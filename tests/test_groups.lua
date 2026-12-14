local core = require("core")

local function eq_list(got, want, msg)
    assert_eq(#got, #want, (msg or "list") .. " length")
    for i = 1, #want do
        assert_eq(got[i], want[i], (msg or "list") .. "[" .. i .. "]")
    end
end

run("groups: parse alias list", function()
    eq_list(core.parse_alias_list("Anna, Ann, Ania"),
            { "Anna", "Ann", "Ania" })
    eq_list(core.parse_alias_list(" Anna ,, ANNA ,Anna "),
            { "Anna" }, "deduped folded")
    eq_list(core.parse_alias_list(""), {})
    eq_list(core.parse_alias_list(nil), {})
end)

run("groups: term identity folds case and diacritics", function()
    assert_eq(core.term_key("ŻANETA"), core.term_key("żaneta"))
    assert_eq(core.term_key("  Anna "), core.term_key("anna"))
end)

run("groups: sanitize drops singletons and empties", function()
    local groups = core.sanitize_groups({
        { "Anna", "Ann" }, { "Solo" }, {}, { "", " " }, "junk",
    })
    assert_eq(#groups, 1)
    eq_list(groups[1], { "Anna", "Ann" })
end)

run("groups: sanitize merges overlapping groups", function()
    local groups = core.sanitize_groups({
        { "Anna", "Ann" }, { "Marie", "Anne-Marie" },
        { "ann", "Ania" },
    })
    assert_eq(#groups, 2)
    local group = core.find_group(groups, "ANIA")
    eq_list(group, { "Anna", "Ann", "Ania" })
end)

run("groups: find_group folded, nil when ungrouped", function()
    local groups = { { "Żaneta", "Żanka" } }
    local group, index = core.find_group(groups, "żanka")
    assert_eq(index, 1)
    eq_list(group, { "Żaneta", "Żanka" })
    assert_eq(core.find_group(groups, "Anna"), nil)
    assert_eq(core.find_group(groups, ""), nil)
end)

run("groups: group_display primary is searched term", function()
    local primary, others =
        core.group_display({ "Anna", "Ann", "Ania" }, "ann")
    assert_eq(primary, "Ann")
    eq_list(others, { "Anna", "Ania" })
end)

run("groups: create merges with existing, reports merged", function()
    local groups, merged = core.create_group(
        { { "Anna", "Ann" } }, { "Ann", "Ania" })
    assert_true(merged)
    assert_eq(#groups, 1)
    eq_list(groups[1], { "Anna", "Ann", "Ania" })

    local groups2, merged2 = core.create_group(
        { { "Anna", "Ann" } }, { "Marie", "Anne-Marie" })
    assert_true(not merged2)
    assert_eq(#groups2, 2)
end)

run("groups: add_to_group, term from other group merges", function()
    local groups = { { "Anna", "Ann" }, { "Marie", "Anne-Marie" } }
    local updated, merged = core.add_to_group(groups, "Ania", 1)
    assert_true(not merged)
    eq_list(updated[1], { "Anna", "Ann", "Ania" })

    local updated2, merged2 = core.add_to_group(groups, "Marie", 1)
    assert_true(merged2)
    assert_eq(#updated2, 1)
    eq_list(updated2[1], { "Anna", "Ann", "Marie", "Anne-Marie" })
end)

run("groups: remove dissolves singleton", function()
    local groups = core.remove_from_group(
        { { "Anna", "Ann" } }, "ann")
    assert_eq(#groups, 0)
    local groups2 = core.remove_from_group(
        { { "Anna", "Ann", "Ania" } }, "Ann")
    eq_list(groups2[1], { "Anna", "Ania" })
end)

run("groups: set_group edit merges overlaps", function()
    local groups = { { "Anna", "Ann" }, { "Marie", "Anne-Marie" } }
    local updated, merged = core.set_group(
        groups, 2, { "Marie", "Ann" })
    assert_true(merged)
    assert_eq(#updated, 1)
    local updated2 = core.set_group(groups, 1, { "Anna", "Ania" })
    assert_eq(#updated2, 2)
    eq_list(updated2[2], { "Anna", "Ania" })
end)

run("groups: delete_group", function()
    local groups = core.delete_group(
        { { "Anna", "Ann" }, { "Marie", "Anne-Marie" } }, 1)
    assert_eq(#groups, 1)
    eq_list(groups[1], { "Marie", "Anne-Marie" })
end)

run("groups: input not mutated", function()
    local groups = { { "Anna", "Ann" } }
    core.create_group(groups, { "Ann", "Ania" })
    core.remove_from_group(groups, "Ann")
    eq_list(groups[1], { "Anna", "Ann" })
end)

run("merge hits: earliest across aliases, count is sum", function()
    local anna = {
        { page = 10, alias = "Anna", matched_text = "Anna" },
        { page = 30, alias = "Anna", matched_text = "Anna" },
    }
    local ann = {
        { page = 3, alias = "Ann", matched_text = "Ann" },
        { page = 20, alias = "Ann", matched_text = "Ann" },
    }
    local merged = core.merge_hits({ anna, ann })
    assert_eq(#merged, 4)
    assert_eq(merged[1].alias, "Ann")
    assert_eq(merged[1].page, 3)
    assert_eq(merged[4].page, 30)
end)

run("merge hits: xpointer ordering within page", function()
    local a = { page = 5, alias = "Anna", matched_text = "Anna",
                xpointer = "/body/DocFragment[5]/body/p[9]/text()[1].0" }
    local b = { page = 5, alias = "Ann", matched_text = "Ann",
                xpointer = "/body/DocFragment[5]/body/p[2]/text()[1].0" }
    local merged = core.merge_hits({ { a }, { b } })
    assert_eq(merged[1].alias, "Ann")
    assert_eq(merged[2].alias, "Anna")
end)

run("merge hits: overlapping aliases dedupe, longer wins", function()
    -- "Anna" alias and "Anna Kowalska" alias hit the same spot.
    local short = { page = 4, alias = "Anna", matched_text = "Anna",
                    prev_text = "Then ", next_text = " Kowalska came." }
    local long = { page = 4, alias = "Anna Kowalska",
                   matched_text = "Anna Kowalska",
                   prev_text = "Then ", next_text = " came." }
    local other = { page = 9, alias = "Anna", matched_text = "Anna",
                    prev_text = "Later ", next_text = " left." }
    local merged = core.merge_hits({ { short, other }, { long } })
    assert_eq(#merged, 2)
    assert_eq(merged[1].alias, "Anna Kowalska")
end)

run("merge hits: same xpointer dedupes", function()
    local xp = "/body/DocFragment[1]/body/p[1]/text()[1].5"
    local a = { page = 1, alias = "Marie", matched_text = "Marie",
                xpointer = xp }
    local b = { page = 1, alias = "Anne-Marie",
                matched_text = "Anne-Marie", xpointer = xp }
    local merged = core.merge_hits({ { a }, { b } })
    assert_eq(#merged, 1)
    assert_eq(merged[1].alias, "Anne-Marie")
end)

run("merge hits: page-scan span overlap dedupes", function()
    local a = { page = 2, position = 100, alias = "Anna",
                matched_text = "Anna" }
    local b = { page = 2, position = 100, alias = "Anna Kowalska",
                matched_text = "Anna Kowalska" }
    local c = { page = 2, position = 300, alias = "Anna",
                matched_text = "Anna" }
    local merged = core.merge_hits({ { a, c }, { b } })
    assert_eq(#merged, 2)
    assert_eq(merged[1].alias, "Anna Kowalska")
end)

run("merge hits: empty lists", function()
    assert_eq(#core.merge_hits({ {}, {} }), 0)
    assert_eq(#core.merge_hits(nil), 0)
end)

run("groups: persistence round-trip via mock doc_settings", function()
    -- Mimic KOReader DocSettings: saveSetting/readSetting with a
    -- plain table; values must survive a serialize-ish copy.
    local store = {}
    local doc_settings = {
        saveSetting = function(_, key, value) store[key] = value end,
        readSetting = function(_, key) return store[key] end,
    }
    local groups = core.sanitize_groups({
        { "Anna", "Ann", "Ania" }, { "Anne-Marie", "Marie" },
    })
    doc_settings:saveSetting("firstmention_name_groups", groups)
    -- Simulate reload from sidecar: deep copy through pairs.
    local function deepcopy(v)
        if type(v) ~= "table" then return v end
        local out = {}
        for k, val in pairs(v) do out[k] = deepcopy(val) end
        return out
    end
    local loaded = core.sanitize_groups(deepcopy(
        doc_settings:readSetting("firstmention_name_groups")))
    assert_eq(#loaded, 2)
    eq_list(core.find_group(loaded, "ann"),
            { "Anna", "Ann", "Ania" })
    eq_list(core.find_group(loaded, "MARIE"),
            { "Anne-Marie", "Marie" })
    -- Corrupt/legacy stored data sanitizes instead of crashing.
    local loaded2 = core.sanitize_groups(deepcopy(
        { { "Anna" }, "junk", { "Ann", "ann" } }))
    assert_eq(#loaded2, 0)
end)
