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

# ---- sv_spec_check agrees with the metatools checks ------------------------

mt <- function(data, mc, ds) {
  one <- metacore::select_dataset(mc, ds, verbose = "silent")
  vw <- tryCatch(withCallingHandlers(
    suppressMessages(metatools::check_variables(data, one)),
    warning = function(w) invokeRestart("muffleWarning")), error = function(e) NULL)
  nm <- names(data)
  vars <- one$ds_vars$variable[is.na(one$ds_vars$supp_flag) | !one$ds_vars$supp_flag]
  warns <- character()
  suppressMessages(withCallingHandlers(
    metatools::check_ct_data(data, one),
    warning = function(w) {
      warns <<- c(warns, conditionMessage(w))
      invokeRestart("muffleWarning")
    }))
  badvars <- unique(sub(" .*", "", sub("^.*Variable: ", "", warns[grepl("Variable: ", warns)])))
  bad <- stats::setNames(lapply(badvars, function(v) {
    metatools:::get_bad_ct(data, one, !!rlang::sym(v))
  }), badvars)
  key_error <- inherits(tryCatch(suppressMessages(metatools::check_unique_keys(data, one)),
                                 error = function(e) e), "error")
  list(missing = setdiff(vars, nm), extra = setdiff(nm, vars), bad = bad, key_error = key_error)
}

# metacore is an R6 object with read-only fields: clone and set the private table.
mc_set <- function(mc, field, fun) {
  m <- mc$clone(deep = TRUE)
  priv <- m$.__enclos_env__$private
  priv[[paste0(".", field)]] <- fun(priv[[paste0(".", field)]])
  m
}

agree <- function(d, mc, ds = "DM", spec = mc) {
  r <- sv_spec_check(d, spec, ds)
  m <- mt(d, mc, ds)
  expect_identical(r$missing, m$missing)
  expect_identical(r$extra, m$extra)
  got <- stats::setNames(lapply(r$ct, function(e) e$bad_values), vapply(r$ct, `[[`, "", "variable"))
  want <- lapply(m$bad, function(v) utils::head(sort(unique(as.character(v)), method = "radix", na.last = TRUE), 20))
  expect_identical(got[sort(names(got))], want[sort(names(want))])
  if (!is.null(r$keys)) {
    expect_identical(length(r$keys$missing) > 0 || r$keys$n_dup_rows > 0, m$key_error)
  }
  r
}

test_that("sv_spec_check agrees with metatools on DM perturbations", {
  mc <- suppressWarnings(sv_spec(spec_p21()))$metacore
  d <- sv_spec_dm(mc)
  r <- agree(d, mc)
  expect_identical(r$n_issues, 0L)
  expect_identical(r$dataset, "DM")
  expect_identical(r$keys$variables, c("STUDYID", "USUBJID"))

  r <- agree(d[setdiff(names(d), "ARM")], mc)
  expect_identical(r$missing, "ARM")

  r <- agree(cbind(d, EXTRA = 1), mc)
  expect_identical(r$extra, "EXTRA")
  expect_identical(r$n_issues, 1L)

  d2 <- d
  d2$SEX[2] <- "Mlae"
  r <- agree(d2, mc)
  expect_identical(r$ct[[1]]$variable, "SEX")
  expect_identical(r$ct[[1]]$n_bad_rows, 1L)
  expect_identical(r$ct[[1]]$bad_values, "Mlae")
  expect_identical(r$ct[[1]]$codelist, "SEX")

  d3 <- d
  d3$SEX[1:2] <- c(NA, "")
  r <- agree(d3, mc)
  expect_length(r$ct, 0)

  d4 <- rbind(d, d[2, ])
  r <- agree(d4, mc)
  expect_identical(r$keys$n_dup_rows, 2L)
  expect_identical(r$n_issues, 1L)

  r <- agree(d[setdiff(names(d), "USUBJID")], mc)
  expect_identical(r$keys$missing, "USUBJID")
  expect_identical(r$keys$n_dup_rows, 0L)
})

test_that("sv_spec_check mirrors metatools on NA, empty and numeric codes", {
  mc <- suppressWarnings(sv_spec(spec_p21()))$metacore
  d <- sv_spec_dm(mc)
  # Required: NA is not allowed
  req <- mc_set(mc, "ds_vars", function(x) {
    x$core[x$dataset == "DM" & x$variable == "SEX"] <- "Required"
    x
  })
  d1 <- d
  d1$SEX[1] <- NA
  r <- agree(d1, req)
  expect_identical(r$ct[[1]]$variable, "SEX")
  expect_identical(r$ct[[1]]$bad_values, NA_character_)
  # numeric codes: NA is allowed, "" is not
  num <- mc_set(mc, "codelist", function(x) {
    idx <- which(x$code_id == "SEX")
    x$codes[[idx]]$code <- c(1, 2)[seq_len(nrow(x$codes[[idx]]))]
    x
  })
  dn <- d
  dn$SEX <- c(1, 2, NA, 1)
  r <- agree(dn, num)
  expect_length(r$ct, 0)
  dn$SEX <- c("1", "", "2", NA)
  r <- agree(dn, num)
  expect_identical(r$ct[[1]]$bad_values, "")
  dn$SEX <- c(1, 3, 2, 9)
  r <- agree(dn, num)
  expect_identical(r$ct[[1]]$bad_values, c("3", "9"))
  expect_identical(r$ct[[1]]$n_bad_rows, 2L)
})

test_that("value-level codelists are not_checked and the rest agrees", {
  mc <- suppressWarnings(sv_spec(metacore::metacore_example("SDTM_spec_CDISC_pilot.xlsx")))$metacore
  d <- sv_spec_table(mc, "QSHI")
  one <- metacore::select_dataset(mc, "QSHI", verbose = "silent")
  r <- sv_spec_check(d, mc, "QSHI")
  expect_true("QSORRES" %in% r$not_checked)
  expect_false("QSORRES" %in% vapply(r$ct, `[[`, "", "variable"))
  coded <- setdiff(names(d)[vapply(names(d), function(v) {
    any(!is.na(one$value_spec$code_id[one$value_spec$variable == v]))
  }, logical(1))], "QSORRES")
  d[[coded[1]]][1] <- "zzz-not-a-code"
  r <- sv_spec_check(d, mc, "QSHI")
  expect_identical(r$ct[[1]]$variable, coded[1])
  warns <- character()
  suppressMessages(withCallingHandlers(
    metatools::check_ct_data(d, one, omit_vars = "QSORRES"),
    warning = function(w) { warns <<- c(warns, conditionMessage(w)); invokeRestart("muffleWarning") }))
  expect_length(warns, 1L)
  expect_match(warns, coded[1], fixed = TRUE)
  expect_match(warns, "zzz-not-a-code", fixed = TRUE)
})

test_that("a spec without keys has keys NULL", {
  dir <- withr::local_tempdir()
  t <- sv_spec_template(dir)
  v <- utils::read.csv(t[["csv"]], check.names = FALSE, colClasses = "character")
  v[["Key Order"]] <- NA_character_
  xl <- file.path(dir, "nokey.xlsx")
  terms <- data.frame(List = "SEX", Value = c("M", "F"), Meaning = c("Male", "Female"))
  writexl::write_xlsx(list(Vars = v, Terms = terms), xl)
  map <- sv_spec_map(
    variables = list(sheet = "Vars", dataset = "Domain", variable = "Var Name",
                     label = "Description", type = "Data Type", codelist = "CT",
                     key = "Key Order", core = "Mandatory"),
    codelists = list(sheet = "Terms", codelist = "List", code = "Value", decode = "Meaning"))
  s <- sv_spec(xl, map = map)
  r <- sv_spec_check(data.frame(USUBJID = "a", SEX = "M", AGE = 1), s, "ADSL")
  expect_null(r$keys)
  expect_identical(r$n_issues, 0L)
})

test_that("bad values are capped at 20 and cut to 100 characters", {
  mc <- suppressWarnings(sv_spec(spec_p21()))$metacore
  d <- sv_spec_dm(mc)
  d <- d[rep(1:4, 10), ]
  d$USUBJID <- paste0("S-", seq_len(nrow(d)))
  d$SEX <- sprintf("bad%02d", 1:40)
  r <- sv_spec_check(d, mc, "DM")
  e <- r$ct[[which(vapply(r$ct, `[[`, "", "variable") == "SEX")]]
  expect_length(e$bad_values, 20L)
  expect_identical(e$bad_values, sprintf("bad%02d", 1:20))
  expect_identical(e$n_bad_rows, 40L)
  d$SEX <- strrep("x", 150)
  r <- sv_spec_check(d, mc, "DM")
  e <- r$ct[[which(vapply(r$ct, `[[`, "", "variable") == "SEX")]]
  expect_identical(nchar(e$bad_values), 100L)
})

test_that("sv_spec_ct_eval applies the metatools allowed set", {
  r <- sv_spec_ct_eval(c("a", NA, "", "z"), c(1L, 2L, 3L, 4L), c("a", "b"), TRUE, TRUE)
  expect_identical(r, list(bad_values = "z", n_bad_rows = 4L))
  r <- sv_spec_ct_eval(c("a", NA, ""), c(1L, 2L, 3L), "a", FALSE, FALSE)
  expect_identical(r$bad_values, c("", NA_character_))
  expect_identical(r$n_bad_rows, 5L)
})

test_that("sv_spec_match orders explicit, CDISC tag and name", {
  fx <- sv_cdisc_fixtures()
  mk <- function(name, data, derived = NULL) {
    new_sideview_card(id = paste0("id_", name), name = name, type = "grid", data = data, derived = derived)
  }
  s <- suppressWarnings(sv_spec(spec_p21()))
  cards <- sv_cdisc_finalize(list(mk("dm", fx$dm), mk("my_ae", fx$ae), mk("dm2", fx$dm)), cdisc = "auto")
  cards[[2]]$cdisc <- list(domain = "AE")
  s2 <- sv_spec(s, match = c(dm2 = "DM"))
  der <- mk("dm_rows", fx$dm, derived = list(kind = "x"))
  m <- sv_spec_match(c(cards, list(der)), s2)
  expect_identical(unname(m), c("DM", "AE", "DM"))
  expect_identical(names(m), c("id_dm", "id_my_ae", "id_dm2"))

  s3 <- sv_spec(s, match = c(nope = "DM"))
  expect_warning(sv_spec_match(cards, s3), "match names no card: nope", fixed = TRUE)

  s4 <- sv_spec(s, match = c(dm = "ZZ"))
  w <- testthat::capture_warnings(m4 <- sv_spec_match(cards, s4))
  expect_match(w, "Not in the spec: ZZ", fixed = TRUE)
  expect_true(is.na(m4[["id_dm"]]))
})

test_that("sv_spec_findings returns a check, no_match or error per card", {
  fx <- sv_cdisc_fixtures()
  s <- suppressWarnings(sv_spec(spec_p21()))
  dm <- sv_spec_dm(s$metacore)
  cards <- list(
    new_sideview_card(id = "a", name = "dm", type = "grid", data = dm),
    new_sideview_card(id = "b", name = "other", type = "grid", data = data.frame(x = 1)))
  f <- sv_spec_findings(cards, s)
  expect_identical(f$a$n_issues, 0L)
  expect_identical(f$b, list(state = "no_match"))
})

test_that("sv_spec_findings checks a lazy card like an in-memory one", {
  skip_if_not_installed("duckdb")
  s <- suppressWarnings(sv_spec(spec_p21()))
  dm <- sv_spec_dm(s$metacore)
  dm$SEX[2] <- "Z"
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "dm", dm)
  lazy <- new_sideview_card(id = "c", name = "dm", type = "grid", data = dm,
                            is_lazy = TRUE, source = dplyr::tbl(con, "dm"))
  mem <- new_sideview_card(id = "m", name = "dm", type = "grid", data = dm)
  f <- sv_spec_findings(list(lazy), s)
  expect_null(f$c$state)
  expect_equal(f$c, sv_spec_findings(list(mem), s)$m, tolerance = 1e-12)
  expect_gt(f$c$n_issues, 0L)
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  expect_equal(sv_spec_findings(list(lazy), s, con_env = e)$c, f$c, tolerance = 1e-12)
})

test_that("REDCap data is checked with the ignore list", {
  d <- withr::local_tempdir()
  f <- sv_spec_redcap(d)
  s <- sv_spec(f[["csv"]])
  r <- sv_spec_check(sv_spec_redcap_data(), s, "REDCAP")
  expect_identical(r$missing, character())
  expect_identical(r$extra, character())
  expect_true("sex" %in% vapply(r$ct, `[[`, "", "variable"))
})
