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

# The browser twin, SideviewPipeline.ruleCheck(), gives what sv_rule_check() gives.
js_rule_check <- function(x, columns, rule, seen = FALSE) {
  cols <- lapply(columns, function(cn) {
    v <- x[[cn]]
    if (inherits(v, "Date")) v <- format(v)
    v
  })
  first <- x[[columns[1]]]
  type <- if (inherits(first, "Date")) "Date" else if (is.numeric(first)) "numeric" else "character"
  run_pipeline_js(sprintf(
    "out = P.ruleCheck(%s, %s, { type: %s, seen: %s });",
    jsonlite::toJSON(cols, na = "null", auto_unbox = FALSE, digits = NA),
    jsonlite::toJSON(rule, auto_unbox = TRUE, null = "null", digits = NA),
    jsonlite::toJSON(type, auto_unbox = TRUE),
    if (seen) "true" else "false"
  ))
}

expect_rule_twin <- function(x, columns, rule, seen = FALSE) {
  r <- sv_rule_check(x, columns, rule, seen = seen)
  j <- js_rule_check(x, columns, rule, seen = seen)
  expect_equal(j$n, r$n)
  expect_equal(j$n_fail, r$n_fail)
  if (is.null(r$seen)) {
    expect_null(j$seen)
  } else {
    expect_equal(as.vector(unlist(j$seen)), if (length(r$seen)) r$seen else NULL)
  }
}

test_that("ruleCheck equals sv_rule_check", {
  expect_rule_twin(d, "AGE", list(kind = "range", left = 0, right = 150))
  expect_rule_twin(d, "AGE", list(kind = "range", left = 35))
  expect_rule_twin(d, "AGE", list(kind = "range", right = 100))
  expect_rule_twin(d, "D", list(kind = "range", left = "2024-01-01", right = "2024-12-31"))
  expect_rule_twin(d, "SEX", list(kind = "in_set", set = c("M", "F")))
  expect_rule_twin(d, "AGE", list(kind = "in_set", set = c(30, 40)))
  expect_rule_twin(d, c("AGE", "SEX"), list(kind = "not_null"))
  both <- data.frame(a = c(NA, 1, NA), b = c(NA, NA, 2))
  expect_rule_twin(both, c("a", "b"), list(kind = "not_null"))
  expect_rule_twin(d, "USUBJID", list(kind = "distinct"))
  expect_rule_twin(d, c("USUBJID", "SEX"), list(kind = "distinct"))
  expect_rule_twin(data.frame(k = c(1, 1, 1, 2, 2, 3)), "k", list(kind = "distinct"))
})

test_that("ruleCheck lists seen values as sv_rule_check does", {
  nn <- list(kind = "not_null")
  expect_rule_twin(d, "SEX", nn, seen = TRUE)
  expect_rule_twin(d, "SEX", nn)
  expect_rule_twin(data.frame(v = as.character(seq_len(51))), "v", nn, seen = TRUE)
  expect_rule_twin(data.frame(v = c(10, 9, 100, NA)), "v", nn, seen = TRUE)
  expect_rule_twin(d, "D", nn, seen = TRUE)
  expect_rule_twin(data.frame(v = c(NA_character_, NA)), "v", nn, seen = TRUE)
  expect_rule_twin(data.frame(v = c(NA_real_, NA)), "v", nn, seen = TRUE)
  expect_rule_twin(data.frame(v = numeric(0)), "v", nn, seen = TRUE)
})

test_that("ruleCheck errors like sv_rule_check", {
  js_err <- function(cols, rule, type) {
    run_pipeline_js(sprintf(
      "try { P.ruleCheck(%s, %s, { type: %s }); out = 'no error'; } catch (e) { out = e.message; }",
      cols, rule, jsonlite::toJSON(type, auto_unbox = TRUE)))
  }
  expect_match(js_err('[[1]]', '{"kind":"bogus"}', "numeric"), "Unknown rule kind")
  expect_match(js_err('[["a"]]', '{"kind":"range","left":0,"right":1}', "character"), "numeric or Date")
  expect_match(js_err('[]', '{"kind":"not_null"}', "numeric"), "Column not in the table")
})
