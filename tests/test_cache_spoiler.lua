-- Cache, spoiler-safe filtering, previous mentions, no-cap
-- behaviour, PDF page-text shapes.
local core = require("core")

local function hit(page, matched, xp)
    return {
        prev_text = "before ", matched_text = matched or "Anna",
        next_text = " after", page = page, xpointer = xp,
        alias = matched or "Anna",
    }
end

run("spoiler: split before/at/after current page", function()
    local hits = { hit(1), hit(5), hit(10), hit(20) }
    local so_far, ahead = core.split_hits(hits, { page = 10 })
    assert_eq(#so_far, 3) -- current page counts as so far
    assert_eq(#ahead, 1)
    assert_eq(ahead[1].page, 20)
end)

run("spoiler: split by xpointer within page", function()
    local hits = {
        hit(5, "Anna", "/body/p[1]/text()[1].0"),
        hit(5, "Anna", "/body/p[9]/text()[1].0"),
    }
    local so_far, ahead = core.split_hits(hits,
        { page = 5, xpointer = "/body/p[5]/text()[1].0" })
    assert_eq(#so_far, 1)
    assert_eq(#ahead, 1)
end)

run("spoiler: no current position means whole book", function()
    local so_far, ahead = core.split_hits({ hit(1), hit(99) }, {})
    assert_eq(#so_far, 2)
    assert_eq(#ahead, 0)
    local so_far2 = core.split_hits({ hit(1) }, nil)
    assert_eq(#so_far2, 1)
end)

run("spoiler: first mention ahead yields empty so-far", function()
    local so_far, ahead = core.split_hits({ hit(50) }, { page = 10 })
    assert_eq(#so_far, 0)
    assert_eq(#ahead, 1)
end)

run("previous: last 3 before current, origin excluded", function()
    local hits = { hit(1), hit(2), hit(3), hit(4), hit(5), hit(9) }
    local prev = core.previous_hits(hits, { page = 5 }, 3)
    assert_eq(#prev, 3)
    assert_eq(prev[1].page, 2)
    assert_eq(prev[3].page, 4) -- hit at current page 5 excluded
end)

run("previous: fewer than 3 and none", function()
    assert_eq(#core.previous_hits({ hit(1) }, { page = 5 }, 3), 1)
    assert_eq(#core.previous_hits({ hit(9) }, { page = 5 }, 3), 0)
    assert_eq(#core.previous_hits({ hit(1) }, nil, 3), 0)
end)

run("first_hits: first 3", function()
    local first = core.first_hits({ hit(1), hit(2), hit(3), hit(4) }, 3)
    assert_eq(#first, 3)
    assert_eq(first[3].page, 3)
end)

run("no cap: 6000 hits merge and label fully", function()
    local lists = { {}, {} }
    for i = 1, 3000 do
        lists[1][i] = hit(i, "Anna")
        lists[2][i] = hit(3000 + i, "Ann")
    end
    local merged = core.merge_hits(lists)
    assert_eq(#merged, 6000)
    local labels = core.mention_labels(merged, true,
        function(page) return "Page " .. page end)
    assert_eq(#labels, 6000)
    assert_contains(labels[6000], "Page 6000")
    assert_contains(labels[1], "Anna")
end)

run("pdf: flatten page text shapes", function()
    assert_eq(core.flatten_page_text("plain"), "plain")
    assert_eq(core.flatten_page_text({ "line1", "line2" }),
              "line1\nline2")
    assert_eq(core.flatten_page_text({ { "a", "b" }, { "c" } }),
              "a\nb\nc")
    assert_eq(core.flatten_page_text({ text = "node" }), "node")
    assert_eq(core.flatten_page_text(nil), "")
    assert_eq(core.flatten_page_text(42), "")
end)

run("pdf: searchable-text detection (scanned vs text layer)", function()
    assert_true(core.has_searchable_text({ "", "Chapter one" }))
    assert_true(core.has_searchable_text({ { "words here" } }))
    assert_eq(core.has_searchable_text({ "", "  \n ", "123 ..." }), false)
    assert_eq(core.has_searchable_text({}), false)
end)

run("cache: put/get round-trip", function()
    local cache = core.cache_put(nil, { "Anna", "Ann" }, "fp1",
                                 { hit(1), hit(7, "Ann") }, 100)
    local hits = core.cache_get(cache, { "Ann", "Anna" }, "fp1", 200)
    assert_eq(#hits, 2)
    assert_eq(hits[2].alias, "Ann")
    assert_eq(hits[1].page, 1)
end)

run("cache: empty result is cached, not a miss", function()
    local cache = core.cache_put(nil, { "Nobody" }, "fp", {}, 1)
    local hits = core.cache_get(cache, { "Nobody" }, "fp", 2)
    assert_true(hits ~= nil)
    assert_eq(#hits, 0)
end)

run("cache: fingerprint mismatch invalidates (book changed)", function()
    local cache = core.cache_put(nil, { "Anna" }, "size1:mtime1",
                                 { hit(1) }, 1)
    local hits, after = core.cache_get(cache, { "Anna" },
                                       "size2:mtime2", 2)
    assert_eq(hits, nil)
    -- Entry dropped, not just bypassed.
    local again = core.cache_get(after, { "Anna" }, "size1:mtime1", 3)
    assert_eq(again, nil)
end)

run("cache: missing fingerprint trusts entry", function()
    local cache = core.cache_put(nil, { "Anna" }, nil, { hit(1) }, 1)
    assert_eq(#core.cache_get(cache, { "Anna" }, "fp", 2), 1)
    local cache2 = core.cache_put(nil, { "Anna" }, "fp", { hit(1) }, 1)
    assert_eq(#core.cache_get(cache2, { "Anna" }, nil, 2), 1)
end)

run("cache: group edit changes key, stale entry never served", function()
    local cache = core.cache_put(nil, { "Anna", "Ann" }, "fp",
                                 { hit(1) }, 1)
    -- Group edited to add Ania: different alias set = miss.
    assert_eq(core.cache_get(cache, { "Anna", "Ann", "Ania" },
                             "fp", 2), nil)
    -- Case/diacritic variants of same set still hit.
    assert_eq(#core.cache_get(cache, { "anna", "ANN" }, "fp", 3), 1)
end)

run("cache: LRU prune by entry count", function()
    local cache = core.cache_clear()
    for i = 1, 5 do
        cache = core.cache_put(cache, { "Name" .. i }, "fp",
                               { hit(i) }, i)
    end
    cache = core.cache_prune(cache, core.cache_key({ "Name5" }), 3, 100000)
    local count = 0
    for _ in pairs(cache.entries) do count = count + 1 end
    assert_eq(count, 3)
    assert_eq(core.cache_get(cache, { "Name1" }, "fp", 9), nil)
    assert_true(core.cache_get(cache, { "Name5" }, "fp", 9) ~= nil)
end)

run("cache: prune by total hits, newest kept", function()
    local many = {}
    for i = 1, 100 do many[i] = hit(i) end
    local cache = core.cache_put(nil, { "Old" }, "fp", many, 1)
    cache = core.cache_put(cache, { "New" }, "fp", many, 2)
    cache = core.cache_prune(cache, core.cache_key({ "New" }),
                             50, 150)
    assert_eq(core.cache_get(cache, { "Old" }, "fp", 3), nil)
    assert_eq(#core.cache_get(cache, { "New" }, "fp", 3), 100)
end)

run("cache: single huge entry kept despite hit budget", function()
    local many = {}
    for i = 1, 500 do many[i] = hit(i) end
    local cache = core.cache_put(nil, { "Anna" }, "fp", many, 1)
    cache = core.cache_prune(cache, core.cache_key({ "Anna" }),
                             50, 10)
    assert_eq(#core.cache_get(cache, { "Anna" }, "fp", 2), 500)
end)

run("cache: stored context trimmed", function()
    local big = hit(1)
    big.prev_text = string.rep("x", 5000)
    big.next_text = string.rep("y", 5000)
    local cache = core.cache_put(nil, { "Anna" }, "fp", { big }, 1)
    local hits = core.cache_get(cache, { "Anna" }, "fp", 2)
    assert_true(#hits[1].prev_text <= 900)
    assert_true(#hits[1].next_text <= 900)
end)

run("cache: corrupt storage sanitizes, never crashes", function()
    assert_eq(core.cache_get("garbage", { "Anna" }, "fp", 1), nil)
    assert_eq(core.cache_get({ version = 99, entries = {} },
                             { "Anna" }, "fp", 1), nil)
    local cache = core.sanitize_cache({
        version = core.CACHE_VERSION,
        entries = {
            [core.cache_key({ "Anna" })] =
                { hits = { { matched_text = "Anna", page = 3 },
                              { bogus = true }, "junk" },
                     fingerprint = "fp", last_used = 1 },
            bad = "nope",
        },
    })
    local hits = core.cache_get(cache, { "Anna" }, "fp", 2)
    assert_eq(#hits, 1)
    assert_eq(hits[1].page, 3)
end)

run("cache: clear empties", function()
    local cache = core.cache_put(nil, { "Anna" }, "fp", { hit(1) }, 1)
    cache = core.cache_clear()
    assert_eq(core.cache_get(cache, { "Anna" }, "fp", 2), nil)
end)

run("compare_position: xpointer segment ordering", function()
    assert_eq(core.compare_position(
        { xpointer = "/body/p[2]/text()[1].0" },
        { xpointer = "/body/p[10]/text()[1].0" }), -1)
    assert_eq(core.compare_position({ page = 3 }, { page = 3 }), 0)
end)
