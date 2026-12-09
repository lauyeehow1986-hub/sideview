# Quarto report export Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One button (gadget, module, widget) and one function, `sv_report()`, write a `.qmd` that a colleague who has never used sideview can read, and render an HTML copy when Quarto is found.

**Ruling (differs from the spec):** the pipeline composes one chain, so there is no code per step. The report lists the steps as numbered sentences, then shows the composed code once in a `Code` section.

**Architecture:** A pure R writer `sv_report_qmd(model)` turns one list (the "report model") into `.qmd` text. R builds the model from the card store for the gadget and module (counts, join checks and sample rows come from R; step sentences and code come from the browser). The widget has no R, so `SideviewPipeline.reportQmd(model)` in sv-pipeline.js is a byte-equal twin that downloads the text. Rendering is `quarto render` through `system2()`, found at run time, never required.

**Tech Stack:** R (testthat, shiny), plain JS (sv-pipeline.js, sideview.js), Quarto 1.6 (optional, run time only).

**Spec:** plans/2026-12-09-quarto-report-design.md

## Global Constraints

- Counts only by default: names, types and counts. Rows only when `report_rows` is 1 to 20 (default `0`, more is cut to `20`); `report_hide = character()` of `"card.column"` names show as `[hidden]`; a name matching no column warns once.
- `report_rows` and `report_hide` are set in R only (`sideview()`, `sideview_widget()`, `sideviewServer()`, `sv_report()`), never taken from the browser.
- Chunks are `eval: false`; the render never runs generated code and reads nothing from the user's session.
- Quarto is found at run time: `Sys.which("quarto")`, then RStudio's bundled `quarto/bin`; never installed by the package, no network, never in `Imports`.
- Whatever the browser or the data supplies (step text, code, table and column names, values) is written so that rendering the file cannot run it: no inline `` `r ` ``, no `{{< >}}` shortcodes, no raw HTML, no code fence broken out of.
- With rows on, the save toast says the file contains data rows; the report's first page states the row count and the hidden columns.
- Module mode is an untrusted client: `report_export` writes a file and runs nothing; the file text goes to the browser like the codebook's (`sideview_report_saved` carries `ns`).
- Generated R code in a report must `parse()`. New Shiny input `report_export` and message `sideview_report_saved` are added to CLAUDE.md's lists. CRLF line endings in every file touched. Icons inline SVG only; CSS uses `--sv-*` tokens.
- Version 0.17.0 (new section in NEWS.md), `Suggests` unchanged.

## Review Focus

- A step text, column name or cell value holding `` `r system("...")` ``, `{{< include x >}}`, `<script>` or a line of three backticks: the file must not run, include or break out (Task 1 test).
- A table with zero columns, zero rows, or a column of all NA: the report still writes and says so, no crash (Task 2 test).
- `report_hide` naming a column that does not exist, or two cards sharing a name: one warning, no values leak (Task 2 test).
- No Quarto found, or `quarto render` fails: the `.qmd` is kept and the message says why there is no HTML (Task 2 test with a fake `quarto` that exits 1).
- A lazy (arrow/duckdb) card with rows on: only its 50 preview rows appear, the table is never collected (Task 2 test).

---

### Task 1: The writer, `sv_report_qmd()`

**Files:**
- Create: `R/report.R`
- Test: `tests/testthat/test-report.R`

**Interfaces:**
- Produces: `sv_report_qmd(model) -> character(1)` (LF, ends with one newline). `model` is a list: `title` (string), `date` (string, passed in, never read from the clock), `steps` (character vector of sentences), `code` (string, may be `""`), `joins` (list of `list(label, summary)`; `summary` is one line such as `1:m · 75% of patients matched · 4 rows`, or `error: <text>`), `tables` (list of `list(name, rows, cols, columns = list(list(name, type, n_missing, n_distinct)))`), `rows_shown` (integer, 0 default), `hidden` (character), `samples` (list of `list(name, header = character, rows = list of character vectors)`, empty when `rows_shown` is 0).
- Produces: `sv_report_text(x) -> character(1)`, the prose escaper used for every string that is not code: `&` `<` `>` become entities, `` ` `` becomes `&#96;`, `{` becomes `&#123;`, `|` becomes `&#124;` and newlines become a space.

- [ ] **Step 1: Write the failing tests** in `test-report.R`:
  - `sv_report_text()` turns `` "`r 1+1` {{< include a >}} <b>x</b> a|b" `` into a string containing none of `` ` ``, `{`, `<`, `|` (`expect_false(grepl("[`{<|]", out))`).
  - `sv_report_qmd()` of a model with one join step, two tables and code `"patients |> left_join(visits)"` has, in order, the YAML header (`title:`, `format:` with `html:` `embed-resources: true` and `toc: true`), `## What this report shows`, `## Steps`, `## Code`, `## Join checks`, `## Tables`; the code chunk starts `` ```{r} `` followed by `#| eval: false`; `expect_parses(code)` on the chunk body.
  - Injection (Review Focus 1): a step `` "`r system('calc')` {{< include secret.qmd >}}" `` and a code string containing a line of ```` ``` ```` give a file where every code chunk's fence is longer than any backtick run inside it, no line starts with `{{<`, and `grepl("`r ", qmd, fixed = TRUE)` is false outside the code chunk.
  - Title with a double quote and a colon is written as a YAML string that `yaml::yaml.load()` reads back unchanged (use `requireNamespace("yaml")` skip guard).
  - With `rows_shown = 0` the text has no `## Sample rows`; with `rows_shown = 3` and one `samples` entry it has that section, a pipe table with `[hidden]` cells kept as given, and the first-page sentence `Shows the first 3 rows of each table` plus `Hidden columns: patients.name`.
  - A model with no steps writes `No steps were added.` under Steps and omits the Code section's chunk.

- [ ] **Step 2: Run to verify failure:** `& "C:\Program Files\R\R-4.5.2\bin\Rscript.exe" -e "devtools::test(filter='report')"`. Expected: FAIL, `could not find function "sv_report_qmd"`.

- [ ] **Step 3: Implement `sv_report_text()` and `sv_report_qmd(model)` in `R/report.R`.** Internal, `@noRd`. The fence is `strrep("`", max(3, longest backtick run in code + 1))`. Cells in pipe tables go through `sv_report_text()`. The YAML title is written with `jsonlite::toJSON(title, auto_unbox = TRUE)` (a JSON string is valid YAML). Table order and section names are exactly those in Step 1; wording of the plain sentences is the builder's, one short sentence each, no jargon.

- [ ] **Step 4: Run to verify pass:** same command. Expected: PASS.

- [ ] **Step 5: Commit** `feat: write a Quarto report from a report model`.

### Task 2: The model, `sv_report()` and rendering

**Files:**
- Modify: `R/report.R`
- Modify: `_pkgdown.yml` (add `sv_report` under the reference group that holds `sv_codebook`)
- Test: `tests/testthat/test-report.R`

**Interfaces:**
- Consumes: `sv_report_qmd()` (Task 1); `sv_join_diagnostics(x, y, by, x_name, y_name, rule)` and `describeDiagnostics`' R equivalent (write the one-line summary in R as `sv_join_summary(d, type, x_name)`, same text as `describeDiagnostics()` in sv-pipeline.js); `sv_codebook()`'s per-column fields (`type`, `n_missing`, `n_distinct`); `sv_preview_table()` for lazy cards.
- Produces: `sv_report_args(report_rows, report_hide) -> list(rows, hide)` (rows an integer 0-20, `hide` a unique character vector; anything else is an error naming the argument, as `sv_ai_values_arg()` does); `sv_report_model(cards, steps, code, joins, rows, hide, title, date) -> model` where `cards` is the card list (as `card_store$all()` gives); `sv_quarto_path() -> character(1)` (`""` when none); `sv_report_render(qmd) -> list(html = path or NULL, note = string or NULL)`; exported `sv_report(tables, steps = character(), code = "", joins = list(), file = "sideview-report.qmd", render = TRUE, report_rows = 0, report_hide = character(), cdisc = "auto") -> invisible(list(qmd, html, note))` with roxygen and an example that sets `render = FALSE`.

- [ ] **Step 1: Write the failing tests:**
  - `sv_report(list(patients = pts, visits = vis), steps = "left join visits on pid", code = "patients |> left_join(visits, by = 'pid')", joins = list(list(left = "patients", right = "visits", by = list(list(left = "pid", right = "pid")), type = "left_join")), file = tmp, render = FALSE)` writes the file; the Tables section lists each column with its type and missing count; the Join checks section holds the summary from `sv_join_diagnostics()` (compare to `sv_join_summary()` of a direct call).
  - Default: no value from the tables appears in the file (`expect_false(any(vapply(unique(pts$name), grepl, NA, qmd, fixed = TRUE)))`).
  - `report_rows = 3, report_hide = "patients.name"`: three rows per table, the `name` cells are `[hidden]`, no real name is in the file; `report_rows = 99` shows 20 (use a 30-row table).
  - Review Focus 2: a zero-column table, a zero-row table and an all-NA column write without error and say `No columns.`, `No rows.`, `All values are missing.`.
  - Review Focus 3: `report_hide = "patients.nope"` gives exactly one warning naming it; two cards named alike give one warning and no sample rows for that name.
  - Review Focus 5: a duckdb-backed card (reuse the fixture helper from `test-lazy.R`, skip without duckdb) with `report_rows = 5` shows 5 rows and the code never calls `collect()` on the full table (the test counts rows sent through a wrapper as `test-lazy.R` does, or at least asserts the sample has 5 rows and `dims` is unchanged).
  - `sv_report_args(-1, character())` and `sv_report_args(NA, "a")` error mentioning `report_rows`; `sv_report_args(2, c("a", "a"))$hide` is `"a"`.
  - Review Focus 4: put a fake `quarto` script that exits 1 first on `PATH` (use `withr::local_path`); `sv_report(..., render = TRUE)` keeps the `.qmd`, returns `html = NULL` and a note containing `Quarto`. With no `quarto` anywhere and the RStudio lookup stubbed to `""`, the note says Quarto was not found and the `.qmd` is still there.
  - If `sv_quarto_path()` is non-empty on this machine and `NOT_CRAN=true`, a real render of a small report gives an `.html` file that exists and contains the table name (skip otherwise).

- [ ] **Step 2: Run to verify failure:** `devtools::test(filter='report')`. Expected: FAIL, `could not find function "sv_report"`.

- [ ] **Step 3: Implement** the five functions in `R/report.R`. `sv_quarto_path()`: `Sys.which("quarto")`, then the `quarto/bin` folder next to `Sys.getenv("RSTUDIO_PANDOC")` (RStudio's bundled copy), then the fixed `C:/Program Files/RStudio/resources/app/bin/quarto/bin/quarto.exe` on Windows. `sv_report_render()` runs `system2(quarto, c("render", shQuote(qmd), "--to", "html"), stdout = FALSE, stderr = TRUE)` with `working directory = dirname(qmd)` and returns the html path only when the exit status is 0 and the file exists; otherwise the note holds the first stderr line. Table facts come from `sv_column_profile()`'s `n_missing` and `n_distinct`, so no extra scan code. Sample cells are formatted with `format()` and `NA` as `""`.

- [ ] **Step 4: Run to verify pass**, then `Rscript -e "devtools::document()"` and `Rscript -e "pkgdown::check_pkgdown()"`. Expected: PASS, no pkgdown error.

- [ ] **Step 5: Commit** `feat: sv_report() writes and renders a Quarto report`.

### Task 3: Server handler and R-side options

**Files:**
- Modify: `R/app_server.R` (new `observeEvent(input$report_export, ...)` after the codebook one; thread `report_rows`, `report_hide` the way `ai_values` is threaded through `sideview_server_impl` and its callers at lines 28, 1207-1240)
- Modify: `R/sideview.R`, `R/module.R`, `R/widget.R` (new args after `ai_values`, documented, checked with `sv_report_args()` at the entry)
- Modify: `CLAUDE.md` (input and message lists)
- Test: `tests/testthat/test-module.R`, `tests/testthat/test-app.R`

**Interfaces:**
- Consumes: `sv_report_model()`, `sv_report_qmd()`, `sv_report_render()`, `sv_report_args()` (Task 2).
- Produces: Shiny input `report_export` = `{steps: [string], code: string, joins: [{left, right, by: [{left, right}], type, rule?}], render: bool}` (all browser text, never evaluated; at most 500 steps and 1e6 bytes of code, over that it is refused with an error reply). Message `sideview_report_saved` = `{path, html?, note?, rows_shown, n_tables}` in the gadget; `{qmd, filename, html: null, note?, rows_shown, n_tables}` in a module (a deployed app has no file dialog and no Quarto promise, so a module never renders); `{cancelled: true}` or `{error}`. The gadget's file dialog is `sv_choose_report_path()` (RStudio save dialog, else a new `sideview-report*.qmd` in `getwd()`, `NULL` on cancel), same shape as `sv_choose_codebook_path()`.

- [ ] **Step 1: Write the failing tests** (use the existing `testServer` patterns in those files):
  - Gadget: a `report_export` input with one step and one join writes a `.qmd` at a stubbed path (stub `sv_choose_report_path` with `testthat::local_mocked_bindings`) and the reply has `path`, `n_tables`, `rows_shown = 0`.
  - Module: the reply has `qmd` text starting `---`, `filename`, and no `path`; `render = TRUE` in the input does not call `sv_report_render` (mock it to fail the test if called).
  - `report_rows = 2` reply has `rows_shown = 2` and a toast whose text contains `data rows`; with 0 no such toast.
  - A forged input naming a card that is not in the store is ignored (no error, no table for it); steps of 501 items get `{error}`.
  - `sideview_widget(report_rows = 99)` stores `reportRows = 20` in `x$options`; `sideview(..., report_rows = "a")` errors naming `report_rows`.

- [ ] **Step 2: Run to verify failure:** `devtools::test(filter='module|app')`. Expected: FAIL.

- [ ] **Step 3: Implement** the handler (same shape as the codebook one: `tryCatch`, `dispatch_message`, `send_toast`), `sv_choose_report_path()` in `R/report.R`, the new arguments and their roxygen (`@param report_rows`, `@param report_hide`, `@inheritParams` where `ai_values` is inherited), and the CLAUDE.md entries (inputs list and messages list, one line each, including the "module never renders" and "rows set in R only" rules).

- [ ] **Step 4: Run to verify pass:** the same filter, then `Rscript -e "devtools::document()"`. Expected: PASS.

- [ ] **Step 5: Commit** `feat: report_export input and R-only report_rows, report_hide`.

### Task 4: Browser side: button, payload, widget twin

**Files:**
- Modify: `inst/www/sv-pipeline.js` (`reportQmd(model)`, exported on `SideviewPipeline`, plus `reportText(x)`)
- Modify: `inst/www/sideview.js` (button next to `export-codebook` at line 8085; `exportReport()` beside `exportCodebook()`; `onMessage('sideview_report_saved')` beside the codebook one at line 11025; shortcut-free)
- Modify: `inst/htmlwidgets/sideview.js` only if options must be passed (`reportRows`, `reportHide`)
- Test: `tests/testthat/test-report.R` (twin), `tests/testthat/gui-test-runner.js` only for the mock-DOM smoke case

**Interfaces:**
- Consumes: Task 1's model shape and Task 3's `report_export` / `sideview_report_saved`.
- Produces: `SideviewPipeline.reportQmd(model) -> string` byte-equal to `sv_report_qmd(model)`; `SideviewPipeline.reportText(s)` equal to `sv_report_text()`; engine `exportReport()`: gadget and module send `report_export` with `steps` = `pipeline.steps.filter(enabled).map(describe)`, `code` = the composed code (`""` for none, see `isNoCode()`), `joins` from the join steps, `render` = true in the gadget; the widget builds the model itself (tables from `tableSchemas()` and `cardColumns()`, join summaries from `joinDiagnostics()` + `describeDiagnostics()`, samples from the card data when `options.reportRows` > 0) and downloads `report.qmd` as the codebook does (`downloadText`).

- [ ] **Step 1: Write the failing tests:**
  - Twin: for three models (the Task 1 model, the injection model, the rows model) `run_pipeline_js("out = P.reportQmd(<model json>)")` equals `sv_report_qmd(model)` with `expect_identical`; `P.reportText(x)` equals `sv_report_text(x)` for the hostile string from Task 1.
  - Mock DOM smoke (`gui-test-runner.js` style): clicking `export-report` in a module-shaped engine calls `send('report_export', ...)` once with the enabled steps only (a disabled step is left out) and an empty `code` when there is no pipeline.
  - Widget: with `reportRows = 2` the downloaded text has two rows per table and a `[hidden]` cell for a `reportHide` column.

- [ ] **Step 2: Run to verify failure:** `devtools::test(filter='report')` and `node tests/testthat/gui-test-runner.js`. Expected: FAIL.

- [ ] **Step 3: Implement** `reportText` and `reportQmd` as the same algorithm as Task 1 (same section names, same escapes, same fence rule), the button (inline SVG `download` icon, label `Export report`, title `A report of the steps, join checks and tables, as a Quarto file`, hidden when the canvas has no tables), `exportReport()` and the message handler (toast text uses `textContent` through `showToast`; gadget success toast `Report saved to <path>` plus `, with HTML` or the note; module and widget download `report.qmd`). `node --check inst/www/sideview.js inst/www/sv-pipeline.js`.

- [ ] **Step 4: Run to verify pass:** the same two commands plus `node --check` on both files. Expected: PASS.

- [ ] **Step 5: Commit** `feat: Export report button and the browser twin of the writer`.

### Task 5: Real-browser checks, docs and notes

**Files:**
- Test: `tests/testthat/test-report-browser.R` (chromote, as `test-access-browser.R` does)
- Modify: `NEWS.md`, `DESCRIPTION` (0.17.0), `MEMORY.md`, `plans/2026-10-24-ui-qa-checklist.md`, `README.md` (one Key Features bullet, no inline `pkg::fn` code spans in root `.md` files), `docs/` (rebuilt and scrubbed per CLAUDE.md, then the Repair-links step's replacement)

**Interfaces:**
- Consumes: everything above.

- [ ] **Step 1: Write the failing browser tests** (use `timeout`; `NOT_CRAN=true`): in a module canvas of two tables with one join, a real click on the `Export report` button leads to a downloaded or received `.qmd` text (read it through `sideview_report_saved`'s effect, as the codebook browser test does) that contains the join sentence; the button is not rendered when the canvas has no tables; in the gadget shape the click sends `report_export` once (a second click while the first is open does not stack two toasts).

- [ ] **Step 2: Run to verify failure:** `$env:NOT_CRAN='true'; Rscript -e "devtools::test(filter='report-browser')"`. Expected: FAIL.

- [ ] **Step 3: Make it pass**, then the full gates: `Rscript -e "devtools::test()"` (all green, report the count), `Rscript -e "devtools::check(args = '--as-cran')"` (no new NOTE), NEWS entry (0.17.0: what it is, `report_rows` and `report_hide`, that Quarto is optional and found at run time), roxygen/man, pkgdown rebuild + scrub + link repair, MEMORY.md entry (RStudio checks left as "to do by the user": the save dialog, a real render with RStudio's Quarto, opening the HTML on a machine without sideview), QA checklist rows.

- [ ] **Step 4: Run the whole suite and read the tail.** Expected: 0 failures.

- [ ] **Step 5: Commit** `docs: NEWS, notes and site for the Quarto report (0.17.0)`. Do not push; the Opus review runs next, then the PR.
