# sideview E3: `dm` import and export Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `sideview(my_dm)` puts one card per `dm` table on the canvas with its foreign keys as one-click suggested joins, and a Data model view writes the canvas's keys back out as `dm` code.

**Architecture:** R expands a `dm` into ordinary cards that carry `dm_keys`, a data source id and a `dm::pull_tbl()` code reference. Declared keys become `kind = "dm"` rows of `sv_suggest_mappings()`, drawn with the CDISC group code; an accepted key is an ordinary join step. The export is one pure JS function, `SideviewPipeline.dmCode()`, fed with the card metadata and the join checks the engine already caches.

**Tech Stack:** R (testthat, shiny, chromote), `dm` 1.1.2 in `Suggests`, vanilla JS in `inst/www` (node for headless tests).

**Spec:** `plans/2026-11-30-e3-dm-design.md` (approved 2026-11-30). Read it with this plan; where the two differ, the spec wins.

## Global Constraints

- `dm` stays in `Suggests`, behind `requireNamespace("dm")`; every test that needs it uses `skip_if_not_installed("dm")`.
- Synthetic data only, built from `sv_cdisc_fixtures()`.
- `inherits(x, "dm")` is tested **before** `sv_is_table_list()`.
- `dm_keys` is never saved in workspace state. No state schema change, no new spline kind, no R twin of `dmCode()`.
- UI text says "data model" or "`dm` object", never bare "DM".
- Exact copy:
  - View label: `Data model (dm package)`. List view section title: `Data model`.
  - Refused key: `These tables already have a join. The other key stays in the dm export.`
  - Toast on open: `<expr>: <n> keys from the dm are drawn as dashed lines. Click one to add it as a join.` (no `<expr>: ` in a module).
  - Buttons: `Hide suggestions`, `Show keys`. Waiting text: `Checking joins...`.
  - `sv_add_card()` with a `dm`: `Add the tables one at a time, or pass the dm to sideviewServer().`
  - Reason: `Foreign key in <dm expr>: <child>(<cols>) to <parent>(<cols>)`; group `dm:<child>~<parent>#<k>`; kind `dm`; confidence `1`.
- Every new R-to-client message carries `ns` in module mode and goes through `onMessage()`. Escape table-derived text before `innerHTML` (prefer `textContent`). Inline SVG icons only, `--sv-*` tokens, CSS scoped under `.sideview-container`. Every global listener is removed in `destroy()`.
- Generated code must `parse()`.
- CRLF files stay CRLF with no BOM (`MEMORY.md`, `NEWS.md`, `DESCRIPTION`, `README.md`, `CLAUDE.md`, `plans/*.md`, `inst/www/sideview.js`, `sideview.css`, `sv-pipeline.js`, `sv-listview.js`, `gui-test-runner.js`, `R/lazy.R`). `R/app_server.R` and `R/say.R` stay LF. New files are LF in the index.
- Commits end with `Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>`. Branch `e/dm`. No push.
- Rscript is `"/c/Program Files/R/R-4.5.2/bin/Rscript.exe"`; node and browser tests need `NOT_CRAN=true`. One test file: `NOT_CRAN=true Rscript -e "devtools::test(filter = '^dm$')"`.

## Review Focus

Most likely first. Each has its test in the named task.

1. **An in-memory `dm`: generated code must use the user's object.** `Pipeline.refFor()` ignores `codeRef` for a card that is not lazy, so the code would name `ae`, which does not exist in the user's session. Expected: pipeline code, auto-clean code and export all say `dm::pull_tbl(my_dm, ae)`. (Task 3)
2. **A `dm` whose expression cannot name it** (`my_dm %>% sideview()` gives `.`, `do.call(sideview, list(my_dm))` gives the whole value, `sideview(list(my_dm))` gives a list element). Expected: no broken or page-long `dm::pull_tbl()`; the code reference falls back to the table name. (Task 1)
3. **A zoomed `dm`** (`dm::dm_zoom_to()` returns class `c("dm_zoomed", "dm")`). Expected: a clear error naming `dm::dm_update_zoomed()` and `dm::dm_discard_zoomed()`, not odd cards. (Task 1)
4. **Zero-row `dm` tables** (an empty schema). `sv_suggest_mappings()` drops tables with no rows. Expected: their declared keys are still suggested and still exported. (Task 2, Task 5)
5. **A card replaced after its join was checked** (`sv_replace_card()` makes the parent non-unique). Expected: the export never keeps a foreign key from the old check. (Task 6)

## File map

| File | Change |
|---|---|
| `R/dm.R` (new) | recognise a `dm`, expand it into cards, data source ids, `dm` suggestion rows |
| `R/sideview.R`, `R/widget.R` | expand `dm` arguments |
| `R/card_store.R`, `R/app_ui.R` | send `dmKeys`, `dm`, `dataSource` |
| `R/copilot.R`, `R/say.R` | `dm` rows and their precedence |
| `R/app_server.R`, `R/module.R` | suggestions on open, auto-clean reference, module support |
| `inst/www/sv-pipeline.js` | card meta, `refFor`, `dmCode` |
| `inst/www/sideview.js`, `sideview.css` | splines on open, refusal, Hide / Show keys, Data model view, snapshot |
| `inst/www/sv-listview.js` | same refusal, Data model section |
| `tests/testthat/helper-dm.R`, `test-dm.R`, `test-dm-code.R`, `test-dm-browser.R` (new) | tests |

---

### Task 1: Recognise a `dm` and turn it into cards

**Files:**
- Create: `R/dm.R`, `tests/testthat/helper-dm.R`, `tests/testthat/test-dm.R`
- Modify: `R/sideview.R:177-262`, `R/widget.R:77-135`, `R/card_store.R:122-150` (`sv_card_payload`), `R/app_ui.R:200-365` (`render_card_tag`), `R/lazy.R:39` (`sv_is_table_list`), `R/codebook.R:275`, `R/describe.R:28`, `R/stack.R:331`, `DESCRIPTION` (Suggests: `dm`)

**Interfaces:**
- Produces:
  - `sv_is_dm(x) -> logical(1)`
  - `sv_dm_expr(e) -> character(1) | NULL`: the deparsed expression when `e` is a symbol or a call that deparses to one line of at most 200 characters and is not `.` and does not use `..1`; else `NULL`.
  - `sv_dm_cards(x, expr = NULL) -> list of sideview_card`. Each card has:
    - `code_ref`: `dm::pull_tbl(<expr>, <table>)`, table backticked when `make.names(table) != table`; the table name when `expr` is `NULL`.
    - `dm = list(expr = <character or NULL>)`
    - `dm_keys = list(pk = <character or NULL>, uks = list(<character>), fks = list(list(cols=, ref_table=, ref_cols=)))`
    - `data_source`
  - `sv_data_source(x) -> list(id = , label = )`: a data frame and anything else collected in R gives `list(id = "memory", label = "memory")`; Arrow gives `list(id = "arrow", label = "Arrow")`; a database tbl (`inherits(x, "tbl_sql")` or `tbl_duckdb_connection`) or a duckdb connection gives `id = "db:<n>"`, one `n` per distinct connection (a package-level list compared with `identical()`), `label` the DBMS name (`"DuckDB"`, `"PostgreSQL"`, `"SQLite"`, else the connection's class). It is computed from the object **before** normalising.
  - `sv_normalize_arg()` sets `card$data_source` on every card.
  - Wire fields from `sv_card_payload()`: `dmKeys` (every `cols`, `pk` and `uks` element wrapped in `I()` or `as.list()` so one column stays a JSON array), `dm` (`list(expr=)`), `dataSource`.
  - Gadget attributes from `render_card_tag()`: `data-dm` (JSON `{"expr": ...}`), `data-dm-keys` (JSON, same shape as `dmKeys`), `data-source` (JSON `{"id","label"}`).

- [ ] **Step 1: Write the fixture** in `helper-dm.R`: `sv_dm_fixture()` returns a real `dm` (base calls, no magrittr) with tables `dm` and `ae` (from `sv_cdisc_fixtures()`), `` `lab results` `` (the fixtures' `lb`), `staff <- data.frame(staff_id = 1:3, role = c("PI", "CRA", "DM lead"))` and `queries <- data.frame(query_id = 1:4, raised_by = c(1L, 2L, 3L, 1L), closed_by = c(2L, 3L, 1L, 2L))`. Keys: PK `dm(STUDYID, USUBJID)`, explicit UK `dm(SUBJID)`, PK `ae(STUDYID, USUBJID, AESEQ)`, PK `staff(staff_id)`; FKs `ae(STUDYID, USUBJID) -> dm`, `` `lab results`(STUDYID, USUBJID) -> dm ``, `queries(raised_by) -> staff`, `queries(closed_by) -> staff`. The helper calls `testthat::skip_if_not_installed("dm")`.

- [ ] **Step 2: Write the failing tests** in `test-dm.R`:

```r
test_that("a dm is expanded before the table-list check: `def` is never a card", {
  d <- sv_dm_fixture()
  app <- sideview(d, run = FALSE)
  names_ <- vapply(app$cards, function(cd) cd$name, "")
  expect_identical(names_, c("dm", "ae", "lab results", "staff", "queries"))
  expect_false("def" %in% names_)
  expect_false(sv_is_table_list(d))
})

test_that("cards carry code_ref, dm_keys and a memory data source", {
  cards <- sv_dm_cards(sv_dm_fixture(), "d")
  by <- stats::setNames(cards, vapply(cards, function(cd) cd$name, ""))
  expect_identical(by$ae$code_ref, "dm::pull_tbl(d, ae)")
  expect_identical(by$`lab results`$code_ref, "dm::pull_tbl(d, `lab results`)")
  expect_identical(by$dm$dm_keys$pk, c("STUDYID", "USUBJID"))
  expect_identical(by$dm$dm_keys$uks, list("SUBJID"))      # explicit only: no PK or implicit rows
  expect_length(by$queries$dm_keys$fks, 2L)
  expect_identical(by$ae$dm_keys$fks[[1]],
                   list(cols = c("STUDYID", "USUBJID"), ref_table = "dm", ref_cols = c("STUDYID", "USUBJID")))
  expect_null(by$queries$dm_keys$pk)
  expect_identical(by$ae$data_source$id, "memory")
})

test_that("an expression that cannot name the dm falls back to the table name", {   # Review Focus 2
  expect_null(sv_dm_expr(quote(.)))
  expect_null(sv_dm_expr(sv_dm_fixture()))
  expect_identical(sv_dm_expr(quote(make_dm(1))), "make_dm(1)")
  d <- sv_dm_fixture()
  for (app in list(do.call(sideview, list(d, run = FALSE)), sideview(list(d), run = FALSE))) {
    expect_identical(app$cards[[2]]$code_ref, "ae")
    expect_null(app$cards[[2]]$dm$expr)
  }
})

test_that("a zoomed dm is refused", {                                              # Review Focus 3
  z <- dm::dm_zoom_to(sv_dm_fixture(), ae)
  expect_error(sideview(z, run = FALSE), "dm_update_zoomed\\(\\) or dm::dm_discard_zoomed\\(\\)")
})
```

Add: `sideview(d, extra = mtcars, run = FALSE)` gives six cards; two `dm`s with a clashing table name give the same error as two tables with one name do today; the widget's `x$cards` for `sideview_widget(d)` has `dmKeys` whose `jsonlite::toJSON(auto_unbox = TRUE)` text contains `"uks":[["SUBJID"]]` and `"cols":["raised_by"]`; the gadget HTML contains `data-dm-keys`; `sv_state_json()` of a state, and the widget's `options`, never contain `dmKeys`; two duckdb file connections give two different `data_source$id`s, both labelled `DuckDB`, and two tables of one connection share an id (skip without duckdb); `sv_codebook(d)`, `sv_describe(d)` and `sv_stack_check(d)` error with `A dm object is not read here: pass dm::dm_get_tables(x).` (one helper, called in `sv_codebook()`, `sv_describe()` and `sv_stack_dots()`, the last of which also serves `sv_stack()` and the compare functions).

- [ ] **Step 3: Run** the `^dm$` filter. Expected: FAIL (`could not find function "sv_dm_cards"`, and `def`-related failures).

- [ ] **Step 4: Implement** `R/dm.R` with the signatures above. Tables from `dm::dm_get_tables(x)`; keys from `dm::dm_get_all_pks(x)` (`pk_col`), `dm::dm_get_all_uks(x)` rows with `kind == "explicit UK"` (`uk_col`), `dm::dm_get_all_fks(x)` (`child_table`, `child_fk_cols`, `parent_table`, `parent_key_cols`); the key columns are `keys`-class lists, so `unclass()` before indexing. A zoomed `dm` stops with: `This dm is zoomed in on a table. Run dm::dm_update_zoomed() or dm::dm_discard_zoomed() first.` In `sideview()` and `sideview_widget()`, after the single-table-list flattening, replace each `dm` element by its cards inside the loop; its `expr` is `sv_dm_expr(dots_exprs[[i]])`, and `NULL` for every element that came out of a flattened list. A `dm`'s own argument name is ignored.

- [ ] **Step 5: Run** the `^dm$`, `widget`, `codebook`, `describe`, `stack` filters. Expected: PASS.

- [ ] **Step 6: Commit** `feat: read a dm object as one card per table`.

---

### Task 2: `dm` rows in `sv_suggest_mappings()`

**Files:**
- Modify: `R/dm.R`, `R/copilot.R:36-200` (and its roxygen: `kind` now includes `"dm"`), `R/say.R` (`sv_say_mappings`), `man/` via `devtools::document()`
- Test: `tests/testthat/test-dm.R`

**Interfaces:**
- Consumes: `sv_is_dm()`, `sv_dm_cards()`, `card$dm`, `card$dm_keys`.
- Produces: `sv_dm_mapping_rows(cards) -> data.frame | NULL` with the columns `from_table, from_col, to_table, to_col, confidence, reason, group, kind`. One row per key column pair; `from_table` is the child. A foreign key whose parent is not among `cards`, or is the child itself, gives no row.

- [ ] **Step 1: Write the failing tests:**

```r
test_that("a dm gives one row per key column pair, grouped per foreign key", {
  d <- sv_dm_fixture()
  res <- as.data.frame(sv_suggest_mappings(d))
  r <- res[res$kind %in% "dm", ]
  expect_identical(nrow(r), 6L)   # 2 + 2 + 1 + 1
  expect_setequal(unique(r$group[r$from_table == "queries"]),
                  c("dm:queries~staff#1", "dm:queries~staff#2"))
  expect_true(all(r$confidence == 1))
  expect_identical(r$reason[r$from_table == "ae"][1],
                   "Foreign key in d: ae(STUDYID, USUBJID) to dm(STUDYID, USUBJID)")
  # a declared key beats every inferred row for the same two tables
  pair <- function(a, b) res[(res$from_table == a & res$to_table == b) | (res$from_table == b & res$to_table == a), ]
  expect_true(all(pair("ae", "dm")$kind == "dm"))
  expect_identical(res$kind[seq_len(6)], rep("dm", 6))
})

test_that("zero-row dm tables keep their suggested keys", {                        # Review Focus 4
  p <- data.frame(id = integer()); k <- data.frame(pid = integer())
  d <- dm::dm_add_fk(dm::dm_add_pk(dm::dm(p = p, k = k), p, id), k, pid, p)
  res <- as.data.frame(sv_suggest_mappings(d))
  expect_identical(res$kind, "dm")
})
```

Add: a self-referencing foreign key gives no row and no error; a one-table `dm` gives the empty result; a module-style card set (`dm$expr` NULL) gives `Foreign key in the dm: ...`; passing the cards of `sv_dm_cards()` instead of the `dm` gives the same rows (this is what Auto Map does, so it shows `dm`, CDISC and heuristic rows together); `sv_suggest_mappings(d, cdisc = FALSE)` still gives the `dm` rows; `min_confidence = 1` keeps them; printing the result does not error and mentions `dm`.

- [ ] **Step 2: Run** the `^dm$` filter. Expected: FAIL (no `dm` rows).

- [ ] **Step 3: Implement.** In `sv_suggest_mappings()`: a `dm` passed as `cards`, in `...` or as a list element is expanded with `sv_dm_cards(x, sv_dm_expr(substitute(cards)))` before the `length(card_list) < 2` return (only the `cards` argument has a usable expression). Compute `sv_dm_mapping_rows()` from **all** normalised cards, before the `nrow > 0` filter, and return them even when fewer than two cards survive it. `dm` rows come first; every pair they name is set in `skip_pair` (both directions) and is also removed from the CDISC and SUPP rule rows. `<k>` numbers the foreign keys between the same two tables, in either direction, from 1 in `dm` order.

- [ ] **Step 4: Run** the `^dm$`, `copilot`, `cdisc` filters. Expected: PASS.

- [ ] **Step 5: Commit** `feat: suggest a dm's foreign keys first`.

---

### Task 3: Generated code names the user's `dm`

**Files:**
- Modify: `inst/www/sv-pipeline.js:493-540` (`setTables`, `refFor`), `inst/www/sideview.js` (card creation near 3405-3430, `syncTableMeta` near 3545), `R/app_server.R:735-750` (auto-clean), `R/codegen.R:757-905` (`sv_auto_clean_rules`)
- Test: `tests/testthat/test-dm-code.R`

**Interfaces:**
- Consumes: wire fields and attributes of Task 1.
- Produces: `Pipeline.tables[name]` also holds `dm` (`{expr}` or `null`), `dmKeys` (object or `null`), `source` (`{id, label}`, default `{id:'memory', label:'memory'}`), `derived` (boolean), `tabular` (boolean), `colNames` (array, every column of the card as imported). `partial` is unchanged. On the card element: `dataset.dm`, `dataset.dmKeys`, `dataset.source` (JSON text), in both the gadget and `addCard()`.

- [ ] **Step 1: Write the failing tests** (with `run_pipeline_js()` and `expect_parses()`):

```r
test_that("an in-memory dm card is written by its code_ref", {                     # Review Focus 1
  out <- run_pipeline_js("
    const p = new P.Pipeline({ pipe: '%>%' });
    p.setTables({
      ae: { codeRef: 'dm::pull_tbl(my_dm, ae)', dm: { expr: 'my_dm' } },
      dm: { codeRef: 'dm::pull_tbl(my_dm, dm)', dm: { expr: 'my_dm' } }
    });
    p.addJoinKeys('ae', 'dm', [{ left: 'USUBJID', right: 'USUBJID' }], 'left_join');
    out = p.compose();")
  expect_match(out, "dm::pull_tbl(my_dm, ae) %>%", fixed = TRUE)
  expect_match(out, "dplyr::left_join(dm::pull_tbl(my_dm, dm)", fixed = TRUE)
  expect_parses(out)
})
```

Add: the same composed code evaluated in an environment holding only `my_dm <- sv_dm_fixture()` returns a data frame with `nrow(ae)` rows; a card with no `dm` and a different `codeRef` that is not lazy still composes by its name (today's behaviour); `setTables` with only `dmKeys` changed returns `true`. In `test-dm.R`, a `testServer`-style (or direct handler) test that the auto-clean reply for an in-memory `dm` card contains `dm::pull_tbl(my_dm, ae)`.

- [ ] **Step 2: Run** `NOT_CRAN=true`, filter `dm`. Expected: FAIL (`ae %>%`).

- [ ] **Step 3: Implement.** `refFor()` returns `m.codeRef` when `(m.lazy || m.dm) && m.codeRef && m.codeRef !== name`. Auto-clean passes `df_name = card$code_ref` with `df_is_code = TRUE` when the card is lazy **or** has `card$dm`, and `code_ref` differs from the name. Today `sv_auto_clean_rules()` honours `df_is_code` only when `lazy`; the in-memory path would backtick the whole call. With `df_is_code = TRUE` and `lazy = FALSE` it must give `dplyr::mutate(dm::pull_tbl(my_dm, ae), ...)`, or `dm::pull_tbl(my_dm, ae) %>% dplyr::mutate(...)` when piped, with no `collect()`; test both forms with `expect_parses()`.

- [ ] **Step 4: Run** the `dm`, `pipeline`, `merged`, `supp`, `stack`, `compare` filters. Expected: PASS.

- [ ] **Step 5: Commit** `feat: generated code reads tables from the dm`.

---

### Task 4: Keys drawn on open, one key per pair, Hide and Show keys

**Files:**
- Modify: `inst/www/sideview.js` (`renderSuggestedSplines` ~3895, `renderSuggestedGroup` ~4037, `showToast` ~9226, `SHORTCUTS` ~1912, Escape handler ~3230-3262, toolbar buttons ~1900, click dispatcher ~2660, the end of the constructor), `inst/www/sideview.css`, `inst/www/sv-listview.js` (`onSuggested`, `groupItem`, `addSuggestedGroup`), `R/widget.R`, `R/app_server.R`
- Test: `tests/testthat/test-dm.R`, `tests/testthat/test-dm-browser.R`

**Interfaces:**
- Consumes: `sv_dm_mapping_rows()`, `card.dm`.
- Produces:
  - widget `options.suggestions`: list of row lists (`I()`-safe), absent when there are none.
  - Gadget: on `session$onFlushed(once = TRUE)`, `sideview_suggested_mappings` with `list(candidates=, count=, open = TRUE)` when there are `dm` rows. No new message type.
  - `engine.showDmSuggestions(rows, announce)`: stores `engine.dmRows`, draws the groups, shows the toast when `announce`. `options.suggestions` calls it after the first layout and after any restored state; a message with `open: true` calls it too.
  - `engine.hideSuggestions()`, `engine.showKeys()`, `engine.dmKeyRefused(from, to, pairs) -> boolean`: true when a join step or connection between the two tables (either direction) exists whose set of pairs differs from `pairs`.
  - Toolbar button `data-action="toggle-suggestions"`.

- [ ] **Step 1: Write the failing R tests:** `sideview_widget(sv_dm_fixture())$x$options$suggestions` has 6 rows, all `kind == "dm"`, and is `NULL` for `sideview_widget(mtcars, iris)`; the gadget server, run with `shiny::testServer` as `test-module.R` does for its sends, dispatches one `sideview_suggested_mappings` with `open = TRUE`.

- [ ] **Step 2: Write the failing browser tests** in `test-dm-browser.R` (pattern of `test-layout-browser.R`: `skip_if_no_browser()`, `sv_start_app()`, `sv_open_page()`, **real** clicks with `b$Input$dispatchMouseEvent`). The app is built from `sv_dm_fixture()`. Assert, in order:
  1. On open there are dashed paths with `data-kind="dm"` for four groups, and a toast whose text ends `4 keys from the dm are drawn as dashed lines. Click one to add it as a join.`
  2. A click on the `ae~dm` group adds one join step with two pairs; one undo removes it entirely.
  3. After accepting `dm:queries~staff#1`, a click on `dm:queries~staff#2` leaves `pipeline.steps` and `pipeline.undoStack.length` unchanged and shows the refusal text; that group's paths stay.
  4. The `Hide suggestions` toolbar button removes every suggested path and the button then reads `Show keys`; clicking it redraws only the groups not yet accepted.
  5. With the canvas owning the keyboard, `Escape` hides them; with the card search dialog open, `Escape` closes the dialog and leaves them.
  6. The `?` dialog lists Esc hiding suggestions.
  7. In the list view, accepting the second `queries~staff` key is refused with the same text.

- [ ] **Step 3: Run** both filters. Expected: FAIL.

- [ ] **Step 4: Implement.**
  - `renderSuggestedGroup`: `kind === 'dm'` uses the CDISC dashed class, title `Suggested join from the dm: ...`, entry `reason: 'dm foreign key'`. Do not filter a `dm` group pair by pair: skip it only when the join between the two tables has exactly its pairs (either direction). In `accept()`, call `dmKeyRefused()` **first**, before the paths are removed or anything is marked accepted. The list view calls the same method.
  - Toast: count the groups actually drawn; singular `1 key from the dm is drawn as a dashed line. Click it to add it as a join.`; prefix `<expr>: ` from the first drawn child card's `dm.expr` when it has one; no toast when 0.
  - `showToast(message, type, key, opts)` gains `opts.action = {label, run}`: a real `<button class="sideview-btn">` after the text. The `dm` toast passes `{label: 'Hide suggestions', run: hideSuggestions}` (browser test 1 asserts the button, and a real click on it hides the paths).
  - The toolbar button is shown while suggestions are drawn, or while `dmRows` is non-empty and a card with `dm` is on the canvas; its label is `Hide suggestions` when paths are drawn, else `Show keys`. `hideSuggestions()` is `clearSuggestedSplines()` plus the label update. Clear and Auto Map keep today's behaviour and update the label.
  - Escape: last branch of the existing handler, only when `ownsKeyboard()` and suggested paths exist. Extend the `Esc` row of `SHORTCUTS` with `, or hide suggested joins`.

- [ ] **Step 5: Run** the `dm`, `copilot`, `layout`, `a11y` filters (`NOT_CRAN=true`) and `node --check inst/www/sideview.js inst/www/sv-listview.js` (one file per call). Expected: PASS.

- [ ] **Step 6: Commit** `feat: draw a dm's keys when the canvas opens`.

---

### Task 5: `dmCode()`

**Files:**
- Modify: `inst/www/sv-pipeline.js` (new function beside `compose`, exported in `api`)
- Test: `tests/testthat/test-dm-code.R`

**Interfaces:**
- Consumes: `Pipeline.tables` fields of Task 3, `Pipeline.prototype.joinSig`.
- Produces:
  - `SideviewPipeline.dmCode(cards, checks, opts) -> {code: string, notes: string[]}`
    - `cards`: array, in canvas order, of `{name, code_ref, is_lazy, lazy_source, derived, tabular, partial, source:{id,label}, dm_keys, columns}`
    - `checks`: object keyed by join signature, values as `joinDiagnostics()` returns them (`{dup_keys_x, dup_keys_y, na_x, na_y}`) or `{error}`; a missing signature is unchecked
    - `opts`: `{steps, pipe}`
  - `Pipeline.prototype.dmCards() -> cards` (from `this.tables`)
  - `Pipeline.prototype.dmCode(checks) -> {code, notes}`
  - `Pipeline.prototype.dmJoins() -> steps`: the enabled join steps between two original tabular cards (the ones the view must check).

**Rules** (spec 5.2 to 5.4):
- Cards used: `tabular` and not `derived`.
- Sources: with more than one `source.id`, or any `arrow` card, return `code: ''` and one note.
  - Mixed: `A dm needs all tables on one source: ae, dm are in memory; lb is in PostgreSQL.` (one clause per source, in card order, joined by `; `; `is` for one table, `are` for more; labels `in memory`, `in Arrow`, `in <label>`).
  - Arrow only: `A dm cannot be written for Arrow tables: ae, lb are in Arrow.`
- Declared keys are written exactly. A declared key naming a column no longer in `columns`: `<table>: <cols> is no longer a column, so that key is left out`. A declared FK whose parent is not among the cards: `<child>: the foreign key to <parent> is left out because <parent> is not on the canvas`.
- A join is ignored when any declared FK connects its two tables (either direction), or when it has no key pairs.
- Left out, each with its note:
  - `<a> ~ <b>: <col> is not a column of <table> itself, so no foreign key`
  - `<name> is a preview here, so the parent side is unknown` (either side `partial`)
  - `<a> ~ <b>: the join has not been checked, so no foreign key`
  - `<a> ~ <b>: the join check failed, so no foreign key`
  - `<a> ~ <b>: neither side has one row per key, so no foreign key`
- A side is unique when its `dup_keys_*` is `0` (`x` is the step's `table`, `y` its `right`). One unique side is the parent; both unique: the right table.
- A join-derived parent whose `na_*` is above 0 keeps its key and adds `<parent>: the key <cols> has missing values; dm::dm_examine_constraints() will report it`.
- (Final review fix) A join-derived foreign key with child keys that have no parent row is kept and adds `<child>: some keys have no row in <parent>; dm::dm_examine_constraints() will report it`; a drawn join on a declared pair whose columns differ from the declared key adds a note too (spec 5.3).
- Join-derived keys only: a parent with no PK gets the first referenced key set (step order) as PK; another set becomes a UK unless it equals one already written. Sets are compared ignoring order; the FK's pairs are reordered to the written key's order.
- `ref_columns` is written only when the referenced columns are not the parent's PK.
- Shape: `dm::dm(...)`, then PKs, UKs, FKs, each in card order (FKs by child, then parent), joined by ` <pipe>\n  `. A table is `name = ref` unless `ref === ident(name)`. One column is bare, several are `c(a, b)`; names go through `ident()`. Notes are `# ` lines above the code (newlines in a note replaced by a space). With nothing to write, `code` is `''`.

- [ ] **Step 1: Write the failing node tests**, one `test_that` per rule, with exact strings. The anchor test:

```r
test_that("a hand-drawn join makes the unique side the parent", {
  out <- run_pipeline_js("
    const cards = [
      { name: 'ae', code_ref: 'ae', source: { id: 'memory', label: 'memory' }, tabular: true, columns: ['USUBJID', 'AESEQ'] },
      { name: 'dm', code_ref: 'dm_tbl', source: { id: 'memory', label: 'memory' }, tabular: true, columns: ['USUBJID', 'AGE'] }];
    const steps = [{ id: 1, kind: 'join', table: 'ae', right: 'dm', type: 'left_join', enabled: true,
                     by: [{ left: 'USUBJID', right: 'USUBJID' }] }];
    const sig = P.Pipeline.prototype.joinSig.call(null, steps[0]);
    out = P.dmCode(cards, { [sig]: { dup_keys_x: 3, dup_keys_y: 0, na_x: 0, na_y: 0 } }, { steps, pipe: '%>%' });")
  expect_identical(out$code, paste0(
    "dm::dm(ae, dm = dm_tbl) %>%\n  dm::dm_add_pk(dm, USUBJID) %>%\n  dm::dm_add_fk(ae, USUBJID, dm)"))
  expect_length(out$notes, 0)
})
```

Cover: left unique (direction flips); both unique (right wins); neither; unchecked; failed (`{error}`); partial side; a key not in `columns`; semi and anti joins count; a disabled step does not; derived and non-tabular cards ignored; missing values note; second key set on a join-derived parent becomes a UK with `ref_columns`; reordered pairs omit `ref_columns`; declared FK between the tables suppresses a join containing it and a join with other columns; a declared self-referencing FK is written; a declared FK to a parent with no PK adds none; missing declared parent and column notes; mixed sources; two database ids with one label count as two sources; Arrow only; `|>`; non-syntactic table and column names; zero cards gives `''`; a card name containing a newline cannot break out of a `#` note. Every non-empty `code` goes through `expect_parses()`.

- [ ] **Step 2: Write the failing round-trip tests:** compose from a real `dm`'s cards and compare keys.

```r
sv_dm_keyset <- function(x) {
  f <- function(df) sort(vapply(seq_len(nrow(df)), function(i) paste(vapply(df, function(col)
    paste(unlist(unclass(col[i])), collapse = "+"), ""), collapse = "|"), ""))
  list(pk = f(dm::dm_get_all_pks(x)[c("table", "pk_col")]),
       uk = f(subset(dm::dm_get_all_uks(x), kind == "explicit UK", c("table", "uk_col"))),
       fk = f(dm::dm_get_all_fks(x)[c("child_table", "child_fk_cols", "parent_table", "parent_key_cols")]))
}
```

`sv_dm_code_for(x, expr)` in `helper-dm.R` builds the node `cards` array from `sv_dm_cards(x, expr)` through `sv_card_payload()` and returns `dmCode()`'s result. Cases, each asserting `sv_dm_keyset(eval(parse(text = res$code), env))` equals `sv_dm_keyset(original)`: the fixture `dm` unedited (both `queries -> staff` keys survive); a `dm` with an FK to a parent with no PK (no PK added); the zero-row `dm` of Task 2 (Review Focus 4); a duckdb-backed `dm` (tables written with `DBI::dbWriteTable`, keys added to `dm::dm()` of the `dplyr::tbl()`s; skip without duckdb). For the duckdb case also assert the notes are empty.

- [ ] **Step 3: Run** filter `dm-code` with `NOT_CRAN=true`. Expected: FAIL (`P.dmCode is not a function`).

- [ ] **Step 4: Implement** as above, pure JS, no DOM. `dmCards()` maps `this.tables`: `code_ref` is `this.refFor(name)`, `is_lazy`/`lazy_source` from `lazy`, `columns` from `colNames`.

- [ ] **Step 5: Run** the filter and `node --check inst/www/sv-pipeline.js`. Expected: PASS.

- [ ] **Step 6: Commit** `feat: compose dm code from cards and join checks`.

---

### Task 6: The Data model view

**Files:**
- Modify: `inst/www/sideview.js` (drawer markup ~2525, `ensureDrawer` ~5212, `activateDrawerTab` ~5256, click dispatcher, `onJoinDiagnostics` ~5902, `renderPipeline`), `inst/www/sideview.css`, `inst/www/sv-listview.js` (`SECTIONS`, `render`)
- Test: `tests/testthat/test-dm-browser.R`

**Interfaces:**
- Consumes: `pipeline.dmCode(this.joinDiag)`, `pipeline.dmJoins()`, `engine.joinDiagFor(step)`, `copyText(text, host)`.
- Produces:
  - `engine.dataModel() -> {pending: boolean, code: string, notes: string[]}`: calls `joinDiagFor()` for every step of `dmJoins()`; `pending` while any is `null`.
  - Pipeline bar button `data-action="show-data-model"`, label `Data model (dm package)`, beside the Code select; a panel with `pre.sideview-code-block > code.sideview-dm-code`, `data-action="copy-dm"`, and `data-action="insert-dm"` rendered only where the Insert button for pipeline code is.
  - List view section key `datamodel`, title `Data model`, after `code`.

- [ ] **Step 1: Write the failing browser tests** (real mouse):
  1. Open the view on the untouched fixture: the text contains `dm::dm_add_fk(ae, c(STUDYID, USUBJID), dm)` and both `queries` foreign keys, and `Checking joins...` is gone.
  2. Copy puts exactly that text through `copyText` (stub the clipboard as `test-copy-browser.R` does).
  3. In the gadget, Insert sends `inject_script` with the same text.
  4. With two plain data frames and a hand-drawn join, the view shows `Checking joins...` and then the FK.
  5. With no keys and no joins, `dmCode` still writes `dm::dm(a, b)`; with only derived cards the panel shows `No tables to write.`
  6. Escaping: a table named `<img src=x onerror=window.__x=1>` appears as text and `window.__x` stays undefined.
  7. The list view section shows the same code and notes, and its Copy works.
  8. **Review Focus 5:** in a module test app, hand-draw `ae -> dm`, open the view (FK present), call `sv_replace_card()` with a `dm` table that has a duplicated key from a button, and assert the view no longer contains `dm_add_fk(ae` and shows the `neither side has one row per key` note.

- [ ] **Step 2: Run** `dm-browser` with `NOT_CRAN=true`. Expected: FAIL.

- [ ] **Step 3: Implement.** Re-render the open panel and list section from `renderPipeline()` and `onJoinDiagnostics()`; a request that gets no answer already becomes `{error}`, so the view never waits forever. Write code and notes with `textContent`. Copy and Insert are disabled while pending or when `code` is `''`; with `code === ''` show the notes (or `No tables to write.`). The panel must not change `generatedCode` or what the existing Copy, Insert and Done use. Fit the narrow layout (`sv-narrow`).

- [ ] **Step 4: Run** `dm-browser`, `layout`, `a11y`, `copy` filters and `node --check` on both JS files. Expected: PASS.

- [ ] **Step 5: Commit** `feat: Data model view in the drawer and list view`.

---

### Task 7: Module mode

**Files:**
- Modify: `R/module.R` (`sideviewServer`, `sv_add_card`, `sv_replace_card`, `sv_module_cards`, `sv_sync_cards`, `sv_module_wire`, `sv_parse_snapshot`), `R/card_store.R:13` (`sv_normalize_cards`), `inst/www/sideview.js` (`sendSnapshot` ~4966, the `onChange` hook ~819)
- Test: `tests/testthat/test-dm.R`

**Interfaces:**
- Consumes: `sv_dm_cards(x, NULL)`, `sv_dm_mapping_rows()`, `engine.dmCode` through `pipeline.dmCode(this.joinDiag)`.
- Produces:
  - `sideview_snapshot` gains `dm_code` (text); `sv_parse_snapshot()` returns `list(code, pipeline, state, dm_code)`, and `dm_code` counts toward the 1e6-byte cap.
  - `proxy$dm_code()`: reactive, `""` until a snapshot arrives.
  - `ctl$send_dm_keys()`: emits `sideview_suggested_mappings` with `list(candidates=, count=, open=)`; `open = TRUE` after `sideview_ready` (after the cards and the queue), `open = FALSE` when keys change later (the browser replaces `dmRows`, redraws if they were drawn, no toast).

- [ ] **Step 1: Write the failing `testServer` tests** (follow `test-module.R`):
  1. `sideviewServer("m", cards = sv_dm_fixture())`: after `sideview_ready`, the sends are five `sideview_card_add` (with `dmKeys`, `codeRef` equal to the name) and then one `sideview_suggested_mappings` with 6 candidates and `open = TRUE`, carrying `ns`.
  2. A snapshot with `dm_code = "dm::dm(ae)"` makes `proxy$dm_code()` return it; a snapshot without `dm_code` gives `""`; an oversized `dm_code` drops the snapshot with the existing warning.
  3. `cards = list(sv_dm_fixture(), mtcars)` errors with `Pass a dm to `cards` on its own; add other tables with sv_add_card().`
  4. `sv_add_card(proxy, sv_dm_fixture(), "x")` and `sv_replace_card()` with a `dm` error with `Add the tables one at a time, or pass the dm to sideviewServer().`
  5. A reactive `cards` returning a `dm`, then the same tables with one FK removed: the child card is sent again with the new `dmKeys`, and a `sideview_suggested_mappings` with `open = FALSE` and one candidate fewer follows.
  6. A reactive that changes into a mixed list keeps the old cards and warns once.

- [ ] **Step 2: Run** `^dm$`. Expected: FAIL.

- [ ] **Step 3: Implement.** `sv_normalize_cards()` expands a top-level `dm` and errors on a list containing one among other items; inside the reactive observer that error is caught, warned once and the old cards kept. `sv_sync_cards()` compares the `dm` rows before and after and calls `send_dm_keys()` when they differ. In the browser, `sendSnapshot()` adds `dm_code: this.pipeline.dmCode(this.joinDiag).code`, and `onJoinDiagnostics()` calls `scheduleSnapshot()` so a finished check reaches R. The snapshot never starts a join check.

- [ ] **Step 4: Add a browser assertion** to `test-dm-browser.R`: in a module app showing `verbatimTextOutput` of `proxy$dm_code()`, the text contains `dm::dm_add_fk(ae` after load, and the toast has no `<expr>:` prefix.

- [ ] **Step 5: Run** the `dm`, `module`, `module-browser` filters. Expected: PASS.

- [ ] **Step 6: Commit** `feat: dm support in module mode`.

---

### Task 8: Docs, version and verification

**Files:**
- Modify: `DESCRIPTION` (Version `0.13.0`), `NEWS.md`, `CLAUDE.md` (input list: snapshot `dm_code`; messages: `sideview_suggested_mappings` carries `open` and `kind "dm"`; `options.suggestions`; one architecture bullet for `R/dm.R`, `dmCode`, `refFor`), `R/sideview.R`, `R/widget.R`, `R/module.R` roxygen (`...`, `cards`, `$dm_code()`), `man/`, `README.md` (one feature line), `MEMORY.md`, `docs/`

- [ ] **Step 1:** Write the docs. NEWS entry under `# sideview 0.13.0`: `dm` import, key suggestions, Data model view, Hide suggestions / Show keys, module `$dm_code()`. Say that copilot-generated code still names tables by card name. Run `devtools::document()`.
- [ ] **Step 2:** `NOT_CRAN=true` full `devtools::test()`; expected `FAIL 0`. Revert line-ending-only changes in `tests/testthat/_snaps/`; delete `_problems/`.
- [ ] **Step 3:** `devtools::check()`; expected no errors or warnings. Then run the `dm` filters once with `dm` hidden from the library path, or confirm every `dm` test skips cleanly via `skip_if_not_installed`.
- [ ] **Step 4:** `pkgdown::check_pkgdown()`, `pkgdown::build_site()`, then remove `docs/CLAUDE.*` and `docs/MEMORY.*` and their `sitemap.xml` / `search.json` entries.
- [ ] **Step 5:** In a real browser, open `sideview(sv_dm_fixture(), viewer = "browser")` at 1400 px and 700 px, light and dark: dashed keys, toast button, toolbar toggle, Data model panel, list view. Save screenshots outside the repo.
- [ ] **Step 6:** Record in `MEMORY.md` what was verified, and list the RStudio checks for the user as **not yet done**: in dialog, Viewer pane and external browser, open a `dm`, accept a key, open Data model, Insert.
- [ ] **Step 7:** Check line endings of every touched CRLF file (no bare LF, no BOM). Commit `docs: dm support, version 0.13.0`. Do not push.
