local core = require("core")

run("normalize: trims and collapses whitespace", function()
    assert_eq(core.normalize_term("  Anna   Kowalska \n"), "Anna Kowalska")
end)

run("normalize: strips wrapping punctuation and quotes", function()
    assert_eq(core.normalize_term("“Anna,”"), "Anna")
    assert_eq(core.normalize_term("(Anna)."), "Anna")
    assert_eq(core.normalize_term("«Żaneta»"), "Żaneta")
end)

run("normalize: keeps internal apostrophe and hyphen", function()
    assert_eq(core.normalize_term("O'Brien"), "O'Brien")
    assert_eq(core.normalize_term("Anne-Marie"), "Anne-Marie")
end)

run("normalize: empty and nil", function()
    assert_eq(core.normalize_term(""), "")
    assert_eq(core.normalize_term(nil), "")
    assert_eq(core.normalize_term("   "), "")
end)

run("fold: ASCII and Polish diacritics", function()
    assert_eq(core.fold("ANNA"), "anna")
    assert_eq(core.fold("ŻANETA"), "żaneta")
    assert_eq(core.fold("ŁÓDŹ"), "łódź")
    assert_eq(core.fold("ĄĆĘŃŚŹŻ"), "ąćęńśźż")
end)

run("find: basic occurrences in order", function()
    local text = "Anna came. Later Anna left. anna again."
    local occ = core.find_occurrences(text, "Anna")
    assert_eq(#occ, 3)
    assert_eq(string.sub(text, occ[1].start, occ[1].end_ - 1), "Anna")
    assert_eq(string.sub(text, occ[3].start, occ[3].end_ - 1), "anna")
end)

run("find: whole word only (Ann vs Anna)", function()
    local occ = core.find_occurrences("Ann met Anna and Annabelle.", "Ann")
    assert_eq(#occ, 1)
end)

run("find: not inside larger word either side", function()
    assert_eq(#core.find_occurrences("xAnna Annax Anna", "Anna"), 1)
    assert_eq(#core.find_occurrences("Anna2 2Anna Anna", "Anna"), 1)
end)

run("find: Polish names case-insensitive", function()
    local occ = core.find_occurrences("Żaneta przyszła. Potem ŻANETA wyszła.", "żaneta")
    assert_eq(#occ, 2)
    assert_eq(#core.find_occurrences("Łukasz i łukasz", "ŁUKASZ"), 2)
end)

run("find: apostrophe name whole, part does not match", function()
    assert_eq(#core.find_occurrences("O'Brien smiled.", "O'Brien"), 1)
    assert_eq(#core.find_occurrences("O'Brien smiled.", "Brien"), 0)
    assert_eq(#core.find_occurrences("O’Brien smiled.", "Brien"), 0)
end)

run("find: hyphenated name whole, part does not match", function()
    assert_eq(#core.find_occurrences("Anne-Marie waved.", "Anne-Marie"), 1)
    assert_eq(#core.find_occurrences("Anne-Marie waved.", "Marie"), 0)
    assert_eq(#core.find_occurrences("Anne-Marie waved.", "Anne"), 0)
end)

run("find: phrase across whitespace and newline", function()
    local text = "Anna Kowalska entered.\nAnna\nKowalska left."
    assert_eq(#core.find_occurrences(text, "Anna Kowalska"), 2)
end)

run("find: punctuation boundaries ok", function()
    assert_eq(#core.find_occurrences("“Anna!” (Anna) Anna.", "Anna"), 3)
end)

run("find: pattern magic chars in term are literal", function()
    assert_eq(#core.find_occurrences("Mr. Smith and MrX Smith", "Mr. Smith"), 1)
end)

run("find: empty term / no match", function()
    assert_eq(#core.find_occurrences("hello", ""), 0)
    assert_eq(#core.find_occurrences("hello", "Anna"), 0)
end)

run("filter hits: whole-word using context", function()
    local hits = {
        { prev_text = "met ", matched_text = "Ann", next_text = "a today" },
        { prev_text = "met ", matched_text = "Ann", next_text = " today" },
        { prev_text = "x", matched_text = "Ann", next_text = " today" },
    }
    local out = core.filter_whole_word_hits(hits)
    assert_eq(#out, 1)
    assert_eq(out[1].next_text, " today")
end)

run("paragraph: expands to blank-line boundaries", function()
    local text = "First para.\n\nAnna entered the room. She smiled.\n\nNext para."
    local s = string.find(text, "Anna", 1, true)
    local para = core.extract_paragraph(text, s, s + 4)
    assert_eq(para, "Anna entered the room. She smiled.")
end)

run("paragraph: match offsets correct", function()
    local text = "Intro.\n\nThen Anna arrived late."
    local s = string.find(text, "Anna", 1, true)
    local para, ms, me = core.extract_paragraph(text, s, s + 4)
    assert_eq(string.sub(para, ms, me - 1), "Anna")
end)

run("paragraph: internal newlines collapsed", function()
    local text = "Anna entered\nthe room and\nsmiled."
    local para = core.extract_paragraph(text, 1, 5)
    assert_eq(para, "Anna entered the room and smiled.")
end)

run("paragraph: cap keeps match and adds ellipses", function()
    local filler = string.rep("word ", 200)
    local text = filler .. "Anna arrived. " .. filler
    local s = string.find(text, "Anna", 1, true)
    local para, ms, me = core.extract_paragraph(text, s, s + 4, 200)
    assert_true(#para <= 210, "capped length, got " .. #para)
    assert_eq(string.sub(para, ms, me - 1), "Anna")
    assert_contains(para, "…")
end)

run("paragraph: short text unchanged", function()
    local para = core.extract_paragraph("Anna smiled.", 1, 5)
    assert_eq(para, "Anna smiled.")
end)

run("paragraph from hit context", function()
    local hit = {
        prev_text = "The door opened. ",
        matched_text = "Anna",
        next_text = " Kowalska, the new archivist, stepped in.",
    }
    local para, ms, me = core.paragraph_from_hit(hit)
    assert_contains(para, "Anna Kowalska, the new archivist")
    assert_eq(string.sub(para, ms, me - 1), "Anna")
end)

run("snippet: radius and ellipses", function()
    local text = string.rep("x ", 100) .. "Anna" .. string.rep(" y", 100)
    local s = string.find(text, "Anna", 1, true)
    local snip = core.snippet(text, s, s + 4, 20)
    assert_contains(snip, "Anna")
    assert_true(#snip < 60, "snippet short, got " .. #snip)
end)

run("is_phrase", function()
    assert_true(core.is_phrase("Anna Kowalska"))
    assert_true(not core.is_phrase("Anna"))
end)
