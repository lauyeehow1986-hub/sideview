skip_if_not_installed("pointblank")

d <- data.frame(
  USUBJID = c("1", "1", "2", NA, NA),
  AGE = c(30, 999, NA, 40, 40),
  SEX = c("M", "Mlae", "F", NA, "M"),
  D = as.Date(c("2024-01-01", "2025-06-01", NA, "2023-12-31", "2024-03-03")),
  stringsAsFactors = FALSE
)

pb_fail <- function(step) {
  agent <- pointblank::interrogate(step(pointblank::create_agent(tbl = d)))
  rep <- as.data.frame(pointblank::get_agent_report(agent, display_table = FALSE))
  as.integer(rep$units - rep$n_pass)
}

test_that("range counts what pointblank counts", {
  expect_equal(
    sv_rule_check(d, "AGE", list(kind = "range", left = 0, right = 150))$n_fail,
    pb_fail(function(a) pointblank::col_vals_between(a, "AGE", 0, 150, na_pass = TRUE))
  )
  expect_equal(
    sv_rule_check(d, "AGE", list(kind = "range", left = 35, right = NULL))$n_fail,
    pb_fail(function(a) pointblank::col_vals_gte(a, "AGE", 35, na_pass = TRUE))
  )
  expect_equal(
    sv_rule_check(d, "AGE", list(kind = "range", left = NULL, right = 100))$n_fail,
    pb_fail(function(a) pointblank::col_vals_lte(a, "AGE", 100, na_pass = TRUE))
  )
  expect_equal(
    sv_rule_check(d, "D", list(kind = "range", left = "2024-01-01", right = "2024-12-31"))$n_fail,
    pb_fail(function(a) pointblank::col_vals_between(
      a, "D", as.Date("2024-01-01"), as.Date("2024-12-31"), na_pass = TRUE))
  )
  res <- sv_rule_check(d, "AGE", list(kind = "range", left = 0, right = 150))
  expect_equal(res$n, 5L)
  expect_null(res$seen)
})

test_that("in_set counts missing values and values outside the set", {
  expect_equal(
    sv_rule_check(d, "SEX", list(kind = "in_set", set = c("M", "F")))$n_fail,
    pb_fail(function(a) pointblank::col_vals_in_set(a, "SEX", c("M", "F")))
  )
  expect_equal(
    sv_rule_check(d, "AGE", list(kind = "in_set", set = c(30, 40)))$n_fail,
    pb_fail(function(a) pointblank::col_vals_in_set(a, "AGE", c(30, 40)))
  )
})

test_that("not_null counts a row once", {
  # pointblank makes one step per column: here each fails one row (the two
  # missing values sit in different rows), so the steps add up to the row count
  expect_equal(
    sv_rule_check(d, c("AGE", "SEX"), list(kind = "not_null"))$n_fail,
    sum(pb_fail(function(a) pointblank::col_vals_not_null(a, c("AGE", "SEX"))))
  )
  # a row missing both counts once, where the per-column steps would add two
  both <- data.frame(a = c(NA, 1, NA), b = c(NA, NA, 2))
  expect_equal(sv_rule_check(both, c("a", "b"), list(kind = "not_null"))$n_fail, 3L)
})

test_that("distinct counts every row of a repeated key, missing parts as values", {
  expect_equal(
    sv_rule_check(d, "USUBJID", list(kind = "distinct"))$n_fail,
    pb_fail(function(a) pointblank::rows_distinct(a, columns = pointblank::vars(USUBJID)))
  )
  expect_equal(
    sv_rule_check(d, c("USUBJID", "SEX"), list(kind = "distinct"))$n_fail,
    pb_fail(function(a) pointblank::rows_distinct(
      a, columns = pointblank::vars(USUBJID, SEX)))
  )
})

test_that("seen lists distinct values only on request and up to 50", {
  expect_equal(
    sv_rule_check(d, "SEX", list(kind = "not_null"), seen = TRUE)$seen,
    c("F", "M", "Mlae")
  )
  expect_null(sv_rule_check(d, "SEX", list(kind = "not_null"))$seen)
  big <- data.frame(v = as.character(seq_len(51)))
  expect_null(sv_rule_check(big, "v", list(kind = "not_null"), seen = TRUE)$seen)
  num <- data.frame(v = c(10, 9, 100, NA))
  expect_equal(sv_rule_check(num, "v", list(kind = "not_null"), seen = TRUE)$seen, c(9, 10, 100))
  # a Date is listed as text, in date order
  expect_equal(
    sv_rule_check(d, "D", list(kind = "not_null"), seen = TRUE)$seen,
    c("2023-12-31", "2024-01-01", "2024-03-03", "2025-06-01")
  )
  # nothing but missing values, or no rows: an empty list, not NULL
  expect_identical(
    sv_rule_check(data.frame(v = c(NA_character_, NA)), "v", list(kind = "not_null"), seen = TRUE)$seen,
    character(0)
  )
  expect_identical(
    sv_rule_check(data.frame(v = c(NA_real_, NA)), "v", list(kind = "not_null"), seen = TRUE)$seen,
    numeric(0)
  )
  expect_identical(
    sv_rule_check(data.frame(v = numeric(0)), "v", list(kind = "not_null"), seen = TRUE)$seen,
    numeric(0)
  )
})

test_that("bad input errors clearly", {
  expect_error(sv_rule_check(d, "AGE", list(kind = "bogus")), "Unknown rule kind")
  expect_error(sv_rule_check(d, "NOPE", list(kind = "not_null")), "NOPE")
  expect_error(sv_rule_check(d, "SEX", list(kind = "range", left = 0, right = 1)), "numeric or Date")
})
