--[[--
First Mention — UI strings (English only).

The UI is deliberately English-only and does not follow KOReader's
UI language. Search matching stays case/diacritic-aware for book
content (see core.lua); that is independent of UI language.
--]]

local i18n = {}

local strings = {
    first_mention = "First mention",
    search_name = "First mention of…",
    enter_name = "Name or phrase",
    search = "Search",
    cancel = "Cancel",
    close = "Close",
    go_to_first = "Go to first mention",
    all_mentions = "All mentions (%d)",
    not_found = "“%s” was not found in this book.",
    this_is_first = "This is already the first mention.",
    first_of = "First of %d mentions",
    only_mention = "The only mention in this book",
    page = "Page %d",
    percent = "%d%% through the book",
    searching = "Searching for “%s”…",
    no_document = "Open a book first.",
    unsupported = "First mention needs a document with searchable text (EPUB and similar, or a PDF with a text layer).",
    empty_term = "Select or type a name first.",
    mentions_title = "Mentions of “%s”",
    group_name = "Group name…",
    name_groups = "Name groups",
    also = "also",
    matched_as = "First appears as “%s”",
    group_header = "“%s” is grouped with: %s",
    add_to_group = "Add to: %s",
    new_group = "New group…",
    new_group_title = "New name group",
    edit_group_title = "Edit name group",
    aliases_hint = "Names separated by commas, e.g. Anna, Ann, Ania",
    save = "Save",
    delete_group = "Delete group",
    delete_group_confirm = "Delete this name group?\n\n%s",
    remove_from_group = "Remove “%s” from group",
    group_saved = "Group saved: %s",
    groups_merged = "Groups merged: %s",
    removed_from_group = "“%s” removed from its group.",
    group_deleted = "Group deleted.",
    group_needs_two = "A group needs at least two different names.",
    no_groups = "No name groups in this book yet.",
    groups_intro = "Group a character's names and nicknames (Anna, Ann, Ania) so First mention searches them together. Groups are stored per book.",
    spoiler_safe = "First mention: spoiler-safe counts",
    clear_cache = "First mention: clear cache",
    cache_cleared = "First mention cache cleared for this book.",
    first_of_so_far = "First of %d mentions so far",
    only_mention_so_far = "The only mention so far",
    all_mentions_so_far = "All mentions so far (%d)",
    mentions_title_so_far = "Mentions of “%s” so far",
    previous_mentions = "Previous mentions (%d)",
    previous_title = "Previous mentions of “%s”",
    previous_header = "Last seen before here:",
    not_yet = "“%s” has not been mentioned yet up to here.",
    show_anyway = "Show whole book anyway",
    scanned = "This book has no searchable text layer (scanned PDF?). First mention needs EPUB/FB2/MOBI or a PDF with a text layer.",
    searching_tap_cancel = "Searching for “%s”… Tap to cancel.",
}

--- Look up `key`, optionally string.format-ing extra args.
-- Unknown keys return the key itself (visible in UI, caught by tests).
function i18n.t(key, ...)
    local s = strings[key] or key
    if select("#", ...) > 0 then
        local ok, formatted = pcall(string.format, s, ...)
        if ok then return formatted end
    end
    return s
end

i18n._strings = strings

return i18n
