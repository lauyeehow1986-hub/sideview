# E4 `pointblank` export Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A "Validation rules" view writes one `pointblank` script (keys from the data model plus rules the user adds in the column inspector) that checks a new data cut, prints every report and stops at the end if any rule failed.

**Architecture:** A pure-JS composer `pointblankCode()` in `sv-pipeline.js` writes the script from a shared data-model function `dmModel()` (split out of E3's `dmCode()`) plus inspector rules held by the engine and saved in workspace state. "Fails now" counts come from a three-way twin, `sv_rule_check()` (R), `sv_lazy_rule_check()` (R, lazy) and `ruleCheck()` (JS), held equal to each other and to pointblank's own failing counts.

**Tech Stack:** R 4.5.2, Shiny, testthat 3, pointblank 0.12.3 (Suggests), dplyr, duckdb/arrow (Suggests), plain JS (no build step), Node for JS tests.

**Spec:** `plans/2026-12-06-e4-pointblank-design.md` (approved). Reads with `plans/2026-11-30-e3-dm-design.md`. Branch `e/pointblank`, cut from `e/dm`.

## Global Constraints

- `pointblank` goes in `Suggests`; every test that runs pointblank uses `skip_if_not_installed("pointblank")`.
- Synthetic fixtures only (`sv_cdisc_fixtures()`, plus a small `adsl` with a 999 AGE and a misspelt SEX).
- Strict joins add no rules (spec decision 6). Rules are on original table cards only, never derived cards.
- Rule kinds: `range` (`col_vals_between(..., na_pass = TRUE)`; an open end gives `col_vals_gte()`/`col_vals_lte()`; no datetime ranges), `in_set` (`col_vals_in_set`, at most 50 distinct values), `not_null` (`col_vals_not_null`), `distinct` (`rows_distinct`). One rule per kind per column.
- Rule object: `{table, column, kind, left?, right?, set?}`. State field `rules` (array, omitted when empty); schema stays `0.3.0`. Rules are not pipeline steps and not in undo.
- Foreign key rule: `row_count_match(count = 0, preconditions = function(x) ...)` that drops child rows with any key part missing, then `dplyr::anti_join()`. The precondition is always a `function(x)`, never a `~ . %>%` formula.
- Every call namespaced (`pointblank::`, `dplyr::`); no `library()`. `tbl = ~ <code_ref>` (a formula). Arrow tables: `tbl = ~ arrow::to_duckdb(<code_ref>)`. The script ends with one `stop()` naming the failed tables, after every agent is printed.
- A mark is a comment above a rule: `# fails on this cut: <n> row(s)`; foreign key: `... of <child> has no row in <parent>`, with `at least <n>` when the count may be short (`exact` false). No mark for a count of 0, or a count that is pending, failed or from a preview.
- Module mode: new messages carry `ns` and go through `onMessage()`; the R handler only reads cards in the R store and never evaluates rule values as code.
- CLAUDE.md: escape table-derived text before `innerHTML` (or use `textContent`); inline SVG icons only; `--sv-*` tokens; CSS under `.sideview-container`; generated code must `parse()`; lazy expressions use `isnan()`/`isinf()`; keep the input/message list in sync; twin rule.
- Line endings: CRLF stays CRLF (`inst/www/*.js`, `sideview.css`, `R/lazy.R`, `R/codebook.R`, `MEMORY.md`, `NEWS.md`, `DESCRIPTION`, `CLAUDE.md`, `plans/*.md`); `R/app_server.R`, `R/dm.R`, `test-dm*.R` and new files are LF. Edit CRLF files through a node script (normalise to LF, replace, write back CRLF). Check: `node -e 'const b=require("fs").readFileSync(process.argv[1],"latin1");console.log((b.match(/(?<!\r)\n/g)||[]).length)' file` must print 0 for CRLF files.
- Commands: Rscript is `"/c/Program Files/R/R-4.5.2/bin/Rscript.exe"`; run tests with `sh /c/src/chk-0120/t.sh '<filter>'` from `/c/src/sv-a11y` (browser tests with `NOT_CRAN=true`). Multi-line `Rscript -e` prints nothing on Windows: use a script file. Never commit `tests/testthat/_problems/`; revert line-ending-only noise with `git checkout -- tests/testthat/_snaps`.
- Commits end with `Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>`. Never push or merge.

## Review Focus

1. A range rule on a column with missing values: the missing values must not fail it (Task 2 test: `n_fail` equals pointblank's, with NAs present).
2. Allowed values containing a quote, a backslash or a non-ASCII character: the script must still `parse()` and evaluate (Task 5 test).
3. A saved rule whose table or column is gone: kept in state, left out of the script with a note (Task 6 and Task 5 tests).
4. A preview-only (lazy) card in the widget: no count and no mark, a note instead (Task 5 test).
5. Tables on different sources: the foreign key is left out with a note, each table's own keys are kept, and `dmCode()` still refuses mixed sources (Task 1 and Task 5 tests).

---

### Task 1: Split `dmModel()` out of `dmCode()`

**Files:**
- Modify: `inst/www/sv-pipeline.js` (functions `dmCode`, `dmOrphans`, `Pipeline.prototype.dmCode`, exports near line 4525)
- Test: `tests/testthat/test-dm-code.R` (existing tests must pass unchanged), new tests in `tests/testthat/test-pointblank-model.R`

**Interfaces:**
- Produces: `dmModel(cards, checks, opts) -> {tables, notes}` where `tables` is an array in card order of `{name, card, pk: string[]|null, uks: string[][], fks: [{child, cols, parent, refs, orphans: number|null, exact: boolean}]}` and `notes` is `string[]`. Unlike `dmCode()`, it does not refuse mixed sources: it returns each table's own keys, and leaves out a foreign key whose two tables are on different sources with the note `<child>: the key to <parent> is left out because the two tables are on different sources`. Exported as `SideviewPipeline.dmModel`; `Pipeline.prototype.dmModel(checks)` takes the pipeline's tables, steps and pipe.
- `dmOrphans(chk, toRight, width)` keeps its boolean result for `dmCode()`; add `dmOrphanCount(chk, toRight, width) -> {n, exact}` with the same arithmetic (`n` is the short count; `exact` is false only in the several-key-columns, missing-on-both-sides case described in the existing comment).
- `dmCode()` is rewritten to call `dmModel()` and write from it; its output and notes must not change.

- [ ] **Step 1: Write the failing test** in `test-pointblank-model.R`: with `run_pipeline_js`, build tables `ae`, `dm` (declared FK ae to dm, PK on dm), call `P.dmModel(...)` and assert `tables[0].fks[0]` has `child "ae"`, `parent "dm"`, `orphans`, `exact`. A second test: tables `a` (source id `"memory"`) and `b` (source id `"duckdb:1"`) joined; `dmModel` returns both tables with own keys and the "different sources" note, while `P.dmCode` returns `code ""`.
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh 'pointblank-model'`. Expected: FAIL (`dmModel` not a function).
- [ ] **Step 3: Implement** the split. Move the key-building body of `dmCode()` into `dmModel()`; keep `dmSourceProblem()` only in `dmCode()`. Add `dmOrphanCount()` and record `{orphans, exact}` on each join-derived foreign key (declared keys get `orphans: null` until Task 8 supplies a check).
- [ ] **Step 4: Run** `sh /c/src/chk-0120/t.sh 'dm-code'` and `'pointblank-model'`, then `node --check inst/www/sv-pipeline.js`. Expected: all pass, 0 bare LF in the file.
- [ ] **Step 5: Commit** `refactor: split dmModel out of dmCode`.

### Task 2: `sv_rule_check()` (R, in memory)

**Files:**
- Create: `R/rules.R` (LF), `tests/testthat/test-rules.R`

**Interfaces:**
- Produces: `sv_rule_check(x, columns, rule) -> list(n, n_fail, seen = NULL)`. `x` is a data frame, `columns` a character vector, `rule` a list `{kind, left, right, set}`. Counts what pointblank counts as failing:
  - `range` (one column): non-missing values outside `[left, right]` (either bound may be `NULL`); a Date column takes `YYYY-MM-DD` bounds.
  - `in_set`: missing values plus values not in `set` (compared as character).
  - `not_null`: rows where any of `columns` is missing.
  - `distinct`: rows whose key (all of `columns`) occurs more than once, every copy counted, if that is what `rows_distinct()` reports as failing (see Step 3).
  - `seen`: with kind `in_set` and a request flag `seen = TRUE`, the sorted distinct non-missing values when there are at most 50, else `NULL`. Add the `seen` argument: `sv_rule_check(x, columns, rule, seen = FALSE)`.
- Errors with a clear message for an unknown kind or a column not in `x`.

- [ ] **Step 1: Write the failing tests** (`skip_if_not_installed("pointblank")`): for each kind, on a small frame with NAs (`AGE = c(30, 999, NA, 40)`, `SEX = c("M","Mlae","F",NA)`, a repeated `USUBJID`), assert `sv_rule_check()$n_fail` equals the failing count read from `pointblank::interrogate()` on the same data (`get_agent_report(display_table = FALSE)$n_failed`... use the column that holds the failing unit count; `n_pass` is `n - n_failed`). Include: a range with NAs (Review Focus 1), open-ended ranges, a Date range, `not_null` over two columns where one row misses both (counts once), a two-column `distinct`, `seen` with 51 distinct values gives `NULL`.
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh 'rules'`. Expected: FAIL (function not defined).
- [ ] **Step 3: Implement** `sv_rule_check()` in `R/rules.R`. Decide the `distinct` count by what pointblank reports for NA keys and repeats, and write that finding in a comment above the function.
- [ ] **Step 4: Run** the same filter. Expected: PASS.
- [ ] **Step 5: Commit** `feat: sv_rule_check counts failing rows like pointblank`.

### Task 3: `sv_lazy_rule_check()` (R, lazy tables)

**Files:**
- Modify: `R/lazy.R` (CRLF), `tests/testthat/test-lazy.R` (CRLF? check with `git ls-files --eol`)

**Interfaces:**
- Consumes: `sv_rule_check()` (Task 2) as the reference result.
- Produces: `sv_lazy_rule_check(tbl, columns, rule, seen = FALSE, con_env = sv_lazy_env()) -> list(n, n_fail, seen)`, same fields as the in-memory twin. Never collects the table: only counts and at most 51 distinct values come back. Use `isnan()`/`isinf()`, never `is.nan()`; mirror how `sv_lazy_column_profile()` builds its summaries.

- [ ] **Step 1: Write the failing test** in `test-lazy.R`: over the existing duckdb and arrow fixtures, for every kind and the same data as Task 2, `expect_equal(sv_lazy_rule_check(...), sv_rule_check(...), tolerance = 1e-12)`. Guard with the file's existing `skip_if_not_installed` pattern.
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh 'lazy'`. Expected: FAIL.
- [ ] **Step 3: Implement** `sv_lazy_rule_check()` after `sv_lazy_column_profile()`.
- [ ] **Step 4: Run** the filter. Expected: PASS; 0 bare LF in the CRLF files.
- [ ] **Step 5: Commit** `feat: sv_lazy_rule_check, the lazy twin`.

### Task 4: `ruleCheck()` (JS twin)

**Files:**
- Modify: `inst/www/sv-pipeline.js` (CRLF), export in the `SideviewPipeline` object
- Test: `tests/testthat/test-rules.R`

**Interfaces:**
- Produces: `SideviewPipeline.ruleCheck(columnsValues, rule, opts) -> {n, n_fail, seen}` where `columnsValues` is an array of value arrays (one per column; `null` is missing) and `opts.seen` asks for the distinct values. Same counting rules as Task 2. A numeric/date range compares by value; dates compare as `YYYY-MM-DD` strings.

- [ ] **Step 1: Write the failing test**: with `run_pipeline_js`, run `P.ruleCheck` on the Task 2 data (passed as JSON) for every kind and compare each result field to `sv_rule_check()`'s with `expect_equal`.
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh 'rules'`. Expected: FAIL.
- [ ] **Step 3: Implement** `ruleCheck()` beside `columnProfile()`.
- [ ] **Step 4: Run** the filter and `node --check inst/www/sv-pipeline.js`. Expected: PASS.
- [ ] **Step 5: Commit** `feat: ruleCheck, the JS twin`.

### Task 5: `pointblankCode()` composer

**Files:**
- Modify: `inst/www/sv-pipeline.js` (CRLF)
- Test: `tests/testthat/test-pointblank-code.R`, extend `tests/testthat/gui-test-runner.js` only if that file already tests `dmCode()`

**Interfaces:**
- Consumes: `dmModel()` (Task 1); rule checks keyed by id (Task 4's reply shape).
- Produces: `pointblankCode(cards, checks, rules, opts) -> {code, notes}`, plus `Pipeline.prototype.pointblankCode(checks, rules)`. `checks` is `{joins: {<joinSig>: reply}, rules: {<ruleId>: {n, n_fail}|{error}}}`. `ruleId(table, columns, rule)` is a deterministic string, exported as `SideviewPipeline.ruleId`, used by the engine (Task 6) and the composer. `opts` is `{steps, pipe}`.
- Output order per table (canvas order): primary key (`rows_distinct` then `rows_complete`), unique keys, foreign keys where the table is the child, then inspector rules in the order given. An inspector rule identical in table, kind and column set to a key rule already written is not written twice. A table with no rules has no agent. No rules at all gives `code: ""`.
- Shape: as spec 5.3: `agents <- list(<name> = pointblank::create_agent(tbl = ~ <ref>, tbl_name = "<name>", label = "<name>") <pipe> ... <pipe> pointblank::interrogate(), ...)`, then `for (agent in agents) print(agent)`, then `failed <- names(agents)[!vapply(agents, pointblank::all_passed, logical(1))]` and the one `stop("Validation failed in: ", ...)`. Each rule has a plain-words `label`. Strings in code are escaped as R strings; names use the existing `ident()`.
- Notes (also `#` comment lines above the code): foreign key left out for different sources or a parent not on the canvas; a rule whose table or column is not on the canvas (`ae.AGE: the column is not on the canvas, so its rule is left out`); a preview-only card (`lb is a preview here, so its rules were not checked on this cut`); an Arrow card (`needs the duckdb package`).

- [ ] **Step 1: Write the failing tests** with `run_pipeline_js`: (a) an imported-`dm` canvas gives PK, UK and FK rules with the function-form precondition and `by = c("STUDYID", "USUBJID")`; a differently named key writes `by = c("a" = "b")`; (b) each inspector kind incl. open-ended ranges and a date bound; (c) an inspector Unique on a one-column PK is written once; (d) a Strict join adds no rule; (e) a rule whose column is gone is omitted with the note; (f) mixed sources omits the FK, keeps own keys, with the note; (g) an Arrow card uses `arrow::to_duckdb(...)`; (h) both pipes; (i) allowed values `c('say "hi"', "back\\slash", "café")` stay parseable (Review Focus 2); (j) marks: `fails on this cut: 1 row` present for `n_fail` 1, absent for 0, unknown, error and preview; `at least` when `exact` is false; (k) empty canvas gives `""`; (l) every non-empty result passes `expect_parses()`.
- [ ] **Step 2: Write the run-the-script test** (`skip_if_not_installed("pointblank")`, `("dm")`): compose for the fixture dm plus `adsl` (999 AGE) with a range rule and an allowed-values rule, `eval(parse(text = code), envir = env)` with the objects in `env`, and assert `expect_error(..., "Validation failed in: adsl")` and that pointblank's report was printed for every agent (capture output); then fix the data and assert it runs without error. Also with a duckdb-backed `dm`. If `print(agent)` errors under `Rscript`, switch the script to `pointblank::get_agent_report(agent, display_table = FALSE)` and print that (spec 8).
- [ ] **Step 3: Run** `sh /c/src/chk-0120/t.sh 'pointblank-code'`. Expected: FAIL.
- [ ] **Step 4: Implement** `pointblankCode()`, `ruleId()` and the prototype method.
- [ ] **Step 5: Run** the filter plus `'dm-code'`. Expected: PASS.
- [ ] **Step 6: Commit** `feat: pointblankCode composes the validation script`.

### Task 6: Engine rules store, state and the rule check handler

**Files:**
- Modify: `inst/www/sideview.js` (CRLF: `this.rules`, `getState()` near 7576, `applyState()` near 7692, a `requestRuleCheck`/`onRuleCheck` pair after `onColumnProfile`, `onMessage('sideview_rule_check', ...)` beside `sideview_column_profile`), `R/app_server.R` (LF: new `observeEvent(input$rule_check_request, ...)` after the column profile handler), `CLAUDE.md` (CRLF: input and message lists)
- Test: `tests/testthat/test-rules.R`, `tests/testthat/test-state.R`, `tests/testthat/test-module.R`

**Interfaces:**
- Consumes: `sv_rule_check()`, `sv_lazy_rule_check()`, `ruleCheck()`, `ruleId()`.
- Produces: engine methods `addRule(rule)`, `removeRule(table, column, kind)`, `rulesFor(table, column) -> rule[]`, `ruleCheckFor(table, columns, rule) -> {n, n_fail}|{error}|null` (cached by `ruleId`, requests R in the gadget and module, computes in the browser for the widget; a widget preview-only card returns `{error: "not checked: preview only"}`); `this.rules` array. Input `rule_check_request` `{id, table, columns, rule, seen?}`; message `sideview_rule_check` `{id, n, n_fail, seen?}` or `{id, error}` (carries `ns` in module mode via `send()`).
- The R handler follows `column_profile_request`: reads only `card_store$get(req$table)`, uses `lazy_or_preview()`, and returns `{error}` for a missing card or column.
- State: `getState()` adds `rules` (omitted when empty); `applyState()` restores it, keeping rules whose table or column is not on the canvas.

- [ ] **Step 1: Write the failing tests:** (a) R handler via `testServer`: a request for a card in the store returns the count; a request naming an unknown table returns `error` and reads nothing else; in module mode the message carries `ns`; (b) `sv_state_json()` / `sv_state_from_json()` round-trips a `rules` field with one-element arrays and nulls intact, and a state with no `rules` loads (`test-state.R`); (c) JS: `getState()`/`applyState()` round trip, a rule for a missing card survives the next `getState()` (Review Focus 3), using the file's existing engine-in-Node pattern if one exists, otherwise leave the engine round trip to Task 9's browser test.
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh 'module'`, `'state'`, `'rules'`. Expected: FAIL.
- [ ] **Step 3: Implement** the handler, the engine methods, the state fields and the CLAUDE.md list entries (`rule_check_request`, `sideview_rule_check`, state `rules`; snapshot `pointblank_code` is added in Task 8).
- [ ] **Step 4: Run** the three filters, `node --check inst/www/sideview.js`, bare-LF check on the CRLF files. Expected: PASS.
- [ ] **Step 5: Commit** `feat: engine keeps validation rules, saves them, checks them in R`.

### Task 7: The Rules block in the Inspect tab and the list view

**Files:**
- Modify: `inst/www/sideview.js` (`renderInspector` near 7291; add `rulesBlockHtml`/handlers), `inst/www/sv-listview.js` (CRLF; the column profile section near `onColumnProfile`), `inst/www/sideview.css` (CRLF; classes `sideview-rules-*`, tokens only, scoped under `.sideview-container`)
- Test: `tests/testthat/test-rules-browser.R` (new, chromote, `NOT_CRAN=true`)

**Interfaces:**
- Consumes: Task 6 engine methods.
- Produces: under the profile, a "Rules" block for a column of an original table card (a derived card's column shows "Rules are for the original tables."). Each rule is a row: text (`between 0 and 150`), `fails now: 1 row` (or `not checked: preview only`, or the error), Edit and Remove buttons. Add buttons for the kinds offered and not yet added: `+ Range` (numeric, date), `+ Allowed values` (only when `seen` came back, at most 50 values), `+ No missing values`, `+ Unique`. Range and Allowed values open a small labelled form prefilled from the profile (observed min and max; every seen value with a remove button; typed values), with Add and Cancel; the other two add at once. The allowed-values note reads "missing values fail this rule too". The count is announced through `this.announce()`. All table-derived text is written with `textContent` or escaped. The list view builds the same block from the same engine data and words.

- [ ] **Step 1: Write the failing browser test:** open `sideview()` on the `adsl` fixture, inspect AGE, add a Range rule and see `fails now: 1 row`; Remove it; add Allowed values on SEX with the misspelt value removed and see the count; the list view shows the same block. Use real mouse input (`Input$dispatchMouseEvent`).
- [ ] **Step 2: Run** `NOT_CRAN=true sh /c/src/chk-0120/t.sh 'rules-browser'`. Expected: FAIL.
- [ ] **Step 3: Implement** the block, form and handlers in `sideview.js`, the list view twin and the CSS. Re-render the block when `sideview_rule_check` arrives.
- [ ] **Step 4: Run** the browser test and `'rules'`. Expected: PASS; `node --check` on both JS files; bare-LF check.
- [ ] **Step 5: Commit** `feat: add and edit validation rules in the inspector`.

### Task 8: The Validation rules view, snapshot and proxy

**Files:**
- Modify: `inst/www/sideview.js` (a `pointblankModel()`, `renderPointblank()`/`fillPointblank()` modelled on `dataModel()`/`fillDataModel()` near line 6074; the drawer item beside "Data model (dm package)" near line 5493; `copy-pb`/`insert-pb` actions beside `copy-dm` near 2757; snapshot near 5217), `inst/www/sv-listview.js` (section list near line 26: add `{ key: 'pointblank', title: 'Validation rules' }` after `datamodel`), `R/module.R` (LF? check: the snapshot reader near 610 and the proxy near 52), `inst/www/sideview.css`, `CLAUDE.md`
- Test: `tests/testthat/test-module.R`, `tests/testthat/test-pointblank-browser.R` (chromote)

**Interfaces:**
- Consumes: `Pipeline.prototype.pointblankCode`, engine `ruleCheckFor`, `joinDiagFor`.
- Produces: the drawer item "Validation rules (pointblank)" and list view section, same behaviour as the Data model view: built once, updated in place; `Checking rules...` until every needed check is in; notes shown when there is no code; Copy; Insert Script only where `canInsertCode()`. The view requests the checks it needs when opened: a rule check for every key (`distinct` on each PK and UK, `not_null` on each PK) and every inspector rule, and a join check for each declared foreign key (a synthetic join step on the key's pairs) so its orphan count fills `orphans` in the model. Snapshot gains `pointblank_code` (text) read in `R/module.R` like `dm_code`; `sideviewProxy()` gains `$pointblank_code()` (`""` before the first change), documented like `$dm_code()`.

- [ ] **Step 1: Write the failing tests:** (a) `testServer`: a snapshot with `pointblank_code` reaches `$pointblank_code()`, and `""` before the first change; (b) chromote: with the fixture dm and the 999 AGE rule, open the view, wait out "Checking rules...", assert the code contains `pointblank::create_agent`, a `# fails on this cut: 1 row` line, the foreign key `row_count_match`, then Copy; the list view section shows the same text.
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh 'module'` and `NOT_CRAN=true sh /c/src/chk-0120/t.sh 'pointblank-browser'`. Expected: FAIL.
- [ ] **Step 3: Implement** the view, requests, snapshot field, proxy method and docs; add `pointblank_code` to the CLAUDE.md snapshot entry.
- [ ] **Step 4: Run** both filters plus `'dm-browser'` (the Data model view must not regress). Expected: PASS.
- [ ] **Step 5: Commit** `feat: Validation rules view with Copy, Insert and module access`.

### Task 9: Docs, DESCRIPTION, full verification

**Files:**
- Modify: `DESCRIPTION` (CRLF: `pointblank` in Suggests; version stays unless NEWS says otherwise), `NEWS.md` (CRLF: 0.14.0 entry), `MEMORY.md` (CRLF: log entry, task line, backlog line 38/438 marked done), `man/` (run `devtools::document()`), `vignettes/articles/` if an article lists views, `_pkgdown.yml` (only if exports change; run `pkgdown::check_pkgdown()`), `plans/2026-12-06-e4-pointblank-design.md` status line
- Test: whole suite

**Interfaces:** none.

- [ ] **Step 1:** Update the files above; no inline `pointblank::fn` code spans in root `.md` files (they break pkgdown); delete `docs/CLAUDE.*`/`docs/MEMORY.*` leftovers if the docs folder is rebuilt.
- [ ] **Step 2:** Run `Rscript -e "devtools::document()"` via a script file, then the full suite (`NOT_CRAN=true`) and `devtools::check()`; report any failure with its output, and compare known flaky browser tests (`test-access-browser.R` load timeouts, `test-a11y-browser.R:580`) against the base before changing code.
- [ ] **Step 3:** Check the UI in a real browser (done by Task 7 and 8 tests) and list what the user must check by hand in RStudio (dialog, Viewer pane, external browser: add rules, open Validation rules, Insert, run the script, fix the data, re-run). Record RStudio results in MEMORY.md only after the user reports them.
- [ ] **Step 4: Commit** `docs: E4 notes, news and verification record`.
