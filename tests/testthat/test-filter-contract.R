# Every implementation of the header filter against the same cases.

contract_label <- function(case, runner) {
  sprintf("%s [%s %s]: %s", case$name, case$filter$op, case$type, runner)
}

test_that("R in memory keeps the contract's rows", {
  for (case in filter_contract()$cases) {
    expect_equal(keep_memory(case), contract_keep(case), label = contract_label(case, "memory"))
  }
})

test_that("duckdb and arrow cards keep the contract's rows", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("arrow")
  for (case in filter_contract()$cases) for (kind in c("duckdb", "arrow")) {
    expect_equal(keep_lazy(case, kind), contract_keep(case), label = contract_label(case, kind))
  }
})

test_that("the browser filter keeps the contract's rows", {
  cases <- filter_contract()$cases
  got <- keep_js(cases)
  for (i in seq_along(cases)) {
    expect_equal(got[[i]], contract_keep(cases[[i]]), label = contract_label(cases[[i]], "js"))
  }
})

test_that("the browser filter reads the cells of a server-rendered card the same way", {
  cases <- filter_contract()$cases
  # what VirtualTable.initData() reads from each cell of sv_rows_html(): its text, whether it is
  # a number cell, and whether it is marked missing
  got <- keep_js(cases, cells = function(case, column) {
    df <- contract_frame(case)
    html <- as.character(sideview:::sv_rows_html(df[column], column, nrow(df)))
    cells <- regmatches(html, gregexpr("<td[^>]*>[^<]*</td>", html))[[1]]
    stopifnot(length(cells) == nrow(df))
    text <- sub("^<td[^>]*>([^<]*)</td>$", "\\1", cells)
    for (e in list(c("&lt;", "<"), c("&gt;", ">"), c("&quot;", "\""), c("&#39;", "'"),
                   c("&#13;", "\r"), c("&#10;", "\n"), c("&amp;", "&"))) {
      text <- gsub(e[1], e[2], text, fixed = TRUE)
    }
    sprintf("%s.map(c => P.cellValue(c[0], c[1], c[2]))", jsonlite::toJSON(
      lapply(seq_along(cells), function(i) list(
        text[i], grepl("class=\"is-number\"", cells[i]), grepl("data-na=\"1\"", cells[i]))),
      auto_unbox = TRUE))
  })
  for (i in seq_along(cases)) {
    expect_equal(got[[i]], contract_keep(cases[[i]]), label = contract_label(cases[[i]], "html"))
  }
})

test_that("the generated filter() keeps the contract's rows on every backend", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  for (case in filter_contract()$cases) for (kind in c("memory", "duckdb", "arrow")) {
    got <- tryCatch(keep_code(case, kind), error = function(e) conditionMessage(e))
    expect_equal(got, contract_keep(case), label = contract_label(case, paste("code", kind)))
  }
})

test_that("a NaN of either sign is the text NaN, as in R", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  # JSON has one NaN; 0/0 and -(0/0) differ in the sign bit, which duckdb writes as "-nan"
  signed <- data.frame(x = c(1, 7, NA, NaN, Inf, 0 / 0, -(0 / 0)))
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "t", signed)
  written <- DBI::dbGetQuery(con, "SELECT CAST(x AS VARCHAR) AS s FROM t")$s
  expect_true(all(c("nan", "-nan") %in% written))

  # no NaN here: whether "nan" sorts before "NaN" depends on the locale
  plain <- data.frame(x = c(1, 7, NA, Inf))
  check <- function(data, val, keep) {
    for (op in names(keep)) {
      case <- list(type = "double", data = data, filter = list(op = op, val = val))
      for (runner in c("memory", "duckdb", "arrow", "code memory", "code duckdb", "code arrow")) {
        got <- tryCatch(switch(runner,
          memory = keep_memory(case),
          duckdb = ,
          arrow = keep_lazy(case, runner),
          # a raw Arrow table cannot order a number against text: it warns and compares in R
          withCallingHandlers(keep_code(case, sub("code ", "", runner)), warning = function(w) {
            if (grepl("not supported in Arrow", conditionMessage(w))) invokeRestart("muffleWarning")
          })
        ), error = function(e) conditionMessage(e))
        expect_equal(got, as.integer(keep[[op]]), label = sprintf("%s \"%s\" [%s]", op, val, runner))
      }
    }
  }
  check(signed, "NaN", list(equals = c(4, 6, 7), not_equals = c(1, 2, 5), gt = NULL,
                            gte = c(4, 6, 7), lt = c(1, 2, 5), lte = c(1, 2, 4, 5, 6, 7)))
  check(signed, "nan", list(equals = NULL, not_equals = c(1, 2, 4, 5, 6, 7)))
  check(signed, "-nan", list(equals = NULL, not_equals = c(1, 2, 4, 5, 6, 7)))
  check(plain, "nan", list(gt = NULL, gte = NULL, lt = c(1, 2, 4), lte = c(1, 2, 4)))
})

test_that("the contract names the operators R and the popover know", {
  ops <- filter_contract()$operators
  names <- vapply(ops, function(o) o$name, "")
  # the arms of the switch() in sv_filter_condition(), its error arm aside
  arms <- function(e) {
    if (!is.call(e)) return(NULL)
    if (identical(e[[1]], as.name("switch"))) return(setdiff(base::names(e)[-(1:2)], ""))
    unlist(lapply(as.list(e), arms))
  }
  # a table operator has no column: the card's row-filter menu offers it, not the column popover
  table_ops <- names[vapply(ops, function(o) o$arity == "table", logical(1))]
  expect_setequal(table_ops, c("any_na", "complete"))
  expect_setequal(setdiff(names, table_ops), arms(body(sideview:::sv_filter_condition)))
  for (o in ops[!names %in% table_ops]) {
    written <- sideview:::sv_filter_condition("col", o$name, "val")
    expect_equal(gsub("\"val\"", "val", written), o$code, label = o$name)
  }
  js <- paste(readLines(system.file("www", "sideview.js", package = "sideview"), warn = FALSE), collapse = "\n")
  popover <- sub("(?s)^.*?openFilterPopover = function.*?var ops = \\[(.*?)\\];.*$", "\\1", js, perl = TRUE)
  offered <- regmatches(popover, gregexpr("\\['[a-z_]+'", popover))[[1]]
  offered <- gsub("[\\['']", "", offered)
  expect_setequal(offered, setdiff(names, table_ops))
  menu <- sub("(?s)^.*?var ROW_FILTERS = \\[(.*?)\\];.*$", "\\1", js, perl = TRUE)
  in_menu <- gsub("[\\['']", "", regmatches(menu, gregexpr("\\['[a-z_]+'", menu))[[1]])
  expect_setequal(in_menu, table_ops)
})
