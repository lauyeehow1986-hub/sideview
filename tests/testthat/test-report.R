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
  expect_match(qmd, "```{r}\n#| eval: false\n", fixed = TRUE)
  body <- strsplit(strsplit(qmd, "#| eval: false\n", fixed = TRUE)[[1]][2], "\n```\n", fixed = TRUE)[[1]][1]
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
  expect_match(qmd, "\n`````{r}\n#| eval: false\n", fixed = TRUE)
})

test_that("a title with quotes and a colon survives the YAML header", {
  skip_if_not_installed("yaml")
  qmd <- sv_report_qmd(report_model(title = "Q: the \"AE\" check"))
  header <- sub("^---\n", "", strsplit(qmd, "\n---\n", fixed = TRUE)[[1]][1])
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
  expect_match(qmd, "| 1 | [hidden] |", fixed = TRUE)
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
