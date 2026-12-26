# Tests for the column inspector (sv_column_profile) and data dictionary
# (sv_codebook), and their browser twins in sv-pipeline.js (used by the widget).

test_that("numeric profile gives counts, quartiles, histogram and outliers", {
  x <- c(54, 61, 47, 50, 52, 55, 58, 999, NA)
  p <- sv_column_profile(x)
  expect_identical(p$kind, "numeric")
  expect_equal(c(p$n, p$n_missing, p$n_distinct), c(9, 1, 8))
  expect_equal(p$pct_missing, 1 / 9)
  expect_false(p$unique_key)                 # has an NA
  q <- stats::quantile(x, c(0, .25, .5, .75, 1), na.rm = TRUE, names = FALSE)
  expect_equal(unlist(p$stats[c("min", "q1", "median", "q3", "max")]), q, ignore_attr = TRUE)
  expect_equal(p$stats$mean, mean(x, na.rm = TRUE))
  expect_equal(p$stats$sd, stats::sd(x, na.rm = TRUE))
  expect_length(p$histogram$counts, 20)
  expect_equal(sum(p$histogram$counts), 8)
  expect_equal(range(p$histogram$breaks), c(47, 999))
  expect_identical(p$issues, "1 value lies beyond 3 IQR of the quartiles (e.g. 999).")
  expect_equal(nrow(p$top), 8)                 # few distinct numbers are listed

  expect_true(sv_column_profile(1:5)$unique_key)
  expect_equal(nrow(sv_column_profile(1:5)$top), 0)   # a key has nothing worth listing
  expect_equal(nrow(sv_column_profile(rnorm(50))$top), 0)
  one <- sv_column_profile(c(3, 3, 3))
  expect_identical(one$histogram, list(breaks = c(3, 3), counts = 3L))
  expect_identical(one$issues, "Only one distinct value.")
  expect_identical(sv_column_profile(c(NA_real_, NA))$issues, "All values are missing.")
})

test_that("text profile lists common values and flags messy text", {
  sex <- c("Male", "male", " Male", "Female", "Female", "", NA)
  p <- sv_column_profile(sex)
  expect_identical(p$kind, "character")
  expect_identical(p$top$value[1], "Female")
  expect_identical(p$top$n[1], 2L)
  expect_identical(p$n_other, 0L)
  expect_identical(p$issues, c(
    "1 value has leading or trailing spaces.",
    "1 empty string, not NA.",
    "1 value differs only in case or spacing (e.g. \" Male\" / \"Male\" / \"male\")."
  ))
  expect_identical(sv_column_profile(c("1", "2.5", " 3"))$issues[2], "All values are numbers stored as text.")
  expect_identical(sv_column_profile(factor(c("a", "b", "a")))$kind, "character")
  lg <- sv_column_profile(c(TRUE, FALSE, TRUE, NA))
  expect_identical(lg$top$value, c("TRUE", "FALSE"))

  many <- sv_column_profile(rep(letters, 1:26), top_n = 3)
  expect_identical(many$top$value, c("z", "y", "x"))
  expect_identical(many$n_other, 23L)

  lab <- structure(c(1, 2), label = "Age at baseline (years)")
  expect_identical(sv_column_profile(lab)$label, "Age at baseline (years)")
})

test_that("sv_profile_issues is unchanged", {
  # tab, CR and LF count as whitespace, as trimws() sees them
  p <- sv_column_profile(c("a\t", "b", "c\n", " d", "e"))
  expect_identical(p$issues[1], "3 values have leading or trailing spaces.")
  # the issue text is built from counts, by one shared formatter
  x <- c(" Male", "male", "Male", "", "Female", NA)
  p <- sv_column_profile(x)
  vals <- x[!is.na(x)]
  counts <- sv_issue_counts("character", vals, p)
  expect_named(counts, c("spaced", "empty", "variants_n", "variants_eg", "numeric_text", "far_n", "far_eg"))
  expect_identical(counts$spaced, 1L)
  expect_identical(counts$empty, 1L)
  expect_identical(counts$variants_n, 1L)
  expect_identical(counts$variants_eg, c(" Male", "Male", "male"))
  expect_false(counts$numeric_text)
  expect_identical(sv_format_issues(p, counts), sv_profile_issues("character", vals, p))
  expect_identical(sv_format_issues(p, counts), p$issues)

  num <- c(rep(10, 6), 11, 12, 500, 900, NA)
  pn <- sv_column_profile(num)
  cn <- sv_issue_counts("numeric", num[!is.na(num)], pn)
  expect_identical(cn$far_n, 2L)
  expect_identical(cn$far_eg, c(900, 500))
  expect_identical(sv_format_issues(pn, cn), pn$issues)
  expect_identical(sv_format_issues(list(n = 2L, n_missing = 2L, n_distinct = 0L), counts),
                   "All values are missing.")
})

test_that("date profile uses ordered values", {
  d <- as.Date("2024-01-01") + c(0, 10, 20, 30, NA)
  p <- sv_column_profile(d)
  expect_identical(p$kind, "date")
  expect_identical(p$stats$min, "2024-01-01")
  expect_identical(p$stats$median, "2024-01-11")
  expect_identical(p$stats$max, "2024-01-31")
  expect_null(p$histogram)
})

test_that("sv_codebook has one row per column and writes CSV", {
  patients <- data.frame(
    id = 1:4, sex = c("M", "F", "f", NA), age = c(40, 51, 62, 999),
    enrolled = as.Date("2020-01-01") + 0:3, stringsAsFactors = FALSE
  )
  attr(patients$age, "label") <- "Age (years)"
  visits <- data.frame(pid = c(1, 1, 2), visit = c("v1", "v2", "v1"))
  cb <- sv_codebook(patients, visits)
  expect_s3_class(cb, "data.frame")
  expect_identical(names(cb), c("table", "domain", "column", "position", "class", "label", "n", "rows_profiled",
                                "n_missing", "pct_missing", "n_distinct", "unique_key", "min", "q1", "median", "q3",
                                "max", "mean", "sd", "top_values", "issues"))
  expect_identical(cb$table, c(rep("patients", 4), rep("visits", 2)))
  expect_identical(cb$column, c("id", "sex", "age", "enrolled", "pid", "visit"))
  expect_identical(cb$label[3], "Age (years)")
  expect_identical(cb$unique_key, c(TRUE, FALSE, TRUE, TRUE, FALSE, FALSE))
  expect_equal(cb$pct_missing[2], 25)
  expect_identical(cb$top_values[2], "F (1); M (1); f (1)")
  expect_identical(cb$top_values[5], "1 (2); 2 (1)")
  expect_identical(cb$median[4], "2020-01-02")
  expect_identical(cb$max[3], "999")
  expect_match(cb$issues[2], "differs only in case")

  expect_identical(sv_codebook(list(a = patients))$table[1], "a")
  expect_identical(sv_codebook(top_n = 1, head(patients))$top_values[2], "F (1); +2 more")

  f <- tempfile(fileext = ".csv")
  on.exit(unlink(f), add = TRUE)
  expect_invisible(sv_codebook(patients, file = f))
  back <- utils::read.csv(f, stringsAsFactors = FALSE)
  expect_identical(back$column, cb$column[1:4])
  expect_identical(back$top_values[2], cb$top_values[2])

  expect_error(sv_codebook(), "at least one")
  expect_error(sv_codebook(1:3), "not a data frame or lazy table")
  expect_error(sv_codebook(patients, file = tempfile(fileext = ".txt")), ".csv or .xlsx")
})

test_that("codebook has rows_profiled after n", {
  df <- data.frame(a = 1:7, b = letters[1:7])
  cb <- sv_codebook(df)
  expect_identical(names(cb)[7:8], c("n", "rows_profiled"))
  expect_identical(cb$rows_profiled, cb$n)
})

test_that("preview codebook row reports table size", {
  df <- data.frame(a = 1:100)
  row <- sv_codebook_row("t", "a", 1, df$a[1:50], 5, n_total = 1000)
  expect_equal(row$n, 1000)
  expect_equal(row$rows_profiled, 50)
  expect_identical(names(row)[7:8], c("n", "rows_profiled"))
  # n_missing and the rest describe the profiled rows
  expect_equal(row$n_missing, 0)
  # a preview table among the inputs: n is the true size
  cb <- sv_codebook(t = sv_preview_table(df[1:50, , drop = FALSE], 1000))
  expect_equal(cb$n, 1000)
  expect_equal(cb$rows_profiled, 50)
  expect_identical(cb$table, "t")
  # a single preview table is one table, not a list of tables
  expect_identical(cb$column, "a")
})

test_that("codebook calls progress once per column", {
  df <- data.frame(a = 1:3, b = 4:6)
  seen <- list()
  sv_codebook(x = df, y = df[1], progress = function(table, j, n_cols) {
    seen[[length(seen) + 1L]] <<- list(table, j, n_cols)
  })
  expect_identical(seen, list(list("x", 1L, 2L), list("x", 2L, 2L), list("y", 1L, 1L)))
})

test_that("sv_codebook writes xlsx when writexl is installed", {
  skip_if_not_installed("writexl")
  f <- tempfile(fileext = ".xlsx")
  on.exit(unlink(f), add = TRUE)
  sv_codebook(mtcars, file = f)
  expect_gt(file.size(f), 0)
})

test_that("the JS twin profiles columns like R", {
  set.seed(11)
  cols <- list(
    num = list(x = c(round(rnorm(40, 50, 8), 1), 400, NA, NA), type = "numeric"),
    int = list(x = sample(c(1:4, NA), 30, replace = TRUE), type = "integer"),
    chr = list(x = sample(c("Male", "male", " Male", "Female", "", NA), 50, replace = TRUE), type = "character"),
    txtnum = list(x = c("1", "2.50", " 3", NA), type = "character"),
    lgl = list(x = c(TRUE, FALSE, TRUE, NA), type = "logical"),
    const = list(x = rep(7, 5), type = "numeric"),
    key = list(x = sprintf("P%03d", 1:20), type = "character"),
    allna = list(x = rep(NA_real_, 3), type = "numeric"),
    small = list(x = c(0.1, 1 / 3, 2e6, 0.1), type = "numeric")
  )
  for (nm in names(cols)) {
    x <- cols[[nm]]$x
    r <- sv_column_profile(x)
    js <- run_pipeline_js(sprintf("out = P.columnProfile(%s, %s);",
      jsonlite::toJSON(x, na = "null", digits = NA), jsonlite::toJSON(cols[[nm]]$type, auto_unbox = TRUE)))
    for (f in c("kind", "n", "n_missing", "pct_missing", "n_distinct", "unique_key", "n_other")) {
      expect_equal(js[[f]], r[[f]], info = paste(nm, f))
    }
    expect_identical(unlist(js$issues) %||% character(0), r$issues, info = nm)
    expect_identical(vapply(js$top, `[[`, character(1), "value"), r$top$value, info = nm)
    expect_equal(vapply(js$top, function(t) as.integer(t$n), integer(1)), r$top$n, info = nm)
    if (!is.null(r$stats)) {
      for (s in names(r$stats)) expect_equal(js$stats[[s]] %||% NA_real_, r$stats[[s]], info = paste(nm, s))
      expect_equal(unlist(js$histogram$counts), r$histogram$counts, info = nm)
      expect_equal(unlist(js$histogram$breaks), r$histogram$breaks, info = nm)
    } else {
      expect_null(js$stats)
    }
  }
  d <- as.Date("2024-01-01") + c(0, 10, 20, 30, NA)
  js <- run_pipeline_js(sprintf("out = P.columnProfile(%s, 'Date');", jsonlite::toJSON(d, na = "null")))
  expect_identical(js$stats, sv_column_profile(d)$stats)
})

test_that("codebook has a domain column after table", {
  f <- sv_cdisc_fixtures()
  cb <- sv_codebook(ae = f$ae, mtcars = mtcars)
  expect_identical(names(cb)[1:3], c("table", "domain", "column"))
  expect_true(all(cb$domain[cb$table == "ae"] == "AE"))
  expect_true(all(is.na(cb$domain[cb$table == "mtcars"])))
  ov <- sv_codebook(ae = f$ae, cdisc = c(ae = "XY"))
  expect_true(all(ov$domain == "XY"))
})

test_that("a codebook override is normalised like the detector does", {
  f <- sv_cdisc_fixtures()
  expect_identical(unique(sv_codebook(ae = f$ae, cdisc = c(ae = " ae "))$domain), "AE")
  expect_identical(sv_codebook_domain(f$ae, "x", c(x = " ae ")), "AE")
})

test_that("codebook cdisc = FALSE leaves domain empty", {
  f <- sv_cdisc_fixtures()
  expect_true(all(is.na(sv_codebook(ae = f$ae, cdisc = FALSE)$domain)))
})

test_that("the JS codebook CSV equals write.csv of sv_codebook()", {
  patients <- data.frame(
    id = 1:6, sex = c("M", "F", "f", NA, "M", "M"), age = c(40.5, 51, 62, 999, 47, NA),
    note = c("a \"quoted\" note", "x", "y", "z", "w", "v"), stringsAsFactors = FALSE
  )
  f0 <- sv_cdisc_fixtures()
  r <- sv_codebook(patients, ae = f0$ae)
  expect_identical(unique(r$domain[r$table == "ae"]), "AE")
  expect_true(all(is.na(r$domain[r$table == "patients"])))
  f <- tempfile(fileext = ".csv")
  on.exit(unlink(f), add = TRUE)
  utils::write.csv(r, f, row.names = FALSE, na = "")
  expected <- paste0(paste(readLines(f), collapse = "
"), "
")
  js_rows <- function(tb, tname, domain) vapply(seq_along(tb), function(j) {
    sprintf("P.codebookRow(%s, %s, %d, %s, %s, { domain: %s })",
            jsonlite::toJSON(tname, auto_unbox = TRUE),
            jsonlite::toJSON(names(tb)[j], auto_unbox = TRUE), j,
            jsonlite::toJSON(tb[[j]], na = "null", digits = NA),
            jsonlite::toJSON(class(tb[[j]])[1], auto_unbox = TRUE),
            if (is.na(domain)) "null" else jsonlite::toJSON(domain, auto_unbox = TRUE))
  }, character(1))
  rows <- c(js_rows(patients, "patients", NA), js_rows(f0$ae, "ae", "AE"))
  js <- run_pipeline_js(sprintf("out = P.codebookCsv([%s]);", paste(rows, collapse = ", ")))
  expect_identical(js, expected)
})

test_that("the JS codebook row takes a table size like n_total", {
  x <- c(3, 1, 2, NA, 5, 9, 4, 4)
  r <- sv_codebook_row("t", "x", 1, x, 5, n_total = 1000)
  f <- tempfile(fileext = ".csv")
  on.exit(unlink(f), add = TRUE)
  utils::write.csv(r, f, row.names = FALSE, na = "")
  expected <- paste0(paste(readLines(f), collapse = "
"), "
")
  js <- run_pipeline_js(sprintf(
    "out = P.codebookCsv([P.codebookRow('t', 'x', 1, %s, 'numeric', { nTotal: 1000 })]);",
    jsonlite::toJSON(x, na = "null", digits = NA)))
  expect_identical(js, expected)
  expect_match(expected, ",1000,8,", fixed = TRUE)
  none <- run_pipeline_js(sprintf(
    "out = P.codebookRow('t', 'x', 1, %s, 'numeric');", jsonlite::toJSON(x, na = "null", digits = NA)))
  expect_equal(none$n, 8)
  expect_equal(none$rows_profiled, 8)
})

test_that("the server profiles columns on the full data and exports the codebook", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  patients <- data.frame(patient_id = 1:800, age = c(rep(40:79, 20)), sex = rep(c("M", "F", " m", NA), 200))
  visits <- data.frame(pid = c(1, 1, 2), visit = c("v1", "v2", "v1"))
  cards <- list(sv_normalize(patients, name = "patients"), sv_normalize(visits, name = "visits"))
  dir <- withr::local_tempdir()
  path <- file.path(dir, "cb.csv")
  testthat::local_mocked_bindings(sv_choose_codebook_path = function() path)
  shiny::testServer(sideview_server(cards), {
    last_msg <- function() {
      msgs <- session$userData$custom_messages
      msgs[[length(msgs)]]
    }
    session$setInputs(column_profile_request = list(id = "p1", table = "patients", column = "sex"))
    m <- last_msg()
    expect_identical(m$type, "sideview_column_profile")
    expect_identical(m$message$id, "p1")
    expect_identical(m$message$column, "sex")
    expect_equal(m$message$n, 800)                 # all rows, not the 500-row preview
    expect_equal(m$message$n_missing, 200)
    expect_type(m$message$top, "list")
    expect_identical(m$message$top[[1]]$value, " m")
    expect_type(m$message$issues, "list")

    session$setInputs(column_profile_request = list(id = "p2", table = "patients", column = "age"))
    m <- last_msg()
    expect_equal(m$message$stats$median, 59.5)
    expect_length(m$message$histogram$counts, 20)

    session$setInputs(column_profile_request = list(id = "p3", table = "patients", column = "nope"))
    expect_match(last_msg()$message$error, "No column nope")

    session$setInputs(codebook_export = 1)
    m <- last_msg()
    expect_identical(m$type, "sideview_codebook_saved")
    expect_equal(m$message$n_tables, 2)
    cb <- utils::read.csv(path, stringsAsFactors = FALSE)
    expect_identical(unique(cb$table), c("patients", "visits"))
    expect_equal(cb$n[1], 800)
  })
  testthat::local_mocked_bindings(sv_choose_codebook_path = function() NULL)
  shiny::testServer(sideview_server(cards), {
    session$setInputs(codebook_export = 1)
    msgs <- session$userData$custom_messages
    expect_true(isTRUE(msgs[[length(msgs)]]$message$cancelled))
  })
})

test_that("preview sizes print as integers in R and JS alike", {
  x <- c(3, 1, 2, NA, 5, 9, 4, 4)
  xj <- jsonlite::toJSON(x, na = "null", digits = NA)
  for (n_total in c(100000, 1e6, 123456)) {
    r <- sv_codebook_row("t", "x", 1, x, 5, n_total = n_total)
    expect_true(is.integer(r$n))
    f <- tempfile(fileext = ".csv")
    utils::write.csv(r, f, row.names = FALSE, na = "")
    expected <- paste0(paste(readLines(f), collapse = "\n"), "\n")
    unlink(f)
    js <- run_pipeline_js(sprintf(
      "out = P.codebookCsv([P.codebookRow('t', 'x', 1, %s, 'numeric', { nTotal: %s })]);",
      xj, format(n_total, scientific = FALSE)))
    expect_identical(js, expected, label = format(n_total, scientific = FALSE))
    expect_match(expected, sprintf(",%s,8,", format(n_total, scientific = FALSE)), fixed = TRUE)
  }
})

test_that("a preview size past the integer range prints in full in the CSV file", {
  x <- c(3, 1, 2, NA, 5, 9, 4, 4)
  cb <- sv_codebook(t = sv_preview_table(data.frame(x = x), 3e9))
  expect_identical(cb$n, 3e9)
  f <- tempfile(fileext = ".csv")
  on.exit(unlink(f), add = TRUE)
  sv_codebook(t = sv_preview_table(data.frame(x = x), 3e9), file = f)
  got <- paste0(paste(readLines(f), collapse = "\n"), "\n")
  js <- run_pipeline_js(sprintf(
    "out = P.codebookCsv([P.codebookRow('t', 'x', 1, %s, 'numeric', { nTotal: 3000000000 })]);",
    jsonlite::toJSON(x, na = "null", digits = NA)))
  # the file layout is the same as the CSV the widget writes
  expect_identical(got, js)
  expect_match(got, ",3000000000,8,", fixed = TRUE)
  # and the options are put back
  expect_equal(getOption("scipen"), 0)
})

sv_cb_export <- function(cards, cdisc = "auto") {
  path <- tempfile(fileext = ".csv")
  testthat::local_mocked_bindings(sv_choose_codebook_path = function() path, .env = parent.frame())
  shiny::testServer(sideview_server(cards, cdisc = cdisc), {
    session$setInputs(codebook_export = 1)
  })
  on.exit(unlink(path))
  utils::read.csv(path, stringsAsFactors = FALSE)
}

test_that("the gadget codebook export carries the CDISC domain of tagged cards", {
  f <- sv_cdisc_fixtures()
  cards <- sv_cdisc_finalize(list(sv_normalize(f$ae, name = "ae"), sv_normalize(mtcars, name = "mtcars")))
  cb <- sv_cb_export(cards)
  expect_true(all(cb$domain[cb$table == "ae"] == "AE"))
  expect_true(all(!nzchar(cb$domain[cb$table == "mtcars"])))
})

test_that("the gadget codebook export honours cdisc = FALSE and user overrides", {
  f <- sv_cdisc_fixtures()
  raw <- list(sv_normalize(f$ae, name = "ae"), sv_normalize(mtcars, name = "mtcars"))
  off <- sv_cb_export(sv_cdisc_finalize(raw, FALSE), cdisc = FALSE)
  expect_true(all(is.na(off$domain)))
  ov <- sv_cb_export(sv_cdisc_finalize(raw, c(mtcars = "XY")), cdisc = c(mtcars = "XY"))
  expect_true(all(ov$domain[ov$table == "mtcars"] == "XY"))
  expect_true(all(ov$domain[ov$table == "ae"] == "AE"))
})

test_that("sv_cdisc_domains skips untagged and unnamed cards", {
  f <- sv_cdisc_fixtures()
  cards <- sv_cdisc_finalize(list(sv_normalize(f$ae, name = "ae"), sv_normalize(mtcars, name = "mtcars")))
  expect_identical(as.vector(sv_cdisc_domains(cards)), "AE")
  expect_identical(names(sv_cdisc_domains(cards)), "ae")
  expect_identical(sv_cdisc_domains(cards, FALSE), FALSE)
  expect_identical(sv_cdisc_domains(cards[2]), FALSE)
  cards[[1]]$name <- ""
  expect_identical(sv_cdisc_domains(cards), FALSE)
})

test_that("the gadget codebook agrees with the canvas when a tag was cleared", {
  f <- sv_cdisc_fixtures()
  cards <- sv_cdisc_finalize(list(sv_normalize(f$ae, name = "ae"), sv_normalize(f$dm, name = "dm"),
                                  sv_normalize(mtcars, name = "mtcars")))
  # the user clears the AE tag: the codebook must not detect it again
  cards[[1]]$cdisc <- NULL
  cb <- sv_cb_export(cards)
  expect_true(all(is.na(cb$domain[cb$table == "ae"]) | !nzchar(cb$domain[cb$table == "ae"])))
  expect_true(all(cb$domain[cb$table == "dm"] == "DM"))
  # every tag cleared on an "auto" canvas
  cards[[2]]$cdisc <- NULL
  cb <- sv_cb_export(cards)
  expect_true(all(is.na(cb$domain) | !nzchar(cb$domain)))
  # the public function still detects when asked to
  expect_true(all(sv_codebook(ae = f$ae)$domain == "AE"))
  expect_true(all(is.na(sv_codebook_domain(f$ae, "ae", sv_cdisc_domains(cards)))))
})

# Snapshots of the profile JSON taken at the base commit, before the class existed.
snap_prof_num <- r"({"kind":"numeric","class":"numeric","label":null,"n":5,"n_missing":1,"pct_missing":0.2,"n_distinct":4,"unique_key":false,"stats":{"min":47,"q1":52.25,"median":57.5,"q3":295.5,"max":999,"mean":290.25,"sd":472.534566636841},"histogram":{"breaks":[47,94.6,142.2,189.8,237.4,285,332.6,380.2,427.8,475.4,523,570.6,618.2,665.8,713.4,761,808.6,856.2,903.8,951.4,999],"counts":[3,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1]},"top":[{"value":"47","n":1},{"value":"54","n":1},{"value":"61","n":1},{"value":"999","n":1}],"n_other":0,"issues":[]})"
snap_prof_txt <- r"({"kind":"character","class":"character","label":null,"n":4,"n_missing":1,"pct_missing":0.25,"n_distinct":3,"unique_key":false,"stats":null,"histogram":null,"top":[{"value":" Male","n":1},{"value":"Female","n":1},{"value":"male","n":1}],"n_other":0,"issues":["1 value has leading or trailing spaces.","1 value differs only in case or spacing (e.g. \" Male\" / \"male\")."]})"

test_that("a column profile carries a class and prints as sentences", {
  p <- sv_column_profile(c(54, 61, 47, 999, NA))
  expect_s3_class(p, "sv_column_profile")
  expect_true(is.list(unclass(p)))
  expect_null(p$name)
  expect_output(print(p), "Column is a number column.", fixed = TRUE)
  p$name <- "age"
  expect_identical(capture.output(print(p))[1], "age is a number column.")
  # the browser payload is what it was before the class (snapshots taken at the base commit)
  js <- function(x) as.character(jsonlite::toJSON(sv_column_profile_json(x), auto_unbox = TRUE,
                                                  null = "null", na = "null", digits = NA))
  expect_identical(js(p), snap_prof_num)
  expect_identical(js(sv_column_profile(c(" Male", "male", "Female", NA))), snap_prof_txt)
  expect_false(grepl("\"name\"", js(p)))
  expect_false(is.null(sv_column_profile_json(p)$kind))
})

test_that("the JS twin profiles NaN and Inf that came over the wire like R", {
  df <- data.frame(x = c(1, 2, 2, NA, NaN, Inf, -Inf), y = c(Inf, Inf, NaN, NaN, -Inf, NA, Inf),
                   z = c(seq(1, 40), Inf)[c(1:6, 41)])
  for (col in names(df)) {
    r <- sv_column_profile(df[[col]])
    js <- run_pipeline_js(paste(wire_js(df, "d"),
      sprintf("out = P.columnProfile(d.%s, 'numeric');", col)))
    for (f in c("n", "n_missing", "n_distinct", "unique_key", "n_other")) {
      expect_equal(js[[f]], r[[f]], info = paste(col, f))
    }
    expect_identical(vapply(js$top, `[[`, character(1), "value"), r$top$value, info = col)
    expect_identical(unlist(js$issues) %||% character(0), r$issues, info = col)
  }
  cb <- sv_codebook(t = df)
  f <- tempfile(fileext = ".csv")
  on.exit(unlink(f))
  utils::write.csv(cb, f, row.names = FALSE, na = "")
  rows <- paste(sprintf("P.codebookRow('t', '%1$s', %2$d, d.%1$s, 'numeric')", names(df), seq_along(df)),
                collapse = ", ")
  js <- run_pipeline_js(paste(wire_js(df, "d"), sprintf("out = P.codebookCsv([%s]);", rows)))
  sv_codebook(t = df, file = f)
  expect_identical(gsub("\r", "", js), paste0(paste(readLines(f), collapse = "\n"), "\n"))
})

test_that("ruleCheck reads NaN and Inf from the wire like sv_rule_check()", {
  df <- data.frame(x = c(1, NA, NA, NaN, NaN, Inf, -Inf, Inf))
  rules <- list(list(kind = "distinct"), list(kind = "not_null"), list(kind = "range", left = 0),
                list(kind = "in_set", set = list(1, "Inf")))
  for (rule in rules) {
    r <- sv_rule_check(df, "x", rule)
    js <- run_pipeline_js(paste(wire_js(df, "d"), sprintf(
      "out = P.ruleCheck([d.x], %s, {type: 'numeric'});", jsonlite::toJSON(rule, auto_unbox = TRUE))))
    expect_equal(js$n_fail, r$n_fail, info = rule$kind)
  }
})
