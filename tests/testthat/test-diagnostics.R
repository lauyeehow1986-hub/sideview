# Slow file: skipped for CRAN (NOT_CRAN not true). The "slow tests" CI job runs it
# (.github/scripts/run-lazy-tests.R), so it is still tested on every push.
skip_on_cran()

# Tests for join diagnostics: sv_join_diagnostics() in R and its browser twin
# SideviewPipeline.joinDiagnostics() (used by the htmlwidget).

dplyr_rows <- function(x, y, by) {
  out <- list()
  for (j in c("left_join", "inner_join", "full_join", "right_join")) {
    out[[j]] <- nrow(getExportedValue("dplyr", j)(x, y, by = by, relationship = "many-to-many"))
  }
  out$semi_join <- nrow(dplyr::semi_join(x, y, by = by))
  out$anti_join <- nrow(dplyr::anti_join(x, y, by = by))
  out
}

test_that("row counts for every join type equal dplyr", {
  set.seed(42)
  for (i in 1:6) {
    x <- data.frame(
      id = sample(c(1:8, NA), 25, replace = TRUE),
      site = sample(c("a", "b", NA), 25, replace = TRUE),
      v = 1:25
    )
    y <- data.frame(
      pid = sample(c(3:12, NA), 18, replace = TRUE),
      site = sample(c("a", "b", "c"), 18, replace = TRUE),
      w = 1:18
    )
    for (by in list(c(id = "pid"), c(id = "pid", "site"))) {
      d <- sv_join_diagnostics(x, y, by)
      expect_identical(lapply(d$rows, as.integer), lapply(dplyr_rows(x, y, by), as.integer))
      expect_equal(d$matched_x, nrow(dplyr::semi_join(x, y, by = by)))
      by_x <- ifelse(nzchar(names(by)), names(by), by)
      expect_equal(d$matched_y, nrow(dplyr::semi_join(y, x, by = stats::setNames(by_x, unname(by)))))
    }
  }
})

test_that("relationship follows the keys that match", {
  rel <- function(x, y) sv_join_diagnostics(data.frame(k = x), data.frame(k = y), "k")$relationship
  expect_identical(rel(1:3, 1:3), "one-to-one")
  expect_identical(rel(1:3, c(1, 1, 2)), "one-to-many")
  expect_identical(rel(c(1, 1, 2), 1:3), "many-to-one")
  expect_identical(rel(c(1, 1, 2), c(1, 1)), "many-to-many")
  expect_identical(rel(1:3, 4:6), "no matches")
  # Duplicates that never match do not make a join many-to-many.
  expect_identical(rel(c(1, 2, 9, 9), c(1, 2, 8, 8)), "one-to-one")
})

test_that("summary fields, samples and warnings describe the join", {
  patients <- data.frame(id = c(1, 2, 3, 4, NA), age = 1:5)
  visits <- data.frame(id = c(1, 1, 2, 2, 5, 6, NA), visit = 1:7)
  d <- sv_join_diagnostics(patients, visits, "id", x_name = "patients", y_name = "visits")
  expect_s3_class(d, "sv_join_diagnostics")
  expect_identical(d$by, data.frame(x = "id", y = "id", stringsAsFactors = FALSE))
  expect_equal(c(d$n_x, d$n_y), c(5, 7))
  expect_equal(d$matched_x, 3)            # 1, 2 and NA (NA matches NA, as in dplyr)
  expect_equal(d$matched_y, 5)
  expect_equal(d$match_rate_x, 0.6)
  expect_equal(c(d$na_x, d$na_y), c(1, 1))
  expect_equal(c(d$dup_keys_x, d$dup_keys_y), c(0, 2))
  expect_identical(d$relationship, "one-to-many")
  expect_identical(d$unmatched_x, c("3", "4"))
  expect_identical(d$unmatched_y, c("5", "6"))
  expect_identical(d$status, "warn")
  expect_match(d$warnings, "dplyr matches NA to NA by default", all = FALSE)
  expect_length(d$type_issues, 0)

  expect_output(print(d), "Join of patients and visits by id is one to many.", fixed = TRUE)
  out <- capture.output(print(d))
  expect_match(out, "Rows by join type: left 7, inner 5", all = FALSE, fixed = TRUE)
  hint <- capture.output(print(sv_join_diagnostics(data.frame(k = "a"), data.frame(k = " a"), "k")))
  expect_match(hint, "Trimming whitespace would match 1 more x rows and 1 more y rows.", all = FALSE, fixed = TRUE)
  hint <- capture.output(print(sv_join_diagnostics(data.frame(k = "a"), data.frame(k = c("a", " a")), "k")))
  expect_match(hint, "Trimming whitespace would match 1 more y rows.", all = FALSE, fixed = TRUE)
  expect_output(print(sv_join_diagnostics(data.frame(id = 1), data.frame(id = 1), "id")),
                "Join of x and y by id is one to one.", fixed = TRUE)

  ok <- sv_join_diagnostics(data.frame(k = 1:3), data.frame(k = 1:3), "k")
  expect_identical(ok$status, "ok")
  expect_length(ok$warnings, 0)

  mm <- sv_join_diagnostics(data.frame(k = c(1, 1)), data.frame(k = c(1, 1, 1)), "k", x_name = "a")
  expect_match(mm$warnings[1], "Many-to-many: .* left join gives 6 rows from 2 a rows")

  low <- sv_join_diagnostics(data.frame(k = 1:10), data.frame(k = 1:2), "k")
  expect_match(low$warnings, "Only 20% of x rows", all = FALSE)

  big <- sv_join_diagnostics(data.frame(k = c(1e6, 2.5)), data.frame(k = c("1000000", "2.5")), "k")
  expect_equal(big$matched_x, 2)          # 1e6 is compared as "1000000", not "1e+06"
})

test_that("hints measure what trimming, case and leading zeros would recover", {
  x <- data.frame(code = c(" A1", "b2", "007", "x9"), stringsAsFactors = FALSE)
  y <- data.frame(code = c("A1", "B2", "7", "x9"), stringsAsFactors = FALSE)
  d <- sv_join_diagnostics(x, y, "code")
  fixes <- vapply(d$hints, `[[`, character(1), "fix")
  expect_identical(fixes, c("trim", "case", "zeros"))
  extra <- vapply(d$hints, `[[`, numeric(1), "extra_x")
  expect_equal(extra, c(1, 1, 1))          # each fix is measured on its own

  d2 <- sv_join_diagnostics(data.frame(k = " a"), data.frame(k = "a"), "k")
  expect_identical(vapply(d2$hints, `[[`, character(1), "fix"), "trim")
  expect_length(sv_join_diagnostics(data.frame(k = 1:2), data.frame(k = 1:2), "k")$hints, 0)
})

test_that("key type mismatches are errors and bad input is refused", {
  d <- sv_join_diagnostics(data.frame(id = c("1", "2")), data.frame(id = 1:2), "id",
                           x_name = "a", y_name = "b")
  expect_identical(d$status, "error")
  expect_match(d$type_issues, "id is character in a but numeric in b")
  expect_identical(sv_join_diagnostics(data.frame(id = factor("1")), data.frame(id = "1"), "id")$status, "ok")

  expect_error(sv_join_diagnostics(1:3, data.frame(), "a"), "data frames")
  expect_error(sv_join_diagnostics(data.frame(a = 1), data.frame(a = 1), character()), "at least one")
  expect_error(sv_join_diagnostics(data.frame(a = 1), data.frame(b = 1), "a", y_name = "visits"), "Not in visits: a")
})

test_that("the JS twin gives the same diagnostics as R", {
  set.seed(7)
  x <- data.frame(
    id = sample(c(1:6, NA), 30, replace = TRUE),
    site = sample(c("a", " a", "B", NA), 30, replace = TRUE),
    stringsAsFactors = FALSE
  )
  y <- data.frame(
    pid = sample(c(2:9, NA), 20, replace = TRUE),
    site = sample(c("a", "b", "c"), 20, replace = TRUE),
    stringsAsFactors = FALSE
  )
  cases <- list(c(id = "pid"), c(id = "pid", "site"), c(site = "site"))
  for (by in cases) {
    by_x <- ifelse(nzchar(names(by)), names(by), by)
    r <- sv_join_diagnostics(x, y, by, sample_n = 50, x_name = "x", y_name = "y")
    js <- run_pipeline_js(sprintf(
      "const x = %s; const y = %s; out = P.joinDiagnostics(x, y, %s, {sampleN: 50, xName: 'x', yName: 'y',
         xTypes: {id: 'integer', site: 'character'}, yTypes: {pid: 'integer', site: 'character'}});",
      jsonlite::toJSON(as.list(x), na = "null"), jsonlite::toJSON(as.list(y), na = "null"),
      jsonlite::toJSON(lapply(seq_along(by), function(i) list(left = by_x[i], right = unname(by[i]))), auto_unbox = TRUE)
    ))
    num <- c("n_x", "n_y", "distinct_x", "distinct_y", "distinct_matched", "matched_x", "matched_y",
             "na_x", "na_y", "dup_keys_x", "dup_keys_y", "match_rate_x", "match_rate_y")
    for (f in num) expect_equal(js[[f]], r[[f]], info = paste(f, paste(by, collapse = ",")))
    expect_identical(js$relationship, r$relationship)
    expect_equal(unlist(js$rows), unlist(r$rows))
    expect_setequal(unlist(js$unmatched_x), r$unmatched_x)
    expect_setequal(unlist(js$unmatched_y), r$unmatched_y)
    expect_identical(unlist(js$warnings) %||% character(0), r$warnings)
    expect_identical(js$status, r$status)
    expect_equal(vapply(js$hints, `[[`, character(1), "fix"), vapply(r$hints, `[[`, character(1), "fix"))
    expect_identical(js$strict_args, r$strict_args)
    expect_null(js$rule)
  }
  js <- run_pipeline_js("out = P.describeDiagnostics({relationship: 'one-to-many', match_rate_x: 0.975,
    rows: {left_join: 1240}}, 'left_join', 'patients');")
  expect_identical(js, "1:m · 98% of patients matched · 1,240 rows")
  # a check that could not run is its message, not a half-empty line
  js <- run_pipeline_js("out = P.describeDiagnostics({error: 'Not in labs: nope'}, 'left_join', 'labs');")
  expect_identical(js, "Not in labs: nope")
})

test_that("the server answers join_diagnostics_request on the full data", {
  patients <- data.frame(patient_id = 1:600, age = 30)
  visits <- data.frame(patient_id = c(rep(1:300, 2), 9999), v = 1)
  cards <- list(sv_normalize(patients, name = "patients"), sv_normalize(visits, name = "visits"))
  shiny::testServer(sideview_server(cards), {
    session$setInputs(join_diagnostics_request = list(
      id = "sig1", left = "patients", right = "visits",
      by = list(list(left = "patient_id", right = "patient_id"))
    ))
    msgs <- session$userData$custom_messages
    m <- msgs[[length(msgs)]]
    expect_identical(m$type, "sideview_join_diagnostics")
    expect_identical(m$message$id, "sig1")
    expect_equal(m$message$n_x, 600)
    expect_equal(m$message$matched_x, 300)
    expect_equal(m$message$rows$left_join, 900)
    expect_identical(m$message$relationship, "one-to-many")
    expect_identical(m$message$by, list(list(left = "patient_id", right = "patient_id")))
    expect_type(m$message$warnings, "list")

    session$setInputs(join_diagnostics_request = list(
      id = "sig2", left = "patients", right = "nope",
      by = list(list(left = "patient_id", right = "patient_id"))
    ))
    msgs <- session$userData$custom_messages
    m <- msgs[[length(msgs)]]
    expect_identical(m$message$id, "sig2")
    expect_match(m$message$error, "both tables")
  })
})

# ---- date rules (sideview 0.4.0) -----------------------------------------------

# rule_tables() and rule_cases() are in helper-rules.R (test-lazy.R uses them too).

# The dplyr reference of a rule: the table x (with window helpers) and the join_by().
rule_reference <- function(shape, t, from = -7, to = 7, inclusive = TRUE) {
  x <- t$x
  by <- switch(shape,
    between = dplyr::join_by(id, between(xd, ys, ye)),
    overlaps = dplyr::join_by(id, overlaps(xd, xe, ys, ye)),
    window = {
      x$.lo <- x$xd + from * t$unit
      x$.hi <- x$xd + to * t$unit
      dplyr::join_by(id, between(y$yd, x$.lo, x$.hi))
    },
    before = if (inclusive) dplyr::join_by(id, closest(xd >= yd)) else dplyr::join_by(id, closest(xd > yd)),
    after = if (inclusive) dplyr::join_by(id, closest(xd <= yd)) else dplyr::join_by(id, closest(xd < yd)))
  list(x = x, by = by)
}

test_that("a rule check counts like dplyr", {
  rules <- list(
    list(shape = "between", xCol = "xd", yFrom = "ys", yTo = "ye"),
    list(shape = "overlaps", xFrom = "xd", xTo = "xe", yFrom = "ys", yTo = "ye"),
    list(shape = "window", xCol = "xd", yCol = "yd", from = -7, to = 7),
    list(shape = "window", xCol = "xd", yCol = "yd", from = 0, to = 3),
    list(shape = "window", xCol = "xd", yCol = "yd", from = -10, to = -2),
    list(shape = "before", xCol = "xd", yCol = "yd", inclusive = TRUE),
    list(shape = "before", xCol = "xd", yCol = "yd", inclusive = FALSE),
    list(shape = "after", xCol = "xd", yCol = "yd", inclusive = TRUE),
    list(shape = "after", xCol = "xd", yCol = "yd", inclusive = FALSE)
  )
  n_checked <- 0L
  for (kind in c("Date", "date-time", "numeric")) for (seed in 1:5) for (rule in rules) {
    t <- rule_tables(kind, seed)
    ref <- rule_reference(rule$shape, t, rule$from, rule$to, !identical(rule$inclusive, FALSE))
    d <- sv_join_diagnostics(t$x[c("id", "xd", "xe")], t$y, "id", rule = rule)
    jn <- function(f, ...) f(ref$x, t$y, by = ref$by, na_matches = "never", ...)
    lab <- paste(kind, seed, rule$shape, rule$from, rule$inclusive)
    expect_equal(d$rows$left_join, nrow(jn(dplyr::left_join, relationship = "many-to-many")), label = lab)
    expect_equal(d$rows$inner_join, nrow(jn(dplyr::inner_join, relationship = "many-to-many")), label = lab)
    expect_equal(d$rows$semi_join, nrow(jn(dplyr::semi_join)), label = lab)
    expect_equal(d$rows$anti_join, nrow(jn(dplyr::anti_join)), label = lab)
    if (rule$shape %in% c("between", "window", "overlaps")) {
      expect_equal(d$rows$right_join, nrow(jn(dplyr::right_join, relationship = "many-to-many")), label = lab)
      expect_equal(d$rows$full_join, nrow(jn(dplyr::full_join, relationship = "many-to-many")), label = lab)
    } else {
      expect_true(is.na(d$rows$right_join), label = lab)
      expect_true(is.na(d$rows$full_join), label = lab)
    }
    inner <- jn(dplyr::inner_join, relationship = "many-to-many")
    expect_equal(d$matched_x, dplyr::n_distinct(inner$.i), label = lab)
    n_checked <- n_checked + 1L
  }
  expect_equal(n_checked, 135L)
})

rule_visits <- function(ids = 1:3) {
  data.frame(id = ids, visit_date = rep(as.Date("2024-01-10"), length(ids)))
}
win7 <- list(shape = "window", xCol = "visit_date", yCol = "lab_date", from = -7, to = 7)

test_that("rule fields and strict_args", {
  d0 <- as.Date("2024-01-10")
  visits <- rule_visits()
  labs <- data.frame(id = c(1, 1, 2, 9), lab_date = d0 + c(-2, 2, 50, 0))
  d <- sv_join_diagnostics(visits, labs, "id", rule = win7)
  expect_equal(c(d$matched_x, d$matched_y), c(1, 2))
  expect_identical(d$relationship, "one-to-many")
  # one labs row has no partner: no unmatched = "error" on left or inner
  expect_identical(d$strict_args$left_join, list(relationship = "one-to-many"))
  expect_identical(d$strict_args$inner_join, list(relationship = "one-to-many"))
  expect_identical(d$strict_args$right_join, list(relationship = "one-to-many"))
  expect_identical(d$strict_args$full_join, list(relationship = "one-to-many"))
  expect_identical(names(d$strict_args), c("left_join", "inner_join", "right_join", "full_join"))
  # ids 1 and 2 have a key partner but only id 1 has a rule pair (hand count: 1 x row, 1 y row)
  expect_equal(d$rule_dropped_x, 1)
  expect_equal(d$rule_dropped_y, 1)
  expect_identical(d$rule$shape, "window")
  expect_identical(d$rule$from, -7)

  # everything matches: Strict can also write unmatched = "error"
  v2 <- rule_visits(1:2)
  l2 <- data.frame(id = c(1, 1, 2), lab_date = d0 + c(-2, 2, 1))
  f <- sv_join_diagnostics(v2, l2, "id", rule = win7)
  full <- list(relationship = "one-to-many", unmatched = "error")
  expect_identical(f$strict_args$left_join, full)
  expect_identical(f$strict_args$inner_join, full)
  expect_identical(f$strict_args$right_join, full)
  expect_identical(f$strict_args$full_join, list(relationship = "one-to-many"))
  expect_equal(c(f$rule_dropped_x, f$rule_dropped_y), c(0, 0))
  # visit 2 has no labs row: left and inner cannot say "error", right can
  l3 <- data.frame(id = c(1, 1), lab_date = d0 + c(-2, 2))
  g <- sv_join_diagnostics(v2, l3, "id", rule = win7)
  expect_identical(g$strict_args$left_join, full)
  expect_identical(g$strict_args$right_join, list(relationship = "one-to-many"))
  expect_identical(g$strict_args$inner_join, list(relationship = "one-to-many"))

  # no matches: no entry at all
  none <- sv_join_diagnostics(visits, data.frame(id = 1, lab_date = d0 + 99), "id", rule = win7)
  expect_identical(none$relationship, "no matches")
  expect_length(none$strict_args, 0)

  # nearest match: no right or full entry, and no right/full row counts
  b <- sv_join_diagnostics(v2, l2, "id",
                           rule = list(shape = "before", xCol = "visit_date", yCol = "lab_date", inclusive = TRUE))
  expect_true(is.na(b$rows$right_join))
  expect_true(is.na(b$rows$full_join))
  expect_identical(names(b$strict_args), c("left_join", "inner_join"))
  expect_identical(b$rule$inclusive, TRUE)
})

test_that("no rule changes nothing but adds strict_args", {
  patients <- data.frame(id = c(1, 2, 3, 4, NA), age = 1:5)
  visits <- data.frame(id = c(1, 1, 2, 2, 5, 6, NA), visit = 1:7)
  d <- sv_join_diagnostics(patients, visits, "id", x_name = "patients", y_name = "visits")
  expect_identical(names(d), c("by", "n_x", "n_y", "distinct_x", "distinct_y", "distinct_matched",
                               "matched_x", "matched_y", "match_rate_x", "match_rate_y", "na_x", "na_y",
                               "dup_keys_x", "dup_keys_y", "relationship", "rows", "unmatched_x",
                               "unmatched_y", "type_issues", "hints", "x_name", "y_name", "strict_args", "warnings",
                               "status"))
  expect_null(d$rule)
  expect_match(d$warnings, "dplyr matches NA to NA by default", fixed = TRUE, all = FALSE)
  expect_identical(d$strict_args$left_join, list(relationship = "one-to-many"))
  expect_identical(names(d$strict_args), c("left_join", "inner_join", "right_join", "full_join"))
  all <- sv_join_diagnostics(data.frame(k = 1:3), data.frame(k = 1:3), "k")
  expect_identical(all$strict_args$full_join, list(relationship = "one-to-one"))
  expect_identical(all$strict_args$inner_join, list(relationship = "one-to-one", unmatched = "error"))
})

test_that("print and json show the rule", {
  d0 <- as.Date("2024-01-10")
  d <- sv_join_diagnostics(rule_visits(1:2), data.frame(id = c(1, 1, 2), lab_date = d0 + c(-2, 2, 40)),
                           "id", rule = win7)
  out <- capture.output(print(d))
  expect_match(out, "Date rule: lab_date within -7..+7 days of visit_date.", fixed = TRUE, all = FALSE)
  expect_match(out, "The rule drops", fixed = TRUE, all = FALSE)

  b <- sv_join_diagnostics(rule_visits(1:2), data.frame(id = c(1, 2), lab_date = d0 + c(-2, 1)), "id",
                           rule = list(shape = "before", xCol = "visit_date", yCol = "lab_date"))
  j <- sv_join_diagnostics_json(b)
  expect_false("right_join" %in% names(j$rows))
  expect_false("full_join" %in% names(j$rows))
  expect_true(all(c("left_join", "inner_join", "semi_join", "anti_join") %in% names(j$rows)))
  txt <- jsonlite::toJSON(j, auto_unbox = TRUE, null = "null")
  expect_false(grepl("right_join", txt, fixed = TRUE))
  none <- sv_join_diagnostics_json(sv_join_diagnostics(data.frame(k = 1), data.frame(k = 2), "k"))
  expect_identical(as.character(jsonlite::toJSON(none$strict_args, auto_unbox = TRUE)), "{}")
})

test_that("a rule changes the missing-key warning", {
  d0 <- as.Date("2024-01-10")
  v <- data.frame(id = c(1, NA), visit_date = d0)
  l <- data.frame(id = c(1, NA, NA), lab_date = d0)
  d <- sv_join_diagnostics(v, l, "id", rule = win7, x_name = "visits", y_name = "labs")
  expect_true(paste0("Missing keys (1 in visits, 2 in labs): with a date rule they match nothing ",
                     "(na_matches = \"never\").") %in% d$warnings)
  # a missing key matches nothing under a rule: the NA rows have no partner
  expect_equal(d$matched_x, 1)
  expect_equal(d$matched_y, 1)
  expect_equal(c(d$na_x, d$na_y), c(1, 2))
})

test_that("a bad rule stops with the shared message", {
  v <- rule_visits()
  l <- data.frame(id = 1, lab_date = as.Date("2024-01-10"))
  bad <- function(...) modifyList(win7, list(...))
  expect_error(sv_join_diagnostics(v, l, "id", rule = bad(from = 7.5)), "Window bounds must be whole numbers")
  expect_error(sv_join_diagnostics(v, l, "id", rule = bad(from = 9, to = 7)), "must not be after its end")
  expect_error(sv_join_diagnostics(v, l, "id", rule = bad(yCol = "nope")), "nope is not a date")
  expect_error(sv_join_diagnostics(v, l, "id", rule = list(shape = "zig")), "Unknown date rule.")
})

test_that("sv_join_rule_problem and sv_join_rule_label match the browser", {
  kx <- c(a = "Date", n = "numeric", t = "date-time", c = "character")
  ky <- c(b = "Date", n2 = "numeric", t2 = "date-time")
  w <- function(...) modifyList(list(shape = "window", xCol = "a", yCol = "b", from = -7, to = 7), list(...))
  p <- function(r, type = "left_join") sv_join_rule_problem(r, kx, ky, type)
  expect_null(p(w()))
  expect_identical(p(list(shape = "zig")), "Unknown date rule.")
  expect_identical(p(NULL), "Unknown date rule.")
  expect_identical(p(w(yCol = "")), "Pick a column for every slot.")
  expect_identical(p(list(shape = "between", xCol = "a", yFrom = "b")), "Pick a column for every slot.")
  expect_identical(p(w(xCol = "c")), "c is not a date, date-time or number.")
  expect_identical(p(w(yCol = "zzz")), "zzz is not a date, date-time or number.")
  expect_identical(p(w(yCol = "t2")), "a is Date but t2 is date-time: both sides of a date rule need the same kind.")
  expect_identical(p(w(yCol = "n2")), "a is Date but n2 is numeric: both sides of a date rule need the same kind.")
  bounds <- "Window bounds must be whole numbers from -3650 to 3650."
  expect_identical(p(w(from = "7.5")), bounds)
  expect_identical(p(w(from = -3651)), bounds)
  expect_identical(p(w(to = 3651)), bounds)
  expect_identical(p(utils::modifyList(w(), list(to = NULL))), bounds)
  expect_identical(p(w(from = "abc")), bounds)
  expect_identical(p(w(from = 8, to = 7)), "The window start must not be after its end.")
  expect_null(p(w(from = "-7", to = "7")))
  expect_null(p(w(from = -3650, to = 3650)))
  nearest <- "A nearest-match rule works with left, inner, semi and anti joins only."
  expect_identical(p(list(shape = "before", xCol = "a", yCol = "b"), "right_join"), nearest)
  expect_identical(p(list(shape = "after", xCol = "a", yCol = "b"), "full_join"), nearest)
  expect_null(p(list(shape = "after", xCol = "a", yCol = "b"), "semi_join"))
  expect_null(p(w(), "right_join"))

  L <- sv_join_rule_label
  expect_identical(L(list(shape = "window", xCol = "v", yCol = "l", from = 0, to = 3), "Date"), "l within 0..+3 days of v")
  expect_identical(L(list(shape = "window", xCol = "v", yCol = "l", from = -10, to = -2), "date-time"),
                   "l within -10..-2 days of v")
  expect_identical(L(list(shape = "window", xCol = "vady", yCol = "ady", from = -7, to = 7), "numeric"),
                   "ady within -7..+7 of vady")
  expect_identical(L(list(shape = "before", xCol = "visit_date", yCol = "lab_date"), "Date"),
                   "last lab_date on or before visit_date")
  expect_identical(L(list(shape = "before", xCol = "visit_date", yCol = "lab_date", inclusive = FALSE), "Date"),
                   "last lab_date before visit_date")
  expect_identical(L(list(shape = "after", xCol = "visit_date", yCol = "lab_date", inclusive = TRUE), "Date"),
                   "first lab_date on or after visit_date")
  expect_identical(L(list(shape = "after", xCol = "visit_date", yCol = "lab_date", inclusive = FALSE), "Date"),
                   "first lab_date after visit_date")
  expect_identical(L(list(shape = "between", xCol = "visit_date", yFrom = "start", yTo = "end"), "Date"),
                   "visit_date between start and end")
  expect_identical(L(list(shape = "overlaps", xFrom = "ae_start", xTo = "ae_end", yFrom = "start", yTo = "end"), "Date"),
                   "ae_start..ae_end overlaps start..end")
})

# ---- the JS twin with a rule ------------------------------------------------------

# Columns as the browser holds them: Dates and POSIXct as format() text (UTC fixtures).
rule_js_col <- function(v) I(if (inherits(v, c("Date", "POSIXt"))) format(v) else v)

# Run P.joinDiagnostics() once over many cases (each a list of x, y, by, rule).
rule_js_check <- function(cases) {
  payload <- lapply(cases, function(cs) {
    by_x <- if (is.null(names(cs$by))) cs$by else ifelse(nzchar(names(cs$by)), names(cs$by), cs$by)
    list(
      x = lapply(cs$x, rule_js_col), y = lapply(cs$y, rule_js_col),
      by = lapply(seq_along(cs$by), function(i) list(left = by_x[i], right = unname(cs$by[i]))),
      rule = cs$rule,
      xTypes = lapply(cs$x, function(v) class(v)[1]), yTypes = lapply(cs$y, function(v) class(v)[1])
    )
  })
  json <- jsonlite::toJSON(payload, auto_unbox = TRUE, na = "null", null = "null", digits = NA)
  run_pipeline_js(sprintf(
    "const cases = %s; out = cases.map(c => P.joinDiagnostics(c.x, c.y, c.by,
       {rule: c.rule, sampleN: 50, xName: 'x', yName: 'y', xTypes: c.xTypes, yTypes: c.yTypes}));", json))
}

expect_rule_twin <- function(js, r, lab) {
  num <- c("n_x", "n_y", "distinct_x", "distinct_y", "distinct_matched", "matched_x", "matched_y",
           "match_rate_x", "match_rate_y", "na_x", "na_y", "dup_keys_x", "dup_keys_y",
           "rule_dropped_x", "rule_dropped_y")
  for (f in num) expect_equal(js[[f]], r[[f]], label = paste(lab, f))
  expect_identical(js$relationship, r$relationship, label = lab)
  expect_identical(js$rule_kind, r$rule_kind, label = lab)
  expect_equal(js$rule, r$rule, label = lab)
  rows <- Filter(Negate(is.na), r$rows)
  expect_identical(names(js$rows), names(rows), label = lab)
  expect_equal(unlist(js$rows), unlist(rows), label = lab)
  none <- function(s) if (length(s)) s else list()
  expect_identical(none(js$strict_args), none(r$strict_args), label = lab)
  expect_setequal(as.character(unlist(js$unmatched_x)), r$unmatched_x)
  expect_setequal(as.character(unlist(js$unmatched_y)), r$unmatched_y)
  hint <- function(h) lapply(h, function(e) list(fix = e$fix, extra_x = as.numeric(e$extra_x),
                                                  extra_y = as.numeric(e$extra_y)))
  expect_identical(hint(js$hints), hint(r$hints), label = lab)
  expect_identical(as.character(unlist(js$warnings)), r$warnings, label = lab)
  expect_identical(js$status, r$status, label = lab)
}

test_that("the JS twin gives the same rule check as R", {
  rules <- list(
    list(shape = "between", xCol = "xd", yFrom = "ys", yTo = "ye"),
    list(shape = "overlaps", xFrom = "xd", xTo = "xe", yFrom = "ys", yTo = "ye"),
    list(shape = "window", xCol = "xd", yCol = "yd", from = -7, to = 7),
    list(shape = "window", xCol = "xd", yCol = "yd", from = 0, to = 3),
    list(shape = "window", xCol = "xd", yCol = "yd", from = -10, to = -2),
    list(shape = "before", xCol = "xd", yCol = "yd", inclusive = TRUE),
    list(shape = "before", xCol = "xd", yCol = "yd", inclusive = FALSE),
    list(shape = "after", xCol = "xd", yCol = "yd", inclusive = TRUE),
    list(shape = "after", xCol = "xd", yCol = "yd", inclusive = FALSE)
  )
  cases <- list()
  for (kind in c("Date", "date-time", "numeric")) for (seed in 1:5) for (rule in rules) {
    t <- rule_tables(kind, seed)
    cases[[length(cases) + 1L]] <- list(x = t$x[c("id", "xd", "xe")], y = t$y, by = "id", rule = rule,
                                        lab = paste(kind, seed, rule$shape, rule$from, rule$inclusive))
  }

  # Edge cases: ties, date-times across midnight, empty tables, an all-NA rule column, text keys
  # that a fix would match, two keys, NA keys.
  d0 <- as.Date("2024-01-10")
  bef <- list(shape = "before", xCol = "xd", yCol = "yd", inclusive = TRUE)
  aft <- list(shape = "after", xCol = "xd", yCol = "yd", inclusive = FALSE)
  win <- list(shape = "window", xCol = "xd", yCol = "yd", from = -1, to = 1)
  tie_x <- data.frame(id = c(1, 1, 2), xd = d0 + c(0, 3, 0))
  tie_y <- data.frame(id = c(1, 1, 1, 1, 1, 2), yd = d0 + c(-2, -2, 0, 0, 4, 1))
  at <- function(s) as.POSIXct(s, tz = "UTC")
  dt_x <- data.frame(id = c(1, 1, 2), xd = at(c("2024-01-01 23:30:00", "2024-01-03 00:10:00", "2024-01-01 12:00:00")))
  dt_y <- data.frame(id = c(1, 1, 1, 2, 2),
                     yd = at(c("2024-01-02 00:15:00", "2024-01-01 23:45:00", "2024-01-03 23:30:01",
                               "2024-01-02 12:00:00", "2024-01-02 12:00:01")))
  empty_x <- data.frame(id = numeric(0), xd = as.Date(character(0)))
  na_y <- data.frame(id = c(1, 2), yd = as.Date(c(NA, NA)))
  txt_x <- data.frame(id = c("a", " b", "C", "007", NA), xd = d0 + c(0, 1, 2, 3, 4), stringsAsFactors = FALSE)
  txt_y <- data.frame(id = c("a", "b", "c", "7", NA), yd = d0 + c(0, 1, 2, 3, 4), stringsAsFactors = FALSE)
  two_x <- data.frame(id = c(1, 1, 2, NA), site = c("a", "b", "a", "a"), xd = d0 + c(0, 0, 5, 0),
                      stringsAsFactors = FALSE)
  two_y <- data.frame(id = c(1, 1, 2, 2), site = c("a", "a", "a", NA), yd = d0 + c(-1, 1, 5, 5),
                      stringsAsFactors = FALSE)
  edge <- list(
    list(x = tie_x, y = tie_y, rule = bef, lab = "tie before"),
    list(x = tie_x, y = tie_y, rule = modifyList(bef, list(inclusive = FALSE)), lab = "tie before strict"),
    list(x = tie_x, y = tie_y, rule = aft, lab = "tie after strict"),
    list(x = tie_x, y = tie_y, rule = modifyList(aft, list(inclusive = TRUE)), lab = "tie after"),
    list(x = dt_x, y = dt_y, rule = win, lab = "midnight window"),
    list(x = dt_x, y = dt_y, rule = modifyList(win, list(from = 0, to = 0)), lab = "midnight window 0"),
    list(x = dt_x, y = dt_y, rule = bef, lab = "midnight before"),
    list(x = dt_x, y = dt_y, rule = aft, lab = "midnight after"),
    list(x = empty_x, y = tie_y, rule = win, lab = "empty x"),
    list(x = tie_x, y = tie_y[0, , drop = FALSE], rule = bef, lab = "empty y"),
    list(x = tie_x, y = na_y, rule = win, lab = "all-NA dates"),
    list(x = txt_x, y = txt_y, rule = win, lab = "text keys window"),
    list(x = txt_x, y = txt_y, rule = bef, lab = "text keys before"),
    list(x = two_x, y = two_y, by = c("id", "site"), rule = win, lab = "two keys")
  )
  cases <- c(cases, lapply(edge, function(cs) modifyList(list(by = "id"), cs)))

  js <- rule_js_check(cases)
  expect_length(js, length(cases))
  for (i in seq_along(cases)) {
    cs <- cases[[i]]
    r <- sv_join_diagnostics(cs$x, cs$y, cs$by, sample_n = 50, rule = cs$rule)
    expect_rule_twin(js[[i]], r, cs$lab)
  }
  expect_equal(length(cases), 135L + length(edge))

  # the edge cases do what they are for
  r <- sv_join_diagnostics(tie_x, tie_y, "id", rule = bef)
  expect_equal(r$rows$inner_join, 4)          # both id-1 visits keep the two tied labs at d0
  expect_identical(r$relationship, "many-to-many")
  r <- sv_join_diagnostics(txt_x, txt_y, "id", rule = win)
  expect_identical(vapply(r$hints, `[[`, character(1), "fix"), c("trim", "case", "zeros"))
  r <- sv_join_diagnostics(dt_x, dt_y, "id", rule = win)
  expect_equal(c(r$matched_x, r$matched_y), c(3, 4))   # 12:00:01 is one second past the window

  # a rule that does not hold comes back as the error R stops with
  bad <- run_pipeline_js("out = P.joinDiagnostics({id: [1], xd: ['2024-01-01']}, {id: [1], yd: [1]},
    [{left: 'id', right: 'id'}], {rule: {shape: 'window', xCol: 'xd', yCol: 'yd', from: 0, to: 1},
    xTypes: {id: 'numeric', xd: 'Date'}, yTypes: {id: 'numeric', yd: 'numeric'}});")
  expect_error(sv_join_diagnostics(data.frame(id = 1, xd = as.Date("2024-01-01")), data.frame(id = 1, yd = 1), "id",
                                   rule = list(shape = "window", xCol = "xd", yCol = "yd", from = 0, to = 1)),
               bad$error, fixed = TRUE)
})

test_that("P.strictArgs() and P.ruleValue() follow R", {
  js <- run_pipeline_js("out = {
    full: P.strictArgs({relationship: 'one-to-many', matched_x: 2, matched_y: 3, n_x: 2, n_y: 3}, null),
    near: P.strictArgs({relationship: 'one-to-one', matched_x: 2, matched_y: 3, n_x: 2, n_y: 3},
                       {shape: 'before', xCol: 'a', yCol: 'b'}),
    none: P.strictArgs({relationship: 'no matches', matched_x: 0, matched_y: 0, n_x: 2, n_y: 3}, null),
    v: [P.ruleValue('1970-01-02', 'Date'), P.ruleValue('2024-02-30', 'Date'), P.ruleValue('x', 'Date'),
        P.ruleValue(null, 'Date'), P.ruleValue('1970-01-01 00:00:01.5', 'date-time'),
        P.ruleValue('1970-01-02T01:00', 'date-time'), P.ruleValue('1970-01-02', 'date-time'),
        P.ruleValue(3.5, 'numeric'), P.ruleValue('3', 'numeric')].map(v => isNaN(v) ? 'NaN' : v)
  };")
  core <- list(relationship = "one-to-many", matched_x = 2, matched_y = 3)
  expect_identical(js$full, sv_join_strict_args(core, 2, 3))
  core$relationship <- "one-to-one"
  expect_identical(js$near, sv_join_strict_args(core, 2, 3, list(shape = "before")))
  expect_length(js$none, 0)
  expect_equal(js$v, list(1, "NaN", "NaN", "NaN", 1500, 90000000, 86400000, 3.5, "NaN"))
})

test_that("rule labels and problems are the same in R and the browser", {
  kx <- c(a = "Date", n = "numeric", t = "date-time", c = "character")
  ky <- c(b = "Date", n2 = "numeric", t2 = "date-time")
  w <- function(...) modifyList(list(shape = "window", xCol = "a", yCol = "b", from = -7, to = 7), list(...))
  problems <- list(
    list(rule = w()), list(rule = list(shape = "zig")), list(rule = NULL), list(rule = w(yCol = "")),
    list(rule = list(shape = "between", xCol = "a", yFrom = "b")), list(rule = w(xCol = "c")),
    list(rule = w(yCol = "zzz")), list(rule = w(yCol = "t2")), list(rule = w(yCol = "n2")),
    list(rule = w(from = "7.5")), list(rule = w(from = -3651)), list(rule = w(to = 3651)),
    list(rule = utils::modifyList(w(), list(to = NULL))), list(rule = w(from = "abc")),
    list(rule = w(from = 8, to = 7)), list(rule = w(from = "-7", to = "7")), list(rule = w(from = -3650, to = 3650)),
    list(rule = list(shape = "before", xCol = "a", yCol = "b"), type = "right_join"),
    list(rule = list(shape = "after", xCol = "a", yCol = "b"), type = "full_join"),
    list(rule = list(shape = "after", xCol = "a", yCol = "b"), type = "semi_join"),
    list(rule = w(), type = "right_join"),
    list(rule = list(shape = "overlaps", xFrom = "t", xTo = "t", yFrom = "t2", yTo = "b"))
  )
  labels <- list(
    list(rule = list(shape = "window", xCol = "v", yCol = "l", from = 0, to = 3), kind = "Date"),
    list(rule = list(shape = "window", xCol = "v", yCol = "l", from = -10, to = -2), kind = "date-time"),
    list(rule = list(shape = "window", xCol = "v", yCol = "l", from = -7, to = 7), kind = "numeric"),
    list(rule = list(shape = "before", xCol = "v", yCol = "l"), kind = "Date"),
    list(rule = list(shape = "before", xCol = "v", yCol = "l", inclusive = FALSE), kind = "Date"),
    list(rule = list(shape = "after", xCol = "v", yCol = "l", inclusive = TRUE), kind = "Date"),
    list(rule = list(shape = "after", xCol = "v", yCol = "l", inclusive = FALSE), kind = "Date"),
    list(rule = list(shape = "between", xCol = "v", yFrom = "s", yTo = "e"), kind = "Date"),
    list(rule = list(shape = "overlaps", xFrom = "a", xTo = "b", yFrom = "s", yTo = "e"), kind = "Date")
  )
  json <- function(v) jsonlite::toJSON(v, auto_unbox = TRUE, null = "null")
  js <- run_pipeline_js(sprintf(
    "const kx = %s, ky = %s, probs = %s, labs = %s;
     out = {probs: probs.map(c => P.ruleProblem(c.rule, kx, ky, c.type || 'left_join')),
            labs: labs.map(c => P.ruleLabel(c.rule, c.kind))};",
    json(as.list(kx)), json(as.list(ky)), json(problems), json(labels)))
  for (i in seq_along(problems)) {
    pr <- problems[[i]]
    expect_identical(js$probs[[i]], sv_join_rule_problem(pr$rule, kx, ky, pr$type %||% "left_join"),
                     label = paste("problem", i))
  }
  for (i in seq_along(labels)) {
    expect_identical(js$labs[[i]], sv_join_rule_label(labels[[i]]$rule, labels[[i]]$kind), label = paste("label", i))
  }
})

# ---- the date rule over the wire (sideview 0.4.0) --------------------------------

diag_msgs <- function(session, type) {
  Filter(function(m) identical(m$type, type), session$userData$custom_messages)
}

test_that("the server answers a join_diagnostics_request that carries a date rule", {
  t <- rule_tables("Date", 3)
  cards <- list(sv_normalize(t$x, name = "labs"), sv_normalize(t$y, name = "meds"))
  rule <- list(shape = "window", xCol = "xd", yCol = "yd", from = -7, to = 7)
  expected <- sv_join_diagnostics(t$x, t$y, by = c(id = "id"), x_name = "labs", y_name = "meds", rule = rule)
  shiny::testServer(sideview_server(cards), {
    session$setInputs(join_diagnostics_request = list(
      id = "r1", left = "labs", right = "meds",
      by = list(list(left = "id", right = "id")),
      # Shiny can hand scalars over as length-1 lists
      rule = list(shape = "window", xCol = "xd", yCol = list("yd"), from = list(-7), to = 7)
    ))
    m <- diag_msgs(session, "sideview_join_diagnostics")
    expect_length(m, 1)
    msg <- m[[1]]$message
    expect_null(msg$error)
    expect_identical(msg$id, "r1")
    expect_equal(msg$rule_dropped_x, expected$rule_dropped_x)
    expect_equal(msg$rule_dropped_y, expected$rule_dropped_y)
    expect_identical(msg$rule_kind, "Date")
    expect_equal(msg$rule$from, -7)
    expect_identical(msg$strict_args$left_join$relationship, expected$strict_args$left_join$relationship)
    expect_true(nzchar(msg$strict_args$left_join$relationship))

    # a nearest-match rule with inclusive as a logical
    session$setInputs(join_diagnostics_request = list(
      id = "r2", left = "labs", right = "meds",
      by = list(list(left = "id", right = "id")),
      rule = list(shape = "before", xCol = "xd", yCol = "yd", inclusive = FALSE)
    ))
    m <- diag_msgs(session, "sideview_join_diagnostics")
    expect_null(m[[2]]$message$error)
    expect_identical(m[[2]]$message$rule$inclusive, FALSE)
  })
})

test_that("a rule naming a missing column answers like a missing key", {
  t <- rule_tables("Date", 3)
  cards <- list(sv_normalize(t$x, name = "labs"), sv_normalize(t$y, name = "meds"))
  shiny::testServer(sideview_server(cards), {
    session$setInputs(join_diagnostics_request = list(
      id = "r3", left = "labs", right = "meds",
      by = list(list(left = "id", right = "id")),
      rule = list(shape = "window", xCol = "nope", yCol = "yd", from = -7, to = 7)
    ))
    m <- diag_msgs(session, "sideview_join_diagnostics")
    expect_identical(m[[1]]$message$error, "Not in labs: nope")
    expect_identical(m[[1]]$message$id, "r3")

    session$setInputs(join_diagnostics_request = list(
      id = "r4", left = "labs", right = "meds",
      by = list(list(left = "id", right = "id")),
      rule = list(shape = "between", xCol = "xd", yFrom = "ys", yTo = "gone")
    ))
    m <- diag_msgs(session, "sideview_join_diagnostics")
    expect_identical(m[[2]]$message$error, "Not in meds: gone")

    # a rule that does not hold (a text column) is R's message, with no half-empty result
    session$setInputs(join_diagnostics_request = list(
      id = "r5", left = "labs", right = "meds",
      by = list(list(left = "id", right = "id")),
      rule = list(shape = "window", xCol = "xd", yCol = "yd", from = -7, to = 7000)
    ))
    m <- diag_msgs(session, "sideview_join_diagnostics")
    expect_match(m[[3]]$message$error, "whole numbers")
    expect_null(m[[3]]$message$n_x)
  })
})

test_that("a malformed rule answers with an error, never an observer error", {
  t <- rule_tables("Date", 3)
  cards <- list(sv_normalize(t$x, name = "labs"), sv_normalize(t$y, name = "meds"))
  shiny::testServer(sideview_server(cards), {
    send <- function(id, rule) {
      session$setInputs(join_diagnostics_request = list(
        id = id, left = "labs", right = "meds",
        by = list(list(left = "id", right = "id")), rule = rule))
      diag_msgs(session, "sideview_join_diagnostics")
    }
    m <- send("m1", list(xCol = "xd", yCol = "yd", from = -7, to = 7))
    expect_match(m[[1]]$message$error, "Unknown date rule")
    expect_identical(m[[1]]$message$id, "m1")
    m <- send("m2", list(shape = "window", xCol = 5, yCol = "yd", from = -7, to = 7))
    expect_type(m[[2]]$message$error, "character")
    expect_null(m[[2]]$message$n_x)
    m <- send("m3", list(shape = c("window", "before"), xCol = "xd", yCol = "yd"))
    expect_type(m[[3]]$message$error, "character")
  })
})

test_that("a lazy duckdb card answers a rule request like the data frame", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("DBI")
  gc()
  t <- rule_tables("Date", 5)
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(suppressWarnings(try(DBI::dbDisconnect(con, shutdown = TRUE), silent = TRUE)))
  DBI::dbWriteTable(con, "lx", t$x)
  DBI::dbWriteTable(con, "ly", t$y)
  lazy <- list(sv_normalize(dplyr::tbl(con, "lx"), name = "labs"), sv_normalize(dplyr::tbl(con, "ly"), name = "meds"))
  mem <- list(sv_normalize(t$x, name = "labs"), sv_normalize(t$y, name = "meds"))
  ask <- function(cards, rule) {
    out <- NULL
    shiny::testServer(sideview_server(cards), {
      session$setInputs(join_diagnostics_request = list(
        id = "z", left = "labs", right = "meds",
        by = list(list(left = "id", right = "id")), rule = rule
      ))
      out <<- diag_msgs(session, "sideview_join_diagnostics")[[1]]$message
    })
    out
  }
  for (rule in list(
    list(shape = "window", xCol = "xd", yCol = "yd", from = -7, to = 7),
    list(shape = "before", xCol = "xd", yCol = "yd", inclusive = TRUE),
    list(shape = "overlaps", xFrom = "xd", xTo = "xe", yFrom = "ys", yTo = "ye")
  )) {
    a <- ask(lazy, rule)
    b <- ask(mem, rule)
    expect_null(a$error)
    expect_false(is.null(a$rule_dropped_x))
    # the unmatched samples are row tags that depend on the backend's order; the counts are the reply
    for (k in c("unmatched_x", "unmatched_y", "hints")) { a[[k]] <- NULL; b[[k]] <- NULL }
    expect_equal(a, b, tolerance = 1e-12)
  }
})

# ---- "Missing keys never match" (na_matches = "never") ----

dplyr_rows_na <- function(x, y, by, na) {
  j <- function(f, ...) nrow(getExportedValue("dplyr", f)(x, y, by = by, na_matches = na, ...))
  c(vapply(c("left_join", "inner_join", "full_join", "right_join"), j, integer(1), relationship = "many-to-many"),
    semi_join = j("semi_join"), anti_join = j("anti_join"))
}

js_diag <- function(x, y, never) {
  run_pipeline_js(sprintf(
    "const x = %s; const y = %s; out = P.joinDiagnostics(x, y, [{left: 'k', right: 'k'}],
       {sampleN: 50, xName: 'x', yName: 'y', naNever: %s});",
    jsonlite::toJSON(as.list(x), na = "null"), jsonlite::toJSON(as.list(y), na = "null"),
    tolower(never)))
}

na_keys <- function() {
  list(x = data.frame(k = c(1, 2, NA, NA, 3)), y = data.frame(k = c(1, NA, NA, NA, 4)))
}

test_that("na_matches is read by the check: R and JS agree with dplyr under \"na\" and \"never\"", {
  t <- na_keys()
  for (na in c("na", "never")) {
    r <- sv_join_diagnostics(t$x, t$y, "k", sample_n = 50, na_matches = na)
    expect_equal(unlist(r$rows), dplyr_rows_na(t$x, t$y, "k", na), info = na)
    expect_equal(c(r$n_x, r$n_y, r$na_x, r$na_y), c(5, 5, 2, 3), info = na)
    js <- js_diag(t$x, t$y, na == "never")
    for (f in c("n_x", "n_y", "distinct_x", "distinct_y", "distinct_matched", "matched_x", "matched_y",
                "na_x", "na_y", "dup_keys_x", "dup_keys_y", "match_rate_x", "match_rate_y")) {
      expect_equal(js[[f]], r[[f]], info = paste(na, f))
    }
    expect_identical(js$relationship, r$relationship, info = na)
    expect_equal(unlist(js$rows), unlist(r$rows), info = na)
    expect_setequal(unlist(js$unmatched_x), r$unmatched_x)
    expect_setequal(unlist(js$unmatched_y), r$unmatched_y)
    expect_identical(unlist(js$warnings) %||% character(0), r$warnings, info = na)
    expect_identical(js$strict_args, r$strict_args, info = na)
  }
  w_na <- sv_join_diagnostics(t$x, t$y, "k")$warnings
  expect_true("Missing keys (2 in x, 3 in y): dplyr matches NA to NA by default; SQL does not." %in% w_na)
  w_never <- sv_join_diagnostics(t$x, t$y, "k", na_matches = "never")$warnings
  expect_true("Missing keys (2 in x, 3 in y): they match nothing (na_matches = \"never\")." %in% w_never)
  expect_error(sv_join_diagnostics(t$x, t$y, "k", na_matches = "sometimes"), "should be one of")
})

test_that("strict_args under \"never\" run without error in the written join", {
  t <- list(x = data.frame(k = c(1, 2, NA, NA)), y = data.frame(k = c(1, 2, NA, NA)))
  d <- sv_join_diagnostics(t$x, t$y, "k", na_matches = "never")
  for (type in names(d$strict_args)) {
    args <- c(list(t$x, t$y, by = "k", na_matches = "never"), d$strict_args[[type]])
    expect_no_error(do.call(getExportedValue("dplyr", type), args))
  }
  expect_true(length(d$strict_args) > 0L)
})

test_that("NaN and NA are different keys; under \"never\" neither matches in memory", {
  x <- data.frame(k = c(1, NA, NaN))
  expect_equal(sv_join_diagnostics(x, x, "k")$rows$inner_join, 3)
  expect_equal(sv_join_diagnostics(x, x, "k", na_matches = "never")$rows$inner_join, 1)
  mixed <- data.frame(k = c(NaN, NaN))
  only_na <- data.frame(k = c(NA_real_))
  d <- sv_join_diagnostics(mixed, only_na, "k")
  expect_equal(d$rows$inner_join, nrow(dplyr::inner_join(mixed, only_na, by = "k")))
  expect_equal(c(d$na_x, d$na_y), c(2, 1))
  expect_identical(d$unmatched_x, "NaN")
  expect_identical(d$unmatched_y, "NA")
  # a two-column key
  x2 <- data.frame(a = c(1, NA, NaN, NA), b = c("p", "p", NA, NA))
  expect_equal(sv_join_diagnostics(x2, x2, c("a", "b"))$rows$inner_join, 4)
  expect_equal(sv_join_diagnostics(x2, x2, c("a", "b"), na_matches = "never")$rows$inner_join, 1)
  # the browser twin, with real NaN values
  js <- run_pipeline_js(
    "const c = {k: [1, null, NaN]}; const d = {k: [NaN, NaN]}; const n = {k: [null]};
     const by = [{left: 'k', right: 'k'}];
     out = [P.joinDiagnostics(c, c, by, {}).rows.inner_join,
            P.joinDiagnostics(c, c, by, {naNever: true}).rows.inner_join,
            P.joinDiagnostics(d, n, by, {sampleN: 5})];")
  expect_equal(js[[1]], 3)
  expect_equal(js[[2]], 1)
  expect_equal(js[[3]]$rows$inner_join, 0)
  expect_identical(unlist(js[[3]]$unmatched_x), "NaN")
  expect_identical(unlist(js[[3]]$unmatched_y), "NA")
})

test_that("join_diagnostics_request reads na_never, echoes it and ignores anything else", {
  t <- na_keys()
  cards <- list(sv_normalize(t$x, name = "x"), sv_normalize(t$y, name = "y"))
  shiny::testServer(sideview_server(cards), {
    ask <- function(id, ...) {
      session$setInputs(join_diagnostics_request = list(
        id = id, left = "x", right = "y", by = list(list(left = "k", right = "k")), ...))
      msgs <- session$userData$custom_messages
      msgs[[length(msgs)]]$message
    }
    on <- ask("s1", na_never = TRUE)
    expect_true(on$na_never)
    expect_equal(on$rows$inner_join, 1)
    offer <- Filter(function(o) identical(o$args$side, "x"), on$derive_offers)[[1]]
    expect_true(offer$args$na_never)
    expect_equal(offer$n, 4L)
    for (bad in list("yes", 1, list(TRUE, TRUE), FALSE)) {
      off <- ask(paste0("s", length(session$userData$custom_messages) + 2), na_never = bad)
      expect_null(off$na_never)
      expect_equal(off$rows$inner_join, 7)
    }
  })
})

test_that("the join check's button turns \"Missing keys never match\" on and off", {
  skip_if_no_browser()
  app <- sv_start_app(paste0(
    "local({ x <- data.frame(k = c(1, 2, NA, NA, 3), a = 1:5); y <- data.frame(k = c(1, NA, NA, NA, 4), b = 1:5);",
    "sideview(x, y, run = FALSE) })"))
  b <- sv_open_page(app$url, 1400, 900)
  withr::defer({
    try(b$close(), silent = TRUE)
    try(app$proc$kill(), silent = TRUE)
  })
  eng <- "document.querySelector('.sideview-container')._sideviewInstance"
  sv_js(b, sprintf("(() => { const e = %s; e.addConnections([{fromTable: 'x', fromCol: 'k', toTable: 'y', toCol: 'k', type: 'inner_join'}]); return true; })()", eng))
  sv_js(b, "document.querySelector('.sideview-drawer').classList.remove('collapsed'); document.querySelector('.sideview-drawer-tab[data-tab=discrepancy]').click(); true")
  code <- function() sv_js(b, sprintf("%s.pipeline.compose()", eng))
  inner <- "Array.from(document.querySelectorAll('.sideview-joincheck-rows tr')).filter(r => r.cells[0].textContent === 'inner_join').map(r => r.cells[1].textContent)[0]"
  press <- function(label, rows) {
    sel <- "document.querySelector('.sideview-joincheck button.sideview-nanever-btn')"
    expect_true(sv_wait_js(b, sprintf("(() => { const x = %s; if (!x || x.textContent !== '%s') return false; x.scrollIntoView({block: 'center'}); const r = x.getBoundingClientRect(); const h = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2); return h === x; })()", sel, label), timeout = 60))
    pt <- sv_js(b, sprintf("(() => { const r = %s.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; })()", sel))
    for (type in c("mousePressed", "mouseReleased")) {
      b$Input$dispatchMouseEvent(type = type, x = pt$x, y = pt$y, button = "left", clickCount = 1)
    }
    expect_true(sv_wait_js(b, sprintf("%s === '%s'", inner, rows), timeout = 60))
  }
  expect_true(sv_wait_js(b, sprintf("%s === '7'", inner), timeout = 60))
  expect_no_match(code(), "na_matches", fixed = TRUE)
  press("Missing keys never match", "1")
  expect_match(code(), "na_matches = \"never\"", fixed = TRUE)
  # Export report hands R the flag, so its join check agrees with the code
  sent <- sv_js(b, sprintf("(() => { const e = %s, send = e.send; let got = null; e.send = (n, p) => { got = p; return true; }; e.exportReport(); e.send = send; return got.joins[0].na_never; })()", eng))
  expect_true(sent)
  # keyboard focus stays on the button that replaced the clicked one
  expect_true(sv_wait_js(b, "document.activeElement.textContent === 'Let missing keys match'"))
  press("Let missing keys match", "7")
  expect_no_match(code(), "na_matches", fixed = TRUE)

  # the list view's join check has the same button, and it changes the same step
  sv_js(b, sprintf("%s.setView('list'); true", eng))
  sv_js(b, "(() => { const s = document.querySelector('[data-sv-lv-section=join]'); const sel = s.querySelectorAll('select'); window.svJoin = s; return sel.length; })()")
  sv_js(b, sprintf("(() => { const j = %s.listView.join; const set = (el, v) => { el.value = v; el.dispatchEvent(new Event('change', {bubbles: true})); }; set(j.left, 'x'); set(j.right, 'y'); set(j.pairs[0].pair.left, 'k'); set(j.pairs[0].pair.right, 'k'); j.check.click(); return true; })()", eng))
  lv <- "document.querySelector('[data-sv-lv-section=join] button.sideview-nanever-btn')"
  expect_true(sv_wait_js(b, sprintf("!!%s && %s.textContent === 'Missing keys never match'", lv, lv), timeout = 60))
  # each sentence of the check is written once
  times <- function(text) {
    sv_js(b, sprintf("%s.listView.join.result.textContent.split('%s').length - 1", eng, text))
  }
  expect_equal(times("SQL does not"), 1)
  sv_js(b, sprintf("%s.click(); true", lv))
  expect_true(sv_wait_js(b, sprintf("!!%s && %s.textContent === 'Let missing keys match'", lv, lv), timeout = 60))
  expect_match(code(), "na_matches = \"never\"", fixed = TRUE)
  expect_true(sv_wait_js(b, sprintf("/inner 1\\b/.test(%s.listView.join.result.textContent)", eng), timeout = 60))
  expect_equal(times("match nothing"), 1)
  # a NaN warning (lazy tables only) is written once too
  sv_js(b, sprintf("(() => { const e = %s, lvw = e.listView, f = lvw.readJoin(); const d = Object.assign({}, e.joinDiagFor(f)); d.warnings = d.warnings.concat(['Some key values are NaN.']); lvw.onJoinDiag(e.joinDiagSig(f), d); return true; })()", eng))
  expect_equal(times("Some key values are NaN"), 1)

  # the form runs the other way from the pipeline's x-to-y step: the flag is still that step's
  form <- function(left, right) {
    sv_js(b, sprintf("(() => { const j = %s.listView.join; const set = (el, v) => { el.value = v; el.dispatchEvent(new Event('change', {bubbles: true})); }; set(j.left, '%s'); set(j.right, '%s'); set(j.pairs[0].pair.left, 'k'); set(j.pairs[0].pair.right, 'k'); j.check.click(); return true; })()", eng, left, right))
  }
  button <- function(label) {
    sv_wait_js(b, sprintf("!!%s && %s.textContent === '%s'", lv, lv, label), timeout = 20)
  }
  steps <- function() sv_js(b, sprintf("%s.pipeline.steps.filter(s => s.kind === 'join').length", eng))
  form("y", "x")
  expect_true(button("Let missing keys match"))
  sv_js(b, sprintf("%s.click(); true", lv))
  expect_true(button("Missing keys never match"))
  expect_no_match(code(), "na_matches", fixed = TRUE)
  sv_js(b, sprintf("%s.click(); true", lv))
  expect_true(button("Let missing keys match"))
  expect_match(code(), "na_matches = \"never\"", fixed = TRUE)
  # Add merges into that step, and the code still says what the check said
  sv_js(b, sprintf("%s.listView.join.add.click(); true", eng))
  expect_equal(steps(), 1)
  expect_match(code(), "na_matches = \"never\"", fixed = TRUE)
  expect_length(attr(b, "sv_errors")(), 0L)
})

test_that("joinDiagnostics() reads NaN and Inf keys from the wire like sv_join_diagnostics()", {
  x <- data.frame(k = c(1, NA, NaN, Inf, -Inf, 7, Inf, -Inf))
  y <- data.frame(k = c(1, NaN, Inf, 9))
  for (na in c("na", "never")) {
    r <- sv_join_diagnostics(x, y, "k", na_matches = na)
    js <- run_pipeline_js(paste(wire_js(x, "x"), wire_js(y, "y"), sprintf(
      "out = P.joinDiagnostics(x, y, [{left: 'k', right: 'k'}], {sampleN: 50, xName: 'x', yName: 'y',
         xTypes: {k: 'numeric'}, yTypes: {k: 'numeric'}, naNever: %s});", tolower(na == "never"))))
    for (f in c("n_x", "distinct_x", "distinct_y", "matched_x", "matched_y", "na_x", "na_y",
                "dup_keys_x", "match_rate_x", "relationship")) {
      expect_equal(js[[f]], r[[f]], info = paste(na, f))
    }
    expect_equal(unlist(js$rows)[names(r$rows)], unlist(r$rows), info = na)
    expect_identical(unlist(js$unmatched_x), r$unmatched_x, info = na)
    expect_identical(unlist(js$unmatched_y), r$unmatched_y, info = na)
  }
})

# haven_labelled keys: the check works on the bare values, as dplyr joins them. A declared missing
# value (na_values / na_range) is an ordinary value, and format() of the class pads by width.
labelled_key_cases <- function() {
  lab <- function(v, ...) haven::labelled(v, ...)
  spss <- function(v, ...) haven::labelled_spss(v, ...)
  num <- function(...) data.frame(k = c(...))
  list(
    double = list(data.frame(k = lab(c(1, 120, 3, NA), c(One = 1))), num(1, 120, 7, NA), "k"),
    integer = list(data.frame(k = lab(c(1L, 120L, 3L, NA))), num(1L, 120L, 3L), "k"),
    decimals = list(data.frame(k = lab(c(1.5, 120.25, 3))), num(1.5, 120.25, 3.0), "k"),
    spss_values_range = list(
      data.frame(k = spss(c(1, 99, 5, NA, 120), na_values = 99, na_range = c(4, 6))),
      num(1, 99, 5, NA, NA), "k"),
    spss_both = list(data.frame(k = spss(c(1, 99, 120), na_values = 99)),
                     data.frame(k = spss(c(99, 1, 1200), na_values = 1200)), "k"),
    character = list(data.frame(k = spss(c("a", "bb", "z", NA), na_values = "z")),
                     data.frame(k = c("a", "bb", "z", "q")), "k"),
    two_columns = list(
      data.frame(a = lab(c(1, 120, 3)), b = spss(c("x", "z", "long"), na_values = "z")),
      data.frame(a = c(1, 120, 3), b = c("x", "z", "other")), c("a", "b"))
  )
}

test_that("labelled join keys are counted as dplyr joins them", {
  skip_if_not_installed("haven")
  cases <- labelled_key_cases()
  for (nm in names(cases)) {
    for (swap in c(FALSE, TRUE)) {
      x <- cases[[nm]][[if (swap) 2L else 1L]]
      y <- cases[[nm]][[if (swap) 1L else 2L]]
      by <- cases[[nm]][[3L]]
      for (na in c("na", "never")) {
        info <- paste(nm, na, if (swap) "swapped")
        d <- sv_join_diagnostics(x, y, by, na_matches = na, sample_n = 50)
        inner <- dplyr::inner_join(x, y, by = by, na_matches = na, relationship = "many-to-many")
        expect_equal(d$rows$inner_join, nrow(inner), info = info)
        expect_equal(d$matched_x, nrow(dplyr::semi_join(x, y, by = by, na_matches = na)), info = info)
        expect_equal(d$matched_y, nrow(dplyr::semi_join(y, x, by = by, na_matches = na)), info = info)
        expect_equal(d$rows$full_join,
                     nrow(dplyr::full_join(x, y, by = by, na_matches = na, relationship = "many-to-many")),
                     info = info)
        # only a true NA is a missing key; a declared one is a value
        bare_na <- function(df) sum(Reduce(`|`, lapply(df[by], function(v) is.na(unclass(v)))))
        expect_equal(c(d$na_x, d$na_y), c(bare_na(x), bare_na(y)), info = info)
        expect_length(d$type_issues, 0)
      }
    }
  }
  d <- sv_join_diagnostics(cases$double[[1L]], cases$double[[2L]], "k")
  expect_identical(d$unmatched_x, "3")
})

test_that("the JS twin counts labelled keys from the widget payload as R does", {
  skip_if_not_installed("haven")
  wire <- function(df, var) {
    card <- sideview:::sv_card_payload(sideview:::new_sideview_card(name = var, data = df))
    list(code = sprintf("const %1$s = %2$s; for (const c of %3$s) %1$s[c] = P.decodeDoubles(%1$s[c]);",
                        var, htmlwidgets:::toJSON(card$data), jsonlite::toJSON(as.list(card$encoded), auto_unbox = TRUE)),
         types = jsonlite::toJSON(card$col_types, auto_unbox = TRUE))
  }
  cases <- labelled_key_cases()
  for (nm in names(cases)) {
    x <- cases[[nm]][[1L]]
    y <- cases[[nm]][[2L]]
    by <- cases[[nm]][[3L]]
    wx <- wire(x, "x")
    wy <- wire(y, "y")
    for (na in c("na", "never")) {
      r <- sv_join_diagnostics(x, y, by, na_matches = na, sample_n = 50)
      js <- run_pipeline_js(paste(wx$code, wy$code, sprintf(
        "out = P.joinDiagnostics(x, y, %s, {sampleN: 50, xName: 'x', yName: 'y', xTypes: %s, yTypes: %s, naNever: %s});",
        jsonlite::toJSON(lapply(by, function(k) list(left = k, right = k)), auto_unbox = TRUE),
        wx$types, wy$types, tolower(na == "never"))))
      for (f in c("na_x", "na_y", "matched_x", "matched_y")) expect_equal(js[[f]], r[[f]], info = paste(nm, na, f))
      expect_identical(as.character(unlist(js$unmatched_x)), r$unmatched_x, info = paste(nm, na))
      expect_identical(as.character(unlist(js$unmatched_y)), r$unmatched_y, info = paste(nm, na))
    }
  }
})

test_that("the JS twin reads a labelled key's base type: type_issues and every field as in R", {
  skip_if_not_installed("haven")
  wire <- function(df, var) {
    card <- sideview:::sv_card_payload(sideview:::new_sideview_card(name = var, data = df))
    list(code = sprintf("const %1$s = %2$s; for (const c of %3$s) %1$s[c] = P.decodeDoubles(%1$s[c]);",
                        var, htmlwidgets:::toJSON(card$data), jsonlite::toJSON(as.list(card$encoded), auto_unbox = TRUE)),
         types = jsonlite::toJSON(card$col_types, auto_unbox = TRUE),
         numeric = jsonlite::toJSON(as.character(unlist(card$numeric_cols))))
  }
  lab <- function(v, ...) data.frame(k = haven::labelled(v, ...), at = 1:3)
  spss <- function(v, ...) data.frame(k = haven::labelled_spss(v, ...), at = 1:3)
  plain <- function(v) data.frame(k = v, at = c(2L, 3L, 4L), stringsAsFactors = FALSE)
  num <- c(1, 2, 3)
  cases <- list(
    "labelled numeric x numeric" = list(lab(num), plain(num)),
    "labelled numeric x integer" = list(lab(num), plain(1:3)),
    "labelled numeric x labelled" = list(lab(num), lab(num)),
    "labelled numeric x character" = list(lab(num), plain(c("1", "2", "3"))),
    "labelled numeric x factor" = list(lab(num), plain(factor(c("1", "2", "3")))),
    "labelled character x character" = list(lab(c("a", "b", "c")), plain(c("a", "b", "z"))),
    "labelled character x numeric" = list(lab(c("a", "b", "c")), plain(num)),
    "labelled character, all missing" = list(lab(rep(NA_character_, 3)), plain(c("a", "b", "c"))),
    "labelled_spss numeric x numeric" = list(spss(num, na_values = 3), plain(num)),
    "labelled_spss numeric x integer" = list(spss(num, na_values = 3), plain(1:3)),
    "labelled_spss numeric x character" = list(spss(num, na_values = 3), plain(c("1", "2", "3")))
  )
  fields <- c("n_x", "n_y", "distinct_x", "distinct_y", "distinct_matched", "matched_x", "matched_y",
              "na_x", "na_y", "dup_keys_x", "dup_keys_y", "match_rate_x", "match_rate_y", "relationship",
              "status")
  check <- function(x, y, rule, info) {
    wx <- wire(x, "x")
    wy <- wire(y, "y")
    r <- sv_join_diagnostics(x, y, "k", sample_n = 50, x_name = "x", y_name = "y", rule = rule)
    js <- run_pipeline_js(paste(wx$code, wy$code, sprintf(paste0(
      "out = P.joinDiagnostics(x, y, [{left: 'k', right: 'k'}], {sampleN: 50, xName: 'x', yName: 'y',",
      " xTypes: %s, yTypes: %s, xNumeric: %s, yNumeric: %s, rule: %s});"),
      wx$types, wy$types, wx$numeric, wy$numeric,
      if (is.null(rule)) "null" else jsonlite::toJSON(rule, auto_unbox = TRUE))))
    for (f in fields) expect_equal(js[[f]], r[[f]], info = paste(info, f))
    # a nearest rule has no full or right count: NA in R, absent in the browser
    expect_equal(unlist(js$rows), unlist(r$rows)[!is.na(unlist(r$rows))], info = info)
    for (f in c("unmatched_x", "unmatched_y", "type_issues", "warnings")) {
      expect_identical(as.character(unlist(js[[f]])), as.character(unlist(r[[f]])), info = paste(info, f))
    }
  }
  for (nm in names(cases)) check(cases[[nm]][[1L]], cases[[nm]][[2L]], NULL, nm)
  # with a date rule the labelled key is read the same way
  check(lab(num), plain(num), list(shape = "after", xCol = "at", yCol = "at"), "rule")
  check(spss(c("a", "b", "c"), na_values = "c"), plain(c("a", "b", "c")),
        list(shape = "after", xCol = "at", yCol = "at"), "rule, character key")
})

