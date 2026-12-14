--[[--
First Mention — pure-Lua core logic (no KOReader dependencies).

Everything here is unit-tested off-device with a plain Lua
interpreter (tests/run_tests.lua). The KOReader glue in main.lua
only feeds text/results in and renders what comes back.

Responsibilities:
  * term normalisation (trim, collapse whitespace, strip wrapping
    punctuation from a selection)
  * case-insensitive matching incl. Polish/Latin diacritics
    (Lua's string.lower is ASCII-only, so we fold UTF-8 ourselves)
  * whole-word boundary checks (apostrophes/hyphens inside names)
  * finding occurrences in a plain-text chunk
  * paragraph extraction around a match, with a length cap
  * snippet building for the occurrence list
--]]

local core = {}

----------------------------------------------------------------------
-- UTF-8 helpers
----------------------------------------------------------------------

--- Decode the UTF-8 codepoint starting at byte index i.
-- Returns codepoint, next_index. Invalid bytes are returned as
-- their byte value with width 1, so scanning never stalls.
local function decode(s, i)
    local b = string.byte(s, i)
    if not b then return nil, i end
    if b < 0x80 then return b, i + 1 end
    local function cont(j)
        local c = string.byte(s, j)
        if c and c >= 0x80 and c < 0xC0 then return c - 0x80 end
        return nil
    end
    if b >= 0xC2 and b < 0xE0 then
        local c1 = cont(i + 1)
        if c1 then return (b - 0xC0) * 0x40 + c1, i + 2 end
    elseif b >= 0xE0 and b < 0xF0 then
        local c1, c2 = cont(i + 1), cont(i + 2)
        if c1 and c2 then
            return (b - 0xE0) * 0x1000 + c1 * 0x40 + c2, i + 3
        end
    elseif b >= 0xF0 and b < 0xF5 then
        local c1, c2, c3 = cont(i + 1), cont(i + 2), cont(i + 3)
        if c1 and c2 and c3 then
            return (b - 0xF0) * 0x40000 + c1 * 0x1000 + c2 * 0x40 + c3, i + 4
        end
    end
    return b, i + 1
end
core._decode = decode

local function encode(cp)
    if cp < 0x80 then
        return string.char(cp)
    elseif cp < 0x800 then
        return string.char(0xC0 + math.floor(cp / 0x40),
                           0x80 + (cp % 0x40))
    elseif cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 0x1000),
                           0x80 + (math.floor(cp / 0x40) % 0x40),
                           0x80 + (cp % 0x40))
    else
        return string.char(0xF0 + math.floor(cp / 0x40000),
                           0x80 + (math.floor(cp / 0x1000) % 0x40),
                           0x80 + (math.floor(cp / 0x40) % 0x40),
                           0x80 + (cp % 0x40))
    end
end
core._encode = encode

--- Is this codepoint a letter (for word-boundary purposes)?
-- Covers ASCII, Latin-1 supplement and Latin Extended-A (Polish
-- ą ć ę ł ń ó ś ź ż and friends), Greek and Cyrillic blocks.
local function is_letter(cp)
    if not cp then return false end
    if (cp >= 0x41 and cp <= 0x5A) or (cp >= 0x61 and cp <= 0x7A) then
        return true
    end
    if cp >= 0xC0 and cp <= 0x24F and cp ~= 0xD7 and cp ~= 0xF7 then
        return true -- Latin-1 letters + Latin Extended-A/B
    end
    if cp >= 0x370 and cp <= 0x3FF then return true end -- Greek
    if cp >= 0x400 and cp <= 0x4FF then return true end -- Cyrillic
    return false
end
core.is_letter = is_letter

local function is_digit(cp)
    return cp ~= nil and cp >= 0x30 and cp <= 0x39
end

--- Lowercase one codepoint. ASCII + Latin-1 + Latin Extended-A
-- pairs (even/odd pattern mostly holds there) + Greek + Cyrillic.
local function lower_cp(cp)
    if cp >= 0x41 and cp <= 0x5A then return cp + 0x20 end
    if cp >= 0xC0 and cp <= 0xDE and cp ~= 0xD7 then return cp + 0x20 end
    -- Latin Extended-A case pairs flip parity mid-block:
    -- Ā(0x100)/ā .. Ķ(0x136)/ķ are even/odd, then
    -- Ĺ(0x139)/ĺ .. Ň(0x147)/ň are odd/even (incl. Ł 0x141,
    -- Ń 0x143), then Ŋ(0x14A)/ŋ .. Ŷ(0x176)/ŷ even/odd again
    -- (incl. Ś 0x15A). Polish Ą 0x104, Ć 0x106, Ę 0x118 fall in
    -- the first range. Ź/Ż/Ž are odd one-offs at the end.
    if cp >= 0x100 and cp <= 0x137 and cp % 2 == 0 then return cp + 1 end
    if cp >= 0x139 and cp <= 0x148 and cp % 2 == 1 then return cp + 1 end
    if cp >= 0x14A and cp <= 0x177 and cp % 2 == 0 then return cp + 1 end
    if cp == 0x179 or cp == 0x17B or cp == 0x17D then return cp + 1 end
    if cp >= 0x391 and cp <= 0x3AB and cp ~= 0x3A2 then return cp + 0x20 end
    if cp >= 0x410 and cp <= 0x42F then return cp + 0x20 end
    if cp >= 0x400 and cp <= 0x40F then return cp + 0x50 end
    return cp
end

--- Case-fold a whole string (UTF-8 aware).
function core.fold(s)
    if not s then return "" end
    local out, i, n = {}, 1, #s
    while i <= n do
        local cp, nxt = decode(s, i)
        out[#out + 1] = encode(lower_cp(cp))
        i = nxt
    end
    return table.concat(out)
end

----------------------------------------------------------------------
-- Term normalisation
----------------------------------------------------------------------

--- Normalise a selected/typed term: collapse whitespace, trim,
-- strip wrapping punctuation/quotes a selection often drags along
-- (but keep internal apostrophes/hyphens: O'Brien, Anne-Marie).
function core.normalize_term(s)
    if not s then return "" end
    s = string.gsub(s, "%s+", " ")
    s = string.gsub(s, "^%s+", "")
    s = string.gsub(s, "%s+$", "")
    -- Strip leading/trailing punctuation (ASCII + common quotes).
    local changed = true
    while changed and #s > 0 do
        changed = false
        local first = string.sub(s, 1, 1)
        if string.find(".,;:!?()[]{}<>\"'`", first, 1, true) then
            s = string.sub(s, 2)
            changed = true
        end
        -- UTF-8 quotes/dashes at the edges: “ ” ‘ ’ « » — –
        for _, p in ipairs({ "“", "”", "‘", "’", "«", "»", "—", "–" }) do
            if string.sub(s, 1, #p) == p then
                s = string.sub(s, #p + 1)
                changed = true
            end
            if #s >= #p and string.sub(s, -#p) == p then
                s = string.sub(s, 1, -#p - 1)
                changed = true
            end
        end
        local last = string.sub(s, -1)
        if #s > 0 and string.find(".,;:!?()[]{}<>\"'`", last, 1, true) then
            s = string.sub(s, 1, -2)
            changed = true
        end
        s = string.gsub(s, "^%s+", "")
        s = string.gsub(s, "%s+$", "")
    end
    return s
end

function core.is_phrase(term)
    return string.find(term, " ", 1, true) ~= nil
end

----------------------------------------------------------------------
-- Whole-word boundaries
----------------------------------------------------------------------

--- Codepoint immediately before byte index i (nil at start).
local function cp_before(s, i)
    if i <= 1 then return nil end
    local j = i - 1
    -- Walk back over UTF-8 continuation bytes (max 3).
    local steps = 0
    while j > 1 and steps < 3 do
        local b = string.byte(s, j)
        if b >= 0x80 and b < 0xC0 then
            j = j - 1
            steps = steps + 1
        else
            break
        end
    end
    local cp = decode(s, j)
    return cp
end

local function cp_at(s, i)
    if i > #s then return nil end
    local cp = decode(s, i)
    return cp
end

--- Would a match spanning [start_i, end_i] (byte indices, end
-- exclusive) count as a whole word/phrase in `text`?
-- A letter/digit directly adjacent disqualifies it, so "Ann"
-- does not match inside "Anna" or "Ann2". An apostrophe or
-- hyphen adjacent to a letter counts as part of the word, so
-- searching "Brien" does not match "O'Brien", and "Marie" does
-- not match "Anne-Marie" — but searching the full "O'Brien" /
-- "Anne-Marie" matches fine.
function core.is_whole_word(text, start_i, end_i)
    local before = cp_before(text, start_i)
    if before and (is_letter(before) or is_digit(before)) then
        return false
    end
    if before == 0x27 or before == 0x2019 or before == 0x2D then
        -- ' or ’ or - directly before: part of a larger name if a
        -- letter precedes that punctuation.
        local before2 = cp_before(text, start_i - 1)
        -- (start_i-1 is the punctuation byte for ASCII '/-; for the
        -- 3-byte ’ this still lands inside it and decodes to a
        -- continuation byte value, which is not a letter — so also
        -- check three bytes back.)
        if before == 0x2019 then
            before2 = cp_before(text, start_i - 3)
        end
        if before2 and is_letter(before2) then return false end
    end
    local after = cp_at(text, end_i)
    if after and (is_letter(after) or is_digit(after)) then
        return false
    end
    if after == 0x27 or after == 0x2019 or after == 0x2D then
        local after2
        if after == 0x2019 then
            after2 = cp_at(text, end_i + 3)
        else
            after2 = cp_at(text, end_i + 1)
        end
        if after2 and is_letter(after2) then return false end
    end
    return true
end

----------------------------------------------------------------------
-- Occurrence scanning in plain text (fallback path + tests)
----------------------------------------------------------------------

--- Find all whole-word, case-insensitive occurrences of `term`
-- in `text`. Returns list of {start=byte, end_=byte_exclusive}.
-- Whitespace in a phrase term matches any run of whitespace
-- (including newlines) in the text.
function core.find_occurrences(text, term)
    local results = {}
    if not text or not term or term == "" then return results end
    local folded_text = core.fold(text)
    -- Build a Lua pattern from the folded term: escape magic
    -- chars, turn spaces into %s+ so phrases match across line
    -- breaks. Note: folding preserves byte length for the scripts
    -- we handle (lowercase forms have the same UTF-8 width), so
    -- match indices in folded_text are valid in text.
    local pattern = string.gsub(core.fold(term), "([%^%$%(%)%%%.%[%]%*%+%-%?])", "%%%1")
    pattern = string.gsub(pattern, " ", "%%s+")
    local init = 1
    while init <= #folded_text do
        local s, e = string.find(folded_text, pattern, init)
        if not s then break end
        if core.is_whole_word(text, s, e + 1) then
            results[#results + 1] = { start = s, end_ = e + 1 }
        end
        init = s + 1
    end
    return results
end

--- Filter document-search hits to whole-word matches.
-- Each hit needs prev_text / matched_text / next_text (KOReader's
-- findText context). Returns the filtered list (same hit tables).
function core.filter_whole_word_hits(hits)
    local out = {}
    for _, hit in ipairs(hits or {}) do
        local joined = (hit.prev_text or "") .. (hit.matched_text or "")
            .. (hit.next_text or "")
        local start_i = #(hit.prev_text or "") + 1
        local end_i = start_i + #(hit.matched_text or "")
        if core.is_whole_word(joined, start_i, end_i) then
            out[#out + 1] = hit
        end
    end
    return out
end

----------------------------------------------------------------------
-- Paragraph extraction
----------------------------------------------------------------------

local ELLIPSIS = "…"

--- Extract the paragraph around a match.
-- `text` is a context chunk, match at [start_i, end_i).
-- Paragraph boundaries: blank lines (\n\s*\n). If the chunk has
-- no blank lines (typical for findText context), fall back to
-- sentence-ish boundaries around the match. Result is capped at
-- max_chars (counted in codepoints, roughly) with ellipses,
-- always keeping the match visible.
-- Returns paragraph string, match_start_in_paragraph,
-- match_end_in_paragraph (byte indices, end exclusive).
function core.extract_paragraph(text, start_i, end_i, max_chars)
    max_chars = max_chars or 1200
    if not text or text == "" then return "", 1, 1 end
    start_i = math.max(1, math.min(start_i or 1, #text + 1))
    end_i = math.max(start_i, math.min(end_i or start_i, #text + 1))

    -- Expand left to a blank line or start of text.
    local left = 1
    local search_from = 1
    while true do
        local s, e = string.find(text, "\n%s*\n", search_from)
        if not s or e >= start_i then break end
        left = e + 1
        search_from = e + 1
    end
    -- Expand right to a blank line or end of text.
    local right = #text + 1
    local s = string.find(text, "\n%s*\n", end_i)
    if s then right = s end

    local para = string.sub(text, left, right - 1)
    local m_start = start_i - left + 1
    local m_end = end_i - left + 1

    -- Trim leading/trailing whitespace of the paragraph, tracking
    -- the match offset.
    local lead = string.match(para, "^%s*") or ""
    if #lead > 0 then
        para = string.sub(para, #lead + 1)
        m_start = m_start - #lead
        m_end = m_end - #lead
    end
    para = string.gsub(para, "%s+$", "")
    -- Collapse internal newlines/indentation to single spaces for
    -- display, adjusting match offsets by rebuilding.
    if string.find(para, "\n") then
        local before = string.sub(para, 1, m_start - 1)
        local match = string.sub(para, m_start, m_end - 1)
        local after = string.sub(para, m_end)
        before = string.gsub(before, "%s+", " ")
        after = string.gsub(after, "%s+", " ")
        match = string.gsub(match, "%s+", " ")
        para = before .. match .. after
        m_start = #before + 1
        m_end = m_start + #match
    end

    if #para <= max_chars then
        return para, m_start, m_end
    end

    -- Cap: keep a window around the match, preferring to show
    -- more of what follows (the introduction usually continues
    -- after the name).
    local match_len = m_end - m_start
    local budget = math.max(0, max_chars - match_len - 2 * #ELLIPSIS)
    local want_before = math.floor(budget * 0.35)
    local avail_before = m_start - 1
    local avail_after = #para - (m_end - 1)
    local take_before = math.min(avail_before, want_before)
    local take_after = math.min(avail_after, budget - take_before)
    -- Give unused after-budget back to before.
    take_before = math.min(avail_before, budget - take_after)

    local win_start = m_start - take_before
    local win_end = m_end + take_after -- exclusive
    local prefix = win_start > 1 and ELLIPSIS or ""
    local suffix = win_end <= #para and ELLIPSIS or ""
    local window = string.sub(para, win_start, win_end - 1)
    local new_start = #prefix + (m_start - win_start) + 1
    local new_end = new_start + match_len
    return prefix .. window .. suffix, new_start, new_end
end

--- Short one-line snippet around a match (occurrence list).
function core.snippet(text, start_i, end_i, radius)
    radius = radius or 60
    if not text then return "" end
    local from = math.max(1, (start_i or 1) - radius)
    local to = math.min(#text, (end_i or start_i or 1) + radius)
    local s = string.sub(text, from, to)
    s = string.gsub(s, "%s+", " ")
    s = string.gsub(s, "^%s+", "")
    s = string.gsub(s, "%s+$", "")
    if from > 1 then s = ELLIPSIS .. s end
    if to < #text then s = s .. ELLIPSIS end
    return s
end

--- Build a display paragraph from a findText hit's context parts.
function core.paragraph_from_hit(hit, max_chars)
    local prev = hit.prev_text or ""
    local matched = hit.matched_text or ""
    local nxt = hit.next_text or ""
    local joined = prev .. matched .. nxt
    return core.extract_paragraph(joined, #prev + 1,
                                  #prev + #matched + 1, max_chars)
end

----------------------------------------------------------------------
-- Name groups (aliases / nicknames)
--
-- A group is a list of alias display forms, e.g.
-- { "Anna", "Ann", "Ania" }. Groups are per-book (characters are
-- per-book) and stored by main.lua in the book's sidecar
-- doc_settings. All functions here are pure: they take a groups
-- list and return a new sanitized one, never mutating the input.
--
-- Invariants of a sanitized groups list:
--   * every group has >= 2 aliases (a singleton is not a group)
--   * no alias appears twice, within a group or across groups
--     (identity is case/diacritic-folded: "Żaneta" == "żaneta")
--   * overlapping groups are merged into one
----------------------------------------------------------------------

--- Identity key for a term: normalized + folded.
function core.term_key(term)
    return core.fold(core.normalize_term(term or ""))
end

--- Parse a comma-separated alias list ("Anna, Ann, Ania") into
-- normalized, deduped display forms, order preserved.
function core.parse_alias_list(text)
    local out, seen = {}, {}
    for part in string.gmatch(text or "", "[^,]+") do
        local term = core.normalize_term(part)
        local key = core.term_key(term)
        if term ~= "" and not seen[key] then
            seen[key] = true
            out[#out + 1] = term
        end
    end
    return out
end

--- Sanitize raw groups (from storage or user input): normalize
-- aliases, drop empties/duplicates, merge groups that share an
-- alias, drop groups left with fewer than 2 aliases.
function core.sanitize_groups(raw)
    local groups = {}
    for _, raw_group in ipairs(raw or {}) do
        if type(raw_group) == "table" then
            local group, seen = {}, {}
            for _, alias in ipairs(raw_group) do
                if type(alias) == "string" then
                    local term = core.normalize_term(alias)
                    local key = core.term_key(term)
                    if term ~= "" and not seen[key] then
                        seen[key] = true
                        group[#group + 1] = term
                    end
                end
            end
            if #group > 0 then groups[#groups + 1] = group end
        end
    end
    -- Merge overlapping groups until stable.
    local merged_any = true
    while merged_any do
        merged_any = false
        for i = 1, #groups do
            if not groups[i] then break end -- list shrank mid-loop
            local keys = {}
            for _, alias in ipairs(groups[i]) do
                keys[core.term_key(alias)] = true
            end
            for j = #groups, i + 1, -1 do
                local overlap = false
                for _, alias in ipairs(groups[j]) do
                    if keys[core.term_key(alias)] then
                        overlap = true
                        break
                    end
                end
                if overlap then
                    for _, alias in ipairs(groups[j]) do
                        if not keys[core.term_key(alias)] then
                            groups[i][#groups[i] + 1] = alias
                            keys[core.term_key(alias)] = true
                        end
                    end
                    table.remove(groups, j)
                    merged_any = true
                end
            end
        end
    end
    local out = {}
    for _, group in ipairs(groups) do
        if #group >= 2 then out[#out + 1] = group end
    end
    return out
end

--- Find the group containing `term` (folded identity).
-- Returns group, index or nil.
function core.find_group(groups, term)
    local key = core.term_key(term)
    if key == "" then return nil end
    for i, group in ipairs(groups or {}) do
        for _, alias in ipairs(group) do
            if core.term_key(alias) == key then
                return group, i
            end
        end
    end
    return nil
end

--- Display parts for a group header: the searched term first
-- (in its stored display form), then the other aliases.
-- Returns primary, others_list. If term is not in the group,
-- primary is the group's first alias.
function core.group_display(group, term)
    local key = core.term_key(term)
    local primary, others = nil, {}
    for _, alias in ipairs(group or {}) do
        if core.term_key(alias) == key and not primary then
            primary = alias
        else
            others[#others + 1] = alias
        end
    end
    if not primary then
        primary = others[1]
        table.remove(others, 1)
    end
    return primary, others
end

--- Add aliases as a new group (merging with any existing groups
-- they overlap). Returns new groups, merged (true if an existing
-- group absorbed the aliases).
function core.create_group(groups, aliases)
    local before = core.sanitize_groups(groups)
    local raw = {}
    for _, g in ipairs(before) do raw[#raw + 1] = g end
    raw[#raw + 1] = aliases
    local after = core.sanitize_groups(raw)
    -- Merged if the result has no more groups than before while
    -- aliases actually landed somewhere.
    local landed = false
    for _, alias in ipairs(aliases or {}) do
        if core.find_group(after, alias) then landed = true end
    end
    return after, landed and #after <= #before
end

--- Add `term` to the group at `index` (merging if the term was
-- in another group). Returns new groups, merged.
function core.add_to_group(groups, term, index)
    local clean = core.sanitize_groups(groups)
    if not clean[index] then return clean, false end
    -- A merge only happens if the term is being pulled out of a
    -- different existing group; adding a fresh term to the
    -- chosen group is a plain save.
    local _, existing_index = core.find_group(clean, term)
    local merged = existing_index ~= nil and existing_index ~= index
    local aliases = {}
    for _, alias in ipairs(clean[index]) do
        aliases[#aliases + 1] = alias
    end
    aliases[#aliases + 1] = term
    local updated = core.create_group(clean, aliases)
    return updated, merged
end

--- Remove `term` from its group. A group left with one alias
-- dissolves (singleton = ungrouped). Returns new groups.
function core.remove_from_group(groups, term)
    local key = core.term_key(term)
    local raw = {}
    for _, group in ipairs(core.sanitize_groups(groups)) do
        local kept = {}
        for _, alias in ipairs(group) do
            if core.term_key(alias) ~= key then
                kept[#kept + 1] = alias
            end
        end
        if #kept > 0 then raw[#raw + 1] = kept end
    end
    return core.sanitize_groups(raw)
end

--- Replace the group at `index` with new aliases (edit).
-- Overlaps with other groups merge. Returns new groups, merged.
function core.set_group(groups, index, aliases)
    local clean = core.sanitize_groups(groups)
    local raw = {}
    for i, group in ipairs(clean) do
        if i ~= index then raw[#raw + 1] = group end
    end
    local before = #raw
    raw[#raw + 1] = aliases
    local after = core.sanitize_groups(raw)
    local landed = false
    for _, alias in ipairs(aliases or {}) do
        if core.find_group(after, alias) then landed = true end
    end
    return after, landed and #after <= before
end

--- Delete the group at `index`. Returns new groups.
function core.delete_group(groups, index)
    local raw = {}
    for i, group in ipairs(core.sanitize_groups(groups)) do
        if i ~= index then raw[#raw + 1] = group end
    end
    return core.sanitize_groups(raw)
end

----------------------------------------------------------------------
-- Merging hits across aliases
----------------------------------------------------------------------

--- Numeric key from an xpointer string for document ordering:
-- "/body/DocFragment[12]/body/p[3]/text()[1].42" -> {12,3,1,42}.
local function xpointer_key(xp)
    local key = {}
    if type(xp) ~= "string" then return key end
    for n in string.gmatch(xp, "%d+") do
        key[#key + 1] = tonumber(n)
    end
    return key
end
core._xpointer_key = xpointer_key

local function hit_sort_key(hit)
    return {
        page = hit.page or math.huge,
        xp = xpointer_key(hit.xpointer),
        pos = hit.position or 0,
    }
end

local function key_less(a, b)
    if a.page ~= b.page then return a.page < b.page end
    local n = math.max(#a.xp, #b.xp)
    for i = 1, n do
        local av, bv = a.xp[i] or 0, b.xp[i] or 0
        if av ~= bv then return av < bv end
    end
    return a.pos < b.pos
end

--- Do two hits point at the same occurrence? True when they
-- share a position (xpointer, or page+offset from page scan),
-- or when one alias's match contains the other's at the same
-- spot ("Anna" inside the "Anna Kowalska" occurrence) — judged
-- by same page and identical preceding-context tail.
local function same_occurrence(a, b)
    if a.xpointer and b.xpointer and a.xpointer == b.xpointer then
        return true
    end
    if a.page and b.page and a.page == b.page
            and a.position and b.position then
        -- Page-scan hits: spans [position, position+len) overlap.
        local a_end = a.position + #(a.matched_text or "")
        local b_end = b.position + #(b.matched_text or "")
        if a.position < b_end and b.position < a_end then
            return true
        end
    end
    if a.page and b.page and a.page == b.page then
        local ma = core.fold(a.matched_text or "")
        local mb = core.fold(b.matched_text or "")
        if ma ~= "" and mb ~= "" and ma ~= mb
                and (string.find(ma, mb, 1, true)
                     or string.find(mb, ma, 1, true)) then
            local tail_a = string.sub(core.fold(a.prev_text or ""), -40)
            local tail_b = string.sub(core.fold(b.prev_text or ""), -40)
            if tail_a ~= "" and tail_a == tail_b then
                return true
            end
        end
    end
    return false
end
core._same_occurrence = same_occurrence

--- Merge per-alias hit lists into one document-ordered list.
-- Each hit should carry .alias (the alias that found it).
-- Duplicate occurrences (overlapping aliases matching the same
-- spot) count once; the longer match wins, as it is the more
-- specific alias. Input order breaks remaining ties stably.
function core.merge_hits(hit_lists)
    local all = {}
    for _, hits in ipairs(hit_lists or {}) do
        for _, hit in ipairs(hits or {}) do
            all[#all + 1] = hit
        end
    end
    -- Stable sort by document position (decorate with index).
    local decorated = {}
    for i, hit in ipairs(all) do
        decorated[i] = { hit = hit, key = hit_sort_key(hit), idx = i }
    end
    table.sort(decorated, function(a, b)
        if key_less(a.key, b.key) then return true end
        if key_less(b.key, a.key) then return false end
        return a.idx < b.idx
    end)
    -- Dedupe with buckets: same_occurrence can only be true for
    -- hits sharing a page or an xpointer, so comparing against
    -- every kept hit (O(n^2)) is wasted work on frequent names.
    local out = {}
    local by_page, by_xpointer = {}, {}
    for _, item in ipairs(decorated) do
        local hit = item.hit
        local dup_index = nil
        if hit.xpointer and by_xpointer[hit.xpointer] then
            dup_index = by_xpointer[hit.xpointer]
        elseif hit.page and by_page[hit.page] then
            for _, i in ipairs(by_page[hit.page]) do
                if same_occurrence(out[i], hit) then
                    dup_index = i
                    break
                end
            end
        end
        if dup_index then
            local kept = out[dup_index]
            if #(hit.matched_text or "") > #(kept.matched_text or "") then
                out[dup_index] = hit
                if hit.xpointer then
                    by_xpointer[hit.xpointer] = dup_index
                end
            end
        else
            out[#out + 1] = hit
            if hit.page then
                by_page[hit.page] = by_page[hit.page] or {}
                local bucket = by_page[hit.page]
                bucket[#bucket + 1] = #out
            end
            if hit.xpointer then by_xpointer[hit.xpointer] = #out end
        end
    end
    return out
end

    ----------------------------------------------------------------------
-- Positions: spoiler-safe filtering + previous mentions
--
-- A position is { page = n, xpointer = "...", position = offset }
-- (any subset). Hits carry the same fields. Comparison uses the
-- same document-order key as merge_hits: page, then numeric
-- xpointer segments, then page offset. When only a page is known
-- for the current spot (paging documents / manual search), a hit
-- on the current page counts as "so far" — page granularity.
----------------------------------------------------------------------

--- Compare hit/position a vs b: -1 (a before b), 0, 1.
function core.compare_position(a, b)
    local ka, kb = hit_sort_key(a or {}), hit_sort_key(b or {})
    if key_less(ka, kb) then return -1 end
    if key_less(kb, ka) then return 1 end
    return 0
end

--- Split document-ordered hits at the current position.
-- Returns so_far (at or before current), ahead (after current).
-- With no usable current position, everything is "so far".
function core.split_hits(hits, current)
    local so_far, ahead = {}, {}
    if not current or (not current.page and not current.xpointer) then
        for _, hit in ipairs(hits or {}) do so_far[#so_far + 1] = hit end
        return so_far, ahead
    end
    for _, hit in ipairs(hits or {}) do
        if core.compare_position(hit, current) <= 0 then
            so_far[#so_far + 1] = hit
        else
            ahead[#ahead + 1] = hit
        end
    end
    return so_far, ahead
end

--- Last `n` hits strictly before the current position (the
-- "where did I last see this name" list), document order.
-- A hit exactly at the current position (the selection itself)
-- is excluded.
function core.previous_hits(hits, current, n)
    n = n or 3
    local before = {}
    if current and (current.page or current.xpointer) then
        for _, hit in ipairs(hits or {}) do
            if core.compare_position(hit, current) < 0 then
                before[#before + 1] = hit
            end
        end
    end
    local out = {}
    for i = math.max(1, #before - n + 1), #before do
        out[#out + 1] = before[i]
    end
    return out
end

--- First `n` hits.
function core.first_hits(hits, n)
    local out = {}
    for i = 1, math.min(n or 3, #(hits or {})) do
        out[#out + 1] = hits[i]
    end
    return out
end

----------------------------------------------------------------------
-- Mention list labels (no truncation: KOReader's Menu paginates)
----------------------------------------------------------------------

--- One label per hit, all of them — no artificial cap.
-- `page_label` is a function(page) -> string (i18n in main.lua).
function core.mention_labels(hits, show_alias, page_label)
    local labels = {}
    for _, hit in ipairs(hits or {}) do
        local prev = hit.prev_text or ""
        local matched = hit.matched_text or ""
        local joined = prev .. matched .. (hit.next_text or "")
        local snippet = core.snippet(joined, #prev + 1,
                                     #prev + #matched + 1, 55)
        local label = snippet
        if hit.page and page_label then
            label = page_label(hit.page) .. " · " .. snippet
        end
        if show_alias and hit.alias then
            label = hit.alias .. " · " .. label
        end
        labels[#labels + 1] = label
    end
    return labels
end

----------------------------------------------------------------------
-- Page-text flattening (PDF fallback)
--
-- MuPDF-backed getPageText may return a table (lines/blocks of
-- strings) instead of a plain string, depending on engine and
-- KOReader version. Flatten recursively to plain text.
----------------------------------------------------------------------

function core.flatten_page_text(value)
    if type(value) == "string" then return value end
    if type(value) ~= "table" then return "" end
    -- Common shape: { text = "..." } nodes.
    if type(value.text) == "string" and #value == 0 then
        return value.text
    end
    local parts = {}
    for _, item in ipairs(value) do
        local flat = core.flatten_page_text(item)
        if flat ~= "" then parts[#parts + 1] = flat end
    end
    return table.concat(parts, "\n")
end

--- Does any sampled page text contain real text? Used to tell
-- "name not in book" apart from "scanned PDF, no text layer".
function core.has_searchable_text(samples)
    for _, sample in ipairs(samples or {}) do
        local text = core.flatten_page_text(sample)
        if string.find(text, "%a") then return true end
    end
    return false
end

----------------------------------------------------------------------
-- Result cache (per book, stored by main.lua in doc_settings)
--
-- Whole-book merged hit lists are cached per alias set, so repeat
-- lookups are instant and spoiler-safe filtering happens at
-- display time (toggling it never invalidates the cache).
--
-- Cache shape (plain tables, sidecar-serialisable):
--   { version = 1, entries = { [key] = {
--       aliases = {...}, fingerprint = "...", hits = {...},
--       created = ts, last_used = ts } } }
--
-- Invalidation:
--   * book file changed -> fingerprint mismatch (size/mtime/md5,
--     computed by main.lua) drops the entry;
--   * group edited -> alias set changes -> different key, the old
--     entry is simply never hit again and gets pruned;
--   * manual "Clear cache" in Tools.
-- Pruning: at most max_entries entries and max_total_hits cached
-- hits; least-recently-used entries go first.
--
-- Stored context is trimmed (last/first CONTEXT_KEEP bytes of
-- prev/next text): enough for the paragraph popup and snippets,
-- without bloating the sidecar on a 5000-mention name.
----------------------------------------------------------------------

core.CACHE_VERSION = 1
core.CACHE_MAX_ENTRIES = 50
core.CACHE_MAX_TOTAL_HITS = 20000
local CONTEXT_KEEP = 900

--- Cache key for an alias set: folded, sorted, joined.
function core.cache_key(aliases)
    local keys = {}
    for _, alias in ipairs(aliases or {}) do
        keys[#keys + 1] = core.term_key(alias)
    end
    table.sort(keys)
    -- Length-prefixed join: injective for any alias content and
    -- safe as a sidecar table key (no control characters).
    local parts = {}
    for _, key in ipairs(keys) do
        parts[#parts + 1] = #key .. ":" .. key
    end
    return table.concat(parts, ";")
end

local function trim_context(hit)
    local prev = hit.prev_text or ""
    local nxt = hit.next_text or ""
    if #prev > CONTEXT_KEEP then prev = string.sub(prev, -CONTEXT_KEEP) end
    if #nxt > CONTEXT_KEEP then nxt = string.sub(nxt, 1, CONTEXT_KEEP) end
    return {
        prev_text = prev,
        matched_text = hit.matched_text or "",
        next_text = nxt,
        page = hit.page,
        position = hit.position,
        xpointer = hit.xpointer,
        alias = hit.alias,
    }
end
core._trim_context = trim_context

local function sanitize_hit(raw)
    if type(raw) ~= "table" then return nil end
    if type(raw.matched_text) ~= "string" then return nil end
    return {
        prev_text = type(raw.prev_text) == "string" and raw.prev_text or "",
        matched_text = raw.matched_text,
        next_text = type(raw.next_text) == "string" and raw.next_text or "",
        page = type(raw.page) == "number" and raw.page or nil,
        position = type(raw.position) == "number" and raw.position or nil,
        xpointer = type(raw.xpointer) == "string" and raw.xpointer or nil,
        alias = type(raw.alias) == "string" and raw.alias or nil,
    }
end

--- Sanitize a raw cache table from storage. Never crashes on
-- corrupt/foreign data; unknown versions start empty.
function core.sanitize_cache(raw)
    local cache = { version = core.CACHE_VERSION, entries = {} }
    if type(raw) ~= "table" or raw.version ~= core.CACHE_VERSION
            or type(raw.entries) ~= "table" then
        return cache
    end
    for key, entry in pairs(raw.entries) do
        if type(key) == "string" and type(entry) == "table"
                and type(entry.hits) == "table" then
            local hits = {}
            for _, raw_hit in ipairs(entry.hits) do
                local hit = sanitize_hit(raw_hit)
                if hit then hits[#hits + 1] = hit end
            end
            cache.entries[key] = {
                aliases = type(entry.aliases) == "table"
                    and entry.aliases or {},
                fingerprint = type(entry.fingerprint) == "string"
                    and entry.fingerprint or nil,
                hits = hits,
                created = type(entry.created) == "number"
                    and entry.created or 0,
                last_used = type(entry.last_used) == "number"
                    and entry.last_used or 0,
            }
        end
    end
    return cache
end

local function cache_total_hits(cache)
    local total = 0
    for _, entry in pairs(cache.entries) do
        total = total + #entry.hits
    end
    return total
end
core._cache_total_hits = cache_total_hits

--- Prune least-recently-used entries until within limits.
-- The entry at `keep_key` (just used/written) is never pruned;
-- if it alone exceeds the hit budget it is kept anyway (a single
-- very frequent name must not make the cache useless).
function core.cache_prune(cache, keep_key, max_entries, max_total_hits)
    max_entries = max_entries or core.CACHE_MAX_ENTRIES
    max_total_hits = max_total_hits or core.CACHE_MAX_TOTAL_HITS
    local function entry_count()
        local n = 0
        for _ in pairs(cache.entries) do n = n + 1 end
        return n
    end
    while entry_count() > max_entries
            or cache_total_hits(cache) > max_total_hits do
        local oldest_key, oldest_used = nil, math.huge
        for key, entry in pairs(cache.entries) do
            if key ~= keep_key and entry.last_used < oldest_used then
                oldest_key, oldest_used = key, entry.last_used
            end
        end
        if not oldest_key then break end
        cache.entries[oldest_key] = nil
    end
    return cache
end

--- Look up cached hits for an alias set.
-- Returns hits, cache (touched for LRU) or nil, cache.
-- A fingerprint mismatch (book file changed) drops the entry.
-- When either side has no fingerprint, the entry is trusted
-- (manual clear remains available).
function core.cache_get(cache, aliases, fingerprint, now)
    cache = core.sanitize_cache(cache)
    local key = core.cache_key(aliases)
    local entry = cache.entries[key]
    if not entry then return nil, cache end
    if fingerprint and entry.fingerprint
            and fingerprint ~= entry.fingerprint then
        cache.entries[key] = nil
        return nil, cache
    end
    entry.last_used = now or entry.last_used
    return entry.hits, cache
end

--- Store merged whole-book hits for an alias set. Returns cache.
function core.cache_put(cache, aliases, fingerprint, hits, now)
    cache = core.sanitize_cache(cache)
    local stored = {}
    for _, hit in ipairs(hits or {}) do
        stored[#stored + 1] = trim_context(hit)
    end
    local key = core.cache_key(aliases)
    cache.entries[key] = {
        aliases = aliases,
        fingerprint = fingerprint,
        hits = stored,
        created = now or 0,
        last_used = now or 0,
    }
    return core.cache_prune(cache, key)
end

function core.cache_clear()
    return { version = core.CACHE_VERSION, entries = {} }
end

return core
