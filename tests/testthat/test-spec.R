skip_if_not_installed("metacore")
skip_if_not_installed("metatools")
skip_if_not_installed("readxl")
skip_if_not_installed("writexl")

spec_p21 <- function() metacore::metacore_example("p21_mock.xlsx")
spec_define <- function() metacore::metacore_example("ADaM_define_CDISC_pilot3.xml")

test_that("sv_spec reads a P21 workbook", {
  s <- suppressWarnings(sv_spec(spec_p21()))
  expect_s3_class(s, "sideview_spec")
  expect_identical(s$layout, "p21")
  expect_identical(s$label, "p21_mock.xlsx (P21)")
  expect_true("DM" %in% s$metacore$ds_spec$dataset)
  expect_identical(s$ignore, character())
  expect_identical(s$source$path, spec_p21())
})

test_that("sv_spec reads a define.xml", {
  s <- suppressWarnings(sv_spec(spec_define()))
  expect_identical(s$layout, "define")
  expect_match(s$label, "(define.xml)", fixed = TRUE)
  expect_true("ADSL" %in% s$metacore$ds_spec$dataset)
})

test_that("sv_spec detects REDCap dictionaries and mapped templates", {
  d <- withr::local_tempdir()
  f <- sv_spec_redcap(d)
  s <- sv_spec(f[["csv"]])
  expect_identical(s$layout, "redcap")
  expect_match(s$label, "(REDCap)", fixed = TRUE)
  expect_true(length(s$ignore) > 0)

  t <- sv_spec_template(d)
  map <- sv_spec_map(
    variables = list(sheet = "Vars", dataset = "Domain", variable = "Var Name",
                     label = "Description", type = "Data Type", codelist = "CT",
                     key = "Key Order", core = "Mandatory"),
    codelists = list(sheet = "Terms", codelist = "List", code = "Value", decode = "Meaning")
  )
  m <- sv_spec(t[["xlsx"]], map = map)
  expect_identical(m$layout, "map")
  expect_match(m$label, "(template)", fixed = TRUE)
  expect_true("ADSL" %in% m$metacore$ds_spec$dataset)
})

test_that("sv_spec reads a REDCap dictionary saved as .xlsx", {
  d <- withr::local_tempdir()
  f <- sv_spec_redcap(d)
  x <- file.path(d, "dict.xlsx")
  writexl::write_xlsx(utils::read.csv(f[["csv"]], check.names = FALSE,
                                      colClasses = "character"), x)
  s <- sv_spec(x)
  expect_identical(s$layout, "redcap")
  expect_true(length(s$ignore) > 0)
  expect_true("REDCAP" %in% s$metacore$ds_spec$dataset)
})

test_that("sv_spec takes a metacore object and records its symbol", {
  mc <- suppressWarnings(sv_spec(spec_p21()))$metacore
  s <- sv_spec(mc)
  expect_identical(s$layout, "metacore")
  expect_identical(s$source$expr, quote(mc))
  expect_identical(s$label, "metacore object mc")
  s2 <- sv_spec(suppressWarnings(sv_spec(spec_p21()))$metacore)
  expect_null(s2$source$expr)
  expect_identical(s2$label, "metacore object")
})

test_that("a sideview_spec passes through and match is replaced", {
  s <- suppressWarnings(sv_spec(spec_p21()))
  s2 <- sv_spec(s, match = c(a = "DM"))
  expect_identical(s2$match, c(a = "DM"))
  expect_identical(s2$layout, "p21")
})

test_that("sv_spec stops clearly", {
  err <- tryCatch(sv_spec("no-such.xlsx"), error = function(e) e)
  expect_s3_class(err, "sideview_spec_error")
  expect_match(conditionMessage(err), "^Can't read this spec as the P21 layout: ")

  f <- withr::local_tempfile(fileext = ".csv")
  utils::write.csv(data.frame(Dataset = "A", Variable = "B"), f, row.names = FALSE)
  expect_error(sv_spec(f), "Can't tell this spec's layout. For a company template, use sv_spec(path, map = sv_spec_map(...)).",
               fixed = TRUE)
})

test_that("sv_spec_resolve turns errors into notices", {
  r <- sv_spec_resolve("no-such.xlsx", quote("no-such.xlsx"))
  expect_null(r$spec)
  expect_match(r$notice, "^Can't read this spec")
  r0 <- sv_spec_resolve(NULL, NULL)
  expect_null(r0$spec)
  expect_null(r0$notice)
  ok <- sv_spec_resolve(spec_p21(), quote(spec_p21()))
  expect_s3_class(ok$spec, "sideview_spec")
  expect_match(ok$notice, "never used")  # reader warnings become the notice, spec kept
  expect_true(is.null(r0$notice))
})

test_that("sv_spec_available reflects installed packages", {
  expect_true(sv_spec_available())
})

test_that("reader warnings pass through sv_spec as warnings", {
  w <- testthat::capture_warnings(sv_spec(spec_p21()))
  expect_true(any(grepl("never used", w)))
})
