# Tests for the Quarto report export (R/report.R) and its browser twin (sv-pipeline.js).

report_model <- function(...) {
  m <- list(
    title = "Sideview report", date = "2026-12-09",
    steps = "left join visits on pid",
    code = "patients |> left_join(visits, by = \"pid\")",
    joins = list(list(label = "patients to visits", summary = "1:m · 75% of patients matched · 4 rows")),
    tables = list(
      list(name = "patients", rows = 4L, cols = 2L, columns = list(
        list(name = "pid", type = "integer", n_missing = 0L, n_distinct = 4L),
        list(name = "name", type = "character", n_missing = 1L, n_distinct = 3L))),
      list(name = "visits", rows = 4L, cols = 1L, columns = list(
        list(name = "pid", type = "integer", n_missing = 0L, n_distinct = 3L)))),
    rows_shown = 0L, hidden = character(), samples = list()
  )
  args <- list(...)
  for (n in names(args)) m[[n]] <- args[[n]]
  m
}

test_that("sv_report_text leaves nothing that could run or render as markup", {
  out <- sv_report_text("`r 1+1` {{< include a >}} <b>x</b> a|b")
  expect_false(grepl("[`{<|]", out))
  expect_identical(sv_report_text("a\nb"), "a b")
})

test_that("the report has its sections in order and the code chunk parses", {
  qmd <- sv_report_qmd(report_model())
  expect_match(qmd, "^---\n")
  pos <- vapply(c("title:", "embed-resources: true", "toc: true", "## What this report shows",
                  "## Steps", "## Code", "## Join checks", "## Tables"),
                function(p) regexpr(p, qmd, fixed = TRUE)[[1]], numeric(1))
  expect_true(all(pos > 0))
  expect_identical(order(pos), seq_along(pos))
  # a plain highlighted block, not a {r} chunk: Quarto then needs no R to render it
  expect_match(qmd, "\n```r\n", fixed = TRUE)
  expect_false(grepl("{r}", qmd, fixed = TRUE))
  expect_false(grepl("#| ", qmd, fixed = TRUE))
  body <- strsplit(strsplit(qmd, "\n```r\n", fixed = TRUE)[[1]][2], "\n```\n", fixed = TRUE)[[1]][1]
  expect_parses(body)
  expect_false(grepl("## Sample rows", qmd, fixed = TRUE))
})

test_that("hostile text cannot run, include or break out of a chunk", {
  m <- report_model(steps = "`r system('calc')` {{< include secret.qmd >}} <script>x</script>",
                    code = "x <- 1\n```\nsystem('calc')\n````\ny")
  qmd <- sv_report_qmd(m)
  expect_false(grepl("`r ", qmd, fixed = TRUE))
  expect_false(any(startsWith(strsplit(qmd, "\n")[[1]], "{{<")))
  expect_false(grepl("<script", qmd, fixed = TRUE))
  # the fence is longer than the longest backtick run in the code
  expect_match(qmd, "\n`````r\n", fixed = TRUE)
})

test_that("a title with quotes and a colon survives the YAML header", {
  skip_if_not_installed("yaml")
  qmd <- sv_report_qmd(report_model(title = "Q: the \"AE\" check"))
  header <- sub("^---\n", "", strsplit(qmd, "\n---\n", fixed = TRUE)[[1]][1])
  skip_if_not_installed("yaml")
  expect_identical(yaml::yaml.load(header)$title, "Q: the \"AE\" check")
})

test_that("sample rows appear only when asked, and say what is hidden", {
  m <- report_model(rows_shown = 3L, hidden = "patients.name",
                    samples = list(list(name = "patients", header = c("pid", "name"),
                                        rows = list(c("1", "[hidden]"), c("2", "[hidden]")))))
  qmd <- sv_report_qmd(m)
  expect_match(qmd, "## Sample rows", fixed = TRUE)
  expect_match(qmd, "Shows the first 3 rows of each table", fixed = TRUE)
  expect_match(qmd, "Hidden columns: patients.name", fixed = TRUE)
  expect_match(qmd, "| 1 | &#91;hidden&#93; |", fixed = TRUE)
})

test_that("a report with no steps says so", {
  qmd <- sv_report_qmd(report_model(steps = character(), code = "", joins = list()))
  expect_match(qmd, "No steps were added.", fixed = TRUE)
  expect_false(grepl("```{r}", qmd, fixed = TRUE))
})

test_that("large counts are written in full, never as 1e+05", {
  m <- report_model(tables = list(list(name = "big", rows = 100000, cols = 1L, columns = list(
    list(name = "x", type = "numeric", n_missing = 100000, n_distinct = 2500000)))))
  qmd <- sv_report_qmd(m)
  expect_match(qmd, "100000 rows, 1 columns", fixed = TRUE)
  expect_match(qmd, "| x | numeric | 100000 | 2500000 |", fixed = TRUE)
  expect_false(grepl("e+", qmd, fixed = TRUE))
})

# ---- the browser twin ----------------------------------------------------------------------

js_report <- function(m) {
  json <- jsonlite::toJSON(m, auto_unbox = TRUE, na = "null", null = "null", digits = NA)
  run_pipeline_js(sprintf("out = P.reportQmd(%s);", json))
}

test_that("the browser writer gives the same report text as R", {
  nasty <- report_model(
    title = "Q: the \"AE\" check \ done", steps = c("a `b` {c}", "x|y <z> & w", "multi\nline"),
    code = "x <- c(1, 2)\n````r\nnested <- `a`\n````",
    joins = list(list(label = "a to b", summary = "m:m \u00b7 50% of a matched \u00b7 1,000 rows"),
                 list(label = "c to d", summary = "Not checked: a table is not held in memory.")),
    tables = list(
      list(name = "ae|1", rows = 100000, cols = 2L, domain = "AE", all_missing = "note",
           columns = list(list(name = "a", type = "numeric", n_missing = 100000, n_distinct = 2500000),
                          list(name = "note", type = "character", n_missing = 100000, n_distinct = 0L))),
      list(name = "empty", rows = 0L, cols = 1L, domain = NA_character_,
           columns = list(list(name = "z", type = "integer", n_missing = 0L, n_distinct = 0L))),
      list(name = "bare", rows = 0L, cols = 0L, columns = list())),
    rows_shown = 2L, hidden = c("ae|1.a", "empty.z"),
    samples = list(list(name = "ae|1", header = c("a", "note"), rows = list(c("[hidden]", "x|y"), c("[hidden]", ""))),
                   list(name = "one", header = "k", rows = list("v1", "v2")),
                   list(name = "none", header = c("k"), rows = list())))
  plain_rows <- report_model(rows_shown = 3L, hidden = character(),
    samples = list(list(name = "patients", header = c("pid", "name"),
                        rows = list(c("1", "Ann"), c("2", "Bo")))))
  for (m in list(report_model(), nasty, plain_rows)) {
    expect_identical(js_report(m), sv_report_qmd(m))
  }
  empty <- list(title = "t", date = "d", steps = character(), code = "", joins = list(),
                tables = list(), rows_shown = 0L, hidden = character(), samples = list())
  expect_identical(js_report(empty), sv_report_qmd(empty))
})

test_that("a link or image written in a name or a step is not live Markdown", {
  m <- report_model(
    steps = "see [x](javascript:alert(1)) and ![y](secret.txt)",
    tables = list(list(name = "![t](secret.txt)", rows = 1L, cols = 1L, columns = list(
      list(name = "[c](javascript:alert(1))", type = "character", n_missing = 0L, n_distinct = 1L)))))
  q <- sv_report_qmd(m)
  body <- sub("^---\n.*?\n---\n", "", q)
  prose <- paste(grep("^```", strsplit(body, "\n")[[1]], value = TRUE, invert = TRUE), collapse = "\n")
  expect_false(grepl("[", prose, fixed = TRUE))
  expect_false(grepl("](", prose, fixed = TRUE))
  skip_if_not(nzchar(Sys.which("node")))
  js <- run_pipeline_js(sprintf("out = P.reportQmd(%s)", jsonlite::toJSON(m, auto_unbox = TRUE, null = "null")))
  expect_identical(js, q)
})

test_that("a table with rows but no columns writes no empty sample table, in R and in the browser", {
  m <- report_model(rows_shown = 2L,
                    tables = list(list(name = "bare", rows = 3L, cols = 0L, columns = list())),
                    samples = list(list(name = "bare", header = character(), rows = list())))
  qmd <- sv_report_qmd(m)
  tail_part <- sub(".*## Sample rows", "", qmd)
  expect_match(tail_part, "No columns.", fixed = TRUE)
  expect_false(grepl("||", qmd, fixed = TRUE))
  skip_if_not(nzchar(Sys.which("node")))
  expect_identical(js_report(m), qmd)
})

test_that("the first page says steps and code can hold values the tables' own values do not", {
  qmd <- sv_report_qmd(report_model())
  expect_match(qmd, "no values from the tables", fixed = TRUE)
  expect_match(qmd, "Steps and code are written as typed and can contain values.", fixed = TRUE)
  skip_if_not(nzchar(Sys.which("node")))
  expect_identical(js_report(report_model()), qmd)
})

test_that("a table profiled from a preview says its Missing and Distinct counts come from the first rows", {
  tb <- function(rp) list(name = "big", rows = 5000, rows_profiled = rp, cols = 1L,
                          columns = list(list(name = "x", type = "integer", n_missing = 1L, n_distinct = 40L)))
  cut <- sv_report_qmd(report_model(tables = list(tb(50))))
  expect_match(cut, "Missing and distinct counts come from the first 50 rows.", fixed = TRUE)
  full <- sv_report_qmd(report_model(tables = list(tb(5000))))
  expect_false(grepl("come from the first", full, fixed = TRUE))
  # a table with no rows_profiled (older callers) writes no note
  none <- sv_report_qmd(report_model())
  expect_false(grepl("come from the first", none, fixed = TRUE))
  skip_if_not(nzchar(Sys.which("node")))
  expect_identical(js_report(report_model(tables = list(tb(50)))), cut)
  expect_identical(js_report(report_model(tables = list(tb(5000)))), full)
})

test_that("the report's join check reads a step's na_never", {
  x <- data.frame(k = c(1, NA), a = 1:2)
  tables <- list(x = x, y = data.frame(k = c(1, NA), b = 1:2))
  join <- list(left = "x", right = "y", by = list(list(left = "k", right = "k")), type = "inner_join")
  summary_of <- function(j) {
    sv_report_model(tables, character(), "", list(j), 0, character(), title = "t", date = "d")$joins[[1]]$summary
  }
  expect_match(summary_of(join), "2 rows", fixed = TRUE)
  expect_match(summary_of(c(join, list(na_never = TRUE))), "1 rows", fixed = TRUE)
})
