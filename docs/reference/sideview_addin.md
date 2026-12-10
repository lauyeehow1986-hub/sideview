# RStudio Addin for Sideview

Automatically discovers tabular datasets in the user's active
environment and launches the Sideview interactive multi-table canvas
gadget.

## Usage

``` r
sideview_addin(
  env = .GlobalEnv,
  viewer = sv_default_viewer(),
  run = interactive(),
  ai_values = FALSE,
  report_rows = 0,
  report_hide = character()
)
```

## Arguments

- env:

  Environment to search for tables, and where **Run in R** stores its
  result (defaults to `.GlobalEnv`, where RStudio addins run).

- viewer:

  Shiny viewer gadget display mode, or character shorthand (`"browser"`,
  `"dialog"`, or `"pane"`). Default is
  [`shiny::dialogViewer()`](https://rdrr.io/pkg/shiny/man/viewer.html)
  (width 1400, height 900) in RStudio,
  [`shiny::browserViewer()`](https://rdrr.io/pkg/shiny/man/viewer.html)
  in Positron (it has no dialog viewer; `"dialog"` there also opens the
  browser, with one message) and
  [`shiny::paneViewer()`](https://rdrr.io/pkg/shiny/man/viewer.html)
  elsewhere.

- run:

  Logical indicating whether to execute the gadget. Default
  [`interactive()`](https://rdrr.io/r/base/interactive.html).

- ai_values:

  As for
  [`sideview()`](https://lauyeehow1986-hub.github.io/sideview/reference/sideview.md).

- report_rows:

  How many rows of each table the report may show, 0 (the default)
  to 20. Zero writes names, types and counts only. Set in R only: the
  browser cannot change it.

- report_hide:

  `"<card name>.<column>"` names shown as `[hidden]` in the report's
  sample rows. Set in R only.

## Value

Result of `sideview(...)`, invisibly when the gadget was run.
