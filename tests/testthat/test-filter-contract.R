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
  # sv_rows_html() writes as.character(), and "NA" for a missing value (NaN included), so these
  # cases' rows depend on something the cell no longer says. Task 4 removes the exclusions.
  ambiguous <- c(
    # a missing value and the text "NA" look alike in a text column
    "contains finds the text NA, not a missing value",
    "equals the text NA is not a missing value",
    "not_equals keeps the empty string and the text NA",
    "not_equals on a factor",
    "not_equals keeps the empty string (character, no NA text)",
    "not_equals keeps the empty string (factor, no NA text)",
    # NaN and a missing value look alike in a number column compared as text
    "not_equals a double with text keeps NaN",
    "not_equals a number R does not read",
    "not_equals nan is not R's spelling",
    "equals the text NaN"
  )
  all_cases <- filter_contract()$cases
  expect_true(all(ambiguous %in% vapply(all_cases, function(case) case$name, "")))
  cases <- Filter(function(case) !case$name %in% ambiguous, all_cases)
  got <- keep_js(cases, cells = function(case) {
    x <- contract_frame(case)$x
    ifelse(is.na(x), "NA", as.character(x))
  })
  for (i in seq_along(cases)) {
    expect_equal(got[[i]], contract_keep(cases[[i]]), label = contract_label(cases[[i]], "html"))
  }
})

test_that("the generated filter() keeps the contract's rows on every backend", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  for (case in filter_contract()$cases) for (kind in c("memory", "duckdb", "arrow")) {
    got <- tryCatch(keep_code(case, kind), error = function(e) conditionMessage(e))
    expect_equal(got, contract_keep(case), label = contract_label(case, paste("code", kind)))
  }
})

test_that("a NaN of either sign is the text NaN, as in R", {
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
  expect_setequal(names, arms(body(sideview:::sv_filter_condition)))
  for (o in ops) {
    written <- sideview:::sv_filter_condition("col", o$name, "val")
    expect_equal(gsub("\"val\"", "val", written), o$code, label = o$name)
  }
  js <- paste(readLines(system.file("www", "sideview.js", package = "sideview"), warn = FALSE), collapse = "\n")
  popover <- sub("(?s)^.*?openFilterPopover = function.*?var ops = \\[(.*?)\\];.*$", "\\1", js, perl = TRUE)
  offered <- regmatches(popover, gregexpr("\\['[a-z_]+'", popover))[[1]]
  binary <- names[vapply(ops, function(o) o$arity, "") == "binary"]
  expect_setequal(gsub("[\\['']", "", offered), binary)
})
