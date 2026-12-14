local i18n = require("i18n")

run("i18n: english strings", function()
    assert_eq(i18n.t("first_mention"), "First mention")
    assert_eq(i18n.t("name_groups"), "Name groups")
end)

run("i18n: formatting", function()
    assert_eq(i18n.t("not_found", "Anna"), "“Anna” was not found in this book.")
    assert_eq(i18n.t("all_mentions", 7), "All mentions (7)")
end)

run("i18n: unknown key returns key", function()
    assert_eq(i18n.t("no_such_key"), "no_such_key")
end)

run("i18n: every key used in main.lua exists", function()
    local f = assert(io.open(PLUGIN_DIR .. "/main.lua", "r"))
    local src = f:read("*a")
    f:close()
    local seen = {}
    for key in string.gmatch(src, 'i18n%.t%("([%w_]+)"') do
        seen[key] = true
        assert_true(i18n._strings[key] ~= nil,
                    "missing string key used in main.lua: " .. key)
    end
    -- Sanity: the scan actually found the call sites.
    local count = 0
    for _ in pairs(seen) do count = count + 1 end
    assert_true(count >= 20, "expected many i18n.t call sites, got " .. count)
end)

run("i18n: no unused string keys", function()
    local f = assert(io.open(PLUGIN_DIR .. "/main.lua", "r"))
    local src = f:read("*a")
    f:close()
    for key in pairs(i18n._strings) do
        -- Keys may be passed via conditional expressions, so search
        -- for the quoted key anywhere in main.lua.
        assert_true(string.find(src, '"' .. key .. '"', 1, true) ~= nil,
                    "unused string key: " .. key)
    end
end)

run("i18n: english only, no language switching", function()
    -- No per-language tables, no language() selector.
    assert_eq(i18n.language, nil)
    assert_eq(type(i18n._strings.first_mention), "string")
    local f = assert(io.open(PLUGIN_DIR .. "/i18n.lua", "r"))
    local src = f:read("*a")
    f:close()
    assert_true(string.find(src, "G_reader_settings", 1, true) == nil,
                "i18n must not read KOReader language setting")
end)
