# `dm` objects (the dm package): a set of tables and their keys. sideview() shows one card per table;
# each card keeps its table's keys as column names (`dm_keys`).
#
# A `dm` is a list under the hood, so it is recognised before anything asks whether an argument is a
# list of tables.

#' Is `x` a `dm` object?
#' @return A single logical.
#' @noRd
sv_is_dm <- function(x) inherits(x, "dm")

#' Stop where tables are read one by one and a `dm` was given
#' @param tables A list of the tables a function was given.
#' @noRd
sv_refuse_dm <- function(tables) {
  if (any(vapply(tables, sv_is_dm, NA))) {
    stop("A dm object is not read here: pass dm::dm_get_tables(x).", call. = FALSE)
  }
  invisible(NULL)
}

#' Stop when a `dm` was given and two cards share a name
#'
#' Keys name their tables, and a card store keeps one card per name. Without a `dm` among the
#' arguments, names are not checked.
#' @param args A list of the arguments the cards were made from.
#' @param cards The list of `sideview_card` made from them.
#' @noRd
sv_dm_check_names <- function(args, cards) {
  if (!any(vapply(args, sv_is_dm, NA))) return(invisible(NULL))
  nms <- vapply(cards, function(card) card$name, "")
  clash <- unique(nms[duplicated(nms)])
  if (length(clash)) {
    stop("Table names must be unique when a dm object is given. More than one table is named ",
         paste0("'", clash, "'", collapse = ", "), ". Rename the tables and try again.",
         call. = FALSE)
  }
  invisible(NULL)
}

#' The expression generated code can use to reach a `dm` again
#'
#' @param e The unevaluated argument.
#' @return `e` as text, or `NULL` when no usable text can be written:
#'   - `e` is not a name or a call (a value placed in the call, as `do.call()` does);
#'   - `e` is a pipe's `.` on its own;
#'   - `e` is or contains `..1`, `..2` and so on;
#'   - the text is more than one line (deparsed with a width of 500);
#'   - the text is longer than 200 characters.
#' @noRd
sv_dm_expr <- function(e) {
  if (!is.symbol(e) && !is.call(e)) return(NULL)
  if (identical(e, quote(.)) || any(grepl("^[.][.][0-9]+$", all.names(e)))) return(NULL)
  txt <- deparse(e, width.cutoff = 500L, backtick = TRUE)
  if (length(txt) != 1L || nchar(txt) > 200L) return(NULL)
  txt
}

#' One card per table of a `dm`
#'
#' @param x A `dm` that is not zoomed in on a table.
#' @param expr The text from `sv_dm_expr()`, or `NULL`.
#' @return A list of `sideview_card`, in the `dm`'s table order. Beside the usual fields each has
#'   `code_ref` (`dm::pull_tbl(<expr>, <table>)`, or the table name without `expr`),
#'   `dm = list(expr =)` and `dm_keys = list(pk =, uks =, fks =)`.
#' @noRd
sv_dm_cards <- function(x, expr = NULL) {
  if (!requireNamespace("dm", quietly = TRUE)) {
    stop("Package 'dm' must be installed to read a dm object.", call. = FALSE)
  }
  if (inherits(x, "dm_zoomed")) {
    stop("This dm is zoomed in on a table. Run dm::dm_update_zoomed() or dm::dm_discard_zoomed() first.",
         call. = FALSE)
  }
  tables <- dm::dm_get_tables(x)
  pks <- dm::dm_get_all_pks(x)
  uks <- dm::dm_get_all_uks(x)
  fks <- dm::dm_get_all_fks(x)
  lapply(names(tables), function(table) {
    card <- sv_normalize_arg(tables[[table]], table)
    card$code_ref <- if (is.null(expr)) table else {
      sprintf("dm::pull_tbl(%s, %s)", expr, sv_dm_table_ref(table))
    }
    card$dm <- list(expr = expr)
    card$dm_keys <- sv_dm_table_keys(table, pks, uks, fks)
    card
  })
}

# A table name as `dm::pull_tbl()` takes it: bare when syntactic, else in backticks.
sv_dm_table_ref <- function(table) {
  if (make.names(table) == table) return(table)
  paste0("`", gsub("([\\\\`])", "\\\\\\1", table), "`")
}

# The keys of one table, as column names, from dm's tables of all keys. Of the unique keys only the
# explicit ones: the others repeat a primary key or follow from a foreign key.
sv_dm_table_keys <- function(table, pks, uks, fks) {
  # a dm "keys" column is a classed list: unclass() before indexing
  cols <- function(keys, i) as.character(unclass(keys)[[i]])
  pk <- which(pks$table == table)
  list(
    pk = if (length(pk)) cols(pks$pk_col, pk[1L]),
    uks = lapply(which(uks$table == table & uks$kind == "explicit UK"),
                 function(i) cols(uks$uk_col, i)),
    fks = lapply(which(fks$child_table == table), function(i) {
      list(cols = cols(fks$child_fk_cols, i), ref_table = fks$parent_table[[i]],
           ref_cols = cols(fks$parent_key_cols, i))
    })
  )
}

#' A card's keys as the browser receives them: every set of columns stays a JSON array
#' @noRd
sv_dm_keys_wire <- function(keys) {
  list(
    pk = if (!is.null(keys$pk)) as.list(keys$pk),
    uks = lapply(keys$uks, as.list),
    fks = lapply(keys$fks, function(f) {
      list(cols = as.list(f$cols), ref_table = f$ref_table, ref_cols = as.list(f$ref_cols))
    })
  )
}

#' The suggestion rows of the cards' foreign keys, for sv_suggest_mappings()
#'
#' @param cards A list of `sideview_card`.
#' @return A data frame with one row per key column pair and the columns of
#'   `sv_suggest_mappings()`, the child table as `from_table`; `NULL` when there is no row. A
#'   foreign key from a table to itself, to a table that is not among `cards`, or with a column
#'   that its card does not have, gives none: a card can be replaced while another keeps its keys.
#' @noRd
sv_dm_mapping_rows <- function(cards) {
  card_names <- vapply(cards, function(card) card$name, "")
  pairs <- list()   # the two tables of each foreign key read so far, whatever its direction
  rows <- list()
  for (card in cards) {
    # `[[`: `card$dm` would give `dm_keys` on a card without `dm`
    expr <- card[["dm"]][["expr"]]
    child <- card$name
    for (fk in card[["dm_keys"]][["fks"]]) {
      parent <- fk$ref_table
      if (parent == child || !parent %in% card_names) next
      if (!all(fk$cols %in% sv_keys_colnames(card)) ||
          !all(fk$ref_cols %in% sv_keys_colnames(cards[[match(parent, card_names)]]))) next
      pair <- sort(c(child, parent))
      pairs <- c(pairs, list(pair))
      k <- sum(vapply(pairs, identical, NA, pair))
      rows[[length(rows) + 1L]] <- data.frame(
        from_table = child, from_col = fk$cols,
        to_table = parent, to_col = fk$ref_cols,
        confidence = 1,
        reason = sprintf("Foreign key in %s: %s(%s) to %s(%s)", expr %||% "the dm",
                         child, paste(fk$cols, collapse = ", "),
                         parent, paste(fk$ref_cols, collapse = ", ")),
        group = sprintf("dm:%s~%s#%d", child, parent, k),
        kind = "dm", stringsAsFactors = FALSE
      )
    }
  }
  if (length(rows)) do.call(rbind, rows)
}

#' The rows of sv_dm_mapping_rows() as they go to the browser: one list per row
#' @return A list; empty for `NULL`.
#' @noRd
sv_dm_wire_rows <- function(rows) {
  lapply(seq_len(NROW(rows)), function(i) as.list(rows[i, , drop = FALSE]))
}

# The database connections seen in this R session: a connection's place in the list is its source id.
sv_source_env <- new.env(parent = emptyenv())
sv_source_env$cons <- list()

#' Where a table's rows are
#'
#' Read from the object as the user passed it, before it is normalised: a card made from a
#' database table that is collected has nothing left to tell it from one made in R.
#' @return `list(id =, label =)`: `"memory"` for a data frame and anything else held in R,
#'   `"arrow"` for Arrow, and `"db:<n>"` for a database table or connection, one `n` per
#'   connection, labelled with the database system.
#' @noRd
sv_data_source <- function(x) {
  if (inherits(x, c("ArrowObject", "ArrowTabular", "arrow_table", "Table", "RecordBatch",
                    "Dataset", "FileSystemDataset", "arrow_dplyr_query"))) {
    return(list(id = "arrow", label = "Arrow"))
  }
  if (!inherits(x, c("tbl_sql", "tbl_duckdb_connection", "duckdb_connection"))) {
    return(list(id = "memory", label = "memory"))
  }
  con <- x
  if (!inherits(x, "duckdb_connection")) {
    # a table whose connection cannot be read (a mock) counts as its own source
    con <- tryCatch(dbplyr::remote_con(x), error = function(e) NULL) %||% x
  }
  n <- Position(function(seen) identical(seen, con), sv_source_env$cons)
  if (is.na(n)) {
    sv_source_env$cons <- c(sv_source_env$cons, list(con))
    n <- length(sv_source_env$cons)
  }
  list(id = paste0("db:", n), label = sv_dbms_label(con))
}

# The database system behind a connection, for people to read.
sv_dbms_label <- function(con) {
  if (inherits(con, c("duckdb_connection", "tbl_duckdb_connection"))) return("DuckDB")
  if (inherits(con, c("PqConnection", "PostgreSQLConnection", "PostgreSQL"))) return("PostgreSQL")
  if (inherits(con, c("SQLiteConnection", "SQLite"))) return("SQLite")
  class(con)[1L]
}
