# Write a Quarto report of how tables were joined

Writes a `.qmd` that explains the steps taken, shows the code, the join
checks and what each table holds, so a colleague who has never used
sideview can read it. When Quarto is found (on the `PATH`, or the copy
bundled with RStudio) an HTML copy is rendered too. The report never
runs the code in it, and Quarto is not installed or downloaded.

## Usage

``` r
sv_report(
  tables,
  steps = character(),
  code = "",
  joins = list(),
  file = "sideview-report.qmd",
  render = TRUE,
  report_rows = 0,
  report_hide = character(),
  cdisc = "auto"
)
```

## Arguments

- tables:

  A named list of data frames (or lazy tables).

- steps:

  A character vector, one sentence per step.

- code:

  The R code of the pipeline, as one string (`""` for none).

- joins:

  A list of joins, each
  `list(left, right, by = list(list(left, right)), type)`.

- file:

  Where to write the `.qmd`.

- render:

  Also render HTML when Quarto is found.

- report_rows:

  How many rows of each table to show, 0 (the default) to 20.

- report_hide:

  `"card.column"` names shown as `[hidden]` in the sample rows.

- cdisc:

  As for
  [`sv_codebook()`](https://lauyeehow1986-hub.github.io/sideview/reference/sv_codebook.md).

## Value

Invisibly, `list(qmd, html, note)`: the paths (`html` is `NULL` when not
rendered) and why there is no HTML.

## Details

By default only names, types and counts are written, no table values.
Set `report_rows` to show the first rows of each table, and
`report_hide` to blank some columns.

## Examples

``` r
f <- tempfile(fileext = ".qmd")
sv_report(list(mtcars = mtcars), steps = "Look at mtcars", file = f, render = FALSE)
```
