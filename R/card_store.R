# Card store, card payload, shared normalisation and the per-session lazy env.
# All internal: the gadget, the widget and (later) the Shiny module use them.

# Rows a module sends to the browser; the rest is paged from R.
sv_preview_rows <- 500L

#' Normalise whatever the user passed into a list of `sideview_card`s
#'
#' A single object becomes a one-element list; unnamed elements are called
#' `Table_<i>`; elements that cannot be normalised are dropped
#' (`on_drop(name)` is called for each). A `dm` becomes one card per table; in a
#' list it must be the only element. Each card made here has its `data_source`.
#' @noRd
sv_normalize_cards <- function(cards, on_drop = NULL) {
  # a dm is a list under the hood: it is recognised before anything asks whether `cards` is one
  dm <- if (sv_is_dm(cards)) {
    cards
  } else if (is.list(cards) && any(vapply(cards, sv_is_dm, NA))) {
    if (length(cards) > 1L) {
      stop("Pass a dm to `cards` on its own; add other tables with sv_add_card().", call. = FALSE)
    }
    cards[[1L]]
  }
  if (!is.null(dm)) {
    out <- sv_dm_cards(dm, NULL)
    sv_dm_check_names(list(dm), out)
    return(out)
  }

  card_list <- if (is.null(cards)) {
    list()
  } else if (inherits(cards, "sideview_card") || is.data.frame(cards) ||
             inherits(cards, c("gt_tbl", "flextable", "table"))) {
    list(cards)
  } else if (is.list(cards)) {
    cards
  } else {
    list(cards)
  }

  out <- list()
  for (i in seq_along(card_list)) {
    item <- card_list[[i]]
    if (inherits(item, "sideview_card")) {
      item <- sv_ready_card(item)
    } else {
      nm <- names(card_list)[i]
      if (is.null(nm) || is.na(nm) || !nzchar(nm)) nm <- paste0("Table_", i)
      item <- tryCatch(sv_normalize_arg(item, nm), error = function(e) NULL)
      if (is.null(item) && is.function(on_drop)) on_drop(nm)
    }
    if (!is.null(item)) out[[length(out) + 1L]] <- item
  }
  out
}

# A ready-made card did not go through sv_normalize_arg(): its data source is read from the
# object it kept. Without one there is nothing to tell where its rows are, so it gets none.
sv_ready_card <- function(card) {
  if (is.null(card[["data_source"]]) && !is.null(card[["source"]])) {
    card$data_source <- sv_data_source(card[["source"]])
  }
  card
}

#' A mutable store of cards, keyed by name (insertion order kept)
#'
#' `add(card)`, `replace(name, card)` (keeps the slot; the card keeps its name), `remove(name)`,
#' `get(key)` (name, then id; `NULL` if absent), `names()`, `all()`, `has(name)`.
#' @noRd
sv_card_store <- function(cards = list()) {
  by_name <- list()
  order <- character()
  self <- new.env(parent = emptyenv())

  self$add <- function(card) {
    nm <- card$name
    if (is.null(nm) || !nzchar(nm)) return(invisible(self))
    if (!nm %in% order) order <<- c(order, nm)
    by_name[[nm]] <<- card
    invisible(self)
  }
  self$replace <- function(name, card) {
    if (name %in% order) {
      by_name[[name]] <<- card
      invisible(self)
    } else {
      self$add(card)
    }
  }
  self$remove <- function(name) {
    by_name[[name]] <<- NULL
    order <<- setdiff(order, name)
    invisible(self)
  }
  self$get <- function(key) {
    if (!is.character(key) || length(key) != 1L || is.na(key)) return(NULL)
    hit <- by_name[[key]]
    if (!is.null(hit)) return(hit)
    for (nm in order) {
      id <- by_name[[nm]]$id
      if (!is.null(id) && identical(id, key)) return(by_name[[nm]])
    }
    NULL
  }
  self$names <- function() order
  self$all <- function() by_name[order]
  self$has <- function(name) is.character(name) && length(name) == 1L && name %in% order

  for (card in cards) self$add(card)
  self
}

#' A CDISC tag as the browser receives it (internal)
#'
#' Drops NULL elements, and keeps `evidence`, `rdomains` and `merge_targets` lists so one line is still a JSON array.
#' A `NULL` tag stays `NULL`.
#' @noRd
sv_cdisc_wire_tag <- function(tag) {
  if (is.null(tag)) return(NULL)
  tag <- Filter(Negate(is.null), tag)
  tag$evidence <- as.list(tag$evidence)
  tag$rdomains <- as.list(as.character(tag$rdomains))
  tag$merge_targets <- unname(lapply(tag$merge_targets, as.list))
  tag
}

#' A derived card's recipe as the browser receives it (internal)
#'
#' `{op, inputs, args}` as JSON-safe lists: `inputs` and a plan's `keys` stay arrays, a plan goes
#' through JSON so data frames and NA become plain rows and nulls.
#' @noRd
sv_derived_wire <- function(d) {
  args <- d$args
  if (!is.null(args$plan)) {
    plan <- args$plan
    plan$keys <- as.list(plan$keys)
    args$plan <- jsonlite::fromJSON(
      as.character(jsonlite::toJSON(plan, auto_unbox = TRUE, null = "null", na = "null",
                                    digits = NA, dataframe = "rows")),
      simplifyVector = FALSE)
  }
  if (!is.null(args$by)) args$by <- unname(lapply(args$by, as.list))
  list(op = d$op, inputs = as.list(as.character(d$inputs)), args = args)
}

#' The card as the browser receives it
#'
#' Drops the R `source` (never serialised), adds labels, `lazy`, `codeRef`, `dmKeys`,
#' `dataSource` and the true row count. With `preview_rows` the data is cut to that many rows and
#' `remote = TRUE` is added. The last step is `sv_encode_card()`; `encode = FALSE` leaves it to a
#' caller that still has to read the data. `naCounts` (and `naBasis`) come from `sv_card_na()`,
#' on `con_env` when the caller has a session's.
#' @noRd
sv_card_payload <- function(card, preview_rows = NULL, encode = TRUE, con_env = NULL) {
  # before the counts: arrow's to_duckdb() takes the grouping off the Table it is given
  groups <- sv_card_groups(card)
  if (length(groups)) card$group_cols <- as.list(groups)
  # first: from the table as R holds it, before haven classes go and doubles are encoded
  na <- sv_card_na(card, con_env)
  if (!is.null(na)) {
    card$naCounts <- na$counts
    card$naBasis <- na$basis
    # the rows the counts are of: a widget that holds fewer says so
    card$naRows <- na$total
  }
  if (is.data.frame(card$data)) {
    labels <- lapply(card$data, function(col) attr(col, "label", exact = TRUE))
    labels <- Filter(function(l) is.character(l) && length(l) == 1L, labels)
    if (length(labels)) card$col_labels <- labels
    # col_types keeps the class name, so say which of the other classes R filters as numbers
    num <- vapply(card$data, function(x) {
      is.numeric(x) && !class(x)[1] %in% c("numeric", "integer")
    }, logical(1))
    if (any(num)) card$numeric_cols <- as.list(names(card$data)[num])
    # jsonlite cannot write haven's classes: the values go out plain. A declared missing value (SPSS
    # na_values / na_range) keeps its value; declared_na says which rows (0-based) is.na() counts
    declared <- list()
    for (j in which(vapply(card$data, inherits, logical(1), "haven_labelled"))) {
      plain <- unclass(card$data[[j]])
      attributes(plain) <- NULL
      rows <- which(is.na(card$data[[j]]) & !is.na(plain))
      if (length(rows)) declared[[names(card$data)[j]]] <- as.list(rows - 1L)
      card$data[[j]] <- plain
    }
    if (length(declared)) card$declared_na <- declared
  }
  if (!is.null(card$cdisc)) card$cdisc <- sv_cdisc_wire_tag(card$cdisc)
  if (!is.null(card$col_types) && is.character(card$col_types)) {
    card$col_types <- as.list(card$col_types)
  }
  # The R source object stays in R; the browser only learns that the card is lazy.
  card$source <- NULL
  if (!is.null(card$derived)) card$derived <- sv_derived_wire(card$derived)
  card$lazy <- if (isTRUE(card$is_lazy)) card$lazy_source else NULL
  card$codeRef <- card$code_ref
  # a dm table's keys and the data source go under their wire names only (`dm` keeps its name)
  if (!is.null(card$dm_keys)) {
    card$dmKeys <- sv_dm_keys_wire(card$dm_keys)
    card$dm_keys <- NULL
  }
  if (!is.null(card$data_source)) {
    card$dataSource <- card$data_source
    card$data_source <- NULL
  }
  total <- card$dims[1]
  if (length(total) == 1L && !is.na(total)) {
    card$totalRows <- if (total == round(total) && abs(total) < .Machine$integer.max) as.integer(total) else total
  }
  if (is.numeric(preview_rows) && length(preview_rows) == 1L && is.data.frame(card$data)) {
    card$data <- utils::head(card$data, preview_rows)
    card$remote <- TRUE
  }
  if (encode) card <- sv_encode_card(card)
  card
}

# The columns the user's table is grouped by, character(0) for none. Generated code runs on that table,
# and if_any() / if_all() cannot see its grouping columns: the browser writes a term for each.
# A lazy card keeps its grouping in `source` (its preview is a plain data frame).
sv_card_groups <- function(card) {
  tbl <- if (isTRUE(card$is_lazy)) card$source else if (is.data.frame(card$data)) card$data
  # a derived lazy card holds a recipe, not a table: the browser knows it from the cards it came from
  if (is.null(tbl)) return(character())
  tryCatch(as.character(dplyr::group_vars(tbl)), error = function(e) character())
}

# Missing values per column, as is.na() counts them (NaN and SPSS declared-missing too, not Inf and
# not the text "NA"). Text and factor columns also count `blank`: empty, or only space, tab, CR, LF,
# as the "is missing" filter's blank option does.
sv_na_counts <- function(df) {
  lapply(df, function(x) {
    miss <- is.na(x)
    # a matrix or data frame column: a row is missing when any of it is
    if (!is.null(dim(miss))) miss <- rowSums(miss) > 0
    out <- list(na = sum(miss))
    if (is.character(x) || is.factor(x)) {
      text <- if (is.factor(x)) as.character(x) else as.vector(unclass(x))
      # by bytes: every card is counted, also one holding text that is not valid UTF-8
      out$blank <- sum(grepl("^[ \t\r\n]*$", text[!miss], perl = TRUE, useBytes = TRUE))
    }
    out
  })
}

# The counts behind a card's missing-value badges: `list(counts, total, basis)`, NULL for a card with
# no table. A lazy card is counted whole (one query); where R cannot reach the table, its preview rows
# are counted and `basis` is "preview".
sv_card_na <- function(card, con_env = NULL) {
  if (!is.data.frame(card$data)) return(NULL)
  preview <- isTRUE(card$is_lazy)
  if (preview && sv_card_is_lazy(card)) {
    env <- con_env
    if (is.null(env)) {
      env <- sv_lazy_env()
      on.exit(sv_lazy_close(env), add = TRUE)
    }
    # the session caches the converted table for later use, so it needs its factor levels; our own does not
    counts <- tryCatch(sv_lazy_na_counts(sv_lazy_tbl(card$source, env, card$id, levels = !is.null(con_env)),
                                         rows = TRUE),
                       error = function(e) NULL)
    if (!is.null(counts)) {
      total <- attr(counts, "rows")
      attr(counts, "rows") <- NULL
      return(list(counts = sv_na_pct(counts, total), total = total, basis = NULL))
    }
  }
  total <- nrow(card$data)
  list(counts = sv_na_pct(sv_na_counts(card$data), total), total = total, basis = if (preview) "preview")
}

# the percentage each badge shows, worked out in R only so that every card reads the same
sv_na_pct <- function(counts, total) {
  lapply(counts, function(x) {
    if (x$na > 0) x$pct <- round(x$na / total * 100, 1)
    x
  })
}

# A double column holding NaN, Inf or -Inf.
sv_has_special <- function(x) {
  is.double(x) && is.numeric(x) && is.null(dim(x)) && !inherits(x, "integer64") &&
    any(is.nan(x) | is.infinite(x))
}

#' Keep NaN and Inf apart from NA on the wire
#'
#' JSON writes NA, NaN, Inf and -Inf all as null. A double column holding one of the last three
#' becomes a list column of numbers, NULL (for NA) and the strings "NaN", "Inf" and "-Inf", which
#' `SideviewPipeline.decodeDoubles()` turns back. Every other column is returned untouched.
#' @noRd
sv_encode_doubles <- function(df) {
  for (j in which(vapply(df, sv_has_special, logical(1)))) {
    x <- as.numeric(df[[j]])
    out <- as.list(x)
    out[is.na(x)] <- list(NULL)
    out[is.nan(x)] <- "NaN"
    out[x %in% Inf] <- "Inf"
    out[x %in% -Inf] <- "-Inf"
    df[[j]] <- out
  }
  df
}

# The cells of a list column that JSON would write as null although is.na() does not call them missing
# (NULL, a single Inf): NULL goes out as an empty array, another value as an array of one. The browser
# takes null, and only null, as missing.
sv_encode_list_cells <- function(x) {
  alone <- function(v) is.null(v) || (is.atomic(v) && length(v) == 1L && (is.na(v) || is.infinite(v)))
  at <- which(vapply(x, alone, NA) & !is.na(x))
  if (length(at)) {
    x <- as.list(unclass(x))
    x[at] <- lapply(x[at], function(v) if (is.null(v)) list() else list(v))
  }
  x
}

# A card payload with its data encoded; `encoded` names the changed columns (absent when none).
sv_encode_card <- function(card) {
  if (!is.data.frame(card$data)) return(card)
  for (col in which(vapply(card$data, function(x) is.list(x) && !is.data.frame(x) && !inherits(x, "POSIXlt"), NA))) {
    card$data[[col]] <- sv_encode_list_cells(card$data[[col]])
  }
  changed <- names(card$data)[vapply(card$data, sv_has_special, logical(1))]
  if (length(changed)) {
    card$data <- sv_encode_doubles(card$data)
    card$encoded <- as.list(changed)
  }
  card
}

#' The double columns that 16-digit JSON does not carry exactly
#'
#' htmlwidgets writes doubles with 16 significant digits, and Inf, -Inf and NaN as null. A
#' column is inexact when it has such a value, or a finite value that does not come back from
#' that JSON as the same double. The test is the wire itself: jsonlite writes the values as
#' htmlwidgets does and parses them back (yajl's parse is correctly rounded, as `JSON.parse` is;
#' R's own `as.numeric()` is not). NA alone is exact (null means NA). An integer64 (bit64)
#' column goes out as plain digits, which the browser reads as a double: it is inexact when some
#' value has |x| > 2^53 (not checked without bit64). `sideview_widget()` sends the result as
#' each card's `col_inexact`, on the rows it embeds; the browser's combine_supp check
#' (sv-pipeline.js) trusts only the other double columns.
#' @return A character vector of column names.
#' @noRd
sv_inexact_cols <- function(df) {
  if (!is.data.frame(df) || !ncol(df)) return(character(0))
  bad <- vapply(df, function(x) {
    if (inherits(x, "integer64")) {
      if (!requireNamespace("bit64", quietly = TRUE)) return(FALSE)
      x <- x[!is.na(x)]
      return(length(x) > 0L && any(abs(x) > bit64::as.integer64("9007199254740992")))
    }
    if (!is.double(x)) return(FALSE)
    x <- as.numeric(unclass(x))
    if (any(is.nan(x) | is.infinite(x))) return(TRUE)
    x <- x[!is.na(x)]
    if (!length(x)) return(FALSE)
    back <- jsonlite::fromJSON(jsonlite::toJSON(x, digits = 16, use_signif = TRUE, na = "null"))
    length(back) != length(x) || !is.numeric(back) || any(is.na(back) | back != x)
  }, logical(1))
  names(df)[bad]
}

#' One private lazy (duckdb / arrow) env per Shiny session
#'
#' Created on first call and kept in `session$userData`; one `onSessionEnded`
#' close is registered, once.
#' @noRd
sv_session_lazy_env <- function(session) {
  env <- session$userData$sv_lazy_env
  if (is.null(env)) {
    env <- sv_lazy_env()
    session$userData$sv_lazy_env <- env
    session$onSessionEnded(function() sv_lazy_close(env))
  }
  env
}
