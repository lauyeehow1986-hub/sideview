# sideview E4: `pointblank` export: design

- **Date:** 2026-12-06
- **Sub-project:** E, part 4 of 5 (E1 `combine_supp()` in 0.11.0, E2 `derive_vars_merged()` in 0.12.0, E3 `dm`
  import and export in 0.13.0 (PR #43); then the `metacore` spec check). Own spec, plan and PR.
- **Branch:** `e/pointblank`, cut from `e/dm` because it reuses E3's data model logic; rebased onto `main` once
  PR #43 is merged.
- **Status:** approach chosen in chat; builder check done (2026-12-06), its one open question answered by the
  user (decision 6); approved by the user (2026-12-06).
- **Reads with:** `plans/2026-11-30-e3-dm-design.md` (the data model: which side is the parent, declared and
  join-derived keys, the orphan count). This spec describes only what E4 adds.

## 1. Intent

A **Validation rules** view writes one `pointblank` script. The script checks a new data cut against the rules the
canvas has a reason for, prints pointblank's report, and stops at the end if any rule failed.

**Why (the user confirmed the builder's reading):** a programmer or QC reviewer works out on the canvas what must
hold between their tables: which keys are unique, which child rows need a parent, which values are allowed. When
the next data cut arrives, they want to re-check all of that without opening sideview, and stop the pipeline if
anything broke. The readers of the script are programmers and QC, so it must be plain pointblank code they can
read, edit and keep in their own repository.

## 2. What was decided in chat

1. **Only rules the canvas has a reason for (option A).** That means two things:
   - the data model's keys (E3: declared `dm` keys plus keys drawn as joins);
   - rules the user adds in the column inspector.

   Rejected: a rule for every column from its profile (pointblank's `draft_validation()` already does that, and
   the noise hides the rules that matter).
2. **Inspector rules are saved with the workspace.** They go in workspace state as an optional field, without a
   schema bump; `view.labels_row` is the precedent.
3. **On failure: Report.** The script runs every rule and prints pointblank's report. Then, and only then, it
   stops with an error if any rule failed. It never stops at the first failure.
4. **A rule that fails on today's cut is still written, with a mark.** The mark is a comment above it, such as
   `# fails on this cut: 1 row of ae has no row in dm`. A known failure must not drop the rule: the next cut may
   fix the data, or the rule may be the point.
5. **Approach 1: composed in the browser** (the user's pick). A pure-JS `pointblankCode()` in `sv-pipeline.js`
   writes the script, as `dmCode()` does for the data model. It works the same in the gadget, the module and
   the widget, and reuses E3's key logic and join checks. There is **no R function that returns the script**,
   so it cannot be had without opening sideview. Rejected:
   - an R composer `sv_pointblank_code()`: the widget would lack it unless it had a twin;
   - JS plus an R twin held equal by tests: the most complete, but the most work, and only worth it for use
     outside sideview. It can be added later.
6. **Strict joins add no rules** (the user's choice after the builder check). A Strict join's `relationship =`
   and `unmatched = "error"` are already in the pipeline code, so running the pipeline on the next cut stops when
   Strict breaks. Translating Strict into rules would test something else:
   - Strict looks only at matched rows, while `rows_distinct()` looks at the whole table;
   - Strict treats a missing key as matching a missing key, while the foreign-key rule skips such rows;
   - a Strict join with a date rule has no key-only equivalent.

   Rejected:
   - mirroring Strict exactly: filtered preconditions, and a new count and twin for the marks;
   - whole-table rules with a "stricter than Strict" note: such a rule can fail where the canvas said all was
     well.

Everything below that is not in this list is the builder's call, marked **(call)** where it matters.

## 3. Goals, non-goals, anti-goals

**Goals**
- A Validation rules view in the drawer and in the list view, with Copy, plus Insert in the gadget. In a module
  the script reaches R through the snapshot and `sideviewProxy()$pointblank_code()`.
- The script, run in R against the same objects, gives one pointblank agent per table with rules. It interrogates
  every agent, prints the report, and stops at the end if anything failed.
- Key rules for every key the Data model view would write (5.2 says which ones are left out, and why).
- Inspector rules: range, allowed values, no missing values, unique. Each shows how many rows fail on the
  current data.
- Works on the canvas, in the list view, in module mode and in the widget (the roadmap rule for D and E).

**Non-goals**
- Rules on derived cards (D1 unmatched rows, D2 stack, D3 compare, derive steps). Rules are on the original
  tables, which are what the next cut replaces.
- Type rules (`col_is_numeric()` and friends), regex rules, cross-column rules (`AESTDTC <= AEENDTC`), conditional
  rules, and `col_schema_match()`.
- pointblank action levels beyond the final stop (`warn_at`, `notify_at`), emailing, YAML export
  (`yaml_write()`), and informants (`create_informant()`).
- Running the script from sideview. sideview writes it; the user runs it.
- An R function that returns the script (decision 5).

**Anti-goals (a failure even if it runs)**
- **A silently lost rule.** A rule the user added must never vanish. A rule whose table or column is no longer on
  the canvas is kept in state and left out of the script with a note saying so.
- **A rule that means something other than the canvas said.** A foreign key rule must test what
  `dm::dm_examine_constraints()` tests: a child row with any key part missing is skipped. A range must not fail
  on a missing value; that is the "no missing values" rule's job.
- **A "fails on this cut" mark that is wrong.** No mark is better than a wrong one. A count taken from a preview,
  a failed check or an unchecked join gives no mark (5.4).
- **A script that collects a big table into memory.** Lazy tables stay lazy; Arrow tables go through duckdb (5.5).
- **Stopping at the first failure** (decision 3).

## 4. Inspector rules

### 4.1 Kinds

| Kind | Columns it is offered on | pointblank call | Prefilled with |
|---|---|---|---|
| Range | numeric, date | `col_vals_between(columns, left, right, na_pass = TRUE)` | the observed min and max |
| Allowed values | any, when the column has at most 50 distinct values | `col_vals_in_set(columns, set)` | every value seen |
| No missing values | any | `col_vals_not_null(columns)` | none |
| Unique | any | `rows_distinct(columns)` | none |

- **Range** uses `na_pass = TRUE` **(call)**: a missing value is the "no missing values" rule's business. Without
  it, one column's missing values would fail two rules. Both ends are inclusive. Either end may be left empty,
  which gives `col_vals_gte()` or `col_vals_lte()`. A date range writes `as.Date("YYYY-MM-DD")`. Datetime columns
  get no range **(call)**: time zones make a written bound easy to get wrong, and no one has asked for it.
- **Allowed values:** the editor lists the seen values, and the user removes the ones that should not be allowed
  (the 999 in an AGE column, a misspelt "Mlae"). Values can also be typed in. `col_vals_in_set()` fails a
  missing value; pointblank has no `na_pass` for it. The UI says so beside the rule ("missing values fail this
  rule too").
- **Unique** is offered on every column, including one the profile already shows as all distinct **(call)**:
  that is exactly the column whose next cut it would catch.
- At most one rule of each kind per column **(call)**. Editing a rule replaces it.

### 4.2 Where they are made

- **The Inspect tab** gets a "Rules" block under the profile, for a column of an original table card. A derived
  card's column shows one line instead: "Rules are for the original tables." A sketch:

  ```
  AGE (numeric)          ...profile as today...
  Rules
    between 0 and 150                fails now: 1 row     [Edit] [Remove]
    [+ Range] [+ Allowed values] [+ No missing values] [+ Unique]
  ```

  Only the kinds that are offered for the column and not yet added are shown as buttons. Adding a Range or
  Allowed values rule opens a small form, prefilled as in 4.1, with Add and Cancel; the other two are added at
  once.
- **The list view** shows the same Rules block under its column profile, built from the same data, with the same
  words and buttons (the list view is the accessible twin of the canvas).
- Every control has a visible label; the count ("fails now: 1 row") is spoken through the existing announcer when
  it arrives. Text from the table (values, column names) is written with `textContent` or escaped.

### 4.3 How a rule is stored

- `{table, column, kind, left?, right?, set?}`, where `kind` is `range`, `in_set`, `not_null` or `distinct`.
  `left` and `right` are numbers or `YYYY-MM-DD` strings, or null for an open end; `set` is an array of strings
  and numbers as the column holds them.
- The engine keeps them in `this.rules`, in the order they were added.
- **State:** `getState()` writes `rules` (an array; left out when empty) and `applyState()` reads it. The
  schema stays `0.3.0`. `R/state.R` must carry the field through `sv_state_json()` / `sv_state_from_json()`
  unchanged (the round trip test pins that), and an older sideview ignores it.
- Rules match their table by **card name**, like everything else in state. A rule whose table or column is not on
  the canvas is kept (decision anti-goal 1). It is shown nowhere in the inspector and left out of the script with
  the note "ae.AGE: the column is not on the canvas, so its rule is left out".
- **Undo (call):** rule edits are not pipeline steps and are not in undo. Remove is one click, and Add is one or
  two. Putting rules in the pipeline would make them part of the pipeline's code and of its undo stack, which
  they are not.
- **Module:** rules come from the browser, so R treats them as untrusted, as it treats the pipeline: R never
  evaluates a rule's values as code. The rule check (4.4) only names cards in the R store.

### 4.4 "Fails now": the rule check

The count must come from the whole table. So it follows the column inspector's pattern:

- **Gadget and module:** a new input `rule_check_request` `{id, table, columns, rule}` and a new message
  `sideview_rule_check` `{id, n, n_fail, seen?}` or `{id, error}`. In a module the message carries `ns`, and the
  handler only reads cards in the R store.
- **Widget:** the browser computes the same reply from the card's data.
- `seen` is the sorted list of distinct values (non-missing), sent only for an `in_set` prefill and only when there
  are at most 50; otherwise it is absent and the Allowed values button is not shown.
- `n_fail` counts what pointblank would count as failing:
  - `range` counts non-missing values outside the bounds;
  - `in_set` counts missing values plus values not in the set;
  - `not_null` counts missing values;
  - `distinct` counts rows whose key occurs more than once (pointblank's `rows_distinct()` fails every copy,
    not only the extra ones; the builder checks this against pointblank and writes it in the test).
- **Twin rule:** this is three twins:
  - `sv_rule_check()` in a new `R/rules.R`;
  - `sv_lazy_rule_check()` in `R/lazy.R`;
  - `SideviewPipeline.ruleCheck()` in `sv-pipeline.js`.

  The tests hold them to each other, and to pointblank's own `n_failed` on the same data (R, `interrogate()`),
  over data frame, duckdb and arrow fixtures. The lazy twin never collects the table: only counts and at most 51
  distinct values come back, the same rules as `sv_lazy_column_profile()`.
- A card the widget shows as a 50-row preview gives no count; the rule shows "not checked: preview only".
- Replies are cached by `id` (a signature of the table, columns and rule) and dropped when the rule changes.

## 5. The script

### 5.1 Where it is composed

- `SideviewPipeline.pointblankCode(cards, checks, rules, opts)` in `sv-pipeline.js`: pure JS, no DOM, next to
  `dmCode()`. It returns `{code, notes}`.
  - `cards` are the same objects `dmCards()` gives.
  - `checks` is two things:
    - the join checks by `joinSig()`, as for `dmCode()`;
    - the rule checks by their `id` (4.4).
  - `opts` is `{steps, pipe}`.
- **Shared model (call):** the key logic is not copied. `dmCode()` is split into `dmModel(cards, checks, opts)`
  and the part that writes `dm` code:
  - `dmModel()` returns the tables with their primary, unique and foreign keys, the notes, and, per foreign key,
    the orphan count when known;
  - `dmCode()` writes from it, and the existing `dmCode()` tests must pass unchanged;
  - `pointblankCode()` writes from the same model.

  One difference: `dmModel()` must still return each table's own keys when the tables are on mixed sources. Only
  `dmCode()` refuses mixed sources, because a `dm` needs one source; a pointblank agent does not (5.2).

### 5.2 Which rules

For each original table card, in canvas order, the agent's rules come in this order:

1. **Primary key** (from the model): `rows_distinct(columns = <pk>)` and `rows_complete(columns = <pk>)`.
2. **Unique keys:** `rows_distinct(columns = <uk>)`.
3. **Foreign keys where this table is the child:** one `row_count_match(count = 0, preconditions = ...)` per
   key. The precondition drops child rows with any key part missing, then anti-joins to the parent:

   ```r
   preconditions = function(x) dplyr::anti_join(
     dplyr::filter(x, !is.na(STUDYID), !is.na(USUBJID)),
     dm::pull_tbl(my_dm, dm),
     by = c("STUDYID", "USUBJID")
   )
   ```

   - A key whose columns have different names writes `by = c("child_col" = "parent_col")`.
   - The precondition is always a `function(x)`, never a `~ . %>%` formula. It was checked with pointblank 0.12.3
     that `~ . |> f()` fails at interrogation ("no applicable method for 'filter' applied to an object of class
     \"call\""), while the function form works with either pipe.
   - A foreign key whose parent is on another source (in memory vs a database, two connections) is left out
     with a note: "ae: the key to lb is left out because the two tables are on different sources". The
     anti-join cannot cross sources.
   - A declared foreign key whose parent is not on the canvas is left out, as in `dmCode()`.
4. **Inspector rules**, in the order they were added. An inspector rule identical to a key rule already written
   (same table, same kind, same column set: a Unique rule on a one-column primary key) is not written twice.

Strict joins add nothing (decision 6).

A table with no rules gets no agent. With no rules at all, the code is `""` (the "no code" rule, `isNoCode()`).

### 5.3 Shape of the code

```r
# Validation rules from sideview. Run on each new data cut: it checks every rule, prints the report,
# and stops if any rule failed.
agents <- list(
  ae = pointblank::create_agent(tbl = ~ dm::pull_tbl(my_dm, ae), tbl_name = "ae", label = "ae") %>%
    pointblank::rows_distinct(columns = c(STUDYID, USUBJID, AESEQ), label = "Primary key is unique") %>%
    pointblank::rows_complete(columns = c(STUDYID, USUBJID, AESEQ), label = "Primary key has no missing values") %>%
    # fails on this cut: 1 row of ae has no row in dm
    pointblank::row_count_match(count = 0, preconditions = function(x) dplyr::anti_join(
      dplyr::filter(x, !is.na(STUDYID), !is.na(USUBJID)), dm::pull_tbl(my_dm, dm),
      by = c("STUDYID", "USUBJID")), label = "Every key has a row in dm") %>%
    pointblank::interrogate(),
  adsl = pointblank::create_agent(tbl = ~ adsl, tbl_name = "adsl", label = "adsl") %>%
    # fails on this cut: 1 row
    pointblank::col_vals_between(columns = AGE, left = 0, right = 150, na_pass = TRUE,
      label = "AGE between 0 and 150") %>%
    pointblank::interrogate()
)
for (agent in agents) print(agent)
failed <- names(agents)[!vapply(agents, pointblank::all_passed, logical(1))]
if (length(failed)) stop("Validation failed in: ", paste(failed, collapse = ", "), call. = FALSE)
```

- Every call is namespaced (`pointblank::`, `dplyr::`) and there is no `library()` call **(call)**, as in the
  `dm` code.
- `tbl = ~ <code_ref>`: a formula, so the table is read when `interrogate()` runs. Re-running the script after
  the objects are reloaded checks the new cut. `code_ref` is the card's reference, as in pipeline code.
- Each rule has a `label` in plain words, written by sideview; the report shows it.
- The pipe is the canvas's pipe setting (`%>%` or `|>`).
- Column names follow the `ident()` rule (non-syntactic in backticks). Values and table names in strings are
  escaped as R strings.
- The notes (5.2, 4.3) go above the code as `#` comment lines, as in `dmCode()`.
- `print(agent)` shows pointblank's report in RStudio. **Builder to check:** that it does not error under
  `Rscript` (no viewer). If it does, use `pointblank::get_agent_report(agent, display_table = FALSE)` there;
  the shape stays the same.
- `all_passed()` exists in pointblank 0.12.3 (checked 2026-12-06).

### 5.4 The "fails on this cut" mark

The mark is a comment above a rule: `# fails on this cut: <n> row(s)`. For a foreign key it reads
`# fails on this cut: <n> row(s) of <child> has no row in <parent>`. Where the count comes from:

- **Inspector rules:** the rule check (4.4).
- **Primary and unique keys:** a rule check of kind `distinct` on the key columns, and for `rows_complete` a
  check of kind `not_null` on the same columns. Over several columns, `not_null` counts **rows with any of them
  missing**, so a row with two missing parts counts once (builder check). This is the same request as 4.4 with
  several columns.
- **Foreign keys:** the join check, on the key's pairs. For a declared key that is not drawn as a join, the view
  asks for that join check (`join_diagnostics_request` with the key's pairs, gadget/module; browser, widget) when
  it opens, the way the Data model view asks for unchecked joins. The count is E3's orphan count (`dmOrphans()`
  as a number, not a boolean). E3's limit applies: with several key columns and missing parts on both sides,
  the count can be short, but it is never too high. **(call, after the builder check)** In that case the mark
  reads `# fails on this cut: at least <n> row(s) of <child> has no row in <parent>`, so the printed number is
  never wrong. When the short count is 0 there is no mark, so a failing key can lack one. `dmModel()` returns
  per foreign key `{orphans, exact}`.
- **No mark** when the count is unknown: the check is pending, failed, or came from a preview. Then the note is
  "lb is a preview here, so its rules were not checked on this cut".
- A rule with a count of 0 gets no mark.

### 5.5 Lazy and Arrow tables

- **duckdb and other DBI tables:** `tbl = ~ <code_ref>` as is. pointblank runs the rules in the database
  (checked with duckdb 2026-12-06: every rule kind above works on a `tbl_dbi`).
- **Arrow tables:** pointblank 0.12.3 returns ERROR for every rule on an Arrow Table (checked 2026-12-06). The
  agent is written `tbl = ~ arrow::to_duckdb(<code_ref>)`, which keeps the table lazy; checked that range,
  distinct and in-set rules evaluate correctly that way. A line in the notes says the script needs duckdb.
- A foreign key between an Arrow card and another table is left out as "different sources" **(call)**, as in
  5.2. `to_duckdb()` puts each table on its own connection.

### 5.6 The view

- **Drawer:** a "Validation rules (pointblank)" item next to "Data model (dm package)", built the same way
  (`fillDataModel()`'s pattern: built once, updated in place, Copy, Insert in the gadget). Until every check is in,
  it says "Checking rules...". Without code, it lists the notes.
- **List view:** a "Validation rules" section after "Data model", with the same text, Copy and notes.
- **Module:**
  - the `sideview_snapshot` gains `pointblank_code` (text);
  - `sideviewProxy()` gains `$pointblank_code()`, `""` before the first change;
  - as with `$code()` and `$dm_code()`: show, save or review it, never `eval()` it unattended;
  - checks not yet in appear as no mark (5.4).
- Gadget Done still returns the pipeline code. **(call)**

## 6. Constraints

- `pointblank` in `Suggests` (CRAN 0.12.3, installed). The script also uses `dplyr` (already imported) and, for
  `dm` or Arrow cards, `dm` / `arrow` + `duckdb`, all already in Suggests. Every test that runs pointblank
  uses `skip_if_not_installed("pointblank")`.
- Synthetic fixtures only (`sv_cdisc_fixtures()`, plus a small `adsl` with a 999 AGE and a misspelt SEX).
- CLAUDE.md applies:
  - update the input/message list with `rule_check_request`, `sideview_rule_check`, snapshot
    `pointblank_code` and state `rules`;
  - every new message carries `ns` in module mode and goes through `onMessage()`;
  - escape table-derived text;
  - inline SVG icons only;
  - `--sv-*` tokens;
  - CSS scoped under `.sideview-container`;
  - the twin rule for the rule check;
  - lazy expressions use `isnan()` / `isinf()`, never `is.nan()`.
- Generated code must `parse()`, with a test for the new generator.
- Line endings: CRLF files stay CRLF; new files are LF.

## 7. Testing

- **JS (node / gui-test-runner):** `pointblankCode()` on:
  - an imported `dm` with no edits: PK, UK and FK rules;
  - a hand-drawn join (parent rules as in E3);
  - a Strict join adds no rule;
  - an inspector Unique rule on a one-column primary key is written once;
  - each inspector rule kind, including open-ended ranges and date bounds;
  - a rule whose column is gone (kept, noted);
  - a derived card (no rules), mixed sources (FK left out, own keys kept), and an Arrow card (`to_duckdb`);
  - both pipes, non-syntactic names, and values that need escaping (a quote, a backslash);
  - the empty canvas (`""`);
  - marks: present for a count, absent for 0, unknown, preview or failed.

  The `dmCode()` tests pass unchanged after the split into `dmModel()`.
- **Twins (R testthat):** `sv_rule_check()`, `sv_lazy_rule_check()` (duckdb, arrow) and `ruleCheck()` (JS via the
  existing harness) agree for each kind. `n_fail` equals pointblank's own failing count from `interrogate()` on
  the same data.
- **Run the script (R, real pointblank):**
  - compose for a fixture canvas (`dm` plus `adsl` with rules);
  - `parse()` it, then `eval()` it in an environment holding the objects;
  - check it stops with "Validation failed in: ae, adsl" and that every agent was interrogated (the report
    printed before the stop);
  - fix the data, and check it runs without error.

  The same with a duckdb-backed `dm`.
- **State:** `rules` round-trips through `sv_state_json()` / `sv_state_from_json()` and the JS
  `getState()` / `applyState()`. A state without `rules` loads. A rule for a missing card is kept on the next save.
- **Module (`testServer`):** `rule_check_request` only reads store cards; snapshot `pointblank_code`;
  `$pointblank_code()`.
- **Real browser (chromote, real mouse input):**
  - add a range rule in the inspector and see the "fails now" count;
  - remove it, and add allowed values with one value removed;
  - open the Validation rules view, check its text, and Copy;
  - check the list view's Rules block and its section;
  - save the workspace, reload it, and see the rules back.
- **RStudio by hand (the user):** dialog, Viewer pane and external browser. Add rules, open Validation rules,
  Insert, run the inserted script (it stops on the fixture's bad rows), and fix the data and re-run.

## 8. Left to the builder

- Exact rule labels and note wording beyond the examples.
- Where the Rules block sits in the list view's column section.
- How `print(agent)` behaves under `Rscript` (5.3).
- The check that `rows_distinct()` fails every copy of a repeated key (4.4) and the count that follows from it.
