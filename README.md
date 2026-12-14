# First Mention — KOReader plugin

Select a character's name and instantly reread the paragraph where
that name **first appears** in the book.

Made for novels that introduce a crowd of side characters early
on: a hundred pages later you meet "Żaneta" again, can't quite
place her, long-press the name, tap **First mention**, and read
her introduction paragraph — without losing your place.

## Usage

- **From a selection:** long-press / highlight a name (one word or
  a phrase like `Anna Kowalska`), then tap **First mention** in
  the selection dialog.
- **By typing:** main menu → **Tools → First mention of…**, type
  the name, tap **Search**.

The popup shows:

- the paragraph containing the first occurrence (capped with
  ellipses if very long),
- how many times the name occurs **so far** (spoiler-safe, see
  below) or in the whole book,
- chapter title (when the book has a TOC), page and percentage,
- **Last seen before here** — the last up-to-3 mentions before
  your current spot, with snippets,
- **Go to first mention** — jumps there; KOReader's back gesture
  returns you to where you were,
- **Previous mentions (N)** — every mention before your current
  spot; tap one to jump to it,
- **All mentions so far (N)** — every occurrence up to here
  (the first mentions are at the top); tap one to jump to it.
  The list is not truncated — KOReader's menu paginates it.

If you invoke it on the first occurrence itself, it tells you so.

## Spoiler-safe counts (default on)

Counts and lists cover only the book **up to your current
position**, so a character's later fate isn't revealed by, say,
their mentions abruptly stopping. The popup labels this
("First of 12 mentions so far"). If the name hasn't been
mentioned yet up to here, it says exactly that — with a
**Show whole book anyway** button if you really want to know.

Toggle: main menu → **Tools → First mention: spoiler-safe
counts** (persisted; off = whole-book counts and lists).
Previous mentions are spoiler-safe by construction either way.
Note: when your exact position within the page is unknown
(manual search in a paging document), mentions on the current
page count as "so far" — page granularity.

## Cache

Whole-book results are cached per name/group in the book's
sidecar metadata, so repeat lookups are instant. The cache is
invalidated when the book file changes (size/mtime/MD5
fingerprint), when a group is edited (the alias set is the cache
key, so stale results are never served), or manually via
**Tools → First mention: clear cache**. It keeps at most 50
entries / 20000 cached mentions per book, pruning
least-recently-used first; stored context is trimmed so the
sidecar stays small. Spoiler-safe filtering happens at display
time, so toggling it never invalidates the cache.

## Name groups (nicknames)

Characters go by several names: `Anna` is also `Ann` and `Ania`;
`Anne-Marie` gets called `Marie`. Group them and First mention
searches **all aliases together**: the first mention is the
earliest across every alias, the count is the merged total, the
popup header shows the group (`Ann (also: Anna, Ania)`), notes
which alias actually appears first, and **All mentions** merges
every alias sorted by position with the alias noted per snippet.
Overlapping aliases (`Anna` + `Anna Kowalska`) never double-count
the same occurrence.

- **From a selection:** long-press a name → **Group name…** →
  add it to an existing group, create a new group (type the
  other names comma-separated), edit its group, or remove it
  from its group.
- **Manager:** main menu → **Tools → Name groups** lists this
  book's groups; tap one to edit its aliases or delete it
  (with confirmation), or create a new group.

Rules:

- Groups are **per book** — stored in the book's sidecar
  metadata (`.sdr`, key `firstmention_name_groups`), so they
  persist across restarts and never leak into other books.
  There is no global list.
- A name can only be in one group. Adding it elsewhere **merges**
  the groups (you get a "Groups merged" notice).
- Identity is case/diacritic-insensitive (`Żaneta` = `żaneta`).
- Removing a name that leaves a group with one alias dissolves
  the group.
- This is also the workaround for declined forms: group
  `Żaneta, Żanety, Żanecie` and they search as one character.

## Matching rules

- Case-insensitive, including Polish and other Latin diacritics
  (`ŻANETA` = `żaneta`, `Łukasz` = `łukasz`).
- Whole-word only: searching `Ann` does not match `Anna`;
  searching `Marie` does not match `Anne-Marie`; searching
  `Brien` does not match `O'Brien`. Search the full
  `Anne-Marie` / `O'Brien` instead.
- Phrases match across line breaks.
- Wrapping punctuation from a sloppy selection (`“Anna,”`) is
  stripped automatically.
- Inflected forms are **not** matched automatically: in Polish,
  searching `Żaneta` won't find `Żanety` / `Żanecie`. Group the
  declined forms as aliases (see Name groups) — or accept that
  the first *nominative* mention is what you get.
  (Lemmatisation is out of scope.)

## Install

1. Copy the `firstmention.koplugin` folder into KOReader's
   `plugins/` directory (on Kindle: `koreader/plugins/`).
2. Restart KOReader.
3. Optional: enable/disable under **More tools → Plugin
   management → First Mention**.

## How it works

- Selection button via `ReaderHighlight:addToHighlightDialog`,
  the standard hook for selection-dialog plugins.
- Search via the document's own full-text search
  (`document:findText` — CREngine for EPUB/FB2/MOBI, MuPDF for
  PDF), requesting wide context so the introduction paragraph
  can be reconstructed; hits are filtered to whole-word matches.
- Fallback (no `findText`): scans page text directly in
  scheduled chunks (UI stays responsive; tap the progress
  message to cancel), handling both plain-string and MuPDF
  table-shaped page text.
- Results cached per book (see Cache); merging/deduping hits
  across aliases is bucketed by page, not quadratic.
- Jumps use `GotoXPointer` / `GotoPage` after pushing the
  current location onto KOReader's link stack.
- UI is English-only (it does not follow KOReader's UI
  language). Search matching is still case/diacritic-aware for
  book content.

## Limitations

- Needs searchable text: EPUB/FB2/MOBI/TXT and PDFs with a text
  layer. Scanned-image PDFs get a clear "no searchable text
  layer" message instead of a misleading "not found".
- Paragraph boundaries are reconstructed from search context;
  in oddly-formatted books the "paragraph" may start/end
  mid-thought. It's capped at ~1400 characters.
- A safety cap of 50000 hits per alias guards memory on
  pathological searches (searching "the"); real character names
  never reach it, so counts are exact in practice. The mention
  list itself is uncapped.
- First search of a name scans the whole book (engine search;
  usually fast, slower on huge books/slow e-readers). Repeat
  lookups hit the cache. The page-scan fallback is cancellable;
  engine search is synchronous and is not.
- Name groups and cache are per book (sidecar metadata); they
  don't sync between devices unless the book's `.sdr` does.
- No lemmatisation (see Matching rules) — group declined forms
  manually.
- Not yet verified on a real device: developed and unit-tested
  off-device against KOReader's documented/plugin-common APIs,
  with every version-sensitive call `pcall`-guarded.

## Compared with WhoIsX

[WhoIsX](https://koplugins.com/plugin/jopidovba-a11y/whoisx) is
the closest existing plugin: long-press a name, see its first 3
and last 3 appearances before your current spot. Differences,
based on its published description:

| | WhoIsX | First Mention |
|---|---|---|
| Formats | Reflowable only | EPUB/FB2/MOBI + PDF with text layer |
| Saved/cached | Nothing saved | Per-book result cache + name groups |
| Search cap | 5000 matches | 50000/alias safety cap; list uncapped |
| First appearance | List of first 3 | Introduction paragraph up front; full list |
| Previous appearances | Last 3 before current spot | Last 3 in popup + full previous list |
| Spoiler safety | Searches only up to current spot | Same by default, toggleable to whole book |
| Nicknames/aliases | — | Name groups (Anna = Ann = Ania) |
| Manual name entry | — | Tools → First mention of… |
| Matching | (not documented) | Whole-word, case/diacritic-aware |

Character-tracking plugins also exist (e.g. Context Creator,
Character Tracker) for manual notes/profiles — a different,
heavier job. KOReader's built-in search finds occurrences from
your current position with snippets, not the introduction
paragraph in one tap.

## Development

Pure-Lua core (`core.lua`: matching, paragraph extraction) is
unit-tested off-device:

```bash
lua5.4 tests/run_tests.lua   # 75 tests
```

`main.lua` is KOReader glue only; every version/format-sensitive
call is `pcall`-guarded.

## License

MIT. Not affiliated with the KOReader project.
