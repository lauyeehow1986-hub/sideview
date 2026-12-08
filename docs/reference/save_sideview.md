# Save Sideview Widget to a Standalone HTML File

Exports a `sideview` htmlwidget or table objects to a self-contained
HTML file with all styles, fonts, and JavaScript embedded.

## Usage

``` r
save_sideview(
  widget,
  file,
  selfcontained = TRUE,
  title = "Sideview",
  background = "white",
  max_rows = 5000,
  cdisc = "auto",
  view = getOption("sideview.view", "canvas"),
  code_style = NULL,
  spec = NULL,
  spec_code = FALSE,
  ...
)
```

## Arguments

- widget:

  A `sideview` htmlwidget object, or tabular data objects that can be
  converted to one via
  [`sideview_widget`](https://lauyeehow1986-hub.github.io/sideview/reference/sideview_widget.md).

- file:

  Path to the output HTML file (e.g. `"report.html"`).

- selfcontained:

  Logical; whether to produce a standalone HTML file with all CSS and
  JavaScript dependencies inlined. Defaults to `TRUE`.

- title:

  HTML title for the output page. Default `"Sideview"`.

- background:

  Background color for the document body. Default `"white"`.

- max_rows:

  Row cap used when `widget` is table data rather than a widget (see
  [`sideview_widget()`](https://lauyeehow1986-hub.github.io/sideview/reference/sideview_widget.md);
  default 5000). A widget you built yourself keeps the cap it was built
  with.

- cdisc:

  CDISC awareness when `widget` is table data (see
  [`sideview_widget()`](https://lauyeehow1986-hub.github.io/sideview/reference/sideview_widget.md)).
  A widget you built yourself keeps its own setting.

- view:

  Starting view when `widget` is table data (see
  [`sideview_widget()`](https://lauyeehow1986-hub.github.io/sideview/reference/sideview_widget.md)).
  A widget you built yourself keeps its own.

- code_style:

  `NULL` (default) keeps the widget's own style (`"dplyr"` for table
  data); `"dplyr"` or `"pharmaverse"` sets it (see
  [`sideview_widget()`](https://lauyeehow1986-hub.github.io/sideview/reference/sideview_widget.md)).
  A workspace the widget carries that records a style still wins in the
  browser.

- spec, spec_code:

  Spec check when `widget` is table data (see
  [`sideview_widget()`](https://lauyeehow1986-hub.github.io/sideview/reference/sideview_widget.md)).
  A widget you built yourself keeps its own.

- ...:

  Additional arguments passed to
  [`htmlwidgets::saveWidget()`](https://rdrr.io/pkg/htmlwidgets/man/saveWidget.html).

## Value

The normalized path to the saved file (invisibly).

## Examples

``` r
# \donttest{
out <- tempfile(fileext = ".html")
save_sideview(mtcars, file = out)
unlink(out)
# }
```
