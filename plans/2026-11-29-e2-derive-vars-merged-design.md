# sideview E2: ADSL merges as `admiral::derive_vars_merged()`, and a column picker for joins: design

- **Date:** 2026-11-29
- **Sub-project:** E, part 2 of 5 (E1 `combine_supp()` done in 0.11.0; then `dm`, `pointblank`, `metacore`
  spec check). Own spec, plan and PR.
- **Status:** decisions made in chat; builder check done; awaiting the user's approval
- **Builds on:** `plans/2026-11-22-e1-combine-supp-design.md` (the `style` setting, the "same result" rule, the
  step-line wording). Read it first; this spec only describes what E2 adds.

## 1. Intent

In the pharmaverse code style (E1's canvas-wide `Code` select), a join that merges subject-level variables onto
another dataset is written the way admiral programs write it:

```r
adae %>%
  admiral::derive_vars_merged(
    dataset_add = adsl,
    by_vars = admiral::exprs(STUDYID, USUBJID),
    new_vars = admiral::exprs(TRT01A, TRTSDT, SEX)
  )
```

instead of `dplyr::left_join(adsl, by = ...)`. The purpose is the same as E1's: code that reads like an admiral
program and can be pasted into one. **This purpose is the builder's assumption, carried over from E1; the user
answered "Looks ok" and did not state it.**

The E1 rule governs everything: **sideview writes `derive_vars_merged()` only when its result (values, labels,
row order, column order) is the same as the dplyr code's result.** Where it might differ, the join stays dplyr and
the step line says why. On a later data cut a loud stop from admiral is acceptable; a silent difference is the
worst outcome.

Admiral merges name the variables they bring in (`new_vars`), and sideview joins today bring in every column of
the right table. So E2 also adds a **column picker** to joins, in both styles.

## 2. What the user decided

1. **Option B: a column picker on joins.** A "Columns from <table>" list, everything ticked to start. In the
   dplyr style a join with a chosen list wraps the right table in `dplyr::select(<keys>, <chosen>)`; in the
   pharmaverse style the list becomes `new_vars = admiral::exprs(...)`. Existing joins and saved workspaces
   behave exactly as now, because all columns stay ticked.
2. **Approach 1: extend the join step.** The join step gets one optional field holding the chosen columns
   (absent = all, as now). Whether admiral applies is decided **in the browser** from facts the join check
   already has. No new R/JS twin check and no E1-style guard block: admiral stops loudly on the later-cut
   problems that matter (repeated ADSL keys, a new variable already in the dataset).
3. Scope calls I stated in chat and the user did not object to:
   - the picker is on every join that brings in columns (left, inner, right, full); semi and anti joins bring in
     none and get no picker;
   - only left joins get the admiral form;
   - it is not limited to tables tagged ADSL: any left join that meets the rules qualifies (a merge from `EX`
     or a lookup table is the same call in admiral);
   - different key names are written `by_vars = admiral::exprs(USUBJID = SUBJID)`;
   - the picker lives in the drawer's join options and in the list view's Join section.
4. **Strict with `unmatched` stays dplyr** (after the builder check). With Strict on, a left join whose right
   rows all match writes `unmatched = "error"`, which `derive_vars_merged()` cannot express, so the join stays
   dplyr and says why (rule 8). This is the usual case for ADSL onto ADVS or ADLB; turning Strict off gives the
   admiral form. Rejected: a guard before the admiral call (reverses decision 2) and dropping `unmatched` (a
   silently lost check).

The sketch shown to the user:

```
Join adae + adsl   left_join  ▾
Keys: STUDYID = STUDYID, USUBJID = USUBJID
Columns from adsl (4 of 6)   [All] [None]
  [x] TRT01A   [x] TRTSDT   [ ] AGE  (already in adae)   [x] SEX ...
Code: admiral::derive_vars_merged()   (or: dplyr: AGE is in both tables)
```

## 3. Goals, non-goals, anti-goals

**Goals**
- Join steps carry an optional chosen-column list; the dplyr code honours it with `select()`.
- In pharmaverse style an eligible left join composes to `admiral::derive_vars_merged()`, and its result equals
  the dplyr code's result on every test fixture (tested against the real admiral).
- An ineligible join says why in its step line, in the same words in the drawer and the list view.
- Works on the canvas, in the list view and in module mode; the widget decides from its own join check.

**Non-goals**
- `filter_add`, `order`, `mode`, `exist_flag`, `missing_values` and the other `derive_vars_merged()` arguments.
  A merge that needs a filtered ADSL is a filter step on the ADSL card, which makes the join dplyr (rule 4).
- `derive_vars_joined()` for date-rule joins; any admiral form for inner, right, full, semi or anti joins.
- Renaming columns on the way in (`new_vars = exprs(TRTA = TRT01A)`).
- A pharmaverse form for any other step.
- Changing how a card refresh disables steps (`disableMissing()`), beyond what §5.6 says.
- admiral as a hard dependency: it goes in `Suggests:`.

**Anti-goals (a failure even if it runs)**
- Pharmaverse code whose result on the checked data differs from the dplyr code's.
- Pharmaverse code that silently drops a check the dplyr code makes (for example Strict's `unmatched = "error"`).
- A saved dplyr-style workspace whose code changes when opened because of E2 (it must stay byte-identical). A
  pharmaverse-style workspace may gain `derive_vars_merged()` for an eligible join, as E1 §5.1 planned ("E2 reads
  the same `style`"); its result does not change, and NEWS says so.
- A chosen-column list that silently changes meaning: "all" today must not become "these six" tomorrow.

## 4. Constraints

- Generated R code must `parse()`; a test for every new code form.
- Workspace state stays schema v0.3.0: the new step field is optional; an older sideview ignores it (and then
  brings in every column, which is the documented downgrade; §5.7).
- Module mode is an untrusted client: the picker and the style only change composed code; R evaluates nothing new.
  The only new R work is one `requireNamespace()` answer in the join check reply.
- The join-diagnostics twin rule (CLAUDE.md) still holds: if a field is added to the twins, add it to both and
  to the parity test. E2 should need none (§5.3).
- No emoji or glyph icons; CSS through `--sv-*` tokens, scoped under `.sideview-container`; escape table-derived
  text before `innerHTML` (column names are table-derived).
- Keep CRLF in MEMORY.md, NEWS.md, DESCRIPTION, plans/*.md, CLAUDE.md, README.md, inst/www/sideview.js,
  sideview.css, sv-pipeline.js, gui-test-runner.js, cdisc.Rmd.

## 5. Design

### 5.1 The step field

A join step gains `cols`: an array of right-table column names, in the right table's column order.

- **Absent (or null): all columns**, as today. This is the default, and what every existing step and saved
  workspace has. "All" means all columns the right table has when the code runs, so a later data cut with a new
  ADSL column brings it in, as today.
- **An array: exactly these columns**, besides the keys. `[]` (None) is allowed: the join adds no columns (it can
  still repeat or drop rows, as the join type says).
- When every listed column is ticked (by hand or with All), the step stores **no** list (absent), so the meaning
  goes back to "all, now and later". The picker says so in its title text.
- The keys on the right (`by[].right`) are never in the list: they are always selected and never added as
  columns (dplyr drops the right key; admiral does too). Date-rule columns on the right (`rule.yCol`, `yFrom`,
  `yTo`) are always selected because the join needs them; the picker shows them ticked and locked, "used by the
  date rule". dplyr keeps them in the result, so they are not part of `cols` either.
- Changing the list is one undoable step (`Pipeline.change('cols', ...)`), like the join type.
- A column in `cols` that the right table no longer has (refresh, or a workspace opened on other data): the step
  is disabled by `disableMissing()` with that column named (§5.6), exactly as a missing key is today.

### 5.2 The dplyr code

Only a step with a `cols` array changes. The right table reference, wherever the join writes it (the plain join,
the `join_by()` rule forms, the duckdb nearest-match form's `dplyr::mutate(<right>, .sv_yd = ...)`), becomes

```r
dplyr::select(<right>, <right keys>, <rule columns>, <cols>)
```

in that order, with names through `ident()` (backticks for non-syntactic names). Duplicates are dropped (a rule
column that is also a key appears once). This works on data frames, dbplyr and arrow alike, so lazy cards get
the picker too. A step without `cols` composes **byte-identically** to today (tested on the existing codegen
fixtures).

Column order in the result is the left table's columns, then the right's chosen columns in `cols` order, which
is the right table's order. Both styles give this order.

### 5.3 When the admiral form applies

`Pipeline.mergedApplies(step)` returns `{ok, reason}` like `strictApplies()`, and `Pipeline.mergedFor(step)`
returns `{ok, reason, rule}` like E1's `combineSuppFor()`: not ok with `rule: 'style'` in the dplyr style; not ok
with `reason: null` while there is no join check yet (the step composes as dplyr until it arrives); else the first
failing rule below. `compose()`, the step line and the join check panel all ask `mergedFor()`.

The rules, in order (the first that fails gives the reason shown after `dplyr: `):

1. **Left join.** Inner, right and full joins: `derive_vars_merged() is a left join`. Semi and anti joins get no
   note at all (they bring in no columns).
2. **No date rule.** `a date rule has no derive_vars_merged() form`.
3. **In memory.** Both cards are data frames and the left chain is still in memory at this step (no earlier
   cross-backend move): `derive_vars_merged() needs data frames: <name> is an arrow table` (or `a duckdb
   table`). Probe: admiral stops on an arrow `Table`.
4. **The right table is the checked card.** No enabled step of its own (custom and derive steps do not count,
   as in `strictApplies()`): `<right> has steps of its own`. The join check reads the original card.
5. **A usable join check.** An error check: `the join check failed`. In the widget, when the right card holds
   only part of its rows (`max_rows`): `the join check saw only part of <right>`.
6. **No repeated keys on the right.** `dup_keys_y` of the check must be 0. Not the check's `relationship`, which
   only looks at matched keys: the probe showed admiral stops on a repeated ADSL key even when no `adae` row has
   it. Reason: `<n> key(s) repeat in <right>; derive_vars_merged() would stop`.
7. **Known left columns, no clash.** The left table's columns at this step must be known (§5.6), and no column
   the join brings in (`cols`, or every non-key right column when `cols` is absent) may already be on the left:
   `AGE is in both tables` (up to three names, then `and <n> more`). Unknown: `the columns of <table> before
   this join are not known`. dplyr would suffix such columns `.x` / `.y`; admiral stops.
8. **Strict that admiral can express.** If Strict writes anything for this join (§5.4) and it includes
   `unmatched`: `Strict's unmatched = "error" has no derive_vars_merged() form`. A Strict `relationship` alone
   is fine.

Why the earlier steps on the **left** chain (filters, sorts, mutates, even an earlier join) do not matter beyond
rules 3 and 7: `derive_vars_merged(x, y)` equals `left_join(x, select(y, ...))` for any `x`, given a `y` with
unique keys and no clash (probe: duplicate `x` rows, NA keys, factor-vs-character and integer-vs-double keys,
Date keys, labels and tibble/data.frame class all agree). Grouped data cannot arise from sideview's own steps
(summarise writes `.groups = "drop"`); a grouped or rowwise input data frame makes admiral stop, loudly.

Where the facts come from: rules 1 to 4 from the pipeline; rules 5 and 6 from the join check, which
`setJoinCheck()` stores today as Strict args only. E2 widens what is stored per signature to include `dup_keys_y`
(and, in the widget, whether the check saw all rows). Both twins already return `dup_keys_y`; the builder confirms
R and JS count it the same way (every repeated right key, NA included, matched or not) and adds that to the parity
test if it is not there. Rule 7 from the card columns and §5.6.

### 5.4 The admiral code

For an eligible step, the join line on the left chain becomes:

```r
admiral::derive_vars_merged(dataset_add = <right>, by_vars = admiral::exprs(<by>),
  new_vars = admiral::exprs(<cols>)<, relationship = "...">)
```

- `<by>`: one entry per key pair: `STUDYID` when the names match, `USUBJID = SUBJID` when they differ (left name
  first; probe confirms the right key is not added).
- `new_vars`: written only when `cols` is an array. With `cols` absent it is left out, which in admiral means
  every non-key column of `dataset_add`, the same as the dplyr join with no `select()`, now and on later cuts.
  `cols = []` writes `new_vars = admiral::exprs()` (adds nothing; probe confirms).
- `relationship`: written when Strict is on and would write a `relationship` for this join (the same
  `strictApplies()` and stored-args path compose uses today). It is `"one-to-one"` or `"many-to-one"` (rule 6
  rules out the others). admiral passes it to its join (added in admiral 1.1.0).
- `admiral::exprs` rather than a bare `exprs`, so the code runs without `library(admiral)`, as every other verb
  sideview writes is namespaced. The line breaks and indentation follow the existing long-call style in
  `compose()`; the pipe is the canvas pipe.
- No `check_type` (admiral ignores it without `order` and always errors on repeated keys; NEWS 1.1.0).

### 5.5 Where it shows

- **Step line (drawer and list view):** the join text gains the chosen columns when `cols` is set:
  `left join adsl on STUDYID, USUBJID · TRT01A, TRTSDT, SEX` (at most three names, then `+ <n> more`;
  `· no columns` for `[]`). In the pharmaverse style it then adds `· derive_vars_merged()` or
  `· dplyr: <reason>` (no note while the check is pending). When R says admiral is not installed:
  `· needs admiral 1.1.0 or later to run`, as E1 does for metatools.
- **Drawer join options:** after the join-type select, rule button and Strict, a `Columns` button that opens the
  picker under the step (like the rule row opens). The picker: a heading `Columns from <right> (<k> of <n>)`,
  `All` and `None` buttons, then one checkbox per non-key right column. A column already on the left at this step
  gets ` (already in <table>)` after its name, in both styles (in dplyr style it explains the `.x` / `.y` suffix
  the result will have). Rule columns are ticked and disabled with `used by the date rule`. Semi and anti joins:
  no button.
- **When the right columns are not known** (the right table has a join, summarise, reshape or custom step of its
  own): the button is disabled with the title `<right> has steps that change its columns`, and the step keeps
  whatever `cols` it had.
- **List view Join section:** the same picker below the join type, before Check join, for the form's right table;
  `Add join step` writes `cols` when not all are ticked; when it lands on an existing step, the form's columns
  replace that step's `cols`, as its date rule is replaced today (`onJoinAdd`). An existing step's picker in the list view's Pipeline
  section uses the same markup and events. Keyboard: Tab through the boxes, Space toggles; no new shortcuts.
- **Join check panel (Discrepancy tab):** in pharmaverse style one line under the Strict line:
  `derive_vars_merged(): yes` or `derive_vars_merged(): no, <reason>`.
- **Console / module:** `sideviewProxy()`'s `$code()` gives the composed code as now. No new R verb is required;
  `cols` travels in pipeline state like any step field.

### 5.6 Known columns along a chain

Rule 7 and the picker's "already in" mark need the left table's columns at the step. `columnsBefore()` returns
null after any earlier join today. E2 gives the admiral rule and the picker a variant that also follows joins
whose added columns are known: an earlier enabled semi or anti join adds nothing; any other earlier join adds the
right table's chosen columns (`cols`, or all its non-key columns when its own columns are known) and its rule
columns. If that earlier join itself clashed (dplyr's `.x` / `.y`), the columns count as unknown from there.
`disableMissing()` keeps the current `columnsBefore()` and `unknownAfter()` behaviour, except that a join's
`cols` entries are checked against the right table's columns the same way its right keys are (§5.1).

### 5.7 State and compatibility

- `cols` is an optional step field: `toJSON()` / `load()` carry it with no schema bump. `normalize()` leaves it
  as given; a non-array value is dropped (absent = all).
- An older sideview opening a workspace with `cols` ignores the field and brings in every column. This is a
  result change on downgrade only; NEWS says so.
- `style` is E1's field, unchanged. A workspace saved in the pharmaverse style by 0.11.0 opens with its eligible
  left joins written as `derive_vars_merged()`: the same result, different code. No migration marker (builder's
  call, from E1 §5.1).
- The join check cache rule (CLAUDE.md) still applies; the extra stored facts are cleared with the Strict args.

### 5.8 R side

- `DESCRIPTION`: `Suggests: admiral (>= 1.1.0)`.
- The `join_diagnostics_request` reply (gadget and module) gains an R-only field `admiral_installed`
  (`requireNamespace("admiral", quietly = TRUE) && utils::packageVersion("admiral") >= "1.1.0"`), like
  `cdisc_notes`. The widget has no R and shows no install note.
- No other R change: the codegen is the pipeline's.

## 6. Edge cases

- Two joins into one left table (ADSL, then EX): each is decided on its own; the second sees the first's added
  columns through §5.6.
- The same ADSL joined twice: the second clashes (rule 7) unless its `cols` avoid the first's.
- A right table with non-syntactic names: `ident()` backticks them in `select()` and `exprs()` (probe: works).
- NA and NaN keys: both sides match NA to NA (probe), and `dup_keys_y` counts two NA-key ADSL rows as a repeat,
  as admiral does.
- A widget page cut by `max_rows`: rule 5.
- A workspace in pharmaverse style opened with `cdisc = FALSE`: no effect, tags play no part in E2.
- Toggling Strict, the join type, the rule or the picker recomposes immediately; the reason updates in the step
  line.

## 7. Testing

Synthetic fixtures only (extend `helper-cdisc.R` with a small ADSL/ADAE pair carrying labels, a renamed key,
NA keys, a repeated unmatched ADSL key, a clash, a non-syntactic name).

- **Equivalence (`test-merged.R` or in `test-pipeline.R`, `skip_if_not_installed("admiral", "1.1.0")`):** for each
  fixture the JS rules call eligible, compose both styles (through `run_pipeline_js()`), run both, and require
  `identical()` results apart from row names (values, classes, labels, row order, column order). For each fixture
  the rules call ineligible because admiral would stop (repeated key, clash), show the real call errors. Include
  `cols` absent, a subset, `[]`, a renamed key, Strict with `relationship` only, and the pipe `|>`.
- **Later cut:** compose on an eligible fixture, then run the code on ADSL with a repeated key and with a new
  column that clashes: admiral stops with its message (loud), and the dplyr code's behaviour is recorded.
- **dplyr select:** the code with `cols` `parse()`s and equals a hand-written `select()` + join, on a data frame,
  duckdb and arrow card, with and without a date rule (the rule columns stay).
- **No change without `cols`:** every existing codegen expectation still holds byte for byte.
- **Rules:** one mock-DOM or node test per rule (1 to 8) for the reason text; the widget's partial-rows case.
- **Twins:** if `dup_keys_y` parity is not already tested, add it (NA keys, unmatched repeats).
- **State:** `cols` round-trips; absent stays absent; ticking all clears it; one undo step per change.
- **`disableMissing()`:** a refresh that loses a chosen column disables the step and names the column.
- **`testServer`:** the reply carries `admiral_installed`.
- **Mock DOM:** the Columns button, picker, All/None, locked rule columns, "already in" marks, list view form.
- **Real browser (chromote):** open the picker in the drawer and the list view at desktop width and at 560 px;
  untick a column and see the code change in both styles; the picker does not push the step's controls off.
- **RStudio:** dialog, Viewer pane and external browser by hand, recorded in MEMORY.md only after the user reports
  them.

## 8. Left to the builder

- The field and method names (`cols`, `mergedApplies`, `mergedFor`) are proposals; keep them unless they clash.
- How `setJoinCheck()` stores the extra facts (a wider value per signature, or a second map like
  `suppCombine`), keeping `compose()`'s Strict lookup working.
- How the widget tells the pipeline a card holds only part of its rows.
- The exact line breaking of the admiral call inside `compose()`.
- Whether the picker shares markup with the rule row.
- The version bump (0.12.0) in this PR.

## 9. Calls I made (for the user to check)

- Floor `admiral (>= 1.1.0)`: the first version with `relationship` (admiral NEWS). Tests run on the installed
  1.4.0 only.
- Without a chosen list the admiral code has no `new_vars`, so "all" keeps meaning all on later cuts, like dplyr.
- Ticking every column clears the list, rather than storing all names.
- Rule 6 uses `dup_keys_y`, not `relationship` (probe: admiral stops on any repeated ADSL key).
- The "already in" mark shows in both styles.
- Ineligible inner, right and full joins say why in pharmaverse style; semi and anti joins say nothing.
- `admiral::exprs` is namespaced.

## 10. Files

- **Modified:** `inst/www/sv-pipeline.js` (`cols` in `verbs()`, `describe()`, `disableMissing()`, the known-columns
  pass, `mergedApplies` / `mergedFor`, the admiral form in `compose()`, wider join-check store),
  `inst/www/sideview.js` (Columns button, picker, step line, join check panel line, widget partial-rows fact),
  `inst/www/sv-listview.js` (picker in the Join form), `inst/www/sideview.css`, `R/app_server.R`
  (`admiral_installed`), `DESCRIPTION` (Suggests), tests (`helper-cdisc.R`, a new or extended codegen test,
  `test-state.R`, `test-diagnostics.R` if parity needs it, GUI and browser tests), `vignettes/articles/cdisc.Rmd`
  (a paragraph and code sample), `README.md` (one bullet), `CLAUDE.md` (`cols` on the join step, the admiral rule
  and where its facts come from), `NEWS.md`, `MEMORY.md`, `man/`, `docs/`.

## 11. Risks

- **admiral changes `derive_vars_merged()`.** The equivalence tests run against the installed version and fail
  on a change; the floor names 1.1.0.
- **The known-columns pass is wrong.** A wrong "no clash" makes admiral stop (loud, not silent); a wrong "clash"
  only keeps dplyr. The tests cover chains with one and two earlier joins.
- **`dup_keys_y` counted differently in R and JS.** Then the widget and gadget disagree; the parity test is the
  guard.
- **Picker clutter in narrow drawers.** The picker opens on demand under the step, not inline; the 560 px browser
  test checks it.
