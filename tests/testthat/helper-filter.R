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

keep_memory <- function(case) {
  sideview:::sv_rows_order(contract_frame(case), filter = c(list(col = "x"), case$filter))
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
    res <- sideview:::sv_lazy_rows_window(tbl, list(filter = c(list(col = "x"), case$filter), limit = 2000))
    sort(as.integer(res$columns$.row))
  })
}

# filterRows() in node, one call for all cases. `cells` turns a case's values into the cells it
# gets: by default the contract's own values, which keep NaN and Inf (the widget's JSON sends
# null for those until Task 4).
keep_js <- function(cases, cells = function(case) case$values) {
  payload <- lapply(cases, function(case) {
    list(columns = list(x = I(cells(case))), types = list(x = case$type),
         spec = c(list(col = "x"), case$filter))
  })
  out <- run_pipeline_js(sprintf(
    "out = %s.map(c => P.filterRows(c.columns, c.types, c.spec));",
    jsonlite::toJSON(payload, auto_unbox = TRUE, null = "null", digits = NA)
  ))
  lapply(out, function(kept) as.integer(unlist(kept)) + 1L)
}

# The code the header filter writes for a case, on a table of `kind` ("memory", "duckdb", "arrow").
contract_code <- function(case, kind) {
  numeric <- case$type %in% c("double", "integer")
  # the data-col-type the card's header carries for this column
  type <- if (numeric) "numeric" else if (kind == "arrow") {
    c(character = "utf8", factor = "dictionary", logical = "bool", Date = "date32")[[case$type]]
  } else {
    case$type
  }
  args <- list("x", case$filter$op, case$filter$val, numeric, if (kind != "memory") kind, type)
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
