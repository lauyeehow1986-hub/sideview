skip_if_not_installed("metacore")
skip_if_not_installed("readxl")
skip_if_not_installed("writexl")

spec_test_map <- function(codelists = TRUE) {
  sv_spec_map(
    variables = list(sheet = "Vars", dataset = "Domain", variable = "Var Name",
                     label = "Description", type = "Data Type", codelist = "CT",
                     key = "Key Order", core = "Mandatory"),
    codelists = if (codelists) list(sheet = "Terms", codelist = "List",
                                    code = "Value", decode = "Meaning")
  )
}

test_that("sv_metacore_build makes a metacore that metatools accepts", {
  skip_if_not_installed("metatools")
  ds_spec <- tibble::tibble(dataset = "ADSL", structure = "", label = "Subject level")
  ds_vars <- tibble::tibble(dataset = "ADSL", variable = c("USUBJID", "SEX", "AGE"),
                            key_seq = c(1L, NA, NA), order = 1:3, keep = TRUE,
                            core = NA_character_, supp_flag = FALSE)
  var_spec <- tibble::tibble(variable = c("USUBJID", "SEX", "AGE"),
                             type = c("text", "text", "integer"), length = NA_integer_,
                             label = c("a", "b", "c"), format = NA_character_, common = NA)
  value_spec <- tibble::tibble(dataset = "ADSL", variable = c("USUBJID", "SEX", "AGE"),
                               where = NA_character_, type = c("text", "text", "integer"),
                               sig_dig = NA_integer_, code_id = c(NA, "SEX", NA),
                               origin = NA_character_, derivation_id = NA_character_)
  codelist <- tibble::tibble(code_id = "SEX", name = "Sex", type = "code_decode",
                             codes = list(tibble::tibble(code = c("F", "M"),
                                                         decode = c("Female", "Male"))))
  mc <- sv_metacore_build(ds_spec, ds_vars, var_spec, value_spec, codelist)
  expect_s3_class(mc, "Metacore")
  adsl <- metacore::select_dataset(mc, "ADSL", verbose = "silent")
  expect_no_warning(
    metatools::check_variables(data.frame(USUBJID = "a", SEX = "M", AGE = 1), adsl)
  )
})

test_that("sv_read_spec_map reads an xlsx template", {
  files <- sv_spec_template(withr::local_tempdir())
  mc <- sv_read_spec_map(files[["xlsx"]], spec_test_map())
  expect_equal(as.vector(mc$ds_vars$variable), c("USUBJID", "SEX", "AGE"))
  expect_equal(as.vector(metacore::get_keys(mc, "ADSL")$variable), "USUBJID")
  cl <- mc$codelist
  expect_equal(cl$codes[[which(cl$name == "SEX")]]$code, c("M", "F"))
  expect_equal(mc$ds_vars$core[mc$ds_vars$variable == "SEX"], "Required")
})

test_that("a csv template gives the same ds_vars", {
  files <- sv_spec_template(withr::local_tempdir())
  a <- sv_read_spec_map(files[["xlsx"]], spec_test_map())
  b <- sv_read_spec_map(files[["csv"]], spec_test_map(codelists = FALSE))
  expect_equal(b$ds_vars, a$ds_vars)
})

test_that("names and codes are trimmed", {
  d <- withr::local_tempdir()
  vars <- data.frame(Domain = " ADSL ", `Var Name` = c(" SEX ", "AGE"), CT = c("SEX", NA),
                     check.names = FALSE)
  terms <- data.frame(List = "SEX", Value = c(" M ", "F"))
  p <- file.path(d, "t.xlsx")
  writexl::write_xlsx(list(Vars = vars, Terms = terms), p)
  mc <- sv_read_spec_map(p, sv_spec_map(
    variables = list(sheet = "Vars", dataset = "Domain", variable = "Var Name", codelist = "CT"),
    codelists = list(sheet = "Terms", codelist = "List", code = "Value")))
  expect_equal(as.vector(mc$ds_vars$dataset), c("ADSL", "ADSL"))
  expect_equal(as.vector(mc$ds_vars$variable), c("SEX", "AGE"))
  expect_equal(mc$codelist$codes[[1]]$code, c("M", "F"))
})

test_that("a mapped column that is not in the sheet stops", {
  files <- sv_spec_template(withr::local_tempdir())
  map <- sv_spec_map(variables = list(sheet = "Vars", dataset = "Domain", variable = "Var Nme"))
  expect_error(sv_read_spec_map(files[["xlsx"]], map), 'Not in sheet "Vars": Var Nme',
               fixed = TRUE)
})

test_that("keys come from the datasets sheet when the map has no key", {
  d <- withr::local_tempdir()
  vars <- data.frame(Domain = "ADSL", `Var Name` = c("STUDYID", "USUBJID", "AGE"),
                     Keys = c("STUDYID, USUBJID", NA, NA), check.names = FALSE)
  p <- file.path(d, "t.xlsx")
  writexl::write_xlsx(list(Vars = vars), p)
  mc <- sv_read_spec_map(p, sv_spec_map(
    variables = list(sheet = "Vars", dataset = "Domain", variable = "Var Name"),
    datasets = list(sheet = "Vars", dataset = "Domain", keys = "Keys")))
  expect_equal(as.vector(mc$ds_vars$key_seq), c(1L, 2L, NA))
  # the variables sheet wins when both give keys
  vars$KeyNo <- c(NA, "2", NA)
  writexl::write_xlsx(list(Vars = vars), p)
  mc2 <- sv_read_spec_map(p, sv_spec_map(
    variables = list(sheet = "Vars", dataset = "Domain", variable = "Var Name", key = "KeyNo"),
    datasets = list(sheet = "Vars", dataset = "Domain", keys = "Keys")))
  expect_equal(as.vector(mc2$ds_vars$key_seq), c(NA, 2L, NA))
})

test_that("sv_spec_map names the missing required fields", {
  expect_error(sv_spec_map(variables = list(sheet = 1, dataset = "Domain")), "variable")
  expect_error(sv_spec_map(variables = list(sheet = 1, dataset = "D", variable = "V"),
                           codelists = list(sheet = 1, codelist = "L")), "code")
})

test_that("sv_metacore_build lets unrelated metacore warnings through", {
  ds_spec <- tibble::tibble(dataset = "ADSL", structure = "", label = "x")
  ds_vars <- tibble::tibble(dataset = "ADSL", variable = c("A", "B"), key_seq = c(1L, NA),
                            order = 1:2, keep = TRUE, core = NA_character_, supp_flag = FALSE)
  var_spec <- tibble::tibble(variable = c("A", "B"), type = "text", length = NA_integer_,
                             label = c("a", "b"), format = NA_character_, common = NA)
  value_spec <- tibble::tibble(dataset = "ADSL", variable = c("A", "B"), where = NA_character_,
                               type = "text", sig_dig = NA_integer_, code_id = c("ZZ", NA),
                               origin = NA_character_, derivation_id = NA_character_)
  codelist <- tibble::tibble(code_id = "SEX", name = "Sex", type = "code_decode",
                             codes = list(tibble::tibble(code = "M", decode = "Male")))
  # a code id with no codelist is a real problem and must not be muffled
  msgs <- character()
  withCallingHandlers(
    sv_metacore_build(ds_spec, ds_vars, var_spec, value_spec, codelist),
    warning = function(w) {
      msgs <<- c(msgs, conditionMessage(w))
      invokeRestart("muffleWarning")
    }
  )
  expect_true(any(grepl("code ids not found", msgs)))
  expect_false(any(grepl("only contains missing values|deprecated", msgs)))
})
