# The shared filter contract (inst/extdata/filter-contract.json) run through each implementation.
# Every keep_*() returns the 1-based numbers of the rows that implementation keeps.

filter_contract <- function() {
  jsonlite::fromJSON(system.file("extdata", "filter-contract.json", package = "sideview"),
                     simplifyVector = FALSE)
}

contract_column <- function(type, values) {
  text <- vapply(values, function(v) if (is.null(v)) NA_character_ else as.character(v), "")
  switch(type,
    # not as.numeric(text): as.character(-0) has lost the sign
    double = vapply(values, function(v) if (is.null(v)) NA_real_ else as.numeric(v), 0),
    integer = as.integer(text),
    character = text,
    factor = factor(text),
    logical = as.logical(text),
    Date = as.Date(text),
    stop("Unknown contract type: ", type)
  )
}

# The case's table: column `x`, or the case's own `columns` for a table-arity case.
contract_frame <- function(case) {
  # a table built in R, for values JSON cannot carry
  if (!is.null(case$data)) return(case$data)
  cols <- case$columns %||% list(x = list(type = case$type, values = case$values))
  as.data.frame(lapply(cols, function(col) contract_column(col$type, col$values)))
}

contract_keep <- function(case) as.integer(unlist(case$keep))

# A table-arity case (any_na, complete) has its own columns and no `col`.
contract_is_table <- function(case) !is.null(case$columns)

contract_filter <- function(case) {
  if (contract_is_table(case)) case$filter else c(list(col = "x"), case$filter)
}

keep_memory <- function(case) {
  sideview:::sv_rows_order(contract_frame(case), filter = contract_filter(case))
}

# The case's table as a lazy backend holds it, for the length of one call to `fn`.
with_contract_table <- function(case, kind, fn) {
  df <- contract_frame(case)
  df$.row <- seq_len(nrow(df))
  if (kind == "memory") return(fn(df))
  if (kind == "arrow") return(fn(arrow::arrow_table(df)))
  con <- DBI::dbConnect(duckdb::duckdb())
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "t", df)
  fn(dplyr::tbl(con, "t"))
}

# What a lazy card shows: a duckdb table as it is, an Arrow table through sv_lazy_tbl().
keep_lazy <- function(case, kind) {
  env <- sideview:::sv_lazy_env()
  on.exit(sideview:::sv_lazy_close(env))
  with_contract_table(case, kind, function(source) {
    tbl <- sideview:::sv_lazy_tbl(source, env)
    res <- sideview:::sv_lazy_rows_window(tbl, list(filter = contract_filter(case), limit = 2000))
    sort(as.integer(res$columns$.row))
  })
}

# The data of a card as the widget sends it (sv_encode_card(), then htmlwidgets' own JSON), as
# JavaScript statements that leave it, decoded once, in `const <var>` (an object of columns).
wire_js <- function(df, var) {
  card <- sideview:::sv_encode_card(list(data = df))
  sprintf("const %1$s = %2$s; for (const c of %3$s) %1$s[c] = P.decodeDoubles(%1$s[c]);",
          var, htmlwidgets:::toJSON(card$data), jsonlite::toJSON(as.list(card$encoded), auto_unbox = TRUE))
}

# filterRows() in node, one call for all cases. By default the cells are what the widget holds:
# the case's column through the wire. `cells(case)` gives a JavaScript expression for them instead.
keep_js <- function(cases, cells = NULL) {
  body <- vapply(seq_along(cases), function(i) {
    case <- cases[[i]]
    names <- if (contract_is_table(case)) names(case$columns) else "x"
    get_cells <- if (is.null(cells)) {
      wire_js(contract_frame(case)[names], "d")
    } else {
      paste0("const d = {", paste(sprintf("%s: %s", names,
        vapply(names, function(n) cells(case, n), "")), collapse = ", "), "};")
    }
    types <- if (contract_is_table(case)) lapply(case$columns, `[[`, "type") else list(x = case$type)
    sprintf("{ %s out.push(P.filterRows(d, %s, %s)); }", get_cells,
            jsonlite::toJSON(types, auto_unbox = TRUE),
            jsonlite::toJSON(contract_filter(case), auto_unbox = TRUE, null = "null"))
  }, "")
  out <- run_pipeline_js(paste(c("out = [];", body), collapse = "\n"))
  lapply(out, function(kept) as.integer(unlist(kept)) + 1L)
}

# The code the header filter writes for a case, on a table of `kind` ("memory", "duckdb", "arrow").
contract_code <- function(case, kind) {
  if (contract_is_table(case)) {
    numeric <- names(Filter(function(col) col$type %in% c("double", "integer"), case$columns))
    args <- list(case$filter$op, NULL, as.list(numeric), if (kind != "memory") kind)
    return(run_pipeline_js(sprintf("out = P.rowFilterCondition(...%s);",
                                   jsonlite::toJSON(args, auto_unbox = TRUE, null = "null"))))
  }
  numeric <- case$type %in% c("double", "integer")
  # the data-col-type the card's header carries for this column
  type <- if (numeric) "numeric" else if (kind == "arrow") {
    c(character = "utf8", factor = "dictionary", logical = "bool", Date = "date32")[[case$type]]
  } else {
    case$type
  }
  opts <- case$filter[setdiff(names(case$filter), c("op", "val"))]
  args <- list("x", case$filter$op, case$filter$val, numeric, if (kind != "memory") kind, type, opts)
  run_pipeline_js(sprintf("out = P.headerCondition(...%s);",
                          jsonlite::toJSON(args, auto_unbox = TRUE, null = "null")))
}

keep_code <- function(case, kind) {
  code <- sprintf("dplyr::filter(tbl, %s)", contract_code(case, kind))
  with_contract_table(case, kind, function(tbl) {
    res <- eval(parse(text = code), envir = list(tbl = tbl), enclos = baseenv())
    sort(as.integer(dplyr::collect(res)$.row))
  })
}
