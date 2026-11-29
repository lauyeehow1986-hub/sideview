# sideview E2: `derive_vars_merged()` and the join column picker — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Join steps get an optional chosen-column list (`cols`), honoured by a `dplyr::select()` in the dplyr code. In the pharmaverse code style, an eligible left join composes to `admiral::derive_vars_merged()`, whose result equals the dplyr code's.

**Architecture:** All decisions are made in the browser, in `sv-pipeline.js`:
- `cols` lives on the join step, and `effectiveCols(step)` drops keys and rule columns.
- `verbs()` wraps the right reference in `select()` only when `cols` is an array.
- A second store, `joinFacts`, beside the Strict args holds what the join check found (`dup_keys_y`, error).
- `setTables()` learns each card's column order and whether the widget holds only part of it.
- `knownColumnsBefore(step)` follows earlier joins, and `mergedApplies()` / `mergedFor()` apply the eight rules.

The engine and the list view only show and edit these. R adds one field, `admiral_installed`, to the join check reply.

**Tech Stack:** R 4.5.2 (testthat 3, shiny `testServer`, chromote), plain JS (`sv-pipeline.js` pure, `sideview.js` engine, `sv-listview.js`), admiral 1.4.0 installed (Suggests `>= 1.1.0`, tests only).

**Spec:** `plans/2026-11-29-e2-derive-vars-merged-design.md` (builds on `plans/2026-11-22-e1-combine-supp-design.md`). Read both.

## Global Constraints

- The rule: **sideview writes `derive_vars_merged()` only when its result (values, labels, row order, column order) equals the dplyr code's.** Otherwise the join stays dplyr and the step line says why.
- `cols`: absent or null means all columns, now and on later cuts. An array means exactly these, in the right table's column order. `[]` is allowed. Ticking every column stores no list. Right keys and date-rule y columns (`yCol`, `yFrom`, `yTo`) are never in `cols`. Semi and anti joins ignore `cols` and get no picker.
- A join step without `cols` composes **byte-identically** to today, in both styles, for every pipe and backend.
- dplyr form: `dplyr::select(<right>, <right keys>, <rule y columns>, <cols>)`, deduplicated, names through `ident()`. It applies wherever `verbs()` writes the right reference, including the nearest form's `dplyr::mutate(<right>, .sv_yd = ...)`.
- `Suggests: admiral (>= 1.1.0)`. Tests that call admiral use `skip_if_not_installed("admiral", "1.1.0")`.
- `admiral_installed` = `requireNamespace("admiral", quietly = TRUE) && utils::packageVersion("admiral") >= "1.1.0"`. It is an R-only reply field, like `cdisc_notes`, and the widget never has it.
- State stays schema v0.3.0. `cols` is an optional step field, and a non-array value is dropped on `normalize()`.
- Module mode is untrusted. The picker and the style only change composed code, and R evaluates nothing new.
- Generated R code must `parse()`. Test every new form with `%>%` and `|>`.
- No emoji or glyph icons. CSS goes through `--sv-*` tokens under `.sideview-container`. Column names are table-derived: escape them before `innerHTML`, and use `CSS.escape` in attribute selectors.
- CRLF (no bare LF, no BOM) in MEMORY.md, NEWS.md, DESCRIPTION, CLAUDE.md, README.md, plans/*.md, `inst/www/sideview.js`, `sideview.css`, `sv-pipeline.js`, `gui-test-runner.js`, `vignettes/articles/cdisc.Rmd`. Convert with node, because there is no Python. Re-read a file after a CRLF pass before editing it again.
- Never commit `tests/testthat/_problems/` or `testthat-problems.rds`. Revert line-ending-only changes to `_snaps/stack.md`.
- Synthetic data only. Commit on `e/derive-vars-merged`; never push or merge without the user's ask. Trailer: `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- Rscript: `"/c/Program Files/R/R-4.5.2/bin/Rscript.exe"`. Run single files with `devtools::test(filter = "...")`. Node and browser tests need `NOT_CRAN=true`.

### User-facing copy (exact)

| Where | Text |
|---|---|
| rule 1 (inner, right, full) | `derive_vars_merged() is a left join` |
| rule 2 | `a date rule has no derive_vars_merged() form` |
| rule 3 | `derive_vars_merged() needs data frames: <name> is an arrow table` / `... is a duckdb table` |
| rule 4 | `<right> has steps of its own` |
| rule 5 | `the join check failed` / `the join check saw only part of <right>` |
| rule 6 | `1 key repeats in <right>; derive_vars_merged() would stop` / `<n> keys repeat in <right>; derive_vars_merged() would stop` |
| rule 7 | `AGE is in both tables` / `AGE, SEX are in both tables` (2 or 3 names) / `AGE, SEX, RACE and <n> more are in both tables`; unknown: `the columns of <table> before this join are not known` |
| rule 8 | `Strict's unmatched = "error" has no derive_vars_merged() form` |
| step line, cols | ` · TRT01A, TRTSDT, SEX` / ` · A, B, C + <n> more` / ` · no columns` |
| step line, style | ` · derive_vars_merged()` / ` · dplyr: <reason>` / ` · needs admiral 1.1.0 or later to run` |
| join check panel | `derive_vars_merged(): yes` / `derive_vars_merged(): no, <reason>` |
| Columns button | text `Columns`, `aria-label="Columns from <right>"`, `aria-expanded`; disabled title `<right> has steps that change its columns` |
| picker | heading `Columns from <right> (<k> of <n>)`; buttons `All` (title `Every column, including ones a later data cut adds`) and `None`; marks ` (already in <table>)` and ` (used by the date rule)` |

### Rulings made while planning (spec §8, and gaps it left)

- **Names:** `cols`, `mergedApplies`, `mergedFor`, as proposed.
- **`effectiveCols(step) -> string[] | null`**: `null` when `cols` is absent or the join is semi or anti. Otherwise it is `cols` minus the right keys and the rule's y columns, in stored order. `verbs()`, `describe()`, rule 7 and the admiral form all read this, never `cols` directly. A key or rule added later therefore never duplicates a column, and the stored list is left alone.
- **`setJoinCols(id, cols | null)`**: one `change('cols', ...)` undo step; returns false without a change when nothing differs.
  - It sorts the list into the right table's column order. That order is `columnsBefore(right, tables[right].columns)` when known; names not found keep their given order at the end.
  - It drops keys and rule y columns.
  - It deletes the field when the list covers every non-key, non-rule column of a known right table.
  - It refuses (returns false) on a semi or anti join.
- **Facts store:** keep `this.checks` (Strict args) and `setJoinCheck()` unchanged. Add `this.joinFacts = {}` and `setJoinFacts(sig, {dup_keys_y, error} | null)`. It emits `'checks'` only on a change, is not state, and `clearJoinChecks()` clears both maps. No facts for a signature means pending.
- **Table meta:** `setTables()` takes two new optional fields:
  - `columns` (array, the card's column order, from `cardColNames()`);
  - `partial` (true only when the engine has no R and the card's `data-rows-basis` is `preview`).

  Absent `columns` means unknown.
- **`mergedFor(step)` → `{ok, reason, rule}`**. `rule` is one of:
  - `'style'` in the dplyr style;
  - `'type'` for semi and anti joins (reason null);
  - `'pending'` when no facts are stored (reason null);
  - else the failing rule's number, 1 to 8;
  - `null` when ok.

  `mergedApplies(step)` → `{ok, reason}` runs the same checks without the style test.
- **Rule 3** names the first lazy table among the left table, the right table, and the right table of an earlier enabled join on the left chain (`lazyKind()` of each). An earlier lazy join moves the chain out of memory.
- **Rule 4** uses the same "own steps" test as `strictApplies()`: an enabled step on the right table that is not `custom` or `derive`.
- **Rule 7** uses `knownColumnsBefore(step)` (§5.6, below). The columns brought in are `effectiveCols(step)`, or else every column of the right table (`columnsBefore(right, tables[right].columns)`) that is not a right key. If the right table's columns are unknown, the unknown text is used with `<table>` = the right table.
- **`knownColumnsBefore(step) -> string[] | null`** walks the enabled steps before `step` on `step.table`, starting from `tables[step.table].columns`. A missing `columns` list returns null.
  - Rename, mutate and supp steps update the list (`stepColumns`).
  - Summarise, reshape and custom steps return null.
  - A semi or anti join adds nothing.
  - Any other join adds its brought-in columns (as in rule 7) plus its rule y columns. It returns null if that join's right columns are unknown, or if any added name is already in the list (a dplyr `.x` / `.y` clash).
- **Rule 8:** not ok when `s.strict`, `strictApplies(s).ok`, and the stored args for the join type have a string `relationship` and a truthy `unmatched`. A relationship alone is written as `relationship = "<value>"`.
- **Admiral call layout** (the chain element; the chain adds its own 2-space indent and pipe):

```
admiral::derive_vars_merged(
    dataset_add = <right ref>,
    by_vars = admiral::exprs(<by>),
    new_vars = admiral::exprs(<effectiveCols>),
    relationship = "<rel>"
  )
```
  Leave out the `new_vars` line when `effectiveCols` is null, and the `relationship` line when there is no relationship. `<by>` entries are joined with `, `: `ident(left)` when the names match, else `ident(left) + ' = ' + ident(right)`. Columns go through `ident()`.
- **Step line order:** keys, then cols, then the rule label (or `Rule needs fixing`), then the style suffix.
- **Panel line:** pharmaverse style only, and only when `mergedFor().rule` is neither `'type'` nor `'pending'`.
- **Picker interaction:** `this.colsOpen = stepId | null`, so one picker is open at a time; opening it closes the rule row and vice versa. Each box toggle, `All` and `None` is one `setJoinCols` call (one undo step); there is no draft. `All` passes null.
  - The counts: `n` = the right table's non-key columns, including rule columns; `k` = the ticked ones, with rule columns always ticked.
  - One builder, `SideviewEngine.prototype.colsPickerHtml(o)`, serves the drawer, the list view form and the list view pipeline. Here `o = {right, table, columns, ticked: string[] | null, locked: string[], already: string[], idPrefix}`.
- **Version:** 0.12.0 in this PR.

## Review Focus

1. **A key is added to a join whose `cols` already holds that right column** (tick `SUBJID`, then connect `USUBJID = SUBJID`). Expected: `select()` names it once, `new_vars` leaves it out, and the step line drops it. Test in Task 1.
2. **The join type goes left → semi → left with `cols` set.** Expected: the semi code is byte-identical to a semi join with no `cols`, and back on left the `select()` returns. Test in Task 1.
3. **The right card is refreshed with a new column while `cols` is set** (anti-goal 4). Expected: the new column is not brought in and the picker shows it unticked with `n` one higher. With `cols` absent, it is brought in. Test in Task 2 (`setTables`), and in Task 5 for the picker.
4. **A check reply arrives for the old signature after the keys changed.** Expected: the new signature is still pending, the code stays dplyr, and the step line has no note. Test in Task 2.
5. **A column named `<b>x</b>` or `a"b` in the picker.** Expected: the text is escaped, and toggling it works through a `CSS.escape`d `data-col` selector. Test in Task 5.

---

### Task 1: `cols` on the join step and the dplyr `select()`

**Files:**
- Modify: `inst/www/sv-pipeline.js`:
  - `effectiveCols`, `setJoinCols`, and `selectRight(step, ref)` inside `verbs()`'s join case;
  - `describe()`;
  - `normalize()` (drops a non-array `cols`);
  - `disableMissing()` (`need` adds `step.cols`, at lines ~829-834).
- Test: `tests/testthat/test-pipeline.R`, `tests/testthat/test-state.R`, `tests/testthat/test-join-rules.R` (rule forms on all backends).

**Interfaces:**
- Produces:
  - `Pipeline.prototype.effectiveCols(step) -> string[] | null`
  - `Pipeline.prototype.setJoinCols(id, cols: string[] | null) -> boolean`
  - `describe()` adds the cols text from the copy table.
  - `setTables(meta)` accepts and stores `columns` (array or absent) and `partial` (boolean). Task 2 relies on both, but Task 1 already needs `columns` for `setJoinCols` ordering and clearing.

- [ ] **Step 1: Write the failing tests** (node, through `run_pipeline_js`) in `test-pipeline.R`, `describe("join cols", ...)`-style `test_that`s:
  - `select wraps the right table only with cols`. With `adae`/`adsl` left-joined on `STUDYID, USUBJID` and `setJoinCols(id, ['TRT01A','SEX'])`, the code contains `dplyr::left_join(dplyr::select(adsl, STUDYID, USUBJID, TRT01A, SEX), by = `. The same pipeline without cols is `identical()` to the code composed before this change (capture it with `setJoinCols(id, null)`), for `%>%` and `|>`.
  - `[] selects keys only`: `dplyr::select(adsl, STUDYID, USUBJID)`.
  - `non-syntactic names are backticked`: cols `['TRT 01P']` gives `` `TRT 01P` ``, and `expect_parses()` passes.
  - Review Focus 1: cols `['SUBJID','SEX']`, then `addJoinKey('adae','adsl','USUBJID','SUBJID')`. `effectiveCols` equals `['SEX']`, `SUBJID` appears once in the `select(`, and `describe()` ends with ` · SEX`.
  - Review Focus 2: with cols set, change the type to `semi_join`. The code is identical to a semi join without cols, and `effectiveCols` is null. Back to `left_join`, the `select(` returns.
  - `setJoinCols` ordering and clearing:
    - with `setTables({adsl: {columns: ['STUDYID','USUBJID','TRT01A','TRTSDT','SEX']}})`, the list `['SEX','TRT01A']` is stored as `['TRT01A','SEX']`;
    - `['TRT01A','TRTSDT','SEX']` deletes the field (`'cols' in step` is false);
    - a repeat call returns false and the undo depth is unchanged;
    - one call is one undo step, and undo after a clear restores the previous list exactly;
    - on a semi join it returns false.
  - `describe` copy: three names, then ` · A, B, C + 2 more`, then ` · no columns`. With a window rule the cols text comes before the rule label.
  - `normalize drops a non-array cols`: `load({steps: [{..., cols: 'TRT01A'}]})` gives no `cols`.
  - `disableMissing names a lost chosen column`: `disableMissing('adsl', ['STUDYID','USUBJID','SEX'])` with cols `['TRT01A','SEX']` disables the join, `missing` is `['TRT01A']`.
- [ ] **Step 2: Write the backend tests** in `test-join-rules.R`, following its lazy codegen loop (`rule_tables()` / `rule_cases()` with duckdb and arrow fixtures, ~line 930):
  - for the plain join and two rule shapes (`window` and `before`), set cols `['ye']` on the `y` table;
  - check that the code parses, and that the result equals the hand-written `dplyr::select(y, id, <rule y cols>, ye)` join run the same way, `ignore_attr = TRUE`, on a data frame, duckdb and arrow card.
- [ ] **Step 3: Write the state test** in `test-state.R`: cols `['TRT01A']` round-trip through `sv_state_json()` / `sv_state_from_json()` and `P.Pipeline().load()`, and a step without cols stays without them.
- [ ] **Step 4: Run them.** Run `filter = 'pipeline|join-rules|state'`. Expected: the new tests FAIL (`setJoinCols is not a function`).
- [ ] **Step 5: Implement.**
- [ ] **Step 6: Run them again.** Run `node --check inst/www/sv-pipeline.js` too. Expected: PASS, and every existing codegen expectation is unchanged.
- [ ] **Step 7: Commit.** Message: `feat: chosen columns on join steps, written as select()`

### Task 2: Join facts, known columns, and the eight rules

**Files:**
- Modify: `inst/www/sv-pipeline.js`:
  - constructor `this.joinFacts = {}`;
  - `setJoinFacts`;
  - `clearJoinChecks` (clears both maps);
  - `knownColumnsBefore`, `mergedApplies`, `mergedFor`.
- Create: `tests/testthat/test-merged.R` (node rule tests here; Task 3 adds the R equivalence tests).

**Interfaces:**
- Consumes: `effectiveCols`, `setTables` `columns` / `partial` (Task 1); `strictApplies`, `lazyKind`, `columnsBefore`, `joinSig` (existing).
- Produces:
  - `setJoinFacts(sig, facts: {dup_keys_y: number, error: boolean} | null) -> boolean`
  - `knownColumnsBefore(step) -> string[] | null`
  - `mergedApplies(step) -> {ok, reason}`
  - `mergedFor(step) -> {ok, reason, rule}`

- [ ] **Step 1: Write the failing tests** in `test-merged.R`.
  - Use a helper `merged_js(setup)` that builds a pharmaverse `Pipeline` with tables `adae` (`STUDYID, USUBJID, AESEQ, AETERM, AESEV`) and `adsl` (`STUDYID, USUBJID, SUBJID, TRT01A, TRTSDT, SEX, AGE`). It left-joins them on both keys, stores facts `{dup_keys_y: 0, error: false}` for the step's `joinSig`, runs `setup`, and returns `mergedFor(step)`.
  - `eligible`: `{ok: true, reason: NULL, rule: NULL}`.
  - `dplyr style`: `rule` is `'style'`. `semi` and `anti`: `rule` is `'type'` with reason NULL. No facts: `rule` is `'pending'` with reason NULL.
  - One test per rule, each asserting the exact copy-table text and `rule` number:
    1. `inner_join`, `right_join`, `full_join`;
    2. a window rule;
    3. `adsl` arrow, `adae` duckdb, and an earlier join of `adae` to a duckdb `ex`;
    4. an enabled filter on `adsl` (a disabled one and a `custom` one stay ok);
    5. facts `{error: true}`, and `setTables` with `adsl.partial = true`;
    6. `dup_keys_y` 1 and 3 (singular and plural);
    7. `adae` with `AGE`, then with `AGE, SEX`, then with four clashing names; and `adae` with no `columns`;
    8. Strict on with stored args `{left_join: {relationship: 'many-to-one', unmatched: 'error'}}`.
  - Rule 8 has a mirror: Strict with only `relationship` is ok.
  - `knownColumnsBefore`:
    - after a mutate of `adae`;
    - after an earlier join to `ex` with cols `['EXTRT']` (adds `EXTRT`);
    - after an earlier semi join (adds nothing);
    - after an earlier join that clashes (null);
    - after a summarise (null).
  - Spec §6 cases:
    - two joins (`adsl`, then `ex`): the second sees `TRT01A`;
    - the same `adsl` joined twice, as `adsl` and `adsl2` with equal columns: the second clashes unless its cols avoid the first's.
  - Review Focus 3: cols `['TRT01A']`, then `setTables` adds `RACE` to `adsl`. `effectiveCols` is still `['TRT01A']` and rule 7 is still ok. With cols absent, an `adae` that also has `RACE` now fails rule 7.
  - Review Focus 4: facts stored for the signature, then `addJoinKey` adds `AESEQ = SUBJID`. `rule` is `'pending'` and the composed code has no `admiral::`.
  - `setJoinFacts` emits `'checks'` once for two equal calls, and `clearJoinChecks()` empties both maps.
- [ ] **Step 2: Run them.** Run `filter = 'merged'`. Expected: FAIL.
- [ ] **Step 3: Implement**, following the rulings and the rule order in spec §5.3.
- [ ] **Step 4: Run them again.** Run `filter = 'merged|join-rules|pipeline'` and `node --check`. Expected: PASS.
- [ ] **Step 5: Commit.** Message: `feat: derive_vars_merged() rules from the join check and known columns`

### Task 3: The admiral form in `compose()`, proven against admiral

**Files:**
- Modify: `inst/www/sv-pipeline.js` (join path of `compose()`, ~1652-1684: when `self.mergedFor(s).ok`, push the admiral element instead of `verbs()`'s join line)
- Modify: `tests/testthat/helper-cdisc.R` (`sv_dvm_fixtures()`, `dvm_compose()`, `dvm_run()`, `dvm_same()`)
- Modify: `DESCRIPTION` (Suggests `admiral (>= 1.1.0)`)
- Test: `tests/testthat/test-merged.R`

**Interfaces:**
- Consumes: `mergedFor`, `effectiveCols`, `setJoinFacts` (Task 2); the Strict args lookup already in `compose()`.
- Produces:
  - `sv_dvm_fixtures()`: a named list of `list(x, y, by, cols = NULL | character, type = "left_join", strict = NULL | list(...))`.
  - `dvm_compose(f, style, pipe = "%>%")`: composes through `run_pipeline_js()`. It sets the tables' `columns` from `names()`, adds the join with `addJoinKeys`, calls `setJoinCols`, stores facts `{dup_keys_y: <R count>, error: false}`, and returns the code.
  - `dvm_run(code, f)`: evaluates the code in an environment holding `adae` = `f$x` and `adsl` = `f$y`.
  - `dvm_same(a, b)`: `identical()` after resetting row names on both.

- [ ] **Step 1: Add the fixtures.** All are synthetic, and `adsl` columns carry `label` attributes.
  - `dvm_base`: `adsl` has 6 subjects, one with an NA `USUBJID`, plus `SUBJID`, `TRT01A`, `TRTSDT` (Date), `SEX`, `AGE`, and `` `TRT 01P` ``. `adae` repeats subjects, has two NA-`USUBJID` rows and one subject not in `adsl`, and has no `AGE`.
  - Variants: `dvm_subset` (cols `TRT01A, TRTSDT`), `dvm_none` (cols `character(0)`), `dvm_nonsyn` (cols `` `TRT 01P` ``), `dvm_renamed` (`adsl` key `SUBJ`, by `USUBJID = SUBJ`), `dvm_fct` (`adae$USUBJID` factor), `dvm_tbl` (`adae` a tibble), `dvm_strict_rel` (Strict with args `{left_join: {relationship: "many-to-one"}}`).
  - Ineligible: `dvm_clash` (`adae` has `AGE`), `dvm_dup` (`adsl` repeats a key no `adae` row has), `dvm_dup_na` (two NA-key `adsl` rows).
  - Later cut: `dvm_cut_dup` (`dvm_base`'s `adsl` with a repeated key), `dvm_cut_clash` (`adsl` plus `AESEV`, which `adae` has).
- [ ] **Step 2: Write the failing tests** in `test-merged.R`:
  - `admiral call layout`:
    - `dvm_compose(fx$dvm_subset, "pharmaverse")` contains, `fixed = TRUE`, `admiral::derive_vars_merged(\n    dataset_add = adsl,\n    by_vars = admiral::exprs(STUDYID, USUBJID),\n    new_vars = admiral::exprs(TRT01A, TRTSDT)\n  )`;
    - `dvm_base` has no `new_vars`;
    - `dvm_none` has `new_vars = admiral::exprs()`;
    - `dvm_renamed` has `admiral::exprs(STUDYID, USUBJID = SUBJ)`;
    - `dvm_strict_rel` adds `,\n    relationship = "many-to-one"`;
    - every form passes `expect_parses()` with `%>%` and `|>`.
  - `dplyr style is unchanged`: for every fixture, the dplyr code is `identical()` to the code composed with no style set.
  - `pharmaverse equals dplyr on every eligible fixture` (`skip_if_not_installed("admiral", "1.1.0")`): for each eligible fixture and both pipes, `dvm_same(dvm_run(pharma), dvm_run(dplyr))`.
  - `admiral stops where the rules say no`: for `dvm_clash`, `dvm_dup` and `dvm_dup_na`, `mergedFor` is not ok (rules 7, 6, 6). Calling `admiral::derive_vars_merged()` by hand on those tables errors (`expect_error`).
  - `later cut stops loudly`: compose on `dvm_base` (pharmaverse). Running the code with `adsl` from `dvm_cut_dup` and then `dvm_cut_clash` gives `expect_error` both times. Record what the dplyr code does on the same cut with `expect_no_error` and a row or column count, so the difference is written down.
- [ ] **Step 3: Run them.** Run `filter = 'merged'`. Expected: the layout and equivalence tests FAIL (no `admiral::` in the code).
- [ ] **Step 4: Implement**, and add the Suggests line.
- [ ] **Step 5: Run them again.** Run `filter = 'merged|pipeline|join-rules'`. Expected: PASS.
- [ ] **Step 6: Commit.** Message: `feat: pharmaverse style writes admiral::derive_vars_merged() for eligible left joins`

### Task 4: `admiral_installed` in the join check reply

**Files:**
- Modify: `R/app_server.R` (`join_diagnostics_request` handler, next to `cdisc_notes`, non-error replies only)
- Test: `tests/testthat/test-cdisc-keys.R` (next to `join_diagnostics_request carries cdisc_notes as an array`, ~line 307)

**Interfaces:**
- Produces: `sideview_join_diagnostics` replies carry `admiral_installed` (logical scalar) in the gadget and module.

- [ ] **Step 1: Write the failing test.** Use `testServer`, as in the `cdisc_notes` test. The reply has `admiral_installed`, it is a length-1 logical, and it equals the Global Constraints expression. An error reply (a key not in the table) has no `admiral_installed`.
- [ ] **Step 2: Run it.** Run `filter = 'cdisc-keys'`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run it again**, plus `filter = 'module'`. Expected: PASS.
- [ ] **Step 5: Commit.** Message: `feat: join check reply says whether admiral 1.1.0 is installed`

### Task 5: Engine: facts, step line, panel line, drawer picker

**Files:**
- Modify: `inst/www/sideview.js`:
  - `syncTableMeta()` passes `columns: this.cardColNames(c.name)` and `partial: !this.hasR() && d.rowsBasis === 'preview'`.
  - `joinDiagFor()` (widget, ~5619) and `onJoinDiagnostics()` (~5692) call `setJoinFacts(sig, {dup_keys_y: d.dup_keys_y, error: false})`, or `{dup_keys_y: 0, error: true}` on an error reply, beside the existing `setJoinCheck`.
  - The step line (beside E1's `combineSuppFor` block, ~6349) gets the style suffix. It shows ` · needs admiral 1.1.0 or later to run` when `this.joinDiag[sig].admiral_installed === false`.
  - The join check panel (beside `strictLine`, ~5857) gets the `derive_vars_merged():` line.
  - `joinOptionsHtml(s)` gets the Columns button.
  - New `colsPickerHtml(o)` and `colsRowHtml(s)`, rendered after `ruleRowHtml(s)` in the step list (~5556).
  - Click and change handlers for `data-step-action="cols"`, `data-cols-action="all|none"` and `.sideview-cols-box`.
- Modify: `inst/www/sideview.css` (`.sideview-step-cols`, `.sideview-cols-row`, `.sideview-cols-heading`, `.sideview-cols-item`, `.sideview-cols-note`; the boxes wrap, and `sv-narrow` gives one column)
- Test: `tests/testthat/gui-test-runner.js`

**Interfaces:**
- Consumes: `setJoinCols`, `effectiveCols` (Task 1); `setJoinFacts`, `mergedFor`, `knownColumnsBefore` (Task 2); `admiral_installed` (Task 4).
- Produces: `colsPickerHtml(o)` (signature in the rulings), which Task 6 reuses. The picker's root is `.sideview-cols-row[data-step-id]` for a step and `.sideview-cols-row[data-form="join"]` for the list view form. Boxes are `input.sideview-cols-box[data-col]`.

- [ ] **Step 1: Write the failing mock-DOM tests:**
  - **Columns button.** It shows on left, inner, right and full joins. It is absent on semi and anti joins. It is disabled with the title text when `adsl` has a summarise step.
  - **Opening the picker.** It shows `Columns from adsl (5 of 5)`, one box per non-key column, `AGE (already in adae)` when `adae` has `AGE`, and a rule column ticked, disabled and marked ` (used by the date rule)`. Opening it closes an open rule row, and the reverse.
  - **Editing.** Unticking `SEX` makes the heading `(4 of 5)`, gives the step `cols`, and puts `dplyr::select(` in the drawer code; the undo depth grows by one. `None` gives `(0 of 5)` and `cols` `[]`. `All` removes `cols`.
  - **Step line.** It has the cols text in both styles. In pharmaverse style it adds ` · derive_vars_merged()` after a check reply with `dup_keys_y: 0`, ` · dplyr: 1 key repeats in adsl; derive_vars_merged() would stop` after one with `dup_keys_y: 1`, and ` · needs admiral 1.1.0 or later to run` when the reply has `admiral_installed: false`. There is no note before the reply.
  - **Panel line.** `derive_vars_merged(): yes` or `no, <reason>` in pharmaverse style, and no line in dplyr style.
  - **Widget partial.** A widget card with `truncated: true` gives ` · dplyr: the join check saw only part of adsl`.
  - **Review Focus 3.** Re-render with a new `adsl` column while `cols` is set: the heading's `n` is one higher, and the new box is unticked.
  - **Review Focus 5.** Columns named `<b>x</b>` and `a"b`: the picker HTML has `&lt;b&gt;` and no `<b>` element, and toggling `a"b` updates `cols`.
- [ ] **Step 2: Run them.** Run `node tests/testthat/gui-test-runner.js`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them again.** Run `node --check inst/www/sideview.js` too. Expected: PASS.
- [ ] **Step 5: Commit.** Message: `feat: Columns picker, derive_vars_merged() step and panel lines`

### Task 6: List view picker, and real-browser checks

**Files:**
- Modify: `inst/www/sv-listview.js`:
  - the Join form holds `this.join.cols` (null = all, reset when the right table changes) and renders `engine.colsPickerHtml({..., idPrefix: 'svlv-join-cols'})` after the join type, before Check join;
  - `readJoin()` returns `cols`;
  - `onJoinAdd()` calls `eng.pipeline.setJoinCols(step.id, f.cols)` after the rule lines;
  - an existing join in the Pipeline section gets the same Columns button and picker as the drawer.
- Test: `tests/testthat/gui-test-runner.js`, `tests/testthat/test-layout-browser.R`

**Interfaces:**
- Consumes: `colsPickerHtml` (Task 5); `setJoinCols` (Task 1).

- [ ] **Step 1: Write the failing mock-DOM tests:**
  - the form picker appears once a right table is chosen and resets when it changes;
  - `Add join step` with `SEX` unticked gives the step `cols` without `SEX`;
  - adding again on the same pair with all ticked removes `cols`;
  - the Pipeline section's picker edits the step like the drawer's;
  - Tab reaches the boxes and Space toggles one.
- [ ] **Step 2: Run them.** Run `node tests/testthat/gui-test-runner.js`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them again.** Expected: PASS.
- [ ] **Step 5: Write and run the real-browser tests.** Run with `NOT_CRAN=true`, `filter = 'layout-browser'`, in a gadget with the `dvm_base` tables:
  - open the drawer picker and untick `SEX` with real mouse input (`b$Input$dispatchMouseEvent`); the drawer code drops `SEX` from `dplyr::select(`;
  - switch Code to pharmaverse, and the code has `admiral::derive_vars_merged(`;
  - repeat in the list view;
  - at 1400×900 and 560×520, the picker's boxes do not overlap the step's join select, rule button or Strict checkbox, and the drawer does not overflow horizontally.

  Expected: PASS.
- [ ] **Step 6: Commit.** Message: `feat: Columns picker in the list view`

### Task 7: Docs, version, tracking

**Files:**
- Modify:
  - `DESCRIPTION` (Version 0.12.0);
  - `NEWS.md` (`# sideview 0.12.0`):
    - the picker;
    - `derive_vars_merged()`;
    - a pharmaverse-style workspace from 0.11.0 may now open with admiral code, with the same result;
    - opening a workspace with `cols` in an older sideview brings in every column;
  - `CLAUDE.md`:
    - `cols` on the join step and `effectiveCols`;
    - the `admiral_installed` reply field on the `sideview_join_diagnostics` line;
    - a "Pharmaverse joins (0.12.0)" bullet: `mergedFor` and where its facts come from (`joinFacts`, `setTables` `columns`/`partial`, `knownColumnsBefore`); there is no twin;
  - `vignettes/articles/cdisc.Rmd` (a paragraph and the §1 code sample);
  - `README.md` (one Key Features bullet);
  - `MEMORY.md`, `man/`, `docs/`.

- [ ] **Step 1: Generate the docs.** Run `devtools::document()`, then `pkgdown::check_pkgdown()`. Expected: clean.
- [ ] **Step 2: Run the full suite.** Run `devtools::test()` with `NOT_CRAN=true`, then `devtools::check()`. Expected: 0 failures, 0 errors, 0 warnings.
- [ ] **Step 3: Rebuild the site.** Run `pkgdown::build_site(preview = FALSE)`, then delete `docs/CLAUDE.*` / `docs/MEMORY.*` and their `sitemap.xml` / `search.json` entries.
- [ ] **Step 4: Update `MEMORY.md`.** Add a change-log entry and mark the E2 row "built, awaiting RStudio check". Record only the automated checks; the RStudio checks are recorded after the user reports them.
- [ ] **Step 5: Check line endings.** Convert to CRLF and check for bare LF and BOM in every CRLF file touched.
- [ ] **Step 6: Commit.** Message: `docs: derive_vars_merged() and the join column picker (0.12.0)`

## Self-review

- **Spec coverage:**
  - §5.1 → Task 1 (Review Focus 1, 2).
  - §5.2 → Task 1.
  - §5.3:
    - rules 1–4 and 7–8 → Task 2;
    - rules 5–6 facts → Tasks 2 and 5;
    - partial → Tasks 1, 2 and 5.
  - §5.4 → Task 3.
  - §5.5:
    - drawer, step line and panel → Task 5;
    - list view → Task 6;
    - module needs no change (cols travel in state, and the reply field is Task 4).
  - §5.6 → Task 2.
  - §5.7 → Tasks 1 (round trip, normalize) and 7 (NEWS).
  - §5.8 → Tasks 3 (Suggests) and 4.
  - §6 edges:
    - two joins and the same ADSL twice → Task 2;
    - non-syntactic names → Tasks 1 and 3;
    - NA keys → Task 3 fixtures;
    - `max_rows` → Task 5;
    - live recompose → Task 5.
  - §7 tests:
    - `dup_keys_y` parity is already in `test-diagnostics.R:139-149` (NA keys, unmatched repeats), so no twin change is needed;
    - RStudio checks are by hand, after the user reports them.
- **Types:** these names are used the same way in every task:
  - `cols`, `effectiveCols(step)`, `setJoinCols(id, cols)`;
  - `setJoinFacts(sig, {dup_keys_y, error})`, `joinFacts`;
  - `setTables` meta `{lazy, codeRef, kinds, columns, partial}`;
  - `knownColumnsBefore(step)`, `mergedApplies(step)`, `mergedFor(step) -> {ok, reason, rule}`;
  - `colsPickerHtml(o)`, `this.colsOpen`;
  - `admiral_installed`;
  - `sv_dvm_fixtures()`, `dvm_compose()`, `dvm_run()`, `dvm_same()`.
- **Copy deviation to check:** rule 6 and rule 7 get singular and plural forms (`1 key repeats` / `<n> keys repeat`, `is` / `are in both tables`). The spec wrote `<n> key(s)` and gave one example. This costs one string each if the user wants the literal form.
