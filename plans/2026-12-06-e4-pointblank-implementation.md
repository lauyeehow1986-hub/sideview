# E4 `pointblank` export Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A "Validation rules" view writes one `pointblank` script (keys from the data model plus rules the user adds in the column inspector) that checks a new data cut, prints every report and stops at the end if any rule failed.

**Architecture:** A pure-JS composer `pointblankCode()` in `sv-pipeline.js` writes the script from a shared data-model function `dmModel()` (split out of E3's `dmCode()`) plus inspector rules held by the engine and saved in workspace state. "Fails now" counts come from a three-way twin, `sv_rule_check()` (R), `sv_lazy_rule_check()` (R, lazy) and `ruleCheck()` (JS), held equal to each other and to pointblank's own failing counts.

**Tech Stack:** R 4.5.2, Shiny, testthat 3, pointblank 0.12.3 (Suggests), dplyr, dm/duckdb/arrow (Suggests), plain JS (no build step), Node for JS tests.

**Spec:** `plans/2026-12-06-e4-pointblank-design.md` (approved). Reads with `plans/2026-11-30-e3-dm-design.md`. Branch `e/pointblank`, cut from `e/dm`.

## Global Constraints

- `pointblank` goes in `Suggests`; every test that runs pointblank uses `skip_if_not_installed("pointblank")`.
- Synthetic fixtures only: `sv_cdisc_fixtures()` (`tests/testthat/helper-cdisc.R`), `sv_dm_fixture()` (`helper-dm.R`), plus a small `adsl` with a 999 AGE and a misspelt SEX ("Mlae") made in the test.
- Strict joins add no rules (spec decision 6). Rules are on original table cards only (`isDmTable()`: not derived, tabular), never derived cards.
- Rule kinds: `range` (`col_vals_between(..., na_pass = TRUE)`; an open end gives `col_vals_gte()`/`col_vals_lte()` with `na_pass = TRUE`; numeric and Date columns only, no datetime), `in_set` (`col_vals_in_set`; offered when the column has at most 50 distinct values), `not_null` (`col_vals_not_null`), `distinct` (`rows_distinct`). One rule per kind per column; adding a rule of a kind the column already has replaces it.
- Rule object: `{table, column, kind, left?, right?, set?}`. `left`/`right` are numbers or `YYYY-MM-DD` strings, or null for an open end. State field `rules` (array, omitted when empty); schema stays `0.3.0`. Rules are not pipeline steps and not in undo.
- Foreign key rule: `row_count_match(count = 0, preconditions = function(x) ...)` that drops child rows with any key part missing, then `dplyr::anti_join()`. The precondition is always a `function(x)`, never a `~ . %>%` formula.
- Every call namespaced (`pointblank::`, `dplyr::`); no `library()`. `tbl = ~ <code_ref>` (a formula). Arrow tables: `tbl = ~ arrow::to_duckdb(<code_ref>)`. The script ends with one `stop()` naming the failed tables, after every agent is printed.
- A mark is a comment above a rule: `# fails on this cut: 1 row` / `# fails on this cut: <n> rows`; foreign key: `# fails on this cut: 1 row of <child> has no row in <parent>` / `<n> rows of <child> have no row in <parent>`, prefixed `at least ` when the count may be short (`exact` false). No mark for a count of 0, or a count that is pending, failed or from a preview.
- Module mode: new messages carry `ns` and go through `onMessage()`; the R handler only reads cards in the R store, validates the rule's shape, and never evaluates rule values as code.
- CLAUDE.md: escape table-derived text before `innerHTML` (or use `textContent`); inline SVG icons only; `--sv-*` tokens; CSS under `.sideview-container`; generated code must `parse()`; lazy expressions use `isnan()`/`isinf()`; keep the input/message list in sync; twin rule.
- Line endings (check with `git ls-files --eol`): CRLF in the working tree for `inst/www/*.js` (incl. `sv-listview.js`), `sideview.css`, `R/lazy.R`, `R/codebook.R`, `R/module.R`, `R/state.R`, `tests/testthat/test-lazy.R`, `MEMORY.md`, `NEWS.md`, `DESCRIPTION`, `CLAUDE.md`, `plans/*.md`. LF: `R/app_server.R`, `R/dm.R`, `test-dm*.R`, `test-module.R`, `test-state.R`, and every new file. Edit CRLF files through a node script (normalise to LF, replace, write back CRLF). Check: `node -e 'const b=require("fs").readFileSync(process.argv[1],"latin1");console.log((b.match(/(?<!\r)\n/g)||[]).length)' file` must print 0 for CRLF files.
- Commands: Rscript is `"/c/Program Files/R/R-4.5.2/bin/Rscript.exe"`; run tests with `sh /c/src/chk-0120/t.sh '<filter>'` from `/c/src/sv-a11y` (browser tests with `NOT_CRAN=true`). Multi-line `Rscript -e` prints nothing on Windows: use a script file. Never commit `tests/testthat/_problems/`; revert line-ending-only noise with `git checkout -- tests/testthat/_snaps`.
- Commits end with the `Co-Authored-By:` trailer of the model that writes the commit. Never push or merge.

## Review Focus

1. A range rule on a column with missing values: the missing values must not fail it (Task 2 test: `n_fail` equals pointblank's, with NAs present).
2. Allowed values containing a quote, a backslash or a non-ASCII character: the script must still `parse()` and evaluate (Task 5 test).
3. A saved rule whose table or column is gone: kept in state, left out of the script with a note (Task 5 test, Task 7 browser save/reload test).
4. A preview count must never make a mark: a widget preview-only card, a gadget lazy card whose link is lost (R falls back to the preview), and a declared foreign key whose join check ran on a preview (Task 1, 5 and 6 tests).
5. Tables on different sources, including two Arrow tables (`to_duckdb()` puts each on its own connection): the foreign key is left out with a note, each table's own keys are kept, and `dmCode()` output is unchanged (Task 1 and Task 5 tests).

---

### Task 1: Split `dmModel()` out of `dmCode()`

**Files:**
- Modify: `inst/www/sv-pipeline.js` (`dmCode` at ~1958, `dmOrphans` at ~1920, `Pipeline.prototype.dmCards`/`dmCode` at ~2139-2160, exports at ~4525)
- Test: `tests/testthat/test-dm-code.R` (must pass unchanged), new `tests/testthat/test-pointblank-model.R`

**Interfaces:**
- Produces: `dmModel(cards, checks, opts) -> {tables, notes}`.
  - `tables`: array in card order of `{name, card, pk: string[]|null, uks: string[][], fks: [{child, cols, parent, refs, declared: boolean, orphans: number|null, exact: boolean}]}`; each table lists the foreign keys where it is the child.
  - `notes`: array of `{text, dm: boolean}` in the order `dmCode()` writes them today. `dm: true` marks the notes that only make sense for dm code: the two "dm::dm_examine_constraints() will report it" notes and the "already has a foreign key ... so this one is left out" note (dm's one-key-per-slot rule). `pointblankCode()` leaves `dm: true` notes out.
  - It does not refuse mixed sources. A foreign key whose two tables are on different sources is left out of `fks` with the note `<child>: the key to <parent> is left out because the two tables are on different sources` (`dm: false`). Every Arrow card counts as its own source for this test (two Arrow cards are different sources); otherwise "same source" is `dmSource(a).id === dmSource(b).id`.
  - `orphans`/`exact` per foreign key: from `dmOrphanCount()` on the check for that key. For a join-derived key the check is the drawn join's (`checks[joinSig(step)]`, `toRight` as today). For a declared key the check is `checks[Pipeline.prototype.joinSig({table: child, right: parent, by: cols.map((c, i) => ({left: c, right: refs[i]}))})]` with `toRight = true` (Task 8 requests exactly this step). `orphans` is `null` when there is no check, the check has `error`, either card is `partial`, or `chk.preview_tables` names either table.
  - Exported as `SideviewPipeline.dmModel` and `SideviewPipeline.dmOrphanCount`; `Pipeline.prototype.dmModel(checks)` passes `dmCards()`, steps and pipe.
- `dmOrphanCount(chk, toRight, width) -> {n, exact}`: the same arithmetic as `dmOrphans()` with `n = max(0, <the count dmOrphans compares with 0>)`; `exact` is false only when `width > 1` and both sides have missing key parts (`na_x > 0 && na_y > 0`) and there is no `rule_dropped_*` field. `dmOrphans()` becomes `dmOrphanCount(...).n > 0`.
- `Pipeline.prototype.dmCards()` also returns `kinds: m.kinds` (column kinds, as `setTables()` keeps them) for Task 5; `dmCode()` ignores it.
- `dmCode()` keeps its `dmSourceProblem()` refusal first, then writes from `dmModel()`; its `code` and `notes` (as strings) must not change.

- [ ] **Step 1: Write the failing tests** in `test-pointblank-model.R` with `run_pipeline_js` (pattern: `sv_dm_code_for()` in `helper-dm.R` builds the tables JSON; reuse its body with `p.dmModel({})`):
  - `sv_dm_fixture()`: `ae` has `fks[0]` `{child "ae", parent "dm", cols ["STUDYID","USUBJID"], declared true, orphans null}`; `dm.pk` is `["STUDYID","USUBJID"]`, `dm.uks` `[["SUBJID"]]`; `queries` has two foreign keys to `staff`.
  - With a check stored under the declared key's synthetic sig (`{n_x: 4, matched_x: 3, na_x: 0, n_y: 3, matched_y: 3, na_y: 0, dup_keys_x: 0, dup_keys_y: 0}`), `orphans` is 1 and `exact` true; the same check with the `dm` card `partial: true` gives `orphans` null.
  - `dmOrphanCount` with width 2, `na_x: 1, na_y: 1` gives `exact: false`.
  - Tables `a` (source `{id: "memory"}`) and `b` (source `{id: "duckdb:1", label: "duckdb"}`) with a drawn join `a`→`b` and a check making `b` the parent: `dmModel` returns both tables, `b.pk` set, no foreign key, and the "different sources" note; `p.dmCode({}).code` is `""`.
  - Two Arrow cards (`lazy: "arrow"`) with a declared key between them: the key is left out with the same note.
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh 'pointblank-model'`. Expected: FAIL (`dmModel` is not a function).
- [ ] **Step 3: Implement** the split as described in Interfaces.
- [ ] **Step 4: Run** `sh /c/src/chk-0120/t.sh 'dm-code'`, `'dm'` and `'pointblank-model'`, then `node --check inst/www/sv-pipeline.js`. Expected: all pass; 0 bare LF in the file.
- [ ] **Step 5: Commit** `refactor: split dmModel out of dmCode`.

### Task 2: `sv_rule_check()` (R, in memory)

**Files:**
- Create: `R/rules.R` (LF), `tests/testthat/test-rules.R` (LF)

**Interfaces:**
- Produces: `sv_rule_check(x, columns, rule, seen = FALSE) -> list(n, n_fail, seen)` (internal, `@noRd`). `x` is a data frame, `columns` a character vector (one column for `range` and `in_set`), `rule` a list with `kind` and, by kind, `left`, `right` (number, `YYYY-MM-DD` string or `NULL`) or `set` (atomic vector). `n` is `nrow(x)`. Counts what pointblank counts as failing:
  - `range`: non-missing values outside `[left, right]`, either bound `NULL`; a Date column converts the bounds with `as.Date()`. Errors for a column that is not numeric or Date.
  - `in_set`: missing values plus values not in `set`. A numeric column compares as numbers (`x %in% as.numeric(set)`), any other column as text (`as.character(x) %in% as.character(set)`).
  - `not_null`: rows where any of `columns` is missing (a row missing two counts once).
  - `distinct`: decided in Step 3 from what `rows_distinct()` reports, including for missing key parts; write the finding in a comment above the function.
  - `seen`: only when `seen = TRUE`, any kind: the distinct non-missing values of `columns[1]` when there are at most 50, else `NULL`; numbers sorted numerically, everything else as character sorted with `sort(method = "radix")` (code point order, so the JS twin's default string sort agrees). `seen = FALSE` gives `seen = NULL`.
- Errors with a clear message for an unknown kind or a column not in `x`.

- [ ] **Step 1: Write the failing tests** (`skip_if_not_installed("pointblank")`) on `d <- data.frame(USUBJID = c("1","1","2",NA,NA), AGE = c(30, 999, NA, 40, 40), SEX = c("M","Mlae","F",NA,"M"), D = as.Date(c("2024-01-01","2025-06-01",NA,"2023-12-31","2024-03-03")))`. A helper `pb_fail(agent_step)` builds `pointblank::create_agent(tbl = d)`, adds one step, interrogates and returns `units - n_pass` from `get_agent_report(display_table = FALSE)` (that report has no failing-count column). Assert `sv_rule_check()$n_fail == pb_fail(...)` for: range 0-150 on AGE (NAs present: Review Focus 1); range with only `left`, only `right`; a Date range; `in_set` on SEX with `c("M","F")`; `in_set` on AGE with `c(30, 40)`; `not_null` on `c("AGE","SEX")`; `distinct` on `USUBJID` and on `c("USUBJID","SEX")`. Also: `seen` on SEX is `c("F","M","Mlae")`; 51 distinct values give `NULL`; an unknown kind and a missing column error; a range on SEX errors.
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh 'rules'`. Expected: FAIL (function not defined).
- [ ] **Step 3: Implement** `sv_rule_check()` in `R/rules.R`.
- [ ] **Step 4: Run** the same filter. Expected: PASS.
- [ ] **Step 5: Commit** `feat: sv_rule_check counts failing rows like pointblank`.

### Task 3: `sv_lazy_rule_check()` (R, lazy tables)

**Files:**
- Modify: `R/lazy.R` (CRLF), `tests/testthat/test-lazy.R` (CRLF)

**Interfaces:**
- Consumes: `sv_rule_check()` (Task 2) as the reference result.
- Produces: `sv_lazy_rule_check(tbl, columns, rule, seen = FALSE, con_env = sv_lazy_env()) -> list(n, n_fail, seen)`, same fields and errors as the in-memory twin. Never collects the table: only counts and at most 51 distinct values come back (then sorted in R as Task 2 says). Missing is SQL `NULL`, as pointblank's own SQL is; the fixtures hold no `NaN`. Use `isnan()`/`isinf()`, never `is.nan()`; build the summaries the way `sv_lazy_column_profile()` (~line 1678) does.

- [ ] **Step 1: Write the failing test** in `test-lazy.R`: Task 2's data frame over the file's existing duckdb and arrow fixture pattern; for every case in Task 2's list, `expect_equal(sv_lazy_rule_check(...), sv_rule_check(...), tolerance = 1e-12)`. Guard with the file's existing `skip_if_not_installed` pattern.
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh 'lazy'`. Expected: FAIL.
- [ ] **Step 3: Implement** `sv_lazy_rule_check()` after `sv_lazy_column_profile()`.
- [ ] **Step 4: Run** the filter. Expected: PASS; 0 bare LF in both CRLF files.
- [ ] **Step 5: Commit** `feat: sv_lazy_rule_check, the lazy twin`.

### Task 4: `ruleCheck()` (JS twin)

**Files:**
- Modify: `inst/www/sv-pipeline.js` (CRLF; beside `columnProfile()` at ~2600; export)
- Test: `tests/testthat/test-rules.R`

**Interfaces:**
- Produces: `SideviewPipeline.ruleCheck(columnsValues, rule, opts) -> {n, n_fail, seen}` where `columnsValues` is an array of value arrays (one per column; `null` is missing, as `columnProfile()` treats it), `opts` is `{type, seen}`: `type` is the first column's type as `columnProfile()` takes it (`profileKind(type, values)` decides numeric / date / other), `seen` asks for the distinct values. Same counting rules as Task 2; a date range compares `YYYY-MM-DD` strings; `seen` sorts numbers numerically and strings with the default `Array.prototype.sort()`; `seen` is `null` when not asked or over 50.

- [ ] **Step 1: Write the failing test**: with `run_pipeline_js`, run `P.ruleCheck` on Task 2's data (passed as JSON, dates as `YYYY-MM-DD` strings with type `"Date"`) for every Task 2 case and compare each result to `sv_rule_check()`'s with `expect_equal`.
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh 'rules'`. Expected: FAIL.
- [ ] **Step 3: Implement** `ruleCheck()`.
- [ ] **Step 4: Run** the filter and `node --check inst/www/sv-pipeline.js`. Expected: PASS; 0 bare LF.
- [ ] **Step 5: Commit** `feat: ruleCheck, the JS twin`.

### Task 5: `pointblankCode()` composer

**Files:**
- Modify: `inst/www/sv-pipeline.js` (CRLF; after `dmCode()`)
- Test: `tests/testthat/test-pointblank-code.R` (LF)

**Interfaces:**
- Consumes: `dmModel()`, `dmCards()` with `kinds` (Task 1).
- Produces: `pointblankCode(cards, checks, rules, opts) -> {code, notes}` (notes are strings), `Pipeline.prototype.pointblankCode(checks, rules)`, and `ruleId(table, columns, rule) -> string`, exported as `SideviewPipeline.pointblankCode` / `ruleId`. `checks` is `{joins: {<joinSig>: reply}, rules: {<ruleId>: {n, n_fail}|{error}}}`; `opts` is `{steps, pipe}`. `ruleId` is `JSON.stringify([table, columns, kind, left ?? null, right ?? null, set ?? null])`, so a changed rule gets a new id; it never includes `seen`.
- The counts the composer looks up: an inspector rule's own id; a primary key's `rows_distinct` uses `ruleId(table, pk, {kind: 'distinct'})` and its `rows_complete` uses `ruleId(table, pk, {kind: 'not_null'})`; a unique key uses `ruleId(table, uk, {kind: 'distinct'})`; a foreign key uses its `orphans`/`exact` from `dmModel()`. Task 8 requests exactly these.
- Order per table (canvas order): primary key (`rows_distinct` then `rows_complete`), unique keys, foreign keys where the table is the child, then inspector rules in the order given. An inspector `distinct` or `not_null` rule on one column that equals a one-column key's columns is not written twice. A table with no rules has no agent. No rules at all gives `code: ""`.
- Values are written in the column's kind (from `card.kinds`): numbers bare; a Date column's bounds and set values as `as.Date("YYYY-MM-DD")`; strings as escaped R strings (`"` and `\` escaped, non-ASCII kept). Column names use `ident()`; `columns = ` takes `c(...)` for several.
- Shape: spec 5.3. `agents <- list(<ident(name)> = pointblank::create_agent(tbl = ~ <ref>, tbl_name = "<name>", label = "<name>") <pipe> ... <pipe> pointblank::interrogate(), ...)`, then `for (agent in agents) print(agent)`, then `failed <- names(agents)[!vapply(agents, pointblank::all_passed, logical(1))]` and `if (length(failed)) stop("Validation failed in: ", paste(failed, collapse = ", "), call. = FALSE)`. `<ref>` is `card.code_ref || ident(name)`, wrapped in `arrow::to_duckdb()` for an Arrow card. The foreign key's parent in the anti-join is the parent's `<ref>`. Each rule has a plain-words `label` (e.g. `"Primary key is unique"`, `"Every key has a row in dm"`, `"AGE between 0 and 150"`).
- Notes (`dm: false` notes from `dmModel()`, then these; also `#` comment lines above the code): a rule whose table or column is not on the canvas (`ae.AGE: the column is not on the canvas, so its rule is left out`; `ae: the table is not on the canvas, so its rules are left out`); a preview-only card with rules (`lb is a preview here, so its rules were not checked on this cut`); an Arrow card (`<name> is an Arrow table: the script needs the duckdb package`).

- [ ] **Step 1: Write the failing tests** with `run_pipeline_js` (cards built as `sv_dm_code_for()` does):
  - (a) `sv_dm_fixture()` cards, no rules: PK, UK and FK rules; the FK precondition is `function(x) dplyr::anti_join(dplyr::filter(x, !is.na(STUDYID), !is.na(USUBJID)), <dm ref>, by = c("STUDYID", "USUBJID"))`; `queries` writes `by = c("raised_by" = "staff_id")`; `` `lab results` `` is backticked as a list name and `tbl_name = "lab results"`.
  - (b) A hand-drawn join between two plain tables with a check making one side the parent: the parent gets `rows_distinct` + `rows_complete`, the child the FK rule.
  - (c) Each inspector kind, including both open-ended ranges, a Date bound, and an `in_set` on a numeric column (bare numbers) and on a Date column.
  - (d) An inspector Unique on a one-column PK (`staff.staff_id`) is written once.
  - (e) A Strict join adds no rule. A derived card (`derived: true`) gets no agent.
  - (f) A rule whose column is gone, and one whose table is gone: both omitted with their notes.
  - (g) Mixed sources omits the FK, keeps both tables' own keys, with the note; no `dm: true` note text appears.
  - (h) An Arrow card writes `tbl = ~ arrow::to_duckdb(...)` and the duckdb note.
  - (i) Both pipes.
  - (j) Allowed values `c('say "hi"', "back\\slash", "café")` (Review Focus 2).
  - (k) Marks: `# fails on this cut: 1 row` for `n_fail` 1, `2 rows` for 2; none for 0, a missing check, `{error}`, or a `partial` card (with its preview note); FK `1 row of ae has no row in dm`, `at least 2 rows of ae have no row in dm` when `exact` is false.
  - (l) Empty canvas, and a canvas with tables but no keys or rules, give `""`.
  - (m) Every non-empty result passes `expect_parses()`.
- [ ] **Step 2: Write the run-the-script test** (`skip_if_not_installed("pointblank")`, `("dm")`): a dm of `dm` and `ae` from `sv_cdisc_fixtures()` with `dm`'s last row removed (so one `ae` row has no parent), keys as in `sv_dm_fixture()`, plus a plain `adsl` card with AGE 999 in one row, a range 0-150 rule on `adsl.AGE` and an `in_set` `c("M","F")` rule on `adsl.SEX` (fixture `adsl` given a SEX column in the test). Compose, `eval(parse(text = code), envir = env)` with `my_dm` and `adsl` in `env`, and assert `expect_error(..., "Validation failed in: ae, adsl")` and, via `capture.output`, that a report was printed for each of `dm`, `ae`, `adsl` before the error. Then restore the data and assert no error. Repeat with the dm on duckdb (`dm::copy_dm_to(duckdb con, ...)`). If `print(agent)` errors under `Rscript`, write `print(pointblank::get_agent_report(agent, display_table = FALSE))` in the script instead (spec 5.3) and say so in a code comment.
- [ ] **Step 3: Run** `sh /c/src/chk-0120/t.sh 'pointblank-code'`. Expected: FAIL.
- [ ] **Step 4: Implement** `pointblankCode()`, `ruleId()` and the prototype method.
- [ ] **Step 5: Run** the filter plus `'dm-code'` and `'pointblank-model'`; `node --check`. Expected: PASS; 0 bare LF.
- [ ] **Step 6: Commit** `feat: pointblankCode composes the validation script`.

### Task 6: Engine rules store, state and the rule check handler

**Files:**
- Modify: `inst/www/sideview.js` (CRLF: `this.rules`/`this.ruleChecks` in the constructor near the `joinDiag` cache ~750; `getState()` ~7576 and `applyState()` ~7692; `requestRuleCheck`/`onRuleCheck` after `onColumnProfile` ~7254; `onMessage('sideview_rule_check', ...)` beside `sideview_column_profile` ~9831), `R/app_server.R` (LF: `observeEvent(input$rule_check_request, ...)` after the column profile handler ~530), `CLAUDE.md` (CRLF: input and message lists)
- Test: `tests/testthat/test-rules.R`, `tests/testthat/test-state.R`, `tests/testthat/test-module.R`

**Interfaces:**
- Consumes: `sv_rule_check()`, `sv_lazy_rule_check()`, `ruleCheck()`, `ruleId()`.
- Produces engine methods: `addRule(rule)` (replaces the rule with the same table, column and kind), `removeRule(table, column, kind)`, `rulesFor(table, column) -> rule[]`, `ruleCheckFor(table, columns, rule, opts) -> {n, n_fail, seen?}|{error}|null` (`null` while pending; cached in `this.ruleChecks` by `ruleId`; `opts.seen` asks for `seen` and re-asks if the cached reply lacks it). Gadget and module ask R; the widget computes with `ruleCheck()` from the card's data, and a widget card whose `rowsBasis` is `'preview'` gives `{error: 'not checked: preview only'}`. Every add or remove re-renders the inspector, the list view and the Validation rules view (Task 8 adds that last call).
- Input `rule_check_request` `{id, table, columns, rule, seen?}`; message `sideview_rule_check` `{id, n, n_fail, seen?}` or `{id, error}`, sent with `dispatch_message()` so it carries `ns` in module mode.
- The R handler follows `column_profile_request`: reads only `card_store$get(req$table)`; refuses (`{id, error}`) a missing card, a missing column, an unknown kind, or a rule whose `left`/`right` is not a number, a `YYYY-MM-DD` string or null, or whose `set` is not a flat list of strings and numbers. It uses `lazy_or_preview()`; when the preview branch runs for a lazy card (`sv_card_is_lazy(card)`), it replies `{error: "not checked: preview only"}` instead of a count.
- State: `getState()` adds `rules` (omitted when empty); `applyState()` restores it, keeping rules whose table or column is not on the canvas.

- [ ] **Step 1: Write the failing tests:** (a) `testServer` on the gadget server: a request for a store card returns the count; an unknown table returns `error`; a malformed rule (`left = list(1, 2)`, `set = list(list("a"))`) returns `error`; a lazy card whose source is gone replies `not checked: preview only`; in module mode the message carries `ns` (follow `test-module.R`'s column-profile test). (b) `test-state.R`: `sv_state_json()` / `sv_state_from_json()` round-trips a `rules` field whose `set` has one element and whose `left` is null; a state with no `rules` loads.
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh 'module'`, `'state'`, `'rules'`. Expected: FAIL.
- [ ] **Step 3: Implement** the handler, the engine methods, the state field and the CLAUDE.md list entries (`rule_check_request`, `sideview_rule_check`, state `rules`; snapshot `pointblank_code` comes in Task 8).
- [ ] **Step 4: Run** the three filters, `node --check inst/www/sideview.js`, bare-LF check on the CRLF files. Expected: PASS.
- [ ] **Step 5: Commit** `feat: engine keeps validation rules, saves them, checks them in R`.

### Task 7: The Rules block in the Inspect tab and the list view

**Files:**
- Modify: `inst/www/sideview.js` (`renderInspector` ~7291: add `rulesBlockHtml`/handlers), `inst/www/sv-listview.js` (CRLF; its column profile section, near its `onColumnProfile` hook), `inst/www/sideview.css` (CRLF; classes `sideview-rules-*`, tokens only, scoped under `.sideview-container`)
- Test: `tests/testthat/test-rules-browser.R` (new, LF, chromote, `NOT_CRAN=true`)

**Interfaces:**
- Consumes: Task 6 engine methods; the column profile reply (`kind`, `n_distinct`, min/max).
- Produces: under the profile, a "Rules" block for a column of an original table card; a derived card's column shows "Rules are for the original tables." Each rule is a row: its text (`between 0 and 150`, `at least 0`, `one of: M, F`, `no missing values`, `unique`), its count (`fails now: 1 row` / `<n> rows`, `checking...` while pending, `not checked: preview only`, or the error), Edit and Remove buttons. Add buttons, only for kinds offered and not yet added: `+ Range` (profile kind numeric or date), `+ Allowed values` (profile `n_distinct` at most 50), `+ No missing values`, `+ Unique`. Range and Allowed values (and Edit) open a small labelled form with Add (Save when editing) and Cancel: Range prefilled with the observed min and max; Allowed values asks `ruleCheckFor(..., {seen: true})` and lists every seen value with a remove button plus a text box to type more, with the note "missing values fail this rule too". The other two add at once. Each arriving count is announced through `this.announce()`. All table-derived text uses `textContent` or is escaped. The list view builds the same block from the same engine data, words and buttons.

- [ ] **Step 1: Write the failing browser test** (real mouse input, `Input$dispatchMouseEvent`): open `sideview()` on the `adsl` fixture with AGE 999 and SEX "Mlae"; inspect AGE, add a Range rule, see `fails now: 1 row`; Remove it; add Allowed values on SEX with "Mlae" removed and see `fails now: 1 row`; the list view shows the same block; save the workspace, reopen it with the same tables, and the SEX rule is back; reopen it with AGE dropped from `adsl` and save again: the AGE-less state still holds the rule for the dropped column (Review Focus 3).
- [ ] **Step 2: Run** `NOT_CRAN=true sh /c/src/chk-0120/t.sh 'rules-browser'`. Expected: FAIL.
- [ ] **Step 3: Implement** the block, form and handlers in `sideview.js`, the list view twin and the CSS. Re-render the block when `sideview_rule_check` arrives.
- [ ] **Step 4: Run** the browser test and `'rules'`. Expected: PASS; `node --check` on both JS files; bare-LF check.
- [ ] **Step 5: Commit** `feat: add and edit validation rules in the inspector`.

### Task 8: The Validation rules view, snapshot and proxy

**Files:**
- Modify: `inst/www/sideview.js` (`pointblankModel()`, `renderPointblank()`, `fillPointblank()` modelled on `dataModel()`/`renderDataModel()`/`fillDataModel()` ~6069-6130 and called wherever `renderDataModel()` is; the drawer item beside "Data model (dm package)" ~5493; `copy-pb`/`insert-pb` actions beside `copy-dm` ~2757; snapshot ~5218 beside `dm_code`), `inst/www/sv-listview.js` (section list ~26: `{ key: 'pointblank', title: 'Validation rules' }` after `datamodel`), `R/module.R` (CRLF: the snapshot reader ~599-636 and the proxy ~52/115/526/591, like `dm_code`), `inst/www/sideview.css`, `CLAUDE.md`
- Test: `tests/testthat/test-module.R`, `tests/testthat/test-pointblank-browser.R` (new, LF, chromote)

**Interfaces:**
- Consumes: `Pipeline.prototype.pointblankCode`, `dmModel()`, engine `ruleCheckFor`, `joinDiagFor`.
- `pointblankModel() -> {pending, code, notes}`: like `dataModel()`, but it also asks for every count the composer looks up (Task 5): a rule check per key rule and per inspector rule on the canvas, and, for each declared foreign key, a join check on the synthetic step of Task 1. The synthetic join checks use the `joinDiag` cache and request path but must not call `pipeline.setJoinFacts`, `pipeline.setJoinCheck` or `announceJoinDiag` (they are not pipeline joins): add a `quiet` option to `joinDiagFor` for that. `pending` until every requested check is in.
- Produces: the drawer item "Validation rules (pointblank)" and list view section, same behaviour as the Data model view: built once, updated in place; `Checking rules...` while pending; the notes when there is no code; Copy; Insert Script only where `canInsertCode()`. Snapshot gains `pointblank_code` (from current caches; it requests nothing) read in `R/module.R` like `dm_code`; `sideviewProxy()` gains `$pointblank_code()` (`""` before the first change), documented like `$dm_code()` (never `eval()` it unattended).

- [ ] **Step 1: Write the failing tests:** (a) `testServer`: a snapshot with `pointblank_code` reaches `$pointblank_code()`, `""` before the first change; a non-text value is dropped as `dm_code` is. (b) chromote, real mouse input: `sideview()` on `sv_dm_fixture()` with `dm`'s last row removed, plus `adsl` with AGE 999 and a range rule added through the inspector; open the view, wait out "Checking rules..."; assert the code contains `pointblank::create_agent`, `# fails on this cut: 1 row`, `# fails on this cut: 1 row of ae has no row in dm` and `row_count_match`; Copy; the list view section shows the same text; opening the view announced no join check.
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh 'module'` and `NOT_CRAN=true sh /c/src/chk-0120/t.sh 'pointblank-browser'`. Expected: FAIL.
- [ ] **Step 3: Implement** the view, requests, snapshot field, proxy method and roxygen; add `pointblank_code` to the CLAUDE.md snapshot entry and `$pointblank_code()` to its module notes.
- [ ] **Step 4: Run** both filters plus `NOT_CRAN=true ... 'dm-browser'` (the Data model view must not regress). Expected: PASS.
- [ ] **Step 5: Commit** `feat: Validation rules view with Copy, Insert and module access`.

### Task 9: Docs, DESCRIPTION, full verification

**Files:**
- Modify: `DESCRIPTION` (CRLF: `Version: 0.14.0`, `pointblank` in Suggests), `NEWS.md` (CRLF: a `# sideview 0.14.0` section above 0.13.0), `MEMORY.md` (CRLF: change-log entry; the E row of the roadmap table (line ~17) says E4 built; the backlog lines ~38 and ~438 marked done by E4), `man/` (`devtools::document()`), `README.md` (CRLF: one Key Features line for the Validation rules view, beside the Data model line), `_pkgdown.yml` (only if exports change; run `pkgdown::check_pkgdown()`)
- Test: whole suite

**Interfaces:** none.

- [ ] **Step 1:** Update the files above; no inline `pointblank::fn` code spans in root `.md` files (they break pkgdown).
- [ ] **Step 2:** Run `devtools::document()` via a script file, then the full suite (`NOT_CRAN=true`) and `devtools::check()`; report any failure with its output. Known flaky browser tests (`test-access-browser.R:37` and `:1067` load timeouts, `test-a11y-browser.R:580`): re-run alone and compare with the base before changing code.
- [ ] **Step 3:** Write in MEMORY.md what the user must check by hand in RStudio (dialog, Viewer pane, external browser): add rules in the inspector, open Validation rules, Insert, run the inserted script (it stops on the bad rows), fix the data, re-run. Record results only after the user reports them.
- [ ] **Step 4: Commit** `docs: E4 notes, news and verification record`.
