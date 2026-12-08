# sideview E5: `metacore` spec check: design

- **Date:** 2026-12-07
- **Sub-project:** E, part 5 of 5 (E1 `combine_supp()` 0.11.0, E2 `derive_vars_merged()` 0.12.0, E3 `dm` 0.13.0,
  E4 `pointblank` 0.14.0, all merged). Own spec, plan and PR. Version **0.15.0**.
- **Branch:** `e/spec-check`, cut from `main` (a3d3f86).
- **Status:** approach chosen in chat (2026-12-07); builder check done (2026-12-07, findings folded in, section 8); the
  user answered its two open questions (decisions 8 and 9); awaiting the user's approval.
- **Reads with:** `plans/2026-11-01-cdisc-awareness-design.md` (CDISC tags, used for matching) and
  `plans/2026-12-06-e4-pointblank-design.md` (the script pattern this follows).

## 1. Intent

A **spec check** compares the tables on the canvas with a dataset specification and shows where they disagree. A
**Spec check (metacore)** view writes a plain `metacore` + `metatools` script that repeats the check on the next
data cut.

**Why (from chat; the user confirmed this reading):** a programmer has finished a dataset (ADSL, an SDTM domain,
a REDCap export) and wants to know where it disagrees with the spec before QC or export: variables missing or
extra, values outside a codelist, keys that do not identify a row. The script lets them re-check later without
sideview, and it reads the spec at run time, so the spec stays the single source of truth.

**The user's specs come in three shapes:** the P21/pilot Excel layout that `metacore::spec_to_metacore()` reads,
REDCap data dictionaries, and possibly company templates. **Company templates are not shared** with this
project; sideview must let the user map their columns in their own R code.

## 2. What was decided in chat

1. **Option B: a review on the canvas plus a `metatools` script.** Rejected: A (canvas only, nothing to rerun);
   C (turn the spec into E4 pointblank rules: one script, but the spec is copied in and goes stale).
2. **Spec readers and a column mapping in R (approach 1).** Known layouts get readers (P21/pilot Excel,
   define.xml, REDCap); a company template is read through a mapping the user writes in R. **A mapping dialog in
   the gadget is a later step (approach 3)** built on the same mapping object; not in E5.
3. **The checks are exactly the three `metatools` checks**, so the canvas and the script never disagree:
   `check_variables()` (missing / extra variables), `check_ct_data()` (values outside a codelist),
   `check_unique_keys()` (keys do not identify rows).
4. **The script reports every check and stops once at the end** (as E4): it catches `metatools`' warnings and
   errors per check, prints them, and stops with a summary if any check failed.
5. **The spec comes from R only:** an argument (`spec =`), or **Load spec...** in the gadget (RStudio's file
   dialog, R side). In a module the spec comes only from `sideviewServer(spec =)`. The browser never names a
   file.
6. **The spec is not saved in the workspace**; it is given again on each launch, like the CDISC tags.
7. **Not in E5:** fixing data (`add_labels()`, `order_cols()`, `drop_unspec_vars()`); type, label and length
   checks (no `metatools` check exists for them).
8. **REDCap values: raw codes by default, labels as an option** (the user, after the builder check).
   `sv_spec(path, values = c("raw", "label"))`: `"raw"` checks against the codes (`1`, `2`; checkboxes `0`,
   `1`); `"label"` checks against the choice labels (`Male`, `Female`; checkboxes `Unchecked`, `Checked`;
   yesno `No`, `Yes`; `<form>_complete` `Incomplete`, `Unverified`, `Complete`). Only for REDCap.
9. **Where the script may go** (the user, after the builder check). It carries the spec path, and for a mapped
   template its sheet and column names, so it is not sent to viewers by default:
   - **gadget:** the Spec check (metacore) view as designed (Copy, Insert);
   - **module:** the script stays in R only, `sideviewProxy()$spec_code()`; no drawer view, no Copy;
   - **widget:** left out unless `sideview_widget(..., spec_code = TRUE)`; then the view shows it with Copy.

   The issues (badge, drawer list, inspector block) show in every mode.

Everything below that is not in this list is my call, marked **(call)** where it matters; the user may overrule.

## 3. Goals, non-goals, anti-goals

**Goals**
- `sideview(..., spec =)`, `sideview_widget(..., spec =)`, `save_sideview()` (through the widget) and
  `sideviewServer(spec =)` take a spec: a file path, a `metacore` object, or an `sv_spec()` object.
- Every card gets a spec state: matched (with its issue count), no match, or no spec.
- The issues are listed per card and per column; the counts agree with `metatools` on the same data.
- The script, run in a fresh R session against the same objects, reports the same issues.
- Works in the gadget, the list view, module mode and the widget (the roadmap rule for D and E).

**Non-goals**
- The mapping dialog (later, approach 3); a "spec designer"; writing or editing specs.
- Value-level metadata beyond what `check_ct_data()` itself does (see 5.3); `where` clauses are not evaluated by
  sideview.
- Checks on derived cards (D1-D3 outputs, pipeline results). The spec check runs on each card's original data,
  like the join check.
- Running the script from sideview.

**Anti-goals (a failure even if it works)**
- The canvas says "ok" where the script fails, or the reverse.
- A file path, spec content or company column names reach the browser from the browser side, or the LLM. (The
  issue list does reach the browser: it is about the user's tables, like the codebook.)
- A lazy (arrow / duckdb) table is collected to check it.
- A spec that cannot be read stops sideview from opening. It must show as a notice; the canvas still opens.

## 4. Approaches considered (for how)

| | What | Trade-off | Chosen |
|---|---|---|---|
| 1 | Readers for P21 / define.xml / REDCap, plus `sv_spec_map()` written in R for templates | Quick, testable, the script repeats it exactly; mapping is code, not clicks | **Yes** |
| 2 | A mapping dialog in the gadget | Friendlier for one-offs; much more UI across three viewers; mapping must be saved | No |
| 3 | 1 now, 2 later on top of `sv_spec_map()` | | **2 is a later step** |

## 5. Design

### 5.1 The spec object (R/spec.R, new)

`sv_spec(x, layout = c("auto", "p21", "define", "redcap", "map"), map = NULL, match = NULL, ...)` returns a
`sideview_spec`: `list(metacore = <Metacore R6>, source = <how to read it again>, match = <named chr or NULL>,
label = <short text for the UI>)`.

- `x` is a path (`.xlsx`, `.xls`, `.csv`, `.xml`) or a `metacore` object. A `sideview_spec` passes through.
- `layout = "auto"` **(call)**: `.xml` is define; a sheet or `.csv` whose header has REDCap's field-name and
  form-name columns is REDCap; otherwise P21. A `map` given means `"map"`.
- `match` overrides matching: `c(my_card = "ADSL")` (5.2).
- `source` records what the script needs: the layout, the path as given (not normalised; the script uses the
  same path the user wrote, relative paths stay relative), the map, or for a `metacore` object the R expression
  the user passed (5.5).
- Reading errors become a classed condition with a plain message ("Can't read this spec as the P21 layout:
  ..."). `sideview()` turns it into one toast and opens without a spec; `sv_spec()` called directly stops.

`sideview(spec = "x.xlsx")` is shorthand for `sideview(spec = sv_spec("x.xlsx"))`.

**Readers** (each returns a `metacore` object):
- **P21 / pilot Excel:** `metacore::spec_to_metacore(path, verbose = "warn")` **(call: `"silent"` mutes warnings
  too; `"warn"` keeps its warnings, which go to the notice, and drops its messages)**. The same for every
  `metacore` call sideview makes (`metacore()`, `select_dataset()`).
- **define.xml:** `metacore::define_to_metacore(path, verbose = "warn")`.
- **REDCap data dictionary** (`values =` per decision 8; CSV export or the API's column names; both header spellings are accepted):
  - dataset: **one dataset for the whole dictionary by default**, because a REDCap export is usually one flat
    table; `forms = "separate"` makes one dataset per form name **(call)**. The single dataset's name is
    `"REDCAP"` unless `dataset =` is given.
  - variable = the field name; label = the field label.
  - checkbox fields become one column per choice, `<field>___<code>`, each with the codelist `0, 1`
    (REDCap's export shape).
  - radio / dropdown / yesno / truefalse fields get a codelist from the choices (`1, Male | 2, Female` gives
    codes `1, 2` with decodes); `yesno` and `truefalse` get `0, 1`.
  - descriptive fields have no column and are skipped.
  - REDCap's own export columns are **left out of the spec and left out of the check** **(call, after the builder
    check)**: `check_variables()` treats every spec variable as required, and a dictionary cannot say whether a
    project has events, repeats, data access groups or surveys. So `redcap_event_name`, `redcap_repeat_instrument`,
    `redcap_repeat_instance`, `redcap_data_access_group`, `redcap_survey_identifier`, `<form>_timestamp` and
    `<form>_complete` are dropped from the data before the variables check, on the canvas and in the script
    (`dplyr::select(<tbl>, -dplyr::any_of(<those names>))`), so they are neither missing nor extra.
    `<form>_complete` is still checked against `0, 1, 2` when present.
  - key: the first field (the record id) by default; `keys =` overrides (e.g. add `redcap_event_name` for a
    longitudinal project).
  - type: from the validation type where there is one (integer, number, date_*), else text. Types are carried in
    the spec but not checked (decision 7).
  - values: see section 8, question 1 (raw codes or labels).
- **Company template:** `sv_spec_map()` (below), read with `readxl` / `utils::read.csv`.

**The mapping:** `sv_spec_map(variables = list(sheet =, dataset =, variable =, label = NULL, type = NULL,
codelist = NULL, key = NULL, core = NULL), codelists = NULL, datasets = NULL)`.
- `variables`: the sheet (name or number; ignored for `.csv`) and the **column names** that hold each field.
  `key` is a column whose non-empty numeric value is the key order; `core` a column whose `"Required"` value
  makes a missing value a codelist failure (as `check_ct_data()` does).
- `codelists = list(sheet =, codelist =, code =, decode = NULL)`: long format, one row per code.
- `datasets = list(sheet =, dataset =, keys = NULL, label = NULL)` optional: `keys` holds a comma-separated key
  list (`"STUDYID, USUBJID"`), used when the variables sheet has no key column. If both give keys, the
  variables sheet wins **(call)**.
- A mapped column that is not in the sheet stops with `Not in sheet "<sheet>": <col>`.
- Names, codes and keys are trimmed of surrounding whitespace; variable and dataset names keep their case
  **(call: `metatools` is case-sensitive, so sideview is too)**.
- The result is built with `metacore::metacore()` (verified 2026-12-07 with metacore 0.3.0: a minimal
  hand-built object works with all three checks).

### 5.2 Matching cards to spec datasets

For each card, in order: `match` (by card name), then the card's CDISC tag code (`AE`, `ADSL`), then the card
name, case-insensitively. A card with no match is **"no match"**; nothing else is guessed. Two cards may match
the same spec dataset (two cuts side by side). Derived cards are never matched.

### 5.3 The check (R, twins)

`sv_spec_check(data, spec, dataset)` (exported) returns a list:
`{dataset, missing, extra, ct: [{variable, codelist, bad_values, n_bad_rows}], keys: {variables, missing,
n_dup_rows} | null, n_issues}`.

Rules, written to match `metatools` 0.3.0 exactly:
- **Variables:** the spec variables are `ds_vars` rows with `supp_flag` NA or FALSE. Missing = spec variables not
  in the data; extra = data columns not in the spec. Exact names.
- **Codelists:** for each data column that has a `code_id` in `value_spec` whose codelist is not
  `external_library`: allowed values are the codelist's `code` (or the permitted values). Unless the variable's
  `core` is `"Required"`, `NA` is also allowed, and `""` too when the codes are character (not when they are
  numeric). A value is compared as `%in%` does (so `1` matches `"1"`). `bad_values` = the distinct values not
  allowed (first 20, each cut to 100 chars **(call)**); `n_bad_rows` = rows with such a value.
- **A column with several codelists** (several `code_id`s, i.e. `where`-clause value-level codelists;
  `get_control_term()` stops on them, and inside `check_ct_data()` that stop ends the check for the whole
  dataset; metacore's own SDTM pilot spec has four: QSORRES in QSHI/QSMM/QSNI, TSVAL in TS) **(call, after the
  builder check)**: the script passes them to `check_ct_data(omit_vars = )` with a comment
  `# <VAR>: several codelists (value-level), not checked`, and the canvas shows them as **not checked**
  (informational, not counted). The other columns are checked on both sides, so they still agree.
- **Keys:** `metacore::get_keys()` order. Keys missing from the data are an issue (as `check_unique_keys()`
  stops); otherwise `n_dup_rows` = rows in a key group of size > 1 (`add_count()`, NA keys group together, as
  dplyr does). **No keys in the spec** **(call, after the builder check)**: `check_unique_keys()` would group by
  zero columns and stop on any table of two or more rows, so the script leaves the call out with a comment
  `# <DATASET>: no keys in the spec, key check skipped`, and the canvas shows "no keys in the spec" (not an
  issue). They agree.
- `n_issues` = missing count + extra count + columns with bad values + (key problem ? 1 : 0). Not-checked
  columns and "no keys in the spec" are not issues.

**Twins:** `sv_spec_check()` (in-memory) and `sv_lazy_spec_check()` (R/lazy.R, duckdb / arrow: distinct values
and counts only, never collected). `test-spec.R` holds both to each other with `expect_equal()` over the same
fixtures, and holds the in-memory one to `metatools` (the same missing / extra / bad values, and a key error
exactly when `n_dup_rows > 0` or keys are missing). No JS twin: the widget gets the findings computed in R when
it is built **(call)**.

### 5.4 What the user sees

```
┌ ADSL ──────────────── Spec: 3 issues ┐      Inspect: SEX
│ USUBJID  SEX  AGE  EXTRA             │      ── Spec ───────────────────────
                                              codelist SEX: 1 value not allowed:
                                              "Mlae" (1 row)
```

- **Badge** in the card header: `Spec: ok`, `Spec: <n> issue(s)`, `Spec: no match`. No spec, no badge. Uses
  `--sv-*` tokens; the issue state uses the existing danger text token (WCAG checked in test-theme.R).
- **Clicking the badge** opens the card's spec issues in the drawer: missing variables, extra variables, the key
  problem, then each column's codelist problem, with the spec dataset name and the spec's label at the top.
- **Column inspector:** a **Spec** block under E4's Rules block: that column's codelist issue, "extra (not in
  the spec)", or "in the spec" with its codelist name. No block when the card has no match.
- **List view:** the same badge text in the card row and the same Spec block.
- **Spec check (metacore)** in the drawer menu: the script, with Copy and Insert, in the gadget; in the widget
  only with `spec_code = TRUE` (Copy); never in a module (decision 9). Before a spec is given it reads: "No spec. Pass `spec =` to sideview() or use Load spec...".
- **Load spec...** in the gadget's drawer menu: RStudio's file dialog, then `sv_spec(path)` with
  `layout = "auto"`. A template that needs a map fails with: "Can't read this spec. For a company template, use
  sv_spec(path, map = sv_spec_map(...)) in R." Not shown in a module or the widget.
- Without `metacore` / `metatools` installed: the badge and the view say "Spec check needs the metacore and
  metatools packages" (one toast at launch).

### 5.5 The script (composed in R) **(call: R, not JS)**

Unlike E4, every input is on the R side (spec source, matching, card objects), and the reading code for maps
is R. So R composes the script: `sv_spec_code(cards, spec)` (internal) returns the text; the gadget sends
it, a module keeps it in R, the widget embeds it only with `spec_code = TRUE` (decision 9). Generated code must `parse()` (a test per layout).

Shape:

```r
library(metacore)   # (or fully qualified calls; the plan picks one and keeps it)
spec <- metacore::spec_to_metacore("specs/adam_spec.xlsx", verbose = "silent")
problems <- character()
spec_check <- function(what, expr) { ... records warnings and errors as problems, prints them ... }

# adsl -> ADSL
adsl_spec <- metacore::select_dataset(spec, "ADSL", verbose = "silent")
spec_check("adsl: variables", metatools::check_variables(adsl, adsl_spec))
spec_check("adsl: codelists", metatools::check_ct_data(adsl, adsl_spec))
spec_check("adsl: keys",      metatools::check_unique_keys(adsl, adsl_spec))

if (length(problems)) stop(length(problems), " spec check(s) failed:\n", paste(problems, collapse = "\n"))
```

- **Reading the spec:** `spec_to_metacore()` / `define_to_metacore()` for those layouts; for REDCap and maps,
  the reading code in full (read the sheet, rename columns, build the tables, `metacore::metacore()`), with no
  sideview call, so the script runs without sideview. For a `metacore` object, the script uses the expression
  the user passed if it is a symbol (`spec = mc` gives `spec <- mc`); otherwise a parseable placeholder with a
  comment to replace it.
- **Tables:** each matched card by its `code_ref` (as E4). A lazy card is written as `dplyr::collect(<ref>)`
  with the comment `# reads the whole table into memory` **(call)**.
- Unmatched cards get a comment line (`# my_tbl: no dataset in the spec`), no checks.
- A check that fails on today's data is still written, marked `# fails on this cut: <short issue>` (as E4).
- Packages the script needs: `metacore`, `metatools`, and `readxl` for Excel maps and REDCap `.xlsx`.

### 5.6 Wire protocol and modes

- **Message (R to client):** `sideview_spec_update` `{spec: {label, layout} | null, cards: {<card_id>: findings
  | {state: "no_match"} }, code}`, carrying `ns` in module mode (through `onMessage()`). Sent at start, after
  **Load spec...**, and in a module after `sideview_ready` and after any card add / replace / remove.
- **Input (client to R):** `spec_load_request` (gadget only: opens the R file dialog). Not registered in a
  module.
- **Module:** `sideviewServer(spec =)`; the proxy gets `$spec_code()`, a reactive value **kept in R** (R composes
  the script; it is never read back from the browser's snapshot, which R cannot trust); `sv_set_spec(proxy, spec)`
  (exported verb) replaces the spec and re-sends **(call)**.
- **Widget:** `options.spec` holds the findings, computed in R by `sideview_widget()`, and the script only when
  `spec_code = TRUE`.
- `sideview_spec_update` carries `code` only in the gadget; in a module it never does (decision 9).
- Update the CLAUDE.md input/message list and the module notes.

### 5.7 Packages and files

- Suggests, behind `requireNamespace()`: `metatools` is already there (E1); add `metacore` (>= 0.3.0) and `readxl`.
- New: `R/spec.R`, `R/spec_read.R` (readers and maps), `R/spec_code.R`, tests `test-spec.R`,
  `test-spec-read.R`, `test-spec-code.R`, `test-spec-browser.R`. Changes: `R/sideview.R`, `R/widget.R`,
  `R/module.R`, `R/app_server.R`, `R/lazy.R`, `inst/www/sideview.js`, `sv-listview.js`, `sideview.css`.
- Synthetic fixtures only: `metacore_example("p21_mock.xlsx")` (SDTM only: AE, DM, EX, SUPPAE, SUPPDM),
  `ADaM_define_CDISC_pilot3.xml` for an ADaM define, `SDTM_spec_CDISC_pilot.xlsx` for the several-codelist case,
  and tiny files written by the tests (an ADSL P21 sheet, a REDCap dictionary CSV, a mapped template). Never a
  real spec. (`mock_spec.xlsx` does not read in metacore 0.3.0.)
- Exports: `sv_spec()`, `sv_spec_map()`, `sv_spec_check()`, `sv_set_spec()`; `_pkgdown.yml` reference index;
  NEWS 0.15.0; README Key Features line.

## 6. Left to the builder

- The exact text of messages and toasts (plain, short, consistent with E4).
- How `spec_check()` in the script prints (but it must report every check, then stop once).
- The CSS layout of the badge and the Spec block, within the existing tokens and narrow-width rules.
- Test fixture shapes, as long as each layout, the twins and every rule in 5.3 have a test.

## 7. Verification

- `NOT_CRAN=true devtools::test()`, `devtools::check()`, `pkgdown::check_pkgdown()`.
- Real-browser tests for the badge, the drawer issue list, the inspector block and the list view.
- RStudio checks by the user (dialog, Viewer pane, external browser): pass a spec, read the issues, Load
  spec..., Insert the script, run it (reports all, stops once), fix the data, re-run clean.

## 8. Builder check (2026-12-07)

Folded in as calls: `verbose = "warn"` (5.1); REDCap system columns dropped before the variables check (5.1);
several-codelist columns passed to `omit_vars` (5.3); no keys in the spec skips the key check (5.3); `""` allowed
only for character codes (5.3); `$spec_code()` kept in R (5.6); fixtures (5.7). Confirmed: lazy tables must be
collected in the script (`check_ct_data()` on a duckdb `tbl` passes a bad value; `check_variables()` sees `src`
and `lazy_query`).

The two open questions were answered by the user: decisions 8 (REDCap values) and 9 (where the script goes).
