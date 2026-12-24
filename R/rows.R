# Server-side row windows for cards larger than the HTML preview.
#
# The gadget only ships the first 500 rows of each table to the browser, so
# sorting and filtering in the browser alone would be silently wrong for larger
# tables. Instead the client asks for a window of rows under a sort/filter spec
# and these helpers answer from the full data frame, with dplyr semantics.

# Quote a string as an R string literal.
sv_r_string <- function(x) {
  x <- gsub("\\", "\\\\", x, fixed = TRUE)
  x <- gsub("\"", "\\\"", x, fixed = TRUE)
  x <- gsub("\n", "\\n", x, fixed = TRUE)
  paste0("\"", x, "\"")
}

sv_filter_ops <- c("contains", "equals", "not_equals", "gt", "gte", "lt", "lte", "is_na", "not_na")

# Table filters (row-filter presets): they test every column, so they take no column and no options.
sv_filter_table_ops <- c("any_na", "complete")

sv_filter_is_table <- function(filter) {
  op <- filter$op
  is.character(op) && length(op) == 1L && op %in% sv_filter_table_ops
}

# A filter request that cannot be answered. Its class keeps lazy_or_preview() from reading it as a
# failing table.
sv_filter_refuse <- function(message) {
  stop(structure(class = c("sv_filter_refused", "error", "condition"),
                 list(message = message, call = NULL)))
}

# A filter that cannot be applied as asked is refused: ignoring it would show the whole table as if
# it were filtered. A column filter needs a column of the table; a table filter takes nothing but its
# operator (an empty value is what "no value" looks like). Used by both R twins.
sv_filter_check_col <- function(filter, cols) {
  if (!length(filter)) return(invisible(NULL))
  if (!is.list(filter)) sv_filter_refuse("A filter is a list.")
  if (sv_filter_is_table(filter)) {
    extra <- filter[names(filter) != "op"]
    if (!all(vapply(extra, function(v) is.null(v) || identical(v, ""), logical(1)))) {
      sv_filter_refuse("A table filter takes no column and no options.")
    }
    return(invisible(NULL))
  }
  col <- filter$col
  if (is.null(col)) {
    op <- filter$op
    if (!is.null(op) && !(is.character(op) && length(op) == 1L && op %in% sv_filter_ops)) {
      sv_filter_refuse(paste("Unknown filter operator:", paste(format(op), collapse = " ")))
    }
    sv_filter_refuse("A column filter needs a column.")
  }
  if (is.character(col) && length(col) == 1L && col %in% cols) return(invisible(NULL))
  sv_filter_refuse(paste("Unknown filter column:", paste(format(unlist(col)), collapse = ", ")))
}

# The rows any_na / complete keep: missing is is.na() (so NaN, and SPSS declared-missing values).
sv_table_keep <- function(df, op) {
  missing <- logical(nrow(df))
  for (i in seq_along(df)) {
    m <- is.na(df[[i]])
    if (is.matrix(m)) m <- rowSums(m) > 0
    missing <- missing | m
  }
  if (op == "any_na") missing else !missing
}

#' The values typed into a sentinel box
#'
#' Split on commas, with space, tab, CR and LF trimmed, empty items dropped and first occurrences
#' kept; twin of `filterSentinels()` in sv-pipeline.js.
#' @param text The text as typed.
#' @param numeric Logical; whether every value has to be a number.
#' @return A character vector, empty for empty text.
#' @noRd
sv_filter_sentinels <- function(text, numeric) {
  items <- strsplit(text, ",", fixed = TRUE)[[1]]
  items <- gsub("^[ \t\r\n]+|[ \t\r\n]+$", "", items)
  items <- unique(items[nzchar(items)])
  if (!length(items) && grepl(",", text, fixed = TRUE)) sv_filter_refuse("Type at least one value.")
  bad <- if (isTRUE(numeric)) items[!grepl(sv_supp_dbl_re, items, perl = TRUE)]
  if (length(bad)) sv_filter_refuse(sprintf("\"%s\" is not a number.", bad[1]))
  items
}

# A request's operator and options, checked against the column `x` (its values or 0 rows of it).
# The request comes from the browser: only a single TRUE turns a flag on.
sv_filter_opts <- function(filter, x) {
  op <- filter$op %||% "equals"
  if (!is.character(op) || length(op) != 1L || !op %in% sv_filter_ops) {
    sv_filter_refuse(paste("Unknown filter operator:", paste(format(op), collapse = " ")))
  }
  out <- list(op = op)
  if (!op %in% c("is_na", "not_na")) return(out)
  if (isTRUE(filter$blank)) {
    if (!is.character(x) && !is.factor(x)) sv_filter_refuse("Blank values need a text column.")
    out$blank <- TRUE
  }
  if (isTRUE(filter$inf)) {
    if (!is.numeric(x)) sv_filter_refuse("Infinite values need a number column.")
    out$inf <- TRUE
  }
  text <- filter$sentinels
  if (!is.null(text)) {
    if (!is.character(text) || length(text) != 1L || is.na(text)) {
      sv_filter_refuse("Sentinel values must be one piece of text.")
    }
    sv_filter_sentinels(text, is.numeric(x))
    out$sentinels <- text
  }
  out
}

# is_na / not_na as R code for a data frame.
sv_missing_condition <- function(esc_col, op, numeric, opts) {
  parts <- sprintf("is.na(%s)", esc_col)
  if (isTRUE(opts$blank)) parts <- c(parts, sprintf("trimws(%s) == \"\"", esc_col))
  if (isTRUE(opts$inf)) parts <- c(parts, sprintf("is.infinite(%s)", esc_col))
  values <- sv_filter_sentinels(opts$sentinels %||% "", numeric)
  if (length(values)) {
    lits <- if (isTRUE(numeric)) {
      vapply(as.numeric(values), format, character(1), digits = 15)
    } else {
      vapply(values, sv_r_string, character(1))
    }
    parts <- c(parts, sprintf("%s %%in%% c(%s)", esc_col, paste(lits, collapse = ", ")))
  }
  cond <- paste(parts, collapse = " | ")
  if (op == "is_na") cond else if (length(parts) == 1L) paste0("!", cond) else sprintf("!(%s)", cond)
}

#' Build an R filter condition for one column
#'
#' @param col Column name.
#' @param op One of `"contains"`, `"equals"`, `"not_equals"`, `"gt"`, `"gte"`,
#'   `"lt"`, `"lte"`, `"is_na"`, `"not_na"`.
#' @param value Value typed by the user (character); not used by `"is_na"` and `"not_na"`.
#' @param numeric Logical; whether the column is numeric. Comparison values for
#'   numeric columns are written as numbers, otherwise as strings.
#' @param opts For `"is_na"` and `"not_na"`: `blank`, `inf` (logical) and `sentinels` (the
#'   comma-separated text) also count as missing.
#' @return A single character string, e.g. `"age > 50"`.
#' @noRd
sv_filter_condition <- function(col, op, value, numeric = FALSE, opts = list()) {
  esc_col <- sv_escape_ident(col)
  # the two unary operators have no value
  if (op %in% c("is_na", "not_na")) value <- ""
  value <- as.character(value)
  num_ok <- isTRUE(numeric) && !is.na(suppressWarnings(as.numeric(value)))
  lit <- if (num_ok) format(as.numeric(value), digits = 15) else sv_r_string(value)
  switch(op,
    contains = sprintf("grepl(%s, %s, fixed = TRUE)", sv_r_string(value), esc_col),
    equals = sprintf("%s == %s", esc_col, lit),
    not_equals = sprintf("%s != %s", esc_col, lit),
    gt = sprintf("%s > %s", esc_col, lit),
    gte = sprintf("%s >= %s", esc_col, lit),
    lt = sprintf("%s < %s", esc_col, lit),
    lte = sprintf("%s <= %s", esc_col, lit),
    is_na = sv_missing_condition(esc_col, "is_na", numeric, opts),
    not_na = sv_missing_condition(esc_col, "not_na", numeric, opts),
    sv_filter_refuse(paste("Unknown filter operator:", op))
  )
}

# Row order (1-based indices into df) for a sort/filter spec.
# `sort` is list(col, dir) with dir "asc"/"desc"; `filter` is list(col, op, val) and, for is_na and
# not_na, optionally blank, inf and sentinels.
sv_rows_order <- function(df, sort = NULL, filter = NULL) {
  idx <- seq_len(nrow(df))
  sv_filter_check_col(filter, names(df))
  if (sv_filter_is_table(filter)) {
    idx <- which(sv_table_keep(df, filter$op))
  } else if (!is.null(filter$col)) {
    opts <- sv_filter_opts(filter, df[[filter$col]])
    cond <- sv_filter_condition(
      filter$col, opts$op, filter$val %||% "",
      numeric = is.numeric(df[[filter$col]]), opts = opts
    )
    keep <- tryCatch(
      eval(parse(text = cond)[[1]], envir = df, enclos = baseenv()),
      error = function(e) rep(FALSE, nrow(df))
    )
    keep <- rep_len(as.logical(keep), nrow(df))
    idx <- which(!is.na(keep) & keep)
  }
  if (!is.null(sort) && !is.null(sort$col) && sort$col %in% names(df) &&
      (sort$dir %||% "none") %in% c("asc", "desc")) {
    x <- df[[sort$col]][idx]
    if (is.list(x)) x <- vapply(x, function(v) paste(format(v), collapse = ","), character(1))
    # dplyr::arrange(): C-locale strings, NAs last in both directions, stable ties.
    o <- order(x, decreasing = identical(sort$dir, "desc"), na.last = TRUE, method = "radix")
    idx <- idx[o]
  }
  idx
}

# Format a column slice the same way render_card_tag() formats preview cells.
sv_format_cells <- function(x) {
  if (is.list(x)) {
    return(vapply(x, function(v) {
      if (is.null(v) || length(v) == 0L) "" else if (length(v) > 1L || is.list(v)) "[list]" else as.character(v)
    }, character(1)))
  }
  out <- as.character(x)
  # NaN is missing to is.na(), but R prints it as NaN
  out[is.na(x) & !(if (is.double(x)) is.nan(x) else FALSE)] <- NA_character_
  out
}

#' Answer a row-window request from the full data
#'
#' @param df The card's full data frame.
#' @param req List with `offset` (0-based), `limit`, optional `sort` and `filter`.
#' @param order_cache Optional environment used to memoise the row order per spec.
#' @return A list with `offset`, `total`, `row_ids` (0-based) and `columns`
#'   (named list of character vectors, `NA` for missing).
#' @noRd
sv_rows_window <- function(df, req, order_cache = NULL) {
  # names included: two filters that differ only in blank, inf or sentinels are not the same
  spec_key <- paste(deparse(list(req$sort, req$filter)), collapse = "")
  idx <- NULL
  if (!is.null(order_cache) && identical(order_cache$key, spec_key)) idx <- order_cache$idx
  if (is.null(idx)) {
    idx <- sv_rows_order(df, sort = req$sort, filter = req$filter)
    if (!is.null(order_cache)) {
      order_cache$key <- spec_key
      order_cache$idx <- idx
    }
  }
  offset <- max(0L, as.integer(req$offset %||% 0L))
  limit <- max(1L, min(2000L, as.integer(req$limit %||% 200L)))
  win <- idx[seq.int(offset + 1L, length.out = max(0L, min(limit, length(idx) - offset)))]
  win <- win[!is.na(win)]
  cols <- lapply(df, function(col) sv_format_cells(col[win]))
  list(
    offset = offset,
    total = length(idx),
    row_ids = as.integer(win - 1L),
    columns = cols
  )
}
