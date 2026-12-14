local _ = require("gettext")
return {
    name = "firstmention",
    fullname = _("First Mention"),
    description = _([[Select a character's name and read the paragraph where it first appears in the book. Whole-word, case-insensitive search with occurrence count, chapter/page location, jump-to-first-mention and a full mention list.]]),
}
