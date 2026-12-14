-- Syntax-check every plugin Lua file with loadfile (compile only,
-- never execute main.lua/_meta.lua — they require KOReader).
local files = { "_meta.lua", "main.lua", "core.lua", "i18n.lua" }
for _, name in ipairs(files) do
    run("syntax: " .. name, function()
        local chunk, err = loadfile(PLUGIN_DIR .. "/" .. name)
        assert_true(chunk ~= nil, tostring(err))
    end)
end
