#' Locate Sideview Web Assets Directory
#'
#' @return Absolute path to the web assets directory.
#' @noRd
find_sideview_www <- function() {
  candidates <- c(
    system.file("www", package = "sideview"),
    file.path("inst", "www"),
    file.path("..", "inst", "www"),
    file.path("..", "..", "inst", "www"),
    file.path(".", "www")
  )
  for (cand in candidates) {
    if (nzchar(cand) && dir.exists(cand)) {
      return(normalizePath(cand))
    }
  }
  system.file("www", package = "sideview")
}

#' Version String for the Bundled Web Assets
#'
#' The dependency version is part of the asset URL, so it must change whenever
#' the files do; otherwise browsers keep serving cached JS/CSS after an
#' upgrade. Package version plus a short fingerprint of the file contents.
#'
#' @param www_dir Directory holding the assets.
#' @param files Asset file names.
#' @return A version string such as `"0.2.0.1234567"`.
#' @noRd
sv_asset_version <- function(www_dir, files = c("sideview.js", "sideview.css", "sv-panzoom.js", "sv-pipeline.js", "sv-listview.js", "sv-access.js")) {
  pkg <- tryCatch(as.character(utils::packageVersion("sideview")), error = function(e) "0.0.0")
  paths <- file.path(www_dir, files)
  paths <- paths[file.exists(paths)]
  if (!length(paths)) return(pkg)
  sums <- unname(tools::md5sum(paths))
  fp <- sum(strtoi(substr(sums, 1, 6), 16L)) %% 1e7
  paste0(pkg, ".", format(fp, scientific = FALSE))
}

#' HTML Dependency for Sideview Assets
#'
#' The single `sideview-core` dependency (pan/zoom helper, engine, styles) is
#' shared by the gadget and the htmlwidget so a page never loads two copies.
#'
#' @param www_dir Directory holding the assets.
#' @return An `htmltools::htmlDependency` object.
#' @noRd
sideview_html_dependency <- function(www_dir = find_sideview_www()) {
  htmltools::htmlDependency(
    name = "sideview-core",
    version = sv_asset_version(www_dir),
    src = c(file = www_dir),
    stylesheet = "sideview.css",
    script = c("sv-panzoom.js", "sv-pipeline.js", "sv-listview.js", "sv-access.js", "sideview.js")
  )
}

#' Generate Column Header Profiling Tags
#'
#' Computes sparkline histograms for numeric columns, top category frequency
#' for categorical/factor columns, and missingness badges.
#'
#' @param col_vals A vector of column values (of a lazy card, its preview).
#' @param col The column name, for the badge's label.
#' @param na_counts `list(na, blank, pct)` of the column, as `sv_card_na()` gives it.
#' @param preview The counts are of preview rows only.
#' @return A `shiny.tag` or `NULL` representing the header profiling summary.
#' @noRd
render_col_profiling <- function(col_vals, col = "",
                                 na_counts = sv_na_pct(sv_na_counts(list(col_vals)), length(col_vals))[[1L]],
                                 preview = FALSE) {
  if (is.null(col_vals) || length(col_vals) == 0L) return(NULL)
  
  # 1. Missingness indicator (.sideview-na-badge), a button. Twin of naBadgeHtml() in sideview.js
  na_badge <- NULL
  na_cnt <- na_counts$na
  if (isTRUE(na_cnt > 0)) {
    pct <- na_counts$pct
    badge_cls <- if (isTRUE(pct > 50)) "sideview-na-badge is-high" else "sideview-na-badge"
    badge_text <- if (isTRUE(pct == 0)) "<0.1% NA" else paste0(pct, "% NA")
    title_pct <- if (isTRUE(pct == 0)) "<0.1%" else sprintf("%.1f%%", pct)
    title <- sprintf("%s missing values (%s)", plain_count(na_cnt), title_pct)
    if (isTRUE(na_counts$blank > 0)) title <- paste0(title, " + ", plain_count(na_counts$blank), " blank")
    if (preview) title <- paste0(title, ", preview rows only")
    na_badge <- htmltools::tags$button(
      type = "button",
      class = badge_cls,
      `data-action` = "na-filter",
      title = title,
      `aria-label` = sprintf("%s missing values in %s. Show these rows", plain_count(na_cnt), col),
      `aria-haspopup` = "menu",
      `aria-expanded` = "false",
      htmltools::tags$span(class = "sideview-na-pill", badge_text)
    )
  }
  
  # 2. Distribution indicator
  profile_indicator <- NULL
  if (is.numeric(col_vals)) {
    valid_vals <- col_vals[!is.na(col_vals) & is.finite(col_vals)]
    n_valid <- length(valid_vals)
    
    counts <- integer(5L)
    svg_title <- "No valid values (n=0)"
    if (n_valid > 0L) {
      min_val <- min(valid_vals)
      max_val <- max(valid_vals)
      svg_title <- sprintf("Range: [%s, %s] (n=%d)", format(min_val, digits = 3), format(max_val, digits = 3), n_valid)
      if (min_val == max_val) {
        counts[3L] <- n_valid
      } else {
        breaks <- seq(min_val, max_val, length.out = 6L)
        binned <- cut(valid_vals, breaks = breaks, include.lowest = TRUE)
        tab <- as.vector(table(binned))
        counts[seq_along(tab)] <- tab
      }
    }
    
    max_c <- max(counts)
    rect_tags <- lapply(seq_len(5L), function(i) {
      cnt <- counts[i]
      h <- if (max_c > 0L && cnt > 0L) max(1L, round((cnt / max_c) * 12L)) else 0L
      y <- 13L - h
      x <- (i - 1L) * 10L
      htmltools::tag("rect", list(
        x = x,
        y = y,
        width = 8L,
        height = h,
        rx = 1L
      ))
    })
    
    profile_indicator <- htmltools::tag(
      "svg",
      list(
        class = "sideview-sparkline",
        title = svg_title,
        viewBox = "0 0 50 14",
        width = "50",
        height = "14",
        rect_tags
      )
    )
  } else if (is.character(col_vals) || is.factor(col_vals) || is.logical(col_vals)) {
    valid_vals <- col_vals[!is.na(col_vals)]
    n_valid <- length(valid_vals)
    
    if (n_valid > 0L) {
      is_sampled <- n_valid > 25000L
      tab_vals <- if (is_sampled) valid_vals[sample.int(n_valid, 25000L)] else valid_vals
      n_tab <- length(tab_vals)
      tbl <- sort(table(as.character(tab_vals)), decreasing = TRUE)
      top_val <- names(tbl)[1L]
      top_cnt <- as.integer(tbl[1L])
      top_pct <- round(top_cnt / n_tab * 100)
      n_unique <- length(tbl)
      
      display_label <- if (nzchar(top_val)) {
        if (nchar(top_val) > 7L) paste0(substr(top_val, 1L, 6L), "\u2026") else top_val
      } else {
        '""'
      }
      
      title_str <- if (is_sampled) {
        sprintf("Top: %s (~%d%%, sampled %d/%d) | ~%d distinct", top_val, top_pct, top_cnt, n_tab, n_unique)
      } else {
        sprintf("Top: %s (%d%%, %d/%d) | %d distinct", top_val, top_pct, top_cnt, n_valid, n_unique)
      }
      
      profile_indicator <- htmltools::tags$span(
        class = "sideview-cat-profile",
        title = title_str,
        htmltools::tags$span(
          class = "sideview-cat-bar",
          style = sprintf("width: %d%%;", max(5L, min(100L, as.integer(top_pct))))
        ),
        htmltools::tags$span(
          class = "sideview-cat-label",
          sprintf("%d%% %s", top_pct, display_label)
        )
      )
    } else {
      profile_indicator <- htmltools::tags$span(
        class = "sideview-cat-profile",
        title = "All values missing",
        htmltools::tags$span(class = "sideview-cat-bar", style = "width: 0%;")
      )
    }
  }
  
  if (is.null(profile_indicator) && is.null(na_badge)) {
    return(NULL)
  }
  
  htmltools::tags$div(
    class = "col-header-profile",
    profile_indicator,
    na_badge
  )
}

# A value as the JSON text of a data- attribute: single values unboxed, NULL as null.
sv_attr_json <- function(x) as.character(jsonlite::toJSON(x, auto_unbox = TRUE, null = "null"))

# A row count as plain digits: 200000 must not become "2e+05" (the browser would read 2).
plain_count <- function(n) format(n, scientific = FALSE, trim = TRUE)

# The body rows as one block of HTML. A tag per cell makes htmltools slow down
# out of proportion as columns are added (a 400-column table took 90 s).
sv_rows_html <- function(df, col_names, n) {
  rows <- seq_len(n)
  cells <- lapply(col_names, function(col) {
    values <- df[[col]]
    # the browser reads a missing cell from data-na, not from its text ("NA" may be a value)
    missing <- logical(length(rows))
    # a declared missing value (SPSS) shows its value and is marked apart: filters go by the value
    haven <- inherits(values, "haven_labelled")
    # in a list column is.na() is TRUE for a cell that is one NA
    list_na <- is.list(values) && is.null(dim(values))
    if (list_na) list_na <- is.na(values)
    declared <- logical(length(rows))
    text <- vapply(rows, function(r) {
      val <- values[r]
      if (isTRUE(list_na[r])) {
        missing[r] <<- TRUE
        "NA"
      } else if (is.null(val) || length(val) == 0L) {
        ""
      } else if (is.list(val) || length(val) > 1L) {
        "[list]"
      } else if (haven && is.na(val) && !is.na(unclass(val))) {
        declared[r] <<- TRUE
        as.character(unclass(val))
      } else if (is.na(val)) {
        missing[r] <<- TRUE
        if (is.double(val) && is.nan(val)) "NaN" else "NA"
      } else {
        as.character(val)
      }
    }, character(1))
    open <- if (is.numeric(values)) "<td class=\"is-number\"" else "<td"
    na_attr <- ifelse(missing, " data-na=\"1\">", ifelse(declared, " data-declared-na=\"1\">", ">"))
    paste0(open, na_attr, htmltools::htmlEscape(text), "</td>", recycle0 = TRUE)
  })
  if (!n || !length(cells)) return(htmltools::HTML(strrep("<tr></tr>", n)))
  htmltools::HTML(paste0("<tr>", do.call(paste0, cells), "</tr>", collapse = "\n"))
}

#' Render a Single Card to Shiny HTML Tags
#'
#' @param card A `sideview_card` object.
#' @param index Integer index of the card on the canvas.
#' @return A `shiny.tag` element.
#' @noRd
render_card_tag <- function(card, index = 1L) {
  card_id <- card$id %||% paste0("card_", index)
  card_name <- card$name %||% paste0("Table_", index)
  card_type <- card$type %||% "grid"
  
  initial_x <- if (!is.null(card$x)) card$x else 40 + (index - 1) * 360
  initial_y <- if (!is.null(card$y)) card$y else 60 + ((index - 1) %% 2) * 50
  
  dims_text <- if (!is.null(card$dims) && length(card$dims) >= 2) {
    # thousands separators, never scientific: 200000 rows reads "200,000", not "2e+05"
    paste0(fmt_n(card$dims[1]), " \u00d7 ", fmt_n(card$dims[2]))
  } else {
    ""
  }

  # A lazy card whose whole table the server can reach is "full"; otherwise the
  # rows on the canvas are a preview of a larger table.
  is_lazy <- isTRUE(card$is_lazy)
  full <- sv_card_is_lazy(card)
  n_preview <- if (is.data.frame(card$data)) nrow(card$data) else NA_integer_
  n_table <- if (length(card$dims) >= 1L && !is.na(card$dims[1])) card$dims[1] else n_preview
  preview_only <- is_lazy && !full
  badge_title <- NULL
  if (preview_only && !is.na(n_preview) && n_table > n_preview) {
    dims_text <- sprintf("First %s of %s rows", fmt_n(n_preview), fmt_n(n_table))
    if (!sv_has_duckdb()) badge_title <- "Install duckdb to check the whole table"
  }
  
  # variable labels (a "label" attribute), once: header titles and the engine's data-col-labels
  col_labels <- if (is.data.frame(card$data)) {
    Filter(function(l) is.character(l) && length(l) == 1L && !is.na(l),
           lapply(card$data, function(x) attr(x, "label", exact = TRUE)))
  } else list()

  # Header
  header_tag <- htmltools::tags$div(
    class = "sideview-card-header",
    htmltools::tags$div(
      class = "sideview-card-title-group",
      htmltools::tags$span(class = "sideview-card-title", card_name),
      htmltools::tags$span(class = "sideview-badge sideview-badge-type", card_type),
      if (nzchar(dims_text)) htmltools::tags$span(class = "sideview-badge sideview-badge-dims", title = badge_title, dims_text)
    ),
    htmltools::tags$div(
      class = "sideview-card-actions",
      # only a data frame card has rows to filter
      if (card_type == "grid" && is.data.frame(card$data)) htmltools::tags$button(
        type = "button",
        class = "sideview-icon-btn sideview-row-filter-btn",
        `data-action` = "row-filters",
        title = paste("Row filters for", card_name),
        `aria-label` = paste("Row filters for", card_name),
        `aria-haspopup` = "menu",
        `aria-expanded` = "false",
        `data-sv-icon` = "filter"
      ),
      htmltools::tags$button(
        class = "sideview-icon-btn",
        `data-action` = "maximize-card",
        title = "Maximize card",
        `aria-label` = "Maximize card",
        `data-sv-icon` = "maximize"
      ),
      htmltools::tags$button(
        class = "sideview-icon-btn",
        `data-action` = "sync-scroll",
        title = "Synchronize vertical & horizontal scrolling",
        `aria-label` = "Synchronize scrolling",
        `data-sv-icon` = "link"
      ),
      htmltools::tags$button(
        class = "sideview-icon-btn",
        `data-action` = "minimize-card",
        title = "Collapse card",
        `aria-label` = "Collapse card",
        `data-sv-icon` = "minus"
      )
    )
  )
  
  # Body
  body_content <- NULL
  if (card_type == "grid" && !is.null(card$data) && is.data.frame(card$data)) {
    df <- card$data
    col_names <- colnames(df)
    col_types <- card$col_types %||% character(0)
    na <- sv_card_na(card)
    
    # Table header
    th_tags <- lapply(col_names, function(col) {
      c_type <- col_types[col] %||% ""
      col_vals <- df[[col]]
      profile_summary <- render_col_profiling(col_vals, col, na$counts[[col]],
                                              identical(na$basis, "preview"))
      
      htmltools::tags$th(
        `data-col-name` = col,
        `data-col-type` = if (is.numeric(col_vals)) "numeric" else if (nzchar(c_type) && !is.na(c_type)) c_type else NULL,
        title = if (!is.null(col_labels[[col]])) col_labels[[col]] else if (nzchar(c_type)) sprintf("%s (%s)", col, c_type) else col,
        htmltools::tags$div(
          class = "col-header-wrap",
          htmltools::tags$div(
            class = "col-header-left",
            htmltools::tags$span(class = "sideview-col-name", col),
            if (!is.null(c_type) && !is.na(c_type) && nzchar(c_type)) {
              htmltools::tags$span(class = "sideview-col-type", paste0("(", c_type, ")"), title = paste0("Type: ", c_type))
            }
          ),
          htmltools::tags$div(
            class = "col-header-tools",
            htmltools::tags$button(class = "sideview-th-btn sideview-sort-btn", `data-action` = "sort-col", `data-col-name` = col, title = "Sort column (Asc / Desc / Reset)", `aria-label` = paste("Sort", col), `data-sv-icon` = "sort"),
            htmltools::tags$button(class = "sideview-th-btn sideview-filter-btn", `data-action` = "filter-col", `data-col-name` = col, title = "Filter column", `aria-label` = paste("Filter", col), `data-sv-icon` = "filter"),
            htmltools::tags$button(class = "sideview-th-btn sideview-inspect-btn", `data-action` = "inspect-col", `data-col-name` = col, title = "Inspect column", `aria-label` = paste("Inspect", col), `data-sv-icon` = "inspect"),
            htmltools::tags$span(class = "sideview-col-port", `data-col-name` = col, title = "Connect to map field")
          ),
          profile_summary
        ),
        htmltools::tags$span(class = "sideview-col-resizer", title = "Drag to resize column width")
      )
    })
    # Table rows (virtualized preview up to 500 rows)
    body_rows <- sv_rows_html(df, col_names, min(nrow(df), 500L))
    
    body_content <- htmltools::tags$table(
      class = "sideview-table",
      htmltools::tags$thead(htmltools::tags$tr(th_tags)),
      htmltools::tags$tbody(body_rows)
    )
  } else if (!is.null(card$widget)) {
    body_content <- htmltools::as.tags(card$widget)
  } else if (!is.null(card$html_content) && nzchar(card$html_content)) {
    body_content <- htmltools::HTML(card$html_content)
  } else {
    body_content <- htmltools::tags$div(
      class = "sideview-placeholder",
      paste("No preview available for", card_name)
    )
  }
  
  body_tag <- htmltools::tags$div(class = "sideview-card-body", body_content)
  groups <- sv_card_groups(card)
  
  htmltools::tags$div(
    class = "sideview-card panzoom-exclude",
    id = card_id,
    `data-card-id` = card_id,
    `data-card-name` = card_name,
    `data-total-rows` = if (full && !is.na(n_table)) plain_count(n_table) else if (is.data.frame(card$data)) plain_count(nrow(card$data)) else NULL,
    `data-table-rows` = if (!is.na(n_table)) plain_count(n_table) else NULL,
    `data-lazy` = if (is_lazy) card$lazy_source else NULL,
    # the rows R holds for a lazy card: checks that run on them say so (discrepancy, Auto Map)
    `data-preview-rows` = if (is_lazy && !is.na(n_preview)) plain_count(n_preview) else NULL,
    `data-code-ref` = card$code_ref,
    # a dm table's expression and keys, and where the table's rows are; JSON text
    `data-dm` = if (!is.null(card[["dm"]])) sv_attr_json(card[["dm"]]),
    `data-dm-keys` = if (!is.null(card$dm_keys)) sv_attr_json(sv_dm_keys_wire(card$dm_keys)),
    # the columns the table is grouped by, if any (generated row filters name them apart)
    `data-group-cols` = if (length(groups)) sv_attr_json(as.list(groups)),
    `data-source` = if (!is.null(card$data_source)) sv_attr_json(card$data_source),
    # a derived card (the rows behind a check count): the engine keeps it with the step that writes it
    `data-derived` = if (!is.null(card$derived)) "true" else NULL,
    # CDISC tag and variable labels for the engine (badge, header titles, inspector); JSON text
    `data-cdisc` = if (!is.null(card$cdisc)) {
      as.character(jsonlite::toJSON(sv_cdisc_wire_tag(card$cdisc), auto_unbox = TRUE, null = "null"))
    },
    `data-col-labels` = if (length(col_labels)) {
      as.character(jsonlite::toJSON(col_labels, auto_unbox = TRUE))
    },
    `data-rows-basis` = if (!is.data.frame(card$data)) NULL else if (preview_only) "preview" else "full",
    # No saved position: the engine flows these cards into a grid on load.
    `data-auto-place` = if (is.null(card$x) && is.null(card$y)) "true" else NULL,
    style = sprintf("left: %dpx; top: %dpx;", as.integer(initial_x), as.integer(initial_y)),
    header_tag,
    body_tag
  )
}

#' Sideview User Interface
#'
#' Builds the complete 2D infinite canvas user interface for Sideview,
#' containing the draggable table cards, panzoom canvas, SVG connector overlay,
#' action drawer, and natural language AI bar with all HTML dependencies attached.
#'
#' @param cards A `sideview_card` object, a list of `sideview_card` objects,
#'   or tabular objects to be normalized.
#' @param title Display title for the application toolbar. Default is "Sideview Canvas".
#' @param gadget If `TRUE`, add Done and Cancel buttons to the toolbar (used by `sideview()`).
#' @param theme `"auto"`, `"light"`, `"dark"`, an [sv_theme()] or a
#'   `bslib::bs_theme()`. See [sv_theme()].
#' @param state Optional saved workspace to restore on load (see [sideview()]).
#' @param code_style `"dplyr"` (default) or `"pharmaverse"`: the starting style of the
#'   generated code (see [sideview()]).
#'   A workspace state, with or without a recorded style, sets the style, and one without a style loads as `"dplyr"`: `code_style` is only the starting style when no `state` is applied.
#'
#' @param view Starting view: `"canvas"` (default) or `"list"` (see [sideview()]).
#' @param access `TRUE` starts with the Accessible canvas switch on (default
#'   `getOption("sideview.access", FALSE)`); the switch in the `?` list is remembered in
#'   the browser and wins.
#' @param spec_payload Internal: the spec check results [sideview()] embeds for the
#'   canvas (`NULL`, the default, embeds none). Pass `spec` to [sideview()] instead.
#'
#' @return A `shiny.tag.list` UI definition.
#' @export
sideview_ui <- function(cards = list(), title = "Sideview Canvas", gadget = FALSE, theme = "auto",
                        state = NULL, view = getOption("sideview.view", "canvas"),
                        access = getOption("sideview.access", FALSE),
                        code_style = c("dplyr", "pharmaverse"), spec_payload = NULL) {
  view <- sv_check_view(view)
  access <- sv_check_access(access)
  code_style <- match.arg(code_style)
  sv_ui_build(cards = cards, title = title, gadget = gadget, theme = theme, state = state, view = view,
              access = access, code_style = code_style, spec_payload = spec_payload)
}

# The chrome (toolbar, canvas, drawer, AI bar) behind sideview_ui() and sideviewUI().
# `ns` (a module's full input prefix, e.g. "review-") switches to embedded mode: no cards,
# no page-level rules, no buttons that run code, `data-sv-ns` and a per-container init script.
sv_ui_build <- function(cards = list(), title = "Sideview Canvas", gadget = FALSE, theme = "auto",
                        state = NULL, ns = NULL, height = NULL, view = "canvas",
                        access = getOption("sideview.access", FALSE), code_style = "dplyr",
                        spec_payload = NULL) {
  access <- sv_check_access(access)
  module <- !is.null(ns)
  normalized_cards <- if (module) list() else sv_normalize_cards(cards)
  
  # Render all card tags
  rendered_cards <- lapply(seq_along(normalized_cards), function(idx) {
    render_card_tag(normalized_cards[[idx]], index = idx)
  })
  
  # Toolbar
  toolbar_tag <- htmltools::tags$div(
    class = "sideview-toolbar",
    if (!is.null(title)) htmltools::tags$span(class = "sideview-brand", title),
    if (!is.null(title)) htmltools::tags$span(class = "sideview-toolbar-divider"),
    htmltools::tags$button(class = "sideview-btn", `data-action` = "zoom-in", title = "Zoom in (+)", `aria-label` = "Zoom in", "+"),
    htmltools::tags$button(class = "sideview-btn", `data-action` = "zoom-out", title = "Zoom out (-)", `aria-label` = "Zoom out", "-"),
    htmltools::tags$button(class = "sideview-btn", `data-action` = "zoom-reset", title = "Reset view to 100% (0)", `aria-label` = "Reset zoom", "100%"),
    htmltools::tags$button(class = "sideview-btn", `data-action` = "fit-all", title = "Fit all cards in view (F)", "Fit"),
    htmltools::tags$button(class = "sideview-btn", `data-action` = "arrange-cards", title = "Arrange cards in a grid", "Arrange"),
    htmltools::tags$span(class = "sideview-toolbar-divider"),
    htmltools::tags$button(class = "sideview-btn active", `data-action` = "toggle-snap", title = "Snap to Edge", "Snap"),
    htmltools::tags$button(class = "sideview-btn", `data-action` = "suggest-mappings", title = "Suggest Mappings across tables", "Auto Map"),
    htmltools::tags$button(class = "sideview-btn", `data-action` = "toggle-drawer", title = "Show or hide the drawer (D)", "Drawer"),
    htmltools::tags$button(class = "sideview-btn", `data-action` = "toggle-fullscreen", title = "Toggle Fullscreen Canvas", `aria-label` = "Toggle fullscreen canvas", sv_icon_slot("fullscreen"), " ", htmltools::tags$span(class = "sideview-btn-label", "Fullscreen")),
    if (isTRUE(gadget)) htmltools::tagList(
      htmltools::tags$span(class = "sideview-toolbar-divider"),
      htmltools::tags$button(class = "sideview-btn", `data-action` = "gadget-cancel",
                             title = "Close without returning code", "Cancel"),
      htmltools::tags$button(class = "sideview-btn sideview-btn-primary", `data-action` = "gadget-done",
                             title = "Close and return the generated code to R", "Done")
    )
  )
  
  # Swatch palette
  palette_tag <- htmltools::tags$div(
    class = "sideview-palette",
    role = "group",
    `aria-label` = "Highlight colour",
    htmltools::tags$span(class = "sideview-palette-label", "Highlight:"),
    lapply(c("blue", "green", "amber", "rose", "purple"), function(col) {
      label <- paste("Highlight", col)
      htmltools::tags$button(type = "button", class = paste0("sideview-swatch sideview-swatch-", col),
                             `data-color` = col, title = label, `aria-label` = label, `aria-pressed` = "false")
    }),
    htmltools::tags$button(type = "button", class = "sideview-swatch sideview-swatch-clear", `data-color` = "clear",
                           title = "Clear highlight", `aria-label` = "Clear highlight", `aria-pressed` = "false",
                           `data-sv-icon` = "close")
  )
  
  # Canvas & Viewport with SVG overlay
  canvas_tag <- htmltools::tags$div(
    class = "sideview-canvas",
    htmltools::tags$div(
      class = "sideview-viewport",
      htmltools::tags$svg(
        class = "sideview-connector-svg",
        width = "100%",
        height = "100%"
      ),
      rendered_cards
    )
  )
  
  # Action drawer
  drawer_tag <- htmltools::tags$div(
    class = "sideview-drawer collapsed",
    htmltools::tags$div(
      class = "sideview-drawer-header",
      htmltools::tags$span(class = "sideview-drawer-title", "Tidyverse Operations"),
      htmltools::tags$button(class = "sideview-icon-btn", `data-action` = "close-drawer", title = "Close drawer", `aria-label` = "Close drawer", `data-sv-icon` = "close")
    ),
    # sideview.js rebuilds this tab strip and fills the builder panes
    # (ensureDrawer), so keep the ids in sync with DRAWER_TABS there.
    htmltools::tags$div(
      class = "sideview-drawer-tabs",
      role = "tablist",
      lapply(seq_along(sv_drawer_tabs), function(i) {
        htmltools::tags$button(
          type = "button",
          class = if (i == 1) "sideview-drawer-tab active" else "sideview-drawer-tab",
          `data-tab` = names(sv_drawer_tabs)[i],
          role = "tab",
          sv_drawer_tabs[[i]]
        )
      })
    ),
    htmltools::tags$div(
      class = "sideview-drawer-content",
      htmltools::tags$div(
        class = "sideview-tab-pane sideview-pipeline-pane",
        `data-pane` = "pipeline",
        # No whitespace inside <pre>: htmltools' indentation would show as code.
        htmltools::tags$pre(
          class = "sideview-code-block",
          .noWS = c("after-begin", "before-end"),
          htmltools::tags$code(class = "sideview-code-text", "# Connect two columns to generate pipeline code")
        )
      ),
      # Builder panes are filled in by sideview.js from the cards on the canvas.
      lapply(c("filter", "arrange", "mutate", "recode", "summarise"), function(id) {
        htmltools::tags$div(
          class = paste0("sideview-tab-pane sideview-builder-pane sideview-", id, "-pane"),
          `data-pane` = id,
          style = "display: none;"
        )
      }),
      htmltools::tags$div(
        class = "sideview-tab-pane sideview-discrepancy-pane",
        `data-pane` = "discrepancy",
        style = "display: none;",
        htmltools::tags$div(class = "sideview-joincheck", `aria-live` = "polite"),
        htmltools::tags$div(
          class = "sideview-discrepancy-content",
          htmltools::tags$p(class = "sideview-drawer-desc", "Connect columns between two tables to inspect discrepancies.")
        )
      ),
      htmltools::tags$div(
        class = "sideview-tab-pane sideview-chat-pane",
        `data-pane` = "chat",
        style = "display: none;",
        htmltools::tags$div(
          class = "sideview-chat-messages",
          # it scrolls, so the keyboard must be able to reach it
          tabindex = "0", role = "log", `aria-label` = "Copilot messages",
          htmltools::tags$div(
            class = "sideview-chat-bubble sideview-chat-assistant",
            htmltools::tags$div(class = "sideview-chat-bubble-text", "Hello! I am your AI Copilot. Ask me questions about your tables, request tidyverse code, or refine an existing pipeline. I see table and column names and types, not table values (unless allowed in R with ai_values). What you type and the pipeline code are sent to the model.")
          )
        ),
        htmltools::tags$div(
          class = "sideview-chat-input-wrap",
          htmltools::tags$input(
            type = "text",
            class = "sideview-chat-input",
            placeholder = "Ask Copilot... (e.g. filter rows where age > 30)"
          ),
          htmltools::tags$button(
            class = "sideview-btn sideview-btn-primary sideview-chat-send",
            "Send"
          )
        )
      )
    ),
    htmltools::tags$div(
      class = "sideview-drawer-actions",
      if (!module) htmltools::tagList(
      htmltools::tags$button(class = "sideview-btn sideview-btn-primary", `data-action` = "inject-script", `data-r-only` = NA, title = "Insert code into active RStudio script", "Insert Script"),
      htmltools::tags$button(class = "sideview-btn", `data-action` = "send-console-exit", `data-r-only` = NA, title = "Send code to RStudio console and exit gadget to execute immediately", "Run & Exit"),
      htmltools::tags$button(class = "sideview-btn", `data-action` = "eval-env", `data-r-only` = NA, title = "Execute code immediately in active R session environment", "Run in R"),
      htmltools::tags$button(class = "sideview-btn", `data-action` = "send-console", `data-r-only` = NA, title = "Queue code to RStudio console (executes when gadget closes)", "Run Console")
      ),
      htmltools::tags$button(class = "sideview-btn", `data-action` = "copy-code", "Copy"),
      htmltools::tags$button(class = "sideview-btn sideview-btn-danger", `data-action` = "clear-operation", title = "Clear current operations, connector lines, and generated code", "Clear"),
      htmltools::tags$label(
        class = "sideview-autoclear-wrap",
        title = "Automatically clear operations after inserting into script or copying",
        htmltools::tags$input(type = "checkbox", class = "sideview-autoclear-toggle"),
        htmltools::tags$span("Auto-clear")
      )
    )
  )
  
  # Floating AI bar
  ai_bar_tag <- htmltools::tags$div(
    class = "sideview-ai-bar",
    htmltools::tags$span(class = "sideview-ai-icon", `aria-hidden` = "true", `data-sv-icon` = "sparkles"),
    htmltools::tags$input(type = "text", class = "sideview-ai-input", placeholder = "Ask AI: e.g., join patients and labs on ID, impute missing values..."),
    htmltools::tags$button(class = "sideview-ai-send", `data-action` = "send-ai", "Send")
  )
  
  # Client bootstrap script
  init_script <- if (module) {
    ns_js <- gsub("</", "<\\/", jsonlite::toJSON(ns, auto_unbox = TRUE), fixed = TRUE)
    htmltools::tags$script(htmltools::HTML(paste0("
    (function() {
      var ns = ", ns_js, ";
      function start() {
        var el = document.querySelector('[data-sv-ns=\"' + CSS.escape(ns) + '\"]');
        if (el && !el._sideviewInstance && typeof initSideview === 'function') {
          initSideview(el, { mode: 'embedded', ns: ns });
        }
      }
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', start);
      } else {
        start();
      }
    })();
  ")))
  } else htmltools::tags$script(htmltools::HTML("
    (function() {
      function start() {
        if (typeof initSideview === 'function') {
          document.documentElement.classList.add('sv-standalone');
          initSideview('.sideview-container');
          window.sideviewInitialized = true;
        }
      }
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', start);
      } else {
        start();
      }
    })();
  "))
  
  # Saved workspace, read by the engine on start-up. "</" is escaped so the
  # JSON cannot close the script element.
  state <- sv_as_state(state)
  state_tag <- if (!is.null(state)) {
    htmltools::tags$script(type = "application/json", class = "sideview-state",
                           htmltools::HTML(gsub("</", "<\\/", sv_state_json(state), fixed = TRUE)))
  }
  # Spec check results (sideview(spec =)), escaped the same way.
  spec_tag <- if (!is.null(spec_payload)) {
    spec_json <- as.character(jsonlite::toJSON(spec_payload, auto_unbox = TRUE, null = "null"))
    htmltools::tags$script(type = "application/json", class = "sideview-spec",
                           htmltools::HTML(gsub("</", "<\\/", spec_json, fixed = TRUE)))
  }

  # Complete container
  theme <- sv_resolve_theme(theme)
  container_tag <- htmltools::tags$div(
    class = paste0("sideview-container ", if (!module) "sv-standalone ", "sv-theme-", theme$mode),
    `data-sv-theme` = theme$mode,
    `data-sv-ns` = ns,
    `data-sv-view` = view,
    # the starting style of the generated code; a saved state or sideview_code_style overrides it
    `data-sv-code-style` = code_style,
    # access = TRUE (or option sideview.access): the Accessible canvas switch starts on
    `data-sv-access` = if (access) "true" else NULL,
    # option(sideview.shortcuts = FALSE): single-key shortcuts start off (a stored choice wins)
    `data-sv-shortcuts` = if (isFALSE(getOption("sideview.shortcuts", TRUE))) "false" else NULL,
    # Save/Open use RStudio's file dialog through R when there is one.
    `data-sv-file-dialog` = if (isTRUE(gadget) && sv_has_file_dialog()) "r" else NULL,
    # the gadget has an LLM behind its Copilot; a module says so with llm_fn (sideview_llm)
    `data-sv-llm` = if (isTRUE(gadget)) "true" else NULL,
    style = if (module) {
      paste(c(sv_theme_style(theme), sprintf("height: %s; position: relative", shiny::validateCssUnit(height))), collapse = "; ")
    } else {
      sv_theme_style(theme)
    },
    state_tag,
    spec_tag,
    canvas_tag,
    htmltools::tags$div(class = "sideview-topbar", toolbar_tag, palette_tag),
    drawer_tag,
    ai_bar_tag,
    init_script
  )
  
  htmltools::tagList(
    sideview_html_dependency(),
    container_tag
  )
}

# Placeholder for an inline SVG icon. The engine (sideview.js icon()/
# hydrateIcons()) fills every empty [data-sv-icon] element on start-up, so the
# icon set lives in one place and no emoji/Unicode glyphs reach the page.
sv_icon_slot <- function(name) {
  htmltools::tags$span(class = "sv-icon-slot", `aria-hidden` = "true", `data-sv-icon` = name)
}

# Drawer tabs, in order (id = label). Mirrors DRAWER_TABS in sideview.js.
sv_drawer_tabs <- c(
  pipeline = "Pipeline",
  filter = "Filter",
  arrange = "Arrange",
  mutate = "Mutate",
  recode = "Recode",
  summarise = "Summarise",
  inspect = "Inspect",
  discrepancy = "Discrepancy",
  chat = "Copilot"
)

# Validates a `view` argument: one of "canvas" / "list" (match.arg would let a length-2
# vector equal to the choices through as "canvas").
sv_check_view <- function(view) {
  if (length(view) != 1L) stop("'view' must be of length 1", call. = FALSE)
  match.arg(view, c("canvas", "list"))
}

# Validates an `access` argument: a single TRUE or FALSE.
sv_check_access <- function(x) {
  if (!is.logical(x) || length(x) != 1L || is.na(x)) stop("`access` must be TRUE or FALSE.", call. = FALSE)
  x
}
