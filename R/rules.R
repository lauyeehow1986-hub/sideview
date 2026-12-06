# Rule checks behind the pointblank export: how many rows would a rule fail?

# What pointblank reports (0.12.3, probed with get_agent_report(display_table
# = FALSE), failing = units - n_pass):
#   rows_distinct(): a missing key part is an ordinary value, so two rows with
#   NA in the same key parts repeat each other. EVERY row of a repeated key
#   fails, the first one too: c("1","1","2",NA,NA) fails 4 (only "2" passes),
#   c(1,1,1,2,2,3) fails 5. A key with a missing part but no repeat passes.
#   col_vals_in_set() fails missing values; col_vals_between() / gte / lte are
#   run with na_pass = TRUE, so missing values pass a range.
# `sv_rule_check()` returns the same count, so the in-memory, lazy and browser
# twins can be held equal to it.

#' Count the rows that fail a rule
#'
#' @param x A data frame.
#' @param columns Column names (one for `range` and `in_set`).
#' @param rule List with `kind` (`range`, `in_set`, `not_null`, `distinct`)
#'   and `left`/`right` or `set`.
#' @param seen If `TRUE`, also return the distinct non-missing values of
#'   `columns[1]` when there are at most 50.
#' @return `list(n, n_fail, seen)`.
#' @noRd
sv_rule_check <- function(x, columns, rule, seen = FALSE) {
  kind <- rule$kind
  if (!is.character(kind) || length(kind) != 1L ||
      !kind %in% c("range", "in_set", "not_null", "distinct")) {
    stop("Unknown rule kind: ", paste(format(kind), collapse = ", "), call. = FALSE)
  }
  if (!is.data.frame(x)) stop("`x` must be a data frame.", call. = FALSE)
  columns <- as.character(columns)
  gone <- setdiff(columns, names(x))
  if (length(columns) == 0L || length(gone) > 0L) {
    stop("Column not in the table: ", paste(gone, collapse = ", "), call. = FALSE)
  }
  n <- nrow(x)
  col <- x[[columns[1]]]

  n_fail <- switch(
    kind,
    range = {
      is_date <- inherits(col, "Date")
      if (!(is.numeric(col) || is_date)) {
        stop("A range needs a numeric or Date column: ", columns[1], call. = FALSE)
      }
      conv <- function(b) if (is.null(b)) NULL else if (is_date) as.Date(b) else as.numeric(b)
      lo <- conv(rule$left)
      hi <- conv(rule$right)
      out <- rep(FALSE, n)
      if (!is.null(lo)) out <- out | (!is.na(col) & col < lo)
      if (!is.null(hi)) out <- out | (!is.na(col) & col > hi)
      sum(out)
    },
    in_set = {
      ok <- if (is.numeric(col)) {
        col %in% as.numeric(rule$set)
      } else {
        as.character(col) %in% as.character(rule$set)
      }
      sum(!ok | is.na(col))
    },
    not_null = {
      miss <- Reduce(`|`, lapply(columns, function(cn) is.na(x[[cn]])))
      sum(miss)
    },
    distinct = {
      key <- x[, columns, drop = FALSE]
      sum(duplicated(key) | duplicated(key, fromLast = TRUE))
    }
  )

  vals <- NULL
  if (isTRUE(seen)) {
    u <- unique(col[!is.na(col)])
    if (length(u) <= 50L) {
      vals <- if (is.numeric(u)) sort(u) else sort(as.character(u), method = "radix")
    }
  }
  list(n = n, n_fail = as.integer(n_fail), seen = vals)
}

# What a client may ask of the rule check. The rule comes from the browser, so nothing is trusted:
# the kind is one of four, `left`/`right` are null, a finite number or a YYYY-MM-DD date string, `set` is a
# flat list (or vector) of strings and numbers, and every column is a string naming a column of `data`.
# Returns `list(columns, rule)` with plain R values, or stops with the reason.
sv_rule_request_clean <- function(rule, columns, data) {
  if (!is.list(rule)) stop("The rule is missing.", call. = FALSE)
  kind <- rule$kind
  if (!is.character(kind) || length(kind) != 1L || is.na(kind) ||
      !kind %in% c("range", "in_set", "not_null", "distinct")) {
    stop("Unknown rule kind.", call. = FALSE)
  }
  cols <- if (is.list(columns)) columns else as.list(columns)
  ok <- length(cols) >= 1L && length(cols) <= 50L && all(vapply(cols, function(v) {
    is.character(v) && length(v) == 1L && !is.na(v) && nzchar(v)
  }, TRUE))
  if (!ok) stop("The rule needs column names.", call. = FALSE)
  cols <- unlist(cols, use.names = FALSE)
  if (kind %in% c("range", "in_set") && length(cols) != 1L) {
    stop("A range or a set rule takes exactly one column.", call. = FALSE)
  }
  gone <- setdiff(cols, names(data))
  if (length(gone)) stop(sprintf("No column %s in the table.", gone[1L]), call. = FALSE)
  one <- function(v) is.atomic(v) && length(v) == 1L
  bound <- function(b, what) {
    if (is.null(b)) return(NULL)
    if (one(b) && is.numeric(b) && is.finite(b)) return(as.numeric(b))
    if (one(b) && is.character(b) && grepl("^[0-9]{4}-[0-9]{2}-[0-9]{2}$", b) &&
        !is.na(as.Date(b, optional = TRUE))) return(b)
    stop(sprintf("The rule's `%s` must be a number, a YYYY-MM-DD date or null.", what), call. = FALSE)
  }
  out <- list(kind = kind)
  if (kind == "range") {
    out$left <- bound(rule$left, "left")
    out$right <- bound(rule$right, "right")
    is_date <- inherits(data[[cols[1L]]], "Date")
    for (b in list(out$left, out$right)) {
      if (!is.null(b) && is_date != is.character(b)) {
        stop("The range's bounds do not fit the column's type.", call. = FALSE)
      }
    }
  } else if (kind == "in_set") {
    set <- rule$set
    if (is.atomic(set) && !is.null(set)) set <- as.list(set)
    # at most 50 values (what the inspector lists), each string at most 100 characters
    if (is.list(set) && length(set) > 50L) stop("The rule's `set` has more than 50 values.", call. = FALSE)
    flat <- is.list(set) && all(vapply(set, function(v) {
      one(v) && (is.numeric(v) || is.character(v)) && !is.na(v) && (!is.numeric(v) || is.finite(v))
    }, TRUE))
    if (!flat) stop("The rule's `set` must be a flat list of strings and numbers.", call. = FALSE)
    if (any(vapply(set, function(v) is.character(v) && nchar(v) > 100L, TRUE))) {
      stop("A value of the rule's `set` is longer than 100 characters.", call. = FALSE)
    }
    out$set <- unlist(set, use.names = FALSE)
  }
  list(columns = cols, rule = out)
}
