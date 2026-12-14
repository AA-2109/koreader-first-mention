--[[--
First Mention — KOReader plugin entry point.

Select a character's name (long-press / highlight), tap
"First mention", and read the paragraph where that name first
appears in the book — handy when a novel introduces a crowd of
side characters early on. Also available from the main menu
(Tools → First mention of…) to type a name manually.

Names can be grouped with their nicknames/aliases (Anna = Ann =
Ania) per book: selection dialog "Group name…", manager under
Tools → Name groups, stored in the book's sidecar doc_settings.
A grouped lookup searches every alias and merges the hits.

How it works:
  * The selection dialog gets a button via
    ReaderHighlight:addToHighlightDialog (the same hook other
    selection plugins use, e.g. image search / context notes).
  * Searching uses the document's own full-text search
    (document:findText — CREngine for EPUB/FB2/MOBI, MuPDF for
    PDF), asking for generous context words so the paragraph
    around the first hit can be reconstructed. Hits are then
    filtered to whole-word matches in core.lua, so "Ann" does
    not match "Anna".
  * If findText is unavailable, falls back to scanning page text
    (document:getPageText, string or MuPDF table shape) in
    scheduled chunks so the UI stays responsive; tapping the
    progress message cancels. Scanned PDFs (no text layer) get
    a clear message instead of "not found".
  * Whole-book results are cached per alias set in the book's
    sidecar (repeat lookups instant; fingerprint/group-edit/
    manual invalidation, LRU prune — see core.lua).
  * Spoiler-safe counts default ON (Tools toggle): counts and
    lists cover only up to the current position; the popup also
    shows the last mentions before here.
  * Jumping uses GotoXPointer (rolling) / GotoPage (paging)
    after pushing the current location onto KOReader's link
    stack, so the usual "back" gesture returns you.

All matching/paragraph logic lives in core.lua and is unit-tested
off-device. This file is glue and every KOReader call that could
differ between versions/formats is pcall-guarded.
--]]

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local ButtonDialog = require("ui/widget/buttondialog")
local InputDialog = require("ui/widget/inputdialog")
local ConfirmBox = require("ui/widget/confirmbox")
local Menu = require("ui/widget/menu")
local Event = require("ui/event")
local logger = require("logger")

local core = require("core")
local i18n = require("i18n")

-- Safety cap per alias, deliberately far above any real name
-- frequency (WhoIsX caps at 5000): counts are exact in practice;
-- the cap only guards memory on pathological searches ("the").
local MAX_HITS = 50000
local CONTEXT_WORDS = 220      -- findText context each side
local PARAGRAPH_MAX = 1400     -- chars shown in the popup
local GROUPS_SETTING = "firstmention_name_groups" -- doc_settings key
local CACHE_SETTING = "firstmention_cache"        -- doc_settings key
local SPOILER_SETTING = "firstmention_spoiler_safe" -- global setting
local SCAN_PAGES_PER_TICK = 10 -- page-scan fallback chunk size

local FirstMention = WidgetContainer:extend{
    name = "firstmention",
    is_doc_only = true,
}

----------------------------------------------------------------------
-- Lifecycle / entry points
----------------------------------------------------------------------

function FirstMention:init()
    self.ui.menu:registerToMainMenu(self)
    if self.ui.highlight and self.ui.highlight.addToHighlightDialog then
        self.ui.highlight:addToHighlightDialog("first_mention",
            function(reader_highlight)
                return {
                    text = i18n.t("first_mention"),
                    callback = function()
                        local selected = reader_highlight.selected_text
                        local text = selected and selected.text or ""
                        local origin = selected and selected.pos0 or nil
                        if reader_highlight.onClose then
                            reader_highlight:onClose()
                        end
                        self:lookup(text, origin)
                    end,
                }
            end)
        self.ui.highlight:addToHighlightDialog("first_mention_group",
            function(reader_highlight)
                return {
                    text = i18n.t("group_name"),
                    callback = function()
                        local selected = reader_highlight.selected_text
                        local text = selected and selected.text or ""
                        if reader_highlight.onClose then
                            reader_highlight:onClose()
                        end
                        self:groupSelectedTerm(text)
                    end,
                }
            end)
    end
end

function FirstMention:addToMainMenu(menu_items)
    menu_items.first_mention = {
        text = i18n.t("search_name"),
        sorting_hint = "tools",
        callback = function()
            self:promptForName()
        end,
    }
    menu_items.first_mention_groups = {
        text = i18n.t("name_groups"),
        sorting_hint = "tools",
        callback = function()
            self:showGroupManager()
        end,
    }
    menu_items.first_mention_spoiler_safe = {
        text = i18n.t("spoiler_safe"),
        sorting_hint = "tools",
        checked_func = function()
            return self:spoilerSafe()
        end,
        callback = function()
            self:setSpoilerSafe(not self:spoilerSafe())
        end,
    }
    menu_items.first_mention_clear_cache = {
        text = i18n.t("clear_cache"),
        sorting_hint = "tools",
        callback = function()
            self:saveCache(core.cache_clear())
            self:showMessage(i18n.t("cache_cleared"))
        end,
    }
end

--- Spoiler-safe counts (default ON): counts and the mention
-- list only cover the book up to the current position, so a
-- character's later fate (mentions stopping = death, say) is
-- not revealed. Toggle in Tools; persisted globally.
function FirstMention:spoilerSafe()
    local value
    if G_reader_settings then
        local ok, v = pcall(function()
            return G_reader_settings:readSetting(SPOILER_SETTING)
        end)
        if ok then value = v end
    end
    if value == nil then return true end
    return value == true
end

function FirstMention:setSpoilerSafe(enabled)
    if G_reader_settings then
        pcall(function()
            G_reader_settings:saveSetting(SPOILER_SETTING, enabled)
        end)
    end
end

--- Current reading position for spoiler filtering / previous
-- mentions. `origin` (selection start) is the most precise.
function FirstMention:currentPosition(origin)
    local pos = {}
    local origin_xp = (type(origin) == "table" and origin.xpointer)
        or (type(origin) == "string" and origin) or nil
    if origin_xp then pos.xpointer = origin_xp end
    if self.ui and self.ui.getCurrentPage then
        local ok, page = pcall(function()
            return self.ui:getCurrentPage()
        end)
        if ok and type(page) == "number" then pos.page = page end
    end
    if not pos.xpointer and self.ui then
        -- Best-effort rolling xpointer; page alone still works.
        for _, getter in ipairs({
            function() return self.ui.document:getCurrentXPointer() end,
            function() return self.ui.rolling:getCurrentXPointer() end,
            function() return self.ui.rolling.current_xpointer end,
        }) do
            local ok, xp = pcall(getter)
            if ok and type(xp) == "string" then
                pos.xpointer = xp
                break
            end
        end
    end
    return pos
end

----------------------------------------------------------------------
-- Result cache: per-book sidecar, keyed by alias set.
-- Repeat lookups are instant; see core.lua for invalidation
-- (book fingerprint, group edits change the key, LRU prune).
----------------------------------------------------------------------

function FirstMention:loadCache()
    local stored
    if self.ui and self.ui.doc_settings then
        local ok, value = pcall(function()
            return self.ui.doc_settings:readSetting(CACHE_SETTING)
        end)
        if ok then stored = value end
    end
    return core.sanitize_cache(stored)
end

function FirstMention:saveCache(cache)
    if self.ui and self.ui.doc_settings then
        pcall(function()
            self.ui.doc_settings:saveSetting(CACHE_SETTING, cache)
            if self.ui.doc_settings.flush then
                self.ui.doc_settings:flush()
            end
        end)
    end
end

--- Book-file fingerprint for cache invalidation: size + mtime
-- (+ KOReader's partial MD5 when the sidecar has it). Nil when
-- unavailable; core then trusts the cache (manual clear exists).
function FirstMention:bookFingerprint()
    local parts = {}
    local file = self.ui and self.ui.document and self.ui.document.file
    if file then
        for _, mod in ipairs({ "libs/libkoreader-lfs", "lfs" }) do
            local ok, lfs = pcall(require, mod)
            if ok and lfs and lfs.attributes then
                local ok_attr, attr = pcall(lfs.attributes, file)
                if ok_attr and attr then
                    parts[#parts + 1] = tostring(attr.size or "")
                    parts[#parts + 1] = tostring(attr.modification or "")
                end
                break
            end
        end
    end
    if self.ui and self.ui.doc_settings then
        local ok, md5 = pcall(function()
            return self.ui.doc_settings:readSetting("partial_md5_checksum")
        end)
        if ok and type(md5) == "string" then
            parts[#parts + 1] = md5
        end
    end
    if #parts == 0 then return nil end
    return table.concat(parts, ":")
end

function FirstMention:promptForName()
    local dialog
    dialog = InputDialog:new{
        title = i18n.t("first_mention"),
        input_hint = i18n.t("enter_name"),
        buttons = {
            {
                {
                    text = i18n.t("cancel"),
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
                {
                    text = i18n.t("search"),
                    is_enter_default = true,
                    callback = function()
                        local text = dialog:getInputText()
                        UIManager:close(dialog)
                        self:lookup(text, nil)
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

----------------------------------------------------------------------
-- Name groups: per-book storage
--
-- Characters are per-book, so groups live in the book's sidecar
-- settings (ui.doc_settings, the .sdr metadata KOReader keeps
-- next to each book) — they persist across restarts, travel
-- with the book's metadata, and never leak into other books.
-- There is deliberately no global fallback.
----------------------------------------------------------------------

function FirstMention:loadGroups()
    local stored
    if self.ui and self.ui.doc_settings then
        local ok, value = pcall(function()
            return self.ui.doc_settings:readSetting(GROUPS_SETTING)
        end)
        if ok then stored = value end
    end
    return core.sanitize_groups(stored)
end

function FirstMention:saveGroups(groups)
    local clean = core.sanitize_groups(groups)
    if self.ui and self.ui.doc_settings then
        pcall(function()
            self.ui.doc_settings:saveSetting(GROUPS_SETTING, clean)
            if self.ui.doc_settings.flush then
                self.ui.doc_settings:flush()
            end
        end)
    end
    return clean
end

local function group_label(group)
    return table.concat(group, ", ")
end

--- Selection-dialog "Group name…" action.
function FirstMention:groupSelectedTerm(raw_term)
    local term = core.normalize_term(raw_term or "")
    if term == "" then
        self:showMessage(i18n.t("empty_term"))
        return
    end
    local groups = self:loadGroups()
    local group, index = core.find_group(groups, term)
    local items = {}
    if group then
        local _, others = core.group_display(group, term)
        items[#items + 1] = {
            text = i18n.t("group_header", term,
                          table.concat(others, ", ")),
            enabled = false,
        }
        items[#items + 1] = {
            text = i18n.t("edit_group_title") .. ": "
                .. group_label(group),
            callback = function()
                self:editGroup(index)
            end,
        }
        items[#items + 1] = {
            text = i18n.t("remove_from_group", term),
            callback = function()
                self:saveGroups(core.remove_from_group(groups, term))
                self:showMessage(i18n.t("removed_from_group", term))
            end,
        }
    else
        for i, existing in ipairs(groups) do
            items[#items + 1] = {
                text = i18n.t("add_to_group", group_label(existing)),
                callback = function()
                    local updated, merged =
                        core.add_to_group(groups, term, i)
                    updated = self:saveGroups(updated)
                    local joined = core.find_group(updated, term)
                    self:showMessage(i18n.t(
                        merged and "groups_merged" or "group_saved",
                        joined and group_label(joined) or term))
                end,
            }
        end
        items[#items + 1] = {
            text = i18n.t("new_group"),
            callback = function()
                self:editGroup(nil, term .. ", ")
            end,
        }
    end
    local menu
    menu = Menu:new{
        title = i18n.t("group_name"):gsub("…$", "") .. ": " .. term,
        item_table = items,
        close_callback = function()
            UIManager:close(menu)
        end,
    }
    UIManager:show(menu)
end

--- Tools → Name groups: list, add, edit, delete.
function FirstMention:showGroupManager()
    local groups = self:loadGroups()
    local items = {}
    if #groups == 0 then
        items[#items + 1] = {
            text = i18n.t("no_groups"),
            enabled = false,
        }
    end
    for i, group in ipairs(groups) do
        items[#items + 1] = {
            text = group_label(group),
            callback = function()
                self:editGroup(i)
            end,
        }
    end
    items[#items + 1] = {
        text = i18n.t("new_group"),
        callback = function()
            self:editGroup(nil, "")
        end,
    }
    local menu
    menu = Menu:new{
        title = i18n.t("name_groups"),
        item_table = items,
        close_callback = function()
            UIManager:close(menu)
        end,
    }
    UIManager:show(menu)
end

--- Create (index nil) or edit a group via a comma-separated
-- alias prompt. `prefill` seeds the input for new groups.
function FirstMention:editGroup(index, prefill)
    local groups = self:loadGroups()
    local existing = index and groups[index] or nil
    local dialog
    local buttons = {
        {
            {
                text = i18n.t("cancel"),
                callback = function()
                    UIManager:close(dialog)
                end,
            },
            {
                text = i18n.t("save"),
                is_enter_default = true,
                callback = function()
                    local aliases = core.parse_alias_list(
                        dialog:getInputText())
                    UIManager:close(dialog)
                    if #aliases < 2 then
                        self:showMessage(i18n.t("group_needs_two"))
                        return
                    end
                    local updated, merged
                    if index then
                        updated, merged =
                            core.set_group(groups, index, aliases)
                    else
                        updated, merged =
                            core.create_group(groups, aliases)
                    end
                    updated = self:saveGroups(updated)
                    local joined = core.find_group(updated, aliases[1])
                    self:showMessage(i18n.t(
                        merged and "groups_merged" or "group_saved",
                        joined and group_label(joined)
                            or group_label(aliases)))
                end,
            },
        },
    }
    if existing then
        buttons[#buttons + 1] = {
            {
                text = i18n.t("delete_group"),
                callback = function()
                    UIManager:close(dialog)
                    UIManager:show(ConfirmBox:new{
                        text = i18n.t("delete_group_confirm",
                                      group_label(existing)),
                        ok_text = i18n.t("delete_group"),
                        ok_callback = function()
                            self:saveGroups(
                                core.delete_group(groups, index))
                            self:showMessage(i18n.t("group_deleted"))
                        end,
                    })
                end,
            },
        }
    end
    dialog = InputDialog:new{
        title = existing and i18n.t("edit_group_title")
            or i18n.t("new_group_title"),
        input = existing and group_label(existing) or (prefill or ""),
        input_hint = i18n.t("aliases_hint"),
        description = i18n.t("groups_intro"),
        buttons = buttons,
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

----------------------------------------------------------------------
-- Search
----------------------------------------------------------------------

--- Main entry: look up `raw_term`. `origin` is the selection's
-- start position (xpointer table/string) when invoked from a
-- selection, used to detect "this already is the first mention".
function FirstMention:lookup(raw_term, origin)
    local term = core.normalize_term(raw_term or "")
    if term == "" then
        self:showMessage(i18n.t("empty_term"))
        return
    end
    local document = self.ui and self.ui.document
    if not document then
        self:showMessage(i18n.t("no_document"))
        return
    end

    -- If the term belongs to a name group, search every alias
    -- and merge: first mention is the earliest across aliases,
    -- count is the merged total. Ungrouped = exactly as before.
    local group = core.find_group(self:loadGroups(), term)
    local aliases = group or { term }

    -- Cached whole-book results: instant repeat lookups.
    local fingerprint = self:bookFingerprint()
    local cached, cache = core.cache_get(
        self:loadCache(), aliases, fingerprint, os.time())
    if cached then
        self:saveCache(cache) -- persist LRU touch / invalidation
        self:handleHits(term, cached, origin, group, document)
        return
    end

    local cancelled = false
    local progress = InfoMessage:new{
        text = i18n.t(document.findText and "searching"
                      or "searching_tap_cancel", term),
        -- Tapping dismisses; that cancels the chunked page-scan
        -- fallback. Engine findText is synchronous and fast, so
        -- there is nothing to cancel on that path.
        dismiss_callback = function() cancelled = true end,
    }
    UIManager:show(progress)
    local function is_cancelled()
        if cancelled then return true end
        -- Fallback if dismiss_callback is not honoured by this
        -- KOReader version: a tapped-away progress message means
        -- the user cancelled.
        local ok, shown = pcall(function()
            return UIManager:isWidgetShown(progress)
        end)
        return ok and not shown
    end
    -- Let the progress message paint before searching.
    UIManager:scheduleIn(0.1, function()
        self:searchAliases(document, aliases, 1, {},
            is_cancelled,
            function(lists, err)
                if is_cancelled() then return end
                UIManager:close(progress)
                if err == "unsupported" then
                    self:showMessage(i18n.t("unsupported"))
                    return
                end
                local hits = core.merge_hits(lists)
                if #hits == 0 and self:looksScanned(document) then
                    self:showMessage(i18n.t("scanned"))
                    return
                end
                self:saveCache(core.cache_put(
                    self:loadCache(), aliases, fingerprint,
                    hits, os.time()))
                self:handleHits(term, hits, origin, group, document)
            end)
    end)
end

function FirstMention:handleHits(term, hits, origin, group, document)
    if not hits or #hits == 0 then
        if document and self:looksScanned(document) then
            self:showMessage(i18n.t("scanned"))
        else
            self:showMessage(i18n.t("not_found", term))
        end
        return
    end
    self:showResult(term, hits, origin, group)
end

--- Sample first/middle/last page text: no letters anywhere
-- means a scanned-image PDF (or otherwise textless document),
-- which deserves a clearer message than "not found".
function FirstMention:looksScanned(document)
    if not document.getPageText or not document.getPageCount then
        return false
    end
    local ok, count = pcall(function()
        return document:getPageCount()
    end)
    if not ok or not count or count < 1 then return false end
    local samples = {}
    for _, page in ipairs({ 1, math.max(1, math.floor(count / 2)),
                            count }) do
        local ok_text, text = pcall(function()
            return document:getPageText(page)
        end)
        if ok_text then samples[#samples + 1] = text end
    end
    return #samples > 0 and not core.has_searchable_text(samples)
end

--- Search aliases one by one (async: page-scan fallback chunks).
-- done(lists, err) with per-alias hit lists in alias order.
function FirstMention:searchAliases(document, aliases, index, lists,
                                    is_cancelled, done)
    if is_cancelled() then return end
    if index > #aliases then
        done(lists)
        return
    end
    local alias = aliases[index]
    self:searchDocument(document, alias, is_cancelled,
        function(hits, err)
            if is_cancelled() then return end
            if err == "unsupported" then
                done(nil, "unsupported")
                return
            end
            hits = hits or {}
            for _, hit in ipairs(hits) do hit.alias = alias end
            lists[#lists + 1] = hits
            self:searchAliases(document, aliases, index + 1, lists,
                               is_cancelled, done)
        end)
end

--- Async: done(hits) or done(nil, "unsupported").
-- Hits in document order: { prev_text, matched_text, next_text,
-- page, xpointer }.
function FirstMention:searchDocument(document, term, is_cancelled, done)
    if document.findText then
        local ok, hits = pcall(function()
            return self:searchWithFindText(document, term)
        end)
        if ok and hits then
            done(hits)
            return
        end
        if not ok then
            logger.warn("FirstMention: findText failed:", hits)
        end
    end
    if document.getPageText and document.getPageCount then
        self:searchByPages(document, term, is_cancelled, done)
        return
    end
    done(nil, "unsupported")
end

function FirstMention:searchWithFindText(document, term)
    -- Signature used by KOReader's own ReaderSearch:
    -- findText(pattern, origin, reverse, case_insensitive,
    --          nb_context_words, max_hits, regex)
    -- Origin nil/false searches from the start of the book.
    local ok, results = pcall(function()
        return document:findText(term, nil, false, true,
                                 CONTEXT_WORDS, MAX_HITS, false)
    end)
    if not ok or type(results) ~= "table" then
        -- Older/alternate signature without regex flag.
        ok, results = pcall(function()
            return document:findText(term, nil, false, true,
                                     CONTEXT_WORDS, MAX_HITS)
        end)
    end
    if not ok or type(results) ~= "table" then
        return nil
    end
    local hits = {}
    for _, r in ipairs(results) do
        hits[#hits + 1] = {
            prev_text = r.prev_text or "",
            matched_text = r.matched_text or term,
            next_text = r.next_text or "",
            page = r.page,
            -- Rolling docs: start/end are xpointers (strings or
            -- tables with .xpointer). Paging docs: page + rects.
            xpointer = (type(r.start) == "table" and r.start.xpointer)
                or (type(r.start) == "string" and r.start) or nil,
        }
    end
    return core.filter_whole_word_hits(hits)
end


--- Fallback: scan page text in scheduled chunks so the UI stays
-- responsive and the search can be cancelled by tapping the
-- progress message. Handles string and table (MuPDF) page text.
function FirstMention:searchByPages(document, term, is_cancelled, done)
    local ok_count, page_count = pcall(function()
        return document:getPageCount()
    end)
    if not ok_count or not page_count then
        done(nil, "unsupported")
        return
    end
    local hits = {}
    local page = 1
    local function step()
        if is_cancelled() then return end
        local last = math.min(page_count, page + SCAN_PAGES_PER_TICK - 1)
        while page <= last do
            local ok, raw = pcall(function()
                return document:getPageText(page)
            end)
            local text = ok and core.flatten_page_text(raw) or ""
            if text ~= "" then
                for _, occ in ipairs(core.find_occurrences(text, term)) do
                    hits[#hits + 1] = {
                        prev_text = string.sub(text, 1, occ.start - 1),
                        matched_text = string.sub(text, occ.start,
                                                  occ.end_ - 1),
                        next_text = string.sub(text, occ.end_),
                        page = page,
                        position = occ.start,
                        xpointer = nil,
                    }
                    if #hits >= MAX_HITS then
                        done(hits)
                        return
                    end
                end
            end
            page = page + 1
        end
        if page > page_count then
            done(hits)
        else
            UIManager:scheduleIn(0.01, step)
        end
    end
    step()
end

----------------------------------------------------------------------
-- Result popup
----------------------------------------------------------------------

--- `force_whole_book` overrides spoiler-safe for this view
-- (the "Show whole book anyway" escape hatch).
function FirstMention:showResult(term, hits, origin, group,
                                 force_whole_book)
    local current = self:currentPosition(origin)
    local spoiler_safe = self:spoilerSafe() and not force_whole_book
    local visible = hits
    if spoiler_safe then
        visible = core.split_hits(hits, current)
    end

    local title = i18n.t("first_mention") .. ": " .. term
    if group then
        local primary, others = core.group_display(group, term)
        title = i18n.t("first_mention") .. ": " .. primary
            .. " (" .. i18n.t("also") .. ": "
            .. table.concat(others, ", ") .. ")"
    end

    -- Spoiler-safe and not mentioned yet: say so without
    -- revealing anything about later in the book.
    if #visible == 0 then
        local dialog
        dialog = ButtonDialog:new{
            title = title,
            text = i18n.t("not_yet", term),
            buttons = {
                {
                    {
                        text = i18n.t("show_anyway"),
                        callback = function()
                            UIManager:close(dialog)
                            self:showResult(term, hits, origin, group,
                                            true)
                        end,
                    },
                },
                {
                    {
                        text = i18n.t("close"),
                        callback = function()
                            UIManager:close(dialog)
                        end,
                    },
                },
            },
        }
        UIManager:show(dialog)
        return
    end

    local first = visible[1]
    local paragraph = core.paragraph_from_hit(first, PARAGRAPH_MAX)

    local lines = {}
    if #visible == 1 then
        lines[#lines + 1] = i18n.t(spoiler_safe
            and "only_mention_so_far" or "only_mention")
    else
        lines[#lines + 1] = i18n.t(spoiler_safe
            and "first_of_so_far" or "first_of", #visible)
    end
    if group and first.alias
            and core.term_key(first.alias) ~= core.term_key(term) then
        lines[#lines + 1] = i18n.t("matched_as", first.alias)
    end
    local where = self:describeLocation(first)
    if where then lines[#lines + 1] = where end
    if self:isOriginFirst(first, origin) then
        lines[#lines + 1] = i18n.t("this_is_first")
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = paragraph

    -- Last mentions before the current spot (spoiler-safe by
    -- construction): "where did I last see this name?"
    local previous_all = core.previous_hits(hits, current, #hits)
    local previous = core.previous_hits(hits, current, 3)
    if #previous > 0 then
        lines[#lines + 1] = ""
        lines[#lines + 1] = i18n.t("previous_header")
        local labels = core.mention_labels(previous, group ~= nil,
            function(page) return i18n.t("page", page) end)
        for _, label in ipairs(labels) do
            lines[#lines + 1] = "• " .. label
        end
    end

    local dialog
    local buttons = {
        {
            {
                text = i18n.t("go_to_first"),
                callback = function()
                    UIManager:close(dialog)
                    self:jumpTo(first)
                end,
            },
        },
    }
    if #previous_all > 0 then
        buttons[#buttons + 1] = {
            {
                text = i18n.t("previous_mentions", #previous_all),
                callback = function()
                    UIManager:close(dialog)
                    self:showMentionList(term, previous_all, group,
                                         "previous_title")
                end,
            },
        }
    end
    if #visible > 1 then
        buttons[#buttons + 1] = {
            {
                text = i18n.t(spoiler_safe
                    and "all_mentions_so_far" or "all_mentions",
                    #visible),
                callback = function()
                    UIManager:close(dialog)
                    self:showMentionList(term, visible, group,
                        spoiler_safe and "mentions_title_so_far"
                        or "mentions_title")
                end,
            },
        }
    end
    buttons[#buttons + 1] = {
        {
            text = i18n.t("close"),
            callback = function()
                UIManager:close(dialog)
            end,
        },
    }

    dialog = ButtonDialog:new{
        title = title,
        text = table.concat(lines, "\n"),
        buttons = buttons,
    }
    UIManager:show(dialog)
end

--- Every hit is listed — KOReader's Menu paginates; no cap.
function FirstMention:showMentionList(term, hits, group, title_key)
    local labels = core.mention_labels(hits, group ~= nil,
        function(page) return i18n.t("page", page) end)
    local items = {}
    for i, hit in ipairs(hits) do
        items[#items + 1] = {
            text = labels[i],
            callback = function()
                self:jumpTo(hit)
            end,
        }
    end
    local menu
    menu = Menu:new{
        title = i18n.t(title_key or "mentions_title", term),
        item_table = items,
        close_callback = function()
            UIManager:close(menu)
        end,
    }
    UIManager:show(menu)
end

----------------------------------------------------------------------
-- Location helpers
----------------------------------------------------------------------

--- "Chapter title · Page 12 · 3% through the book" (best effort).
function FirstMention:describeLocation(hit)
    local parts = {}
    local page = hit.page
    if not page and hit.xpointer and self.ui.document
            and self.ui.document.getPageFromXPointer then
        local ok, p = pcall(function()
            return self.ui.document:getPageFromXPointer(hit.xpointer)
        end)
        if ok then page = p end
    end
    if page and self.ui.toc and self.ui.toc.getTocTitleByPage then
        local ok, title = pcall(function()
            return self.ui.toc:getTocTitleByPage(page)
        end)
        if ok and title and title ~= "" then
            parts[#parts + 1] = title
        end
    end
    if page then
        parts[#parts + 1] = i18n.t("page", page)
        local ok, total = pcall(function()
            return self.ui.document:getPageCount()
        end)
        if ok and total and total > 0 then
            parts[#parts + 1] = i18n.t("percent",
                math.floor(100 * page / total + 0.5))
        end
    end
    if #parts == 0 then return nil end
    return table.concat(parts, " · ")
end

function FirstMention:isOriginFirst(first, origin)
    if not origin or not first.xpointer then return false end
    local origin_xp = (type(origin) == "table" and origin.xpointer)
        or (type(origin) == "string" and origin) or nil
    return origin_xp ~= nil and origin_xp == first.xpointer
end

function FirstMention:jumpTo(hit)
    -- Push current location so KOReader's back gesture returns.
    if self.ui.link and self.ui.link.addCurrentLocationToStack then
        pcall(function() self.ui.link:addCurrentLocationToStack() end)
    end
    if hit.xpointer then
        self.ui:handleEvent(Event:new("GotoXPointer", hit.xpointer))
    elseif hit.page then
        self.ui:handleEvent(Event:new("GotoPage", hit.page))
    end
end

function FirstMention:showMessage(text)
    UIManager:show(InfoMessage:new{ text = text })
end

return FirstMention
