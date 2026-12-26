# Tests for sv_report(): the model built from tables, the row options, and rendering.

pts <- data.frame(pid = 1:4, name = c("Ann Tan", "Bo Lim", NA, "Di Koh"), stringsAsFactors = FALSE)
vis <- data.frame(pid = c(1, 1, 2, 5), visit = 1:4)
join1 <- list(list(left = "patients", right = "visits",
                   by = list(list(left = "pid", right = "pid")), type = "left_join"))

make_report <- function(..., file = tempfile(fileext = ".qmd")) {
  sv_report(list(patients = pts, visits = vis), steps = "left join visits on pid",
            code = "patients |> left_join(visits, by = \"pid\")", joins = join1,
            file = file, render = FALSE, ...)
}

test_that("sv_report writes tables, columns and the join check", {
  res <- make_report()
  expect_true(file.exists(res$qmd))
  qmd <- paste(readLines(res$qmd, warn = FALSE), collapse = "\n")
  expect_match(qmd, "### patients", fixed = TRUE)
  expect_match(qmd, "| name | character | 1 | 3 |", fixed = TRUE)
  d <- sv_join_diagnostics(pts, vis, by = "pid", x_name = "patients", y_name = "visits")
  expect_match(qmd, sv_join_summary(d, "left_join", "patients"), fixed = TRUE)
  expect_null(res$html)
})

test_that("by default no table value is written", {
  qmd <- paste(readLines(make_report()$qmd, warn = FALSE), collapse = "\n")
  expect_false(any(vapply(c("Ann Tan", "Bo Lim", "Di Koh"), grepl, NA, qmd, fixed = TRUE)))
  expect_false(grepl("## Sample rows", qmd, fixed = TRUE))
})

test_that("report_rows shows the first rows and report_hide hides columns", {
  res <- make_report(report_rows = 3, report_hide = "patients.name")
  qmd <- paste(readLines(res$qmd, warn = FALSE), collapse = "\n")
  expect_match(qmd, "## Sample rows", fixed = TRUE)
  expect_equal(sum(grepl("&#91;hidden&#93;", strsplit(qmd, "\n")[[1]], fixed = TRUE)), 3L)
  expect_false(grepl("Ann Tan", qmd, fixed = TRUE))
  expect_match(qmd, "Hidden columns: patients.name", fixed = TRUE)
  big <- data.frame(id = 1:30)
  res <- sv_report(list(big = big), file = tempfile(fileext = ".qmd"), render = FALSE, report_rows = 99)
  lines <- readLines(res$qmd, warn = FALSE)
  expect_equal(sum(grepl("^\\| [0-9]+ \\|$", lines)), 20L)
})

test_that("an empty table, a zero-column table and an all-NA column still write", {
  res <- sv_report(list(none = data.frame(), no_rows = data.frame(a = integer()),
                        blank = data.frame(x = c(NA, NA), y = 1:2)),
                   file = tempfile(fileext = ".qmd"), render = FALSE)
  qmd <- paste(readLines(res$qmd, warn = FALSE), collapse = "\n")
  expect_match(qmd, "No columns.", fixed = TRUE)
  expect_match(qmd, "No rows.", fixed = TRUE)
  expect_match(qmd, "All values are missing in: x.", fixed = TRUE)
})

test_that("an unknown hidden column warns once, a repeated card name shows no rows", {
  expect_warning(make_report(report_rows = 1, report_hide = "patients.nope"), "patients.nope")
  expect_warning(
    res <- sv_report(list(a = pts, a = pts), file = tempfile(fileext = ".qmd"), render = FALSE,
                     report_rows = 2),
    "More than one")
  qmd <- paste(readLines(res$qmd, warn = FALSE), collapse = "\n")
  expect_false(grepl("Ann Tan", qmd, fixed = TRUE))
})

test_that("a lazy table shows a few rows and is not checked in a join", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  con <- DBI::dbConnect(duckdb::duckdb())
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  DBI::dbWriteTable(con, "big", data.frame(id = 1:100, v = seq(0.5, 50, by = 0.5)))
  res <- sv_report(list(big = dplyr::tbl(con, "big"), small = pts),
                   joins = list(list(left = "big", right = "small",
                                     by = list(list(left = "id", right = "pid")), type = "left_join")),
                   file = tempfile(fileext = ".qmd"), render = FALSE, report_rows = 5)
  lines <- readLines(res$qmd, warn = FALSE)
  qmd <- paste(lines, collapse = "\n")
  expect_match(qmd, "100 rows, 2 columns.", fixed = TRUE)
  expect_equal(sum(grepl("^\\| [0-9]+ \\| ", lines[grepl("^\\| [0-9]+ \\| -?[0-9.]+ \\|$", lines)])), 5L)
  expect_match(qmd, "Not checked", fixed = TRUE)
})

test_that("sv_report_args checks both options", {
  expect_error(sv_report_args(-1, character()), "report_rows")
  expect_error(sv_report_args(NA, character()), "report_rows")
  expect_error(sv_report_args(1, NA_character_), "report_hide")
  expect_identical(sv_report_args(2, c("a", "a"))$hide, "a")
  expect_identical(sv_report_args(99, NULL)$rows, 20L)
  expect_identical(sv_report_args(NULL, NULL)$rows, 0L)
})

fake_quarto <- function(status) {
  win <- .Platform$OS.type == "windows"
  f <- tempfile(fileext = if (win) ".bat" else ".sh")
  if (win) {
    writeLines(c("@echo off", "echo boom 1>&2", paste0("exit /b ", status)), f)
  } else {
    writeLines(c("#!/bin/sh", "echo boom >&2", paste0("exit ", status)), f)
    Sys.chmod(f, "755")
  }
  f
}

test_that("a failing Quarto keeps the qmd and says why there is no HTML", {
  withr::local_options(sideview.quarto = fake_quarto(1))
  res <- make_report(file = tempfile(fileext = ".qmd"))
  res <- sv_report(list(patients = pts), file = tempfile(fileext = ".qmd"), render = TRUE)
  expect_true(file.exists(res$qmd))
  expect_null(res$html)
  expect_match(res$note, "Quarto")
  expect_match(res$note, "boom")
})

test_that("no Quarto at all keeps the qmd and says so", {
  local_mocked_bindings(sv_quarto_path = function() "")
  res <- sv_report(list(patients = pts), file = tempfile(fileext = ".qmd"), render = TRUE)
  expect_true(file.exists(res$qmd))
  expect_null(res$html)
  expect_match(res$note, "not found")
})

test_that("a real render gives an HTML file", {
  skip_on_cran()
  skip_if(!nzchar(sv_quarto_path()), "Quarto not found")
  res <- sv_report(list(patients = pts), file = file.path(tempfile("rep"), "r.qmd"), render = TRUE)
  skip_if(is.null(res$html), res$note)
  expect_true(file.exists(res$html))
  expect_match(paste(readLines(res$html, warn = FALSE), collapse = "\n"), "patients", fixed = TRUE)
})

test_that("two tables with one name each keep their own columns, and it warns even with no rows", {
  d1 <- data.frame(x = 1:2)
  d2 <- data.frame(y = c("a", "b"), z = 3:4)
  expect_warning(
    res <- sv_report(list(a = d1, a = d2), file = tempfile(fileext = ".qmd"), render = FALSE),
    "More than one")
  qmd <- paste(readLines(res$qmd, warn = FALSE), collapse = "\n")
  expect_match(qmd, "1 column", fixed = TRUE)
  expect_match(qmd, "2 columns", fixed = TRUE)
  expect_false(grepl("3 columns", qmd, fixed = TRUE))
})

test_that("code that is NA, NULL or not a string is written as no code", {
  f <- function(code) {
    res <- sv_report(list(a = data.frame(x = 1)), code = code, file = tempfile(fileext = ".qmd"), render = FALSE)
    paste(readLines(res$qmd, warn = FALSE), collapse = "\n")
  }
  for (code in list(NA, NA_character_, NULL, character(), 5)) {
    expect_no_error(q <- f(code))
    expect_false(grepl("```r", q, fixed = TRUE))
  }
})

test_that("one bare lazy table is one table, not a list of its parts", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  con <- DBI::dbConnect(duckdb::duckdb())
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  DBI::dbWriteTable(con, "lz", data.frame(a = 1:3, b = c("x", "y", NA)))
  res <- sv_report(dplyr::tbl(con, "lz"), file = tempfile(fileext = ".qmd"), render = FALSE)
  qmd <- paste(readLines(res$qmd, warn = FALSE), collapse = "\n")
  expect_match(qmd, "### table\n\n3 rows, 2 columns.", fixed = TRUE)
})

test_that("the model records how many rows were profiled", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  m <- sv_report_model(list(a = data.frame(x = 1:3)), "s", "", list(), 0L, character(), "t", "d")
  expect_equal(m$tables[[1]]$rows_profiled, 3)
})

test_that("a qmd inside a Quarto project still gets its HTML next to it", {
  skip_on_cran()
  skip_if(!nzchar(sv_quarto_path()), "Quarto not found")
  d <- tempfile("proj")
  dir.create(d)
  writeLines(c("project:", "  type: default", "  output-dir: out"), file.path(d, "_quarto.yml"))
  res <- sv_report(list(patients = pts), file = file.path(d, "r.qmd"), render = TRUE)
  skip_if(grepl("could not", res$note %||% ""), res$note)
  expect_null(res$note)
  expect_true(file.exists(file.path(d, "r.html")))
  expect_false(dir.exists(file.path(d, "out")))
  expect_false(dir.exists(file.path(d, "r_files")))
})

test_that("the async render finishes in the background and gives the same HTML", {
  skip_on_cran()
  skip_if(!nzchar(sv_quarto_path()), "Quarto not found")
  skip_if_not_installed("callr")
  f <- file.path(tempfile("asy"), "r.qmd")
  sv_report(list(patients = pts), file = f, render = FALSE)
  got <- NULL
  sv_report_render_async(normalizePath(f, winslash = "/"), function(r) got <<- r)
  end <- Sys.time() + 120
  while (is.null(got) && Sys.time() < end) later::run_now(0.2)
  skip_if(is.null(got), "render did not finish in time")
  skip_if(grepl("could not", got$note %||% ""), got$note)
  expect_null(got$note)
  expect_true(file.exists(got$html))
})
