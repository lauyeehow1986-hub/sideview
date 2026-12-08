# E5 `metacore` spec check Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Compare the canvas tables with a dataset spec (P21 Excel, define.xml, REDCap dictionary, or a company template mapped in R), show the issues on each card, and write a `metacore` + `metatools` script that repeats the check on the next data cut.

**Architecture:** Everything is computed in R. Readers turn a spec into a `metacore` object inside a `sideview_spec`; `sv_spec_check()` and its lazy twin `sv_lazy_spec_check()` reproduce the three `metatools` checks; `sv_spec_code()` composes the script. One payload, `sideview_spec_update`, carries the findings (and, in the gadget, the script) to the browser, which only draws them: a card badge, a drawer view, an inspector block and the list view.

**Tech Stack:** R 4.5.2, Shiny, testthat 3, metacore 0.3.0 and metatools 0.3.0 (Suggests), readxl (Suggests), writexl and callr (already Suggests, tests only), dplyr, duckdb/arrow (Suggests), plain JS (no build step), chromote for browser tests.

**Spec:** `plans/2026-12-07-e5-spec-check-design.md` (approved 2026-12-07). Branch `e/spec-check`, cut from `main` (a3d3f86).

## Global Constraints

- `metacore (>= 0.3.0)` and `readxl` go in `Suggests`, beside `metatools (>= 0.3.0)`; every code path that needs them checks `requireNamespace()` and every test that runs them uses `skip_if_not_installed()`.
- Every `metacore` call sideview makes passes `verbose = "warn"` (never `quiet =`, deprecated in 0.3.0; never `"silent"`, which mutes warnings).
- The three checks are exactly `metatools::check_variables()`, `check_ct_data()`, `check_unique_keys()`; the canvas must agree with them on the same data.
- The spec comes from R only (`spec =`, `sv_set_spec()`, or Load spec... through R's file dialog in the gadget). The browser never names a file and never sends spec content; the spec is not saved in workspace state; nothing about the spec goes to the LLM.
- The script reaches the browser only in the gadget, and in the widget with `spec_code = TRUE`. In a module it stays in R (`sideviewProxy()$spec_code()`); it is never read back from a browser snapshot.
- Lazy tables are never collected: only counts, distinct values with their counts, and `collect(head(tbl, 0))` come back. In the script a lazy card is `dplyr::collect(<code_ref>)` with the comment `# reads the whole table into memory`.
- Derived cards (`card$derived` set) and non-grid cards are never matched and get no badge.
- A spec that cannot be read never stops the canvas from opening: it becomes one notice (toast) and the canvas opens without a spec. `sv_spec()` called directly stops with a condition of class `sideview_spec_error`.
- Synthetic fixtures only: `metacore::metacore_example("p21_mock.xlsx")`, `"ADaM_define_CDISC_pilot3.xml"`, `"SDTM_spec_CDISC_pilot.xlsx"`, and tiny files the tests write to `tempfile()` (with `writexl::write_xlsx()` / `utils::write.csv()`). Never a real spec, never a company template.
- Generated code must `parse()`; every call in it is namespaced (`metacore::`, `metatools::`, `dplyr::`, `readxl::`, `tibble::`), no `library()`.
- CLAUDE.md rules: escape table-derived text before `innerHTML` (or use `textContent`); inline SVG icons only; `--sv-*` tokens; CSS scoped under `.sideview-container`; new messages carry `ns` in module mode and go through `onMessage()`; keep the input/message list in CLAUDE.md in sync; every global listener removed in `destroy()`.
- Line endings: git stores LF; the working tree is CRLF for every checked-out file except `_pkgdown.yml` (check with `git ls-files --eol <file>`). Keep each existing file's ending: edit CRLF files through a node script (normalise to LF, replace, write back CRLF) or an editor that keeps CRLF. Check: `node -e 'const b=require("fs").readFileSync(process.argv[1],"latin1");console.log((b.match(/(?<!\r)\n/g)||[]).length)' <file>` prints 0 for a CRLF file. New files may be LF.
- Commands: Rscript is `"/c/Program Files/R/R-4.5.2/bin/Rscript.exe"`; run tests with `sh /c/src/chk-0120/t.sh '<filter>'` from `/c/src/sv-a11y` (sets `NOT_CRAN=true`). Multi-line `Rscript -e` prints nothing on Windows: put probes in a script file under `C:/src/chk-0120/`. Never commit `tests/testthat/_problems/`; revert line-ending-only noise with `git checkout -- tests/testthat/_snaps`.
- Commits end with the `Co-Authored-By:` trailer of the model that writes the commit. Never push or merge.

## Review Focus

1. A spec path with backslashes, spaces, a quote or non-ASCII letters (a Windows path): the script must `parse()` and read the same file (Task 6 test).
2. One missing variable, one bad value, one key: the wire keeps them JSON arrays, not scalars, so the browser lists them (Task 7 test on the JSON text).
3. Matching edge cases: a card whose name differs from the spec dataset only in case; a card whose CDISC tag matches but whose name does not; two cards matching one dataset; a `match =` naming a card that does not exist (ignored with a warning) (Task 4 test).
4. A coded column read as numbers while the codelist codes are text (`"1"`, `"2"`), with `NA` and a `""` in a text column: the canvas must give the same bad values as `check_ct_data()` (Task 4 parity test).
5. A REDCap choice whose label contains a comma (`3, Other, specify`) or whose code has spaces around it: split at the first comma only, trimmed (Task 2 test).

---

### Task 1: The metacore builder and `sv_spec_map()` (company templates)

**Files:**
- Create: `R/spec_read.R`, `tests/testthat/test-spec-read.R`, `tests/testthat/helper-spec.R`
- Modify: `DESCRIPTION` (Suggests: `metacore (>= 0.3.0)`, `readxl`, alphabetical with the rest)

**Interfaces:**
- Produces: `sv_metacore_build(ds_spec, ds_vars, var_spec, value_spec, codelist) -> Metacore` (internal). Fills the empty `derivations` and `supp` tables and calls `metacore::metacore(..., verbose = "warn")`. Column sets as `metacore` 0.3.0 wants them: `ds_spec(dataset, structure, label)`, `ds_vars(dataset, variable, key_seq, order, keep, core, supp_flag)`, `var_spec(variable, type, length, label, format, common)`, `value_spec(dataset, variable, where, type, sig_dig, code_id, origin, derivation_id)`, `codelist(code_id, name, type = "code_decode", codes = list(tibble(code, decode)))`.
- Produces: `sv_spec_map(variables, codelists = NULL, datasets = NULL) -> sideview_spec_map` (exported). `variables = list(sheet, dataset, variable, label = NULL, type = NULL, codelist = NULL, key = NULL, core = NULL)`, `codelists = list(sheet, codelist, code, decode = NULL)`, `datasets = list(sheet, dataset, keys = NULL, label = NULL)`. Values are column names in the template (sheet is a name or a number; ignored for `.csv`). Errors at once if `variables` lacks `sheet`, `dataset` or `variable`, or `codelists` lacks `sheet`, `codelist` or `code`.
- Produces: `sv_read_spec_map(path, map) -> Metacore` (internal). Reads with `readxl::read_excel(path, sheet = , col_types = "text")` or `utils::read.csv(path, colClasses = "character", check.names = FALSE)`. A mapped column not in its sheet stops with `Not in sheet "<sheet>": <col>`. Names, codes and keys are trimmed (`trimws(x, whitespace = "[ \t\r\n]")`); case is kept. Blank `variable` rows are dropped. `key` holds the key order (a non-empty number); else `datasets$keys` (`"STUDYID, USUBJID"`) gives the order; the variables sheet wins if both give keys. `core` passes through (`"Required"` makes `NA` a codelist failure, as `check_ct_data()` does). `type` defaults to `"text"`; `label` to `""`.
- **Self-contained rule (Task 6 relies on it):** `sv_read_spec_map()`, `sv_metacore_build()` and every helper they call use only base R, `utils::`, `readxl::`, `tibble::` and `metacore::` calls, fully namespaced, and call no other sideview function except helpers named in `sv_spec_script_fns()` (Task 6). Keep a list of them in a comment at the top of `R/spec_read.R`.
- `helper-spec.R` produces `sv_spec_template(dir)`: writes a small company-style template to `dir` (`template.xlsx` with sheets `Vars` (columns `Domain`, `Var Name`, `Description`, `Data Type`, `CT`, `Key Order`, `Mandatory`) and `Terms` (`List`, `Value`, `Meaning`), plus `template.csv` holding the `Vars` sheet) for one dataset `ADSL` with `USUBJID` (key 1), `SEX` (codelist `SEX`: `M`, `F`), `AGE`; returns the file paths.

- [ ] **Step 1: Write the failing tests** in `test-spec-read.R` (`skip_if_not_installed("metacore")`, `skip_if_not_installed("readxl")`, `skip_if_not_installed("writexl")`):
  - The minimal build: `mc <- sv_metacore_build(...)` with ADSL `USUBJID`/`SEX`/`AGE`; `metatools::check_variables(data.frame(USUBJID = "a", SEX = "M", AGE = 1), metacore::select_dataset(mc, "ADSL", verbose = "warn"))` gives no warning.
  - `sv_read_spec_map("template.xlsx", sv_spec_map(variables = list(sheet = "Vars", dataset = "Domain", variable = "Var Name", label = "Description", type = "Data Type", codelist = "CT", key = "Key Order", core = "Mandatory"), codelists = list(sheet = "Terms", codelist = "List", code = "Value", decode = "Meaning")))`: `ds_vars$variable` is `c("USUBJID","SEX","AGE")`, `metacore::get_keys(<ADSL>)$variable` is `"USUBJID"`, the `SEX` codelist codes are `c("M","F")`.
  - The `.csv` file with the same map (no codelists) gives the same `ds_vars`.
  - A code written `" M "` in the sheet comes back `"M"`.
  - `variable = "Var Nme"` stops with `Not in sheet "Vars": Var Nme`.
  - Keys from `datasets = list(sheet = "Vars", dataset = "Domain", keys = <a column holding "USUBJID">)` when the map has no `key`.
  - `sv_spec_map(variables = list(sheet = 1, dataset = "Domain"))` errors naming `variable`.
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh 'spec-read'`. Expected: FAIL (functions not defined).
- [ ] **Step 3: Implement** the three functions in `R/spec_read.R`; roxygen for `sv_spec_map()` with `@export` and an example that builds a map (no file read). Run `Rscript -e "devtools::document()"`.
- [ ] **Step 4: Run** the same filter. Expected: PASS.
- [ ] **Step 5: Commit** `feat: build metacore objects and read mapped spec templates`.

### Task 2: The REDCap dictionary reader

**Files:**
- Modify: `R/spec_read.R`, `tests/testthat/test-spec-read.R`, `tests/testthat/helper-spec.R`

**Interfaces:**
- Consumes: `sv_metacore_build()` (Task 1); the self-contained rule.
- Produces: `sv_redcap_is_dictionary(names) -> logical(1)` (internal): `TRUE` when the header has a field-name and a form-name column in either spelling: the CSV export's `Variable / Field Name` and `Form Name`, or the API's `field_name` and `form_name`.
- Produces: `sv_read_redcap(path, values = c("raw", "label"), forms = c("single", "separate"), dataset = "REDCAP", keys = NULL) -> list(metacore, ignore)` (internal). Reads `.csv` (`colClasses = "character"`, `check.names = FALSE`) or `.xlsx` (`col_types = "text"`). Columns are found by either spelling (CSV export / API): field name, form name, field type, field label, choices (`Choices, Calculations, OR Slider Labels` / `select_choices_or_calculations`), validation (`Text Validation Type OR Show Slider Number` / `text_validation_type_or_show_slider_number`).
  - Datasets: one dataset named `dataset` (`forms = "single"`), or one per form name (`"separate"`); each separate dataset starts with the record id (the dictionary's first field) as its key.
  - Variables: field name, label = field label. `descriptive` fields are skipped. A `checkbox` field becomes `<field>___<code>` per choice, each with codelist `0, 1`. `radio` / `dropdown` choices `"1, Male | 2, Female"` split on `|`, then at the first comma only; code and label trimmed. `yesno` codes `0, 1`; `truefalse` codes `0, 1`. `calc`, `text`, `notes`, `file`, `slider`, `sql` get no codelist.
  - `values = "raw"`: codes are the raw codes. `values = "label"`: codes are the labels; checkbox `Unchecked`, `Checked`; yesno `No`, `Yes`; truefalse `False`, `True`; `<form>_complete` `Incomplete`, `Unverified`, `Complete`.
  - Type from the validation: `integer` gives `integer`, `number*` gives `float`, `date_*` gives `date`, `datetime*` gives `datetime`, else `text` (carried, not checked).
  - `<form>_complete` for each form: a `var_spec` + `value_spec` row with codelist `0, 1, 2` (or the labels) but **no** `ds_vars` row, so `check_ct_data()` checks it and `check_variables()` does not require it (verified with metacore/metatools 0.3.0 on 2026-12-07).
  - `ignore` = `c("redcap_event_name", "redcap_repeat_instrument", "redcap_repeat_instance", "redcap_data_access_group", "redcap_survey_identifier", paste0(<forms>, "_timestamp"), paste0(<forms>, "_complete"))`: dropped from the data before the variables check only.
  - Keys: the record id by default; `keys =` (a character vector) replaces them, in that order.
- `helper-spec.R` produces `sv_spec_redcap(dir)`: writes `dict.csv` (CSV export spelling) and `dict_api.csv` (API spelling) with forms `enrolment` (`record_id` text, `sex` radio `1, Male | 2, Female`, `consent` yesno, `race` checkbox `1, White | 2, Asian | 3, Other, specify`, `intro` descriptive, `age` text with validation `integer`) and `followup` (`visit_date` text `date_ymd`, `ae_any` truefalse); returns the paths. Plus `sv_spec_redcap_data()`: a matching raw export data frame (character columns, as `read.csv(colClasses = "character")` gives) with `redcap_event_name`, `enrolment_complete`, `followup_complete` and one bad `sex` value `"3"`.

- [ ] **Step 1: Write the failing tests** (skips as Task 1):
  - `dict.csv` and `dict_api.csv` give equal `ds_vars`, `value_spec` and `codelist` tables.
  - `ds_vars$variable` (single) is `c("record_id","sex","consent","race___1","race___2","race___3","age","visit_date","ae_any")`; no `intro`; keys `record_id`.
  - The `race` choice `3, Other, specify` gives code `"3"`, decode `"Other, specify"` (Review Focus 5); a choice written ` 2 ,  Asian ` gives code `"2"`.
  - `values = "label"`: `sex` codes `c("Male","Female")`, `race___1` codes `c("Unchecked","Checked")`, `consent` `c("No","Yes")`, `ae_any` `c("False","True")`, `enrolment_complete` `c("Incomplete","Unverified","Complete")`.
  - `forms = "separate"`: datasets `enrolment` and `followup`; `followup` variables start with `record_id`.
  - `keys = c("record_id", "redcap_event_name")` gives that key order.
  - Against `metatools` on `sv_spec_redcap_data()`: `check_variables(dplyr::select(d, -dplyr::any_of(ignore)), ds)` gives no warning; `check_ct_data(d, ds)` warns about `sex` value `3` and about `enrolment_complete` only when the test sets it to `"7"`.
  - `sv_redcap_is_dictionary(c("Variable / Field Name", "Form Name", "Field Type"))` is `TRUE`; `c("Dataset", "Variable")` is `FALSE`.
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh 'spec-read'`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement** `sv_redcap_is_dictionary()` and `sv_read_redcap()`.
- [ ] **Step 4: Run** the filter. Expected: PASS.
- [ ] **Step 5: Commit** `feat: read REDCap data dictionaries as specs`.

### Task 3: `sv_spec()`: the spec object and its layouts

**Files:**
- Create: `R/spec.R`, `tests/testthat/test-spec.R`

**Interfaces:**
- Consumes: `sv_read_spec_map()`, `sv_read_redcap()`, `sv_redcap_is_dictionary()` (Tasks 1-2).
- Produces: `sv_spec(x, layout = c("auto", "p21", "define", "redcap", "map"), map = NULL, match = NULL, values = c("raw", "label"), forms = c("single", "separate"), dataset = "REDCAP", keys = NULL) -> sideview_spec` (exported). It is `sv_as_spec(x, substitute(x), ...)`.
- Produces: `sv_as_spec(x, expr, layout = "auto", map = NULL, match = NULL, ...) -> sideview_spec` (internal; the entry points call it with their own `substitute(spec)`). A `sideview_spec` is returned as is (a `match` given here replaces its `match`).
- A `sideview_spec` is `structure(list(metacore, layout, source, match, label, ignore), class = "sideview_spec")`:
  - `layout`: `"p21"`, `"define"`, `"redcap"`, `"map"` or `"metacore"`.
  - `source`: `list(path = <x exactly as given, not normalised>, map, values, forms, dataset, keys)` for files; `list(expr = <expr when it is a symbol, else NULL>)` for a `metacore` object.
  - `match`: named character (`c(my_card = "ADSL")`) or `NULL`.
  - `label`: `"<basename> (P21)"`, `"(define.xml)"`, `"(REDCap)"`, `"(template)"`, or `"metacore object <expr>"` / `"metacore object"`.
  - `ignore`: from the REDCap reader, else `character()`.
- Layout `"auto"`: a `map` means `"map"`; a `.xml` path means `"define"`; a `.csv`/`.xlsx`/`.xls` whose header (first sheet) passes `sv_redcap_is_dictionary()` means `"redcap"`; any other `.xlsx`/`.xls` means `"p21"`; a `.csv` that is not REDCap stops with `Can't tell this spec's layout. For a company template, use sv_spec(path, map = sv_spec_map(...)).`
- Readers: `"p21"` is `metacore::spec_to_metacore(path, verbose = "warn")`; `"define"` is `metacore::define_to_metacore(path, verbose = "warn")`.
- Errors: a missing file, missing packages (`Spec check needs the metacore and metatools packages.`), or any reader error stop with class `sideview_spec_error` and the message `Can't read this spec as the <P21|define.xml|REDCap|template> layout: <reader's message>`. Reader warnings pass through as warnings.
- Produces: `sv_spec_resolve(spec, expr) -> list(spec = sideview_spec | NULL, notice = character(1) | NULL)` (internal): `NULL` gives both `NULL`; a read error gives `spec = NULL` and its message as `notice`; reader warnings are collected into `notice` too (joined with `"; "`) while the spec is kept.
- Produces: `sv_spec_available() -> logical(1)`: `metacore` and `metatools` both installed.

- [ ] **Step 1: Write the failing tests** in `test-spec.R` (skip if `metacore`/`metatools` missing):
  - `sv_spec(metacore::metacore_example("p21_mock.xlsx"))` has layout `"p21"`, label `"p21_mock.xlsx (P21)"`, and its metacore lists `DM` among `ds_spec$dataset`.
  - The define example gives layout `"define"` and lists `ADSL`.
  - Task 2's `dict.csv` gives `"redcap"` and a non-empty `ignore`; Task 1's template with `map =` gives `"map"`.
  - `mc <- sv_spec(p21)$metacore; s <- sv_spec(mc)`: layout `"metacore"`, `source$expr` is the symbol `mc`, label `"metacore object mc"`; `sv_spec(sv_spec(p21)$metacore)` has `source$expr` `NULL`.
  - `sv_spec(s, match = c(a = "DM"))$match` is `c(a = "DM")`.
  - `sv_spec("no-such.xlsx")` gives an error of class `sideview_spec_error`; a plain `.csv` with `Dataset,Variable` headers gives the "Can't tell" message.
  - `sv_spec_resolve("no-such.xlsx", quote("no-such.xlsx"))` returns `spec = NULL` and a notice starting `Can't read this spec`.
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh '^spec$'`. Expected: FAIL.
- [ ] **Step 3: Implement** `R/spec.R` (roxygen `@export` for `sv_spec()`, examples guarded with `@examplesIf requireNamespace("metacore", quietly = TRUE)`), then `devtools::document()`.
- [ ] **Step 4: Run** `sh /c/src/chk-0120/t.sh 'spec'`. Expected: PASS (Tasks 1-3).
- [ ] **Step 5: Commit** `feat: sv_spec reads P21, define.xml, REDCap and mapped specs`.

### Task 4: Matching and `sv_spec_check()` (in memory)

**Files:**
- Modify: `R/spec.R`, `tests/testthat/test-spec.R`, `tests/testthat/helper-spec.R`

**Interfaces:**
- Consumes: `sideview_spec` (Task 3).
- Produces: `sv_spec_match(cards, spec) -> named character` (internal): card id to spec dataset name, `NA` for no match, only for grid cards without `derived`. Order: `spec$match[card$name]`, then the card's CDISC tag domain (`card$cdisc$domain`), then the card name; the last two compare case-insensitively against `ds_spec$dataset` and return the spec's spelling. A `match` entry naming no card warns once: `match names no card: <names>`; one naming a dataset not in the spec warns `Not in the spec: <datasets>` and that card is "no match".
- Produces: `sv_spec_check(data, spec, dataset) -> list(dataset, missing, extra, ct, not_checked, keys, n_issues)` (exported). `spec` is a `sideview_spec`, a `metacore` object or a path (through `sv_as_spec()`); `dataset` a name in the spec. Fields:
  - `missing`: spec variables (`ds_vars` rows with `supp_flag` `NA` or `FALSE`) not in the data, spec order. `extra`: data columns not in the spec, data order. The data is first reduced by `dplyr::select(-dplyr::any_of(spec$ignore))` for these two only.
  - `ct`: one entry per data column (data order) with bad values: `list(variable, codelist, bad_values, n_bad_rows)`. Columns and codes are chosen as `metatools::check_ct_data()` chooses them (`value_spec` `code_id`, skipping `external_library` codelists). **Read `metatools:::check_ct_col()` and `metatools:::get_bad_ct()` (0.3.0) and mirror them** for what counts as allowed (`NA`, and `""` for character codes, unless `core` is `"Required"`), and write what you found in a comment above the function. `bad_values` is `as.character()` of the distinct bad values sorted with `sort(method = "radix")`, the first 20, each cut to 100 characters; `n_bad_rows` an integer.
  - `not_checked`: data columns with more than one `code_id` (value-level codelists); not in `ct`, not counted.
  - `keys`: `NULL` when the spec has no keys for the dataset; else `list(variables = <metacore::get_keys() order>, missing = <keys not in data>, n_dup_rows = <rows in a key group of size > 1, NA keys grouping together; 0 when keys are missing>)`.
  - `n_issues` = `length(missing) + length(extra) + length(ct) + (length(keys$missing) > 0 || keys$n_dup_rows > 0)`.
  - The per-column CT rule is a helper shared with Task 5: `sv_spec_ct_eval(values, counts, codes, na_ok, empty_ok) -> list(bad_values, n_bad_rows)` where `values` are distinct values and `counts` their row counts.
- Produces: `sv_spec_findings(cards, spec, con_env = NULL) -> named list` (internal), card id to: the check result, `list(state = "no_match")`, or `list(state = "error", message = )` when a check fails (for example a lost lazy link). Lazy cards (`card$is_lazy`) go to `sv_lazy_spec_check()` (Task 5) with `card$source`; until Task 5 lands, call it only when it exists.
- `helper-spec.R` produces `sv_spec_dm(mc)`: a data frame with every DM variable of `p21_mock.xlsx` and valid values for each coded column (the first code), 4 rows, unique keys.

- [ ] **Step 1: Write the failing tests** in `test-spec.R`. A helper `mt(data, ds)` runs the three `metatools` checks and returns `list(missing, extra, bad = <named list variable -> bad values parsed from the warnings, or taken from get_bad_ct()>, key_error = <TRUE when check_unique_keys() stops>)`. On `d <- sv_spec_dm(mc)` and these perturbations, `sv_spec_check()` agrees with `mt()` (missing, extra, each column's bad values, and `key_error == (length(keys$missing) > 0 || keys$n_dup_rows > 0)`):
  - unchanged (`n_issues == 0`); one column dropped (`missing` is that one name); an extra column `EXTRA`; `SEX = "Mlae"` in one row (`n_bad_rows == 1`); a coded column with `NA` and `""` (Review Focus 4: text codes, and a numeric code column read as numbers); a duplicated key row (`n_dup_rows == 2`); a key column dropped (`keys$missing`).
  - `SDTM_spec_CDISC_pilot.xlsx`, dataset `QSHI` (or whichever the probe shows carries `QSORRES` with several codelists): `QSORRES` is in `not_checked`; `metatools::check_ct_data(d, ds, omit_vars = "QSORRES")` runs and agrees with `ct`.
  - A spec with no keys for a dataset (Task 1 builder without `key_seq`): `keys` is `NULL` and `n_issues` counts nothing for keys.
  - 25 distinct bad values give 20 `bad_values`; a 150-character value is cut to 100.
  - Matching (Review Focus 3): cards named `dm` (lower case), `my_ae` with CDISC tag `AE`, two cards `dm` and `dm2` with `match = c(dm2 = "DM")`, a derived card, and `match = c(nope = "DM")`: `sv_spec_match()` gives `DM`, `AE`, `DM` for both, no entry for the derived card, and warns `match names no card: nope`. Build cards with `new_sideview_card()` and `sv_cdisc_finalize()` as `tests/testthat/helper-cdisc.R` does.
  - Task 2's REDCap data with `sv_spec(dict.csv)`: `missing` and `extra` are empty although the data has `redcap_event_name`; `ct` names `sex`.
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh '^spec$'`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement** `sv_spec_match()`, `sv_spec_ct_eval()`, `sv_spec_check()` (roxygen `@export`) and `sv_spec_findings()`.
- [ ] **Step 4: Run** the filter. Expected: PASS.
- [ ] **Step 5: Commit** `feat: sv_spec_check agrees with the metatools checks`.

### Task 5: `sv_lazy_spec_check()` (the lazy twin)

**Files:**
- Modify: `R/lazy.R` (after `sv_lazy_rule_check()`, ~1823), `tests/testthat/test-lazy.R`

**Interfaces:**
- Consumes: `sv_spec_ct_eval()` and the rules of `sv_spec_check()` (Task 4).
- Produces: `sv_lazy_spec_check(tbl, spec, dataset, con_env = sv_lazy_env()) -> <same list as sv_spec_check()>`. Column names from `names(dplyr::collect(utils::head(tbl, 0)))`; each coded column's distinct values with counts from `dplyr::count(tbl, <col>)` (a summary), then `sv_spec_ct_eval()`; key duplicates by `dplyr::count(tbl, <keys>) |> dplyr::filter(n > 1) |> dplyr::summarise(sum(n))`. Never `collect()` the table. No `is.nan()`/`is.infinite()` in lazy expressions.

- [ ] **Step 1: Write the failing test** in `test-lazy.R`: Task 4's `sv_spec_dm()` perturbations (the bad `SEX`, the `NA`/`""` column, the duplicated key, the dropped key) over the file's duckdb and arrow fixture pattern; `expect_equal(sv_lazy_spec_check(tbl, s, "DM"), sv_spec_check(d, s, "DM"))`. Guard with the file's existing `skip_if_not_installed` pattern plus `metacore`/`metatools`.
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh 'lazy'`. Expected: FAIL.
- [ ] **Step 3: Implement** `sv_lazy_spec_check()`; make `sv_spec_findings()` call it for lazy cards.
- [ ] **Step 4: Run** the filter and `'spec'`. Expected: PASS; 0 bare LF in both CRLF files.
- [ ] **Step 5: Commit** `feat: sv_lazy_spec_check, the lazy twin`.

### Task 6: `sv_spec_code()`: the script

**Files:**
- Create: `R/spec_code.R`, `tests/testthat/test-spec-code.R`

**Interfaces:**
- Consumes: `sideview_spec`, `sv_spec_match()`, `sv_spec_findings()` (Tasks 3-5); the self-contained readers (Tasks 1-2).
- Produces: `sv_spec_script_fns() -> character` (internal): the names of the reader functions the script defines (`sv_read_spec_map`, `sv_read_redcap`, `sv_metacore_build` and their helpers).
- Produces: `sv_spec_code(cards, spec, findings = sv_spec_findings(cards, spec)) -> character(1)` (internal). `""` when `spec` is `NULL`. The text, in order:
  1. A header comment: `# Spec check: <label>` and `# Needs metacore and metatools` (plus `readxl` for a template or a REDCap `.xlsx`).
  2. Reading the spec: `spec <- metacore::spec_to_metacore(<path>, verbose = "warn")` / `metacore::define_to_metacore(...)`; for `"redcap"` and `"map"`, each function in `sv_spec_script_fns()` written as `<name> <- <deparse(fn)>` followed by the call with the spec's own arguments (`spec <- sv_read_redcap(<path>, values = ..., forms = ..., dataset = ..., keys = ...)$metacore`, `ignore <- c(...)`); for `"metacore"`, `spec <- <expr>` when `source$expr` is a symbol, else `spec <- NULL # replace NULL with your metacore object`. Paths are written with `encodeString(path, quote = '"')`.
  3. `problems <- character()` and a `spec_check <- function(what, expr)` that evaluates `expr`, turns every warning and error into one entry `"<what>: <message>"` in `problems` (`<<-`), prints `<what>: ok` or `<what>: FAILED` with the messages, and returns `invisible(NULL)`.
  4. Per grid, non-derived card in card order: `# <card name> -> <DATASET>` then `<x>_spec <- metacore::select_dataset(spec, "<DATASET>", verbose = "warn")` (`<x>` = `make.names()` of the card name, lower case), and the three calls on `<tbl>` (the card's `code_ref`; a lazy card `dplyr::collect(<code_ref>)` with `# reads the whole table into memory` above it):
     - `spec_check("<name>: variables", metatools::check_variables(dplyr::select(<tbl>, -dplyr::any_of(ignore)), <x>_spec))` when the spec has `ignore`, else without the `select()`;
     - `spec_check("<name>: codelists", metatools::check_ct_data(<tbl>, <x>_spec, omit_vars = c(...)))`, `omit_vars` only for `not_checked` columns that are in the data, each with the comment `# <VAR>: several codelists (value-level), not checked`;
     - `spec_check("<name>: keys", metatools::check_unique_keys(<tbl>, <x>_spec))`, or `# <DATASET>: no keys in the spec, key check skipped` when `keys` is `NULL`.
     - Above a call whose finding fails: `# fails on this cut: <short issue>`, where the short issue is `<n> missing, <n> extra` (variables), `<VAR>: <n> value(s) not allowed` joined with `; ` (codelists), `keys missing: <names>` or `<n> rows share a key` (keys).
     - An unmatched card: `# <card name>: no dataset in the spec`. A card whose finding is an error: `# <card name>: not checked (<message>)`.
  5. `if (length(problems)) stop(length(problems), " spec check(s) failed:\n", paste(problems, collapse = "\n"), call. = FALSE)`.

- [ ] **Step 1: Write the failing tests** in `test-spec-code.R` (skip if `metacore`, `metatools`, `callr` missing). A helper `run_script(code, objects)` runs `callr::r(function(code, objects) { e <- new.env(parent = globalenv()); list2env(objects, e); tryCatch({ eval(parse(text = code), e); "clean" }, error = function(err) conditionMessage(err)) }, args = list(code, objects))` in a fresh R without sideview.
  - For each layout (P21 on `sv_spec_dm()` named `dm`; define on a 3-row synthetic `adsl` built from the define's ADSL variables; REDCap `dict.csv` and `dict.xlsx`; the template map; a `metacore` symbol): the code `parse()`s; with clean data `run_script()` returns `"clean"`; with one bad value it returns a message starting `1 spec check(s) failed` that names the card and the variable; with a bad value, a missing variable and a duplicated key it returns `3 spec check(s) failed` (every check reported, one stop).
  - The REDCap and map scripts read the spec to the same `ds_vars`, `value_spec` and `codelist` as `sv_spec()` (run the reading part in `callr::r()` and compare).
  - The fails-on-this-cut marks appear above the failing calls and not above passing ones; an unmatched card gives its comment and no `spec_check(`; the `QSORRES` case writes `omit_vars = c("QSORRES")` with its comment; a no-keys spec writes the skip comment.
  - A lazy duckdb card writes `dplyr::collect(<ref>)` and its comment.
  - Review Focus 1: a template copied to `tempfile("sp ec 'x' é", fileext = ".xlsx")` with backslashes in the path (`normalizePath(winslash = "\\")`): the code parses and `run_script()` reads it.
  - A non-symbol `metacore` expression writes the placeholder and still parses.
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh 'spec-code'`. Expected: FAIL.
- [ ] **Step 3: Implement** `R/spec_code.R`.
- [ ] **Step 4: Run** `'spec-code'` and `'spec'`. Expected: PASS.
- [ ] **Step 5: Commit** `feat: sv_spec_code writes the metacore spec check script`.

### Task 7: Gadget and widget wiring

**Files:**
- Modify: `R/spec.R` (payload), `R/sideview.R` (`sideview()` ~180), `R/app_ui.R` (`sideview_ui()` ~411; embed beside the `sideview-state` script ~636), `R/app_server.R` (`sideview_server()` ~1169, `sideview_server_impl()` ~26; the `spec_load_request` handler beside the state Save/Open handlers ~645), `R/widget.R` (`sideview_widget()` ~80, `save_sideview()` ~279), `CLAUDE.md` (input/message list)
- Test: `tests/testthat/test-spec.R`, `tests/testthat/test-widget.R` (or the file that tests `sideview_widget()` options)

**Interfaces:**
- Consumes: `sv_spec_resolve()`, `sv_spec_findings()`, `sv_spec_code()`, `sv_spec_available()` (Tasks 3-6).
- Produces: `sv_spec_payload(cards, spec, notice = NULL, code = FALSE, con_env = NULL) -> list(spec, cards, code?, notice?)` (internal), the body of `sideview_spec_update`:
  - `spec`: `list(label, layout)` or `NULL`; `cards`: card id to the wire form of each finding; `code` only when `code = TRUE` (`sv_spec_code()`); `notice` only when given.
  - `sv_spec_wire(finding)` turns every vector field (`missing`, `extra`, `not_checked`, `bad_values`, `keys$variables`, `keys$missing`) into `as.list()` and `ct` into an unnamed list, so `jsonlite::toJSON(x, auto_unbox = TRUE, null = "null")` keeps one-element arrays (Review Focus 2).
- `sideview(..., spec = NULL)`: `sv_spec_resolve(spec, substitute(spec))` before the UI is built; the payload (with `code = TRUE`, findings on the full in-memory or lazy data) is embedded in `sideview_ui(spec_payload = )` as `<script type="application/json" class="sideview-spec">` with `</` escaped as the state script does; `sideview_server(spec = )` keeps the spec in a `reactiveVal`. A notice goes in the payload (the browser shows it as a warning toast).
- `spec_load_request` (gadget only, registered only when `!module`, like `state_open_request`): `sv_choose_spec_path()` (internal; `rstudioapi::selectFile(caption = "Load spec", filter = "Spec files (*.xlsx *.xls *.csv *.xml)")`, `NULL` when cancelled or outside RStudio); then `sv_spec_resolve(path, path)`; on a notice from a failed read send `sideview_toast` `{text: "Can't read this spec. For a company template, use sv_spec(path, map = sv_spec_map(...)) in R.", type: "error"}`; on success store the spec and send `sideview_spec_update` with `code`.
- Without `metacore`/`metatools`: `sv_spec_resolve()` returns the notice `Spec check needs the metacore and metatools packages.`; the payload is `spec = list(label = <the given label or "spec">, layout = NULL, unavailable = TRUE)`, `cards = list()`.
- `sideview_widget(..., spec = NULL, spec_code = FALSE)`: findings computed on `card_list` **before** `sv_cap_card_rows()` (the full data); `options$spec <- sv_spec_payload(..., code = isTRUE(spec_code))`; a notice is also an R `warning()`. `save_sideview()` passes `spec` and `spec_code` on to `sideview_widget()` when `widget` is table data.
- CLAUDE.md: add input `spec_load_request` (gadget only) and message `sideview_spec_update` (`{spec: {label, layout} | null, cards: {<card_id>: findings | {state}}, code?, notice?}`; `code` only in the gadget, never in a module), with a note that the spec never comes from the browser.

- [ ] **Step 1: Write the failing tests:**
  - `sv_spec_payload()` on two cards (`dm` with one missing variable and one bad value; `xx` unmatched) gives `cards$<xx id>$state == "no_match"`; `jsonlite::toJSON(..., auto_unbox = TRUE, null = "null")` text contains `"missing":["` and `"bad_values":["` (arrays, Review Focus 2); `code` absent unless `code = TRUE`.
  - `sideview_ui(cards, spec_payload = p)` HTML contains `class="sideview-spec"`, and a label holding `</script>` is escaped.
  - `testServer(sideview_server(cards, gadget = TRUE, spec = s), ...)`: setting `input$spec_load_request` with `sv_choose_spec_path` mocked (`local_mocked_bindings`) to the P21 path sends `sideview_spec_update` with a non-empty `code`; mocked to a plain `.csv` sends the "Can't read this spec" toast.
  - `sideview_widget(dm = d, spec = s)$x$options$spec` has findings and no `code`; with `spec_code = TRUE` it has `code`. A 6000-row `dm` with the bad value at row 5500 and `max_rows = 5000` still reports it.
  - `sideview_widget(dm = d, spec = "no-such.xlsx")` warns and builds; its `options$spec$notice` starts `Can't read this spec`.
  - `sideview(dm = d, spec = "no-such.xlsx", run = FALSE)` builds (check how existing tests call `sideview()` without running and follow that).
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh 'spec'` and the widget filter. Expected: FAIL.
- [ ] **Step 3: Implement** as in Interfaces; roxygen `@param spec` / `@param spec_code` on `sideview()`, `sideview_widget()`, `save_sideview()`; `devtools::document()`.
- [ ] **Step 4: Run** `'spec'`, `'widget'`, `'app'` and `'state'`. Expected: PASS.
- [ ] **Step 5: Commit** `feat: pass a spec to the gadget and the widget`.

### Task 8: Module wiring: `sideviewServer(spec =)`, `$spec_code()`, `sv_set_spec()`

**Files:**
- Modify: `R/module.R` (`sideviewServer()` ~85, the proxy list ~118, proxy verbs near `sv_proxy_remove()` ~442, the `sideview_ready` observer ~564), `R/app_server.R` (pass `spec` through `sideview_server_impl()`), `CLAUDE.md` (module notes)
- Test: `tests/testthat/test-module.R`

**Interfaces:**
- Consumes: `sv_spec_payload()` (Task 7).
- `sideviewServer(id, cards, state, llm_fn, cdisc, code_style, spec = NULL)`: the spec is resolved once with `sv_spec_resolve(spec, substitute(spec))`; `ctl$spec` holds it; `ctl$spec_code_rv <- shiny::reactiveVal("")`.
- Produces: `sv_module_spec_emit(ctl)` (internal): recomputes the findings for the cards in the store, sets `ctl$spec_code_rv(sv_spec_code(...))`, and `ctl$emit("sideview_spec_update", sv_spec_payload(..., code = FALSE))`. Called on start, after `sv_proxy_add/replace/remove`, and after `sv_set_spec()`. In the `sideview_ready` observer, queued `sideview_spec_update` messages are dropped (as `sideview_cdisc_update` is) and one fresh update is sent after the cards. The notice is sent once.
- The proxy returned by `sideviewServer()` gains `spec_code = ctl$spec_code_rv`; `sideviewProxy()` exposes it the same way as `pointblank_code`.
- Produces: `sv_set_spec(proxy, spec) -> proxy` (exported, invisible): `spec = NULL` clears it (badges go, `spec_code()` is `""`); a read error becomes a `sideview_toast`, and the old spec stays.
- `spec_load_request` is not registered in a module. `sv_parse_snapshot()` is unchanged: a snapshot carrying `spec_code` does not change `$spec_code()`.

- [ ] **Step 1: Write the failing tests** in `test-module.R` (follow its `testServer` pattern for `sideviewServer`):
  - With `spec = s` and a `dm` card: after `sideview_ready`, one `sideview_spec_update` with `ns`, findings for `dm`, and no `code`; `proxy$spec_code()` parses and names `DM`.
  - `sv_add_card()` of an `ae` card sends an update whose `cards` includes the new id; `sv_remove_card()` sends one without it.
  - `sv_set_spec(proxy, NULL)` sends `spec: NULL` and `spec_code()` becomes `""`; `sv_set_spec(proxy, "no-such.xlsx")` sends a toast and keeps the old findings.
  - A snapshot with `spec_code = "x"` leaves `spec_code()` unchanged; `input$spec_load_request` has no observer (setting it sends nothing).
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh 'module'`. Expected: FAIL.
- [ ] **Step 3: Implement**; roxygen for `sv_set_spec()` (`@export`) and the `spec` / `spec_code()` docs on `sideviewServer()`; `devtools::document()`.
- [ ] **Step 4: Run** `'module'` and `'spec'`. Expected: PASS; 0 bare LF in `R/module.R`.
- [ ] **Step 5: Commit** `feat: spec check in module mode`.

### Task 9: Badge, issue list and inspector block (canvas and list view)

**Files:**
- Modify: `inst/www/sideview.js` (the engine: `this.spec`/`this.specCards` in the constructor; `setSpec()` and `renderSpecBadge(meta)` beside `setCdiscTags()`/`renderCdiscBadge()` ~8190-8230; read `script.sideview-spec` where `script.sideview-state` is read ~8290; `options.spec` in the widget start-up; `self.onMessage('sideview_spec_update', ...)` beside `sideview_cdisc_update` ~10671; `specBlockHtml()` under the Rules block in `renderInspector()`), `inst/www/sv-listview.js` (badge text in the card row; a Spec block beside `_rulesHosts` ~630), `inst/www/sideview.css` (`sideview-badge-spec`, `sv-spec-*`, tokens only), `tests/testthat/test-theme.R` (the issue badge colour pair, if the test lists pairs)
- Test: `tests/testthat/test-spec-browser.R` (new, chromote, `NOT_CRAN=true`; follow `test-rules-browser.R`)

**Interfaces:**
- Consumes: the `sideview_spec_update` payload (Task 7).
- Produces: `SideviewEngine.prototype.setSpec(payload)`: keeps `spec`/`cards`/`code`, redraws every badge, the inspector, the list view and the Spec check view (Task 10's `renderSpecCheck()`, when it exists); shows `payload.notice` with `showToast(text, 'warning')`. An unknown card id is ignored.
- Badge (a `<button type="button">` after the CDISC badge in the card header): `Spec: ok`, `Spec: 1 issue` / `Spec: <n> issues`, `Spec: no match`, `Spec: not checked` (state `error`, `title` = message), `Spec: not available` (`unavailable`, `title` = the notice). No spec, no badge. Classes `sideview-badge sideview-badge-spec` plus `sv-spec-ok` / `sv-spec-issues` / `sv-spec-none`; the issue state uses `--sv-danger-text` on the badge background (WCAG >= 4.5:1 in both themes). `aria-label` = the badge text plus `, open spec issues`. A click (or Enter/Space) calls `openSpecCheck(cardId)` (Task 10; until then it is a no-op).
- `specBlockHtml(cardId, column)` in the Inspect tab under the Rules block (and the same text in the list view's column section): heading `Spec`; then one of: `Codelist <CODELIST>: <n> value(s) not allowed: "<v1>", "<v2>"... (<n> row(s))`; `Extra (not in the spec)`; `Several codelists (value-level), not checked`; `In the spec, codelist <CODELIST>`; `In the spec`. No block when the card has no match or there is no spec. All table text via `textContent` or the file's escape helper.

- [ ] **Step 1: Write the failing browser tests** in `test-spec-browser.R` (skip as `test-rules-browser.R`; real input via `b$Input$dispatchMouseEvent`): a widget page from `sideview_widget(dm = d, ae = a, xx = mtcars, spec = s)` saved with `save_sideview()` and opened in chromote:
  - the `dm` header shows `Spec: 2 issues` with the danger class, `ae` shows `Spec: ok`, `xx` shows `Spec: no match`; no badge without `spec`.
  - Selecting `dm`'s `SEX` column in the inspector shows the codelist line with `"Mlae"` and `(1 row)`; an extra column shows `Extra (not in the spec)`; a value `<b>x</b>` shows as text.
  - In the list view (`view = "list"`) the `dm` row shows the same badge text and the column section shows the same Spec line.
  - A notice payload shows one warning toast.
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh 'spec-browser'`. Expected: FAIL.
- [ ] **Step 3: Implement**; `node --check inst/www/sideview.js` and `node --check inst/www/sv-listview.js`.
- [ ] **Step 4: Run** `'spec-browser'`, `'theme'`, `'rules-browser'` and `'layout-browser'`. Expected: PASS; 0 bare LF in the three CRLF files.
- [ ] **Step 5: Commit** `feat: spec badge, issue list and inspector block`.

### Task 10: The Spec check (metacore) view and Load spec...

**Files:**
- Modify: `inst/www/sideview.js` (a `Spec check (metacore)` toggle beside `Validation rules (pointblank)` ~5524, shown when a spec payload exists or in the gadget; `renderSpecCheck()` modelled on `renderPointblank()` ~6257; actions `show-spec-check`, `copy-spec`, `insert-spec`, `load-spec` beside `copy-pb`/`insert-pb` ~2780; `openSpecCheck(cardId)`), `inst/www/sv-listview.js` (section `{ key: 'spec', title: 'Spec check' }` after `pointblank` ~28, filled by `renderSpecCheck()`), `inst/www/sideview.css`, `CLAUDE.md` (the `?` dialog is unchanged: no new shortcut)
- Test: `tests/testthat/test-spec-browser.R`

**Interfaces:**
- Consumes: `this.spec` from Task 9.
- The view, top to bottom: `Spec: <label>`; per matched card (card order) a section titled `<card> -> <DATASET>` listing `Missing: ...`, `Extra: ...`, the key problem (`Keys missing: ...` or `<n> rows share a key (<keys>)`, or `No keys in the spec`), each codelist line as in Task 9, and `Not checked: <VAR> (several codelists)`; or `No issues`; then the unmatched cards in one line `No dataset in the spec: a, b`. Then the script block, only when `payload.code` is a string: the code with Copy, and Insert in the gadget (`sendToR('inject_script', {code})` as `insert-pb` does). With no spec: `No spec. Pass spec = to sideview() or use Load spec...` (the gadget), or `No spec.` elsewhere.
- `openSpecCheck(cardId)` opens the drawer on this view and scrolls that card's section into view with focus on its heading.
- `Load spec...` button in the view header only when `isGadget()` and `data-sv-file-dialog="r"`; it sends `spec_load_request` (`Date.now()`), or shows `The R session is not connected.`.

- [ ] **Step 1: Write the failing browser tests** (add to `test-spec-browser.R`):
  - Widget without `spec_code`: clicking `dm`'s badge opens the view on `dm`'s section listing the missing variable and `"Mlae"`; there is no code block and no Load spec... button.
  - Widget with `spec_code = TRUE`: the code block shows text starting `# Spec check:` and Copy puts it on the clipboard (read through the page as `test-pointblank-browser.R` does).
  - A gadget app in chromote (the pattern `test-pointblank-browser.R` uses for the gadget, with `data-sv-file-dialog="r"`): the view shows Copy, Insert and Load spec...; clicking Load spec... sends `spec_load_request` (check through the test's input recorder).
  - The list view's `Spec check` section lists the same lines.
- [ ] **Step 2: Run** `sh /c/src/chk-0120/t.sh 'spec-browser'`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement**; `node --check` both JS files.
- [ ] **Step 4: Run** `'spec-browser'`, `'pointblank-browser'`, `'layout-browser'`. Expected: PASS; 0 bare LF.
- [ ] **Step 5: Commit** `feat: Spec check (metacore) view and Load spec`.

### Task 11: Docs, version and full verification

**Files:**
- Modify: `DESCRIPTION` (`Version: 0.15.0`), `NEWS.md` (a `# sideview 0.15.0` section above 0.14.0: the spec check, readers, `sv_spec_map()`, the three places the script goes), `README.md` (one Key Features line for the spec check, beside the Validation rules line; no inline `pkg::fn` code spans in root `.md` files), `_pkgdown.yml` (`sv_spec`, `sv_spec_map`, `sv_spec_check`, `sv_set_spec` in the reference index), `CLAUDE.md` (an architecture line for `R/spec.R`, `R/spec_read.R`, `R/spec_code.R`; the spec rules: computed in R, no JS twin, script only in gadget / widget `spec_code = TRUE`), `MEMORY.md` (change-log entry; the roadmap row says E5 built), `man/`
- Test: whole suite

- [ ] **Step 1: Run** `Rscript -e "devtools::document()"` and `Rscript -e "pkgdown::check_pkgdown()"`. Expected: no missing topics.
- [ ] **Step 2: Run** the whole suite: `NOT_CRAN=true` `devtools::test()` through a script file. Expected: 0 failures (record the counts).
- [ ] **Step 3: Run** `devtools::check()` through a script file. Expected: 0 errors, 0 warnings; any note matches main's.
- [ ] **Step 4: Check** 0 bare LF in every CRLF file touched on the branch (`git diff --name-only main...HEAD`), and `git status` shows no `_problems/` or `_snaps` noise.
- [ ] **Step 5: Commit** `docs: E5 spec check, 0.15.0`.

After the build: the final whole-branch review (most capable model), then the user's RStudio checks (design section 7) before any PR.
