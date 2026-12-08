# Sideview User Interface

Builds the complete 2D infinite canvas user interface for Sideview,
containing the draggable table cards, panzoom canvas, SVG connector
overlay, action drawer, and natural language AI bar with all HTML
dependencies attached.

## Usage

``` r
sideview_ui(
  cards = list(),
  title = "Sideview Canvas",
  gadget = FALSE,
  theme = "auto",
  state = NULL,
  view = getOption("sideview.view", "canvas"),
  access = getOption("sideview.access", FALSE),
  code_style = c("dplyr", "pharmaverse"),
  spec_payload = NULL
)
```

## Arguments

- cards:

  A `sideview_card` object, a list of `sideview_card` objects, or
  tabular objects to be normalized.

- title:

  Display title for the application toolbar. Default is "Sideview
  Canvas".

- gadget:

  If `TRUE`, add Done and Cancel buttons to the toolbar (used by
  [`sideview()`](https://lauyeehow1986-hub.github.io/sideview/reference/sideview.md)).

- theme:

  `"auto"`, `"light"`, `"dark"`, an
  [`sv_theme()`](https://lauyeehow1986-hub.github.io/sideview/reference/sv_theme.md)
  or a
  [`bslib::bs_theme()`](https://rstudio.github.io/bslib/reference/bs_theme.html).
  See
  [`sv_theme()`](https://lauyeehow1986-hub.github.io/sideview/reference/sv_theme.md).

- state:

  Optional saved workspace to restore on load (see
  [`sideview()`](https://lauyeehow1986-hub.github.io/sideview/reference/sideview.md)).

- view:

  Starting view: `"canvas"` (default) or `"list"` (see
  [`sideview()`](https://lauyeehow1986-hub.github.io/sideview/reference/sideview.md)).

- access:

  `TRUE` starts with the Accessible canvas switch on (default
  `getOption("sideview.access", FALSE)`); the switch in the `?` list is
  remembered in the browser and wins.

- code_style:

  `"dplyr"` (default) or `"pharmaverse"`: the starting style of the
  generated code (see
  [`sideview()`](https://lauyeehow1986-hub.github.io/sideview/reference/sideview.md)).
  A workspace state, with or without a recorded style, sets the style,
  and one without a style loads as `"dplyr"`: `code_style` is only the
  starting style when no `state` is applied.

- spec_payload:

  Internal: the spec check results
  [`sideview()`](https://lauyeehow1986-hub.github.io/sideview/reference/sideview.md)
  embeds for the canvas (`NULL`, the default, embeds none). Pass `spec`
  to
  [`sideview()`](https://lauyeehow1986-hub.github.io/sideview/reference/sideview.md)
  instead.

## Value

A `shiny.tag.list` UI definition.
