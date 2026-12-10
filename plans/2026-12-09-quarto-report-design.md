# Quarto report export: design (draft for approval, 2026-12-09)

## Why
A canvas of joined tables is hard to hand over. The user wants a report that opens in RStudio and
that a colleague who has never used sideview can read: what the tables are, how they were joined,
how well the joins matched, and the code.

## Goals
- One button (gadget) and one function (`sv_report()`) write a `.qmd`: a heading and one plain
  sentence per pipeline step, the step's R code, the join check (matched and unmatched rows), and a
  summary of each table (rows, columns, types, missing counts).
- If Quarto is found, also render a self-contained HTML copy next to it. Without Quarto the `.qmd`
  is still written and the user is told why there is no HTML.
- Works from the gadget, the widget and a module (module: the file is offered as a download, as the
  codebook is).

## Sample rows (opt-in)
- `report_rows = 0` on `sideview()`, `sideview_widget()`, `sideviewServer()` and `sv_report()`: the number
  of first rows of each table to show (0 to 20, more is cut to 20; a lazy table shows its preview rows).
- `report_hide = character()`: `"card.column"` names left out of those rows (shown as `[hidden]`), for
  identifying columns. A name that matches nothing warns once, as `ai_values` does.
- Set in R only, like `ai_values`: a module's browser can never ask for rows. The report says on its first
  page how many rows it shows and which columns it hid, so a reader knows what they are looking at.
- With rows on, the user is told in the save toast that the file contains data rows.

## Non-goals and anti-goals
- No table rows by default: names, types and counts only. A report is shared with people the data
  owner did not choose, so rows are an opt-in (below), never on by themselves.
- The render never runs the generated code: the code is a plain ```r block, not a {r} chunk, so Quarto starts no R at all. Nothing is read from the
  user's session at render time, so a colleague can render it, and a module client cannot cause R
  to execute anything.
- Quarto is not a dependency: found at run time (`Sys.which("quarto")`, then the copy bundled with
  RStudio), never installed by the package, no network.

## Approaches considered
1. Plain `.qmd` with the code only: smallest, but a colleague reads R to follow it.
2. `.qmd` with a sentence, the code and the check results per step (chosen).
3. Option 2 plus a rendered HTML copy when Quarto is present (chosen, as an addition to 2).

## How it fits the code (twin rule)
- The step sentences and code come from `SideviewPipeline` in the browser (the only source of
  generated code). The join check and table summaries have R twins (`sv_join_diagnostics()`,
  `sv_column_profile()`) and JS twins. The report is composed from one structure `{steps, joins,
  tables}` sent by the client, so the gadget and widget share one writer.
- The writer is pure R (`sv_report_qmd(report)`), unit-tested without a browser; every generated
  chunk must `parse()`.
- New Shiny input `report_export` and message `sideview_report_saved`, both added to the lists in
  CLAUDE.md. In a module the input is accepted (it writes a file, runs nothing) and the file text
  goes to the browser as for the codebook.

## Left to the builder
- Wording of the step sentences; the report's file name and default folder (as the codebook does:
  save dialog in RStudio, else `getwd()`).
- Where the button sits (Pipeline drawer, next to Copy).

## My calls (change any of them)
- Counts only unless `report_rows` is set; cap 20 rows; `report_hide` for identifying columns.
- The code is never a {r} chunk (a chunk makes Quarto start R, which fails on a machine with mismatched or no R).
- Quarto lookup: `Sys.which("quarto")`, then RStudio's bundled `quarto/bin`.
