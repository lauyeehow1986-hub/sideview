# Real-browser test of the report export in a saved widget (no R behind it): the .qmd is built in
# the page. Default is names, types and counts only; report_rows adds rows, report_hide blanks columns.

sv_rep_eng <- "document.querySelector('.sideview-container')._sideviewInstance"
sv_rep_wait <- "!!document.querySelector('.sideview-container')._sideviewInstance && document.querySelectorAll('.sideview-card').length >= 2"

sv_rep_qmd <- function(widget_expr) {
  url <- sv_widget_url(widget_expr)
  w <- sv_open_page(url, 1360, 820, wait_for = sv_rep_wait)
  withr::defer_parent(try(w$close(), silent = TRUE))
  sv_js(w, paste0("(() => { ", sv_rep_eng, ".exportReport(); return true; })()"))
  qmd <- sv_js(w, paste0(sv_rep_eng, ".lastReportQmd"))
  list(qmd = qmd, errors = attr(w, "sv_errors")())
}

test_that("the widget report has no table values by default", {
  skip_if_no_browser()
  r <- sv_rep_qmd("sideview_widget(patients, visits, labs)")
  expect_match(r$qmd, "^---\n")
  expect_match(r$qmd, "### patients", fixed = TRUE)
  expect_match(r$qmd, "names, types and counts only", ignore.case = TRUE)
  expect_false(grepl("## Sample rows", r$qmd, fixed = TRUE))
  expect_false(grepl("P00001", r$qmd, fixed = TRUE))
  expect_equal(r$errors, character())
})

test_that("report_rows adds rows and report_hide blanks the named column", {
  skip_if_no_browser()
  r <- sv_rep_qmd("sideview_widget(patients, visits, labs, report_rows = 2, report_hide = 'patients.patient_id')")
  expect_match(r$qmd, "## Sample rows", fixed = TRUE)
  expect_match(r$qmd, "Hidden columns: patients.patient_id", fixed = TRUE)
  expect_match(r$qmd, "&#91;hidden&#93;", fixed = TRUE)
  expect_false(grepl("P00001", r$qmd, fixed = TRUE))
  expect_false(grepl("P00002", r$qmd, fixed = TRUE))
  expect_equal(r$errors, character())
})

test_that("a table cut by max_rows reports its true row count", {
  skip_if_no_browser()
  r <- sv_rep_qmd("sideview_widget(patients, visits, max_rows = 3)")
  n <- 200
  expect_match(r$qmd, sprintf("%s rows", format(n, scientific = FALSE)), fixed = TRUE)
  expect_equal(r$errors, character())
})
