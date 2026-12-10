# Slow file: skipped for CRAN (NOT_CRAN not true). The "slow tests" CI job runs it
# (.github/scripts/run-lazy-tests.R), so it is still tested on every push.
skip_on_cran()

skip_if_not_installed("metacore")
skip_if_not_installed("metatools")
skip_if_not_installed("readxl")
skip_if_not_installed("writexl")
skip_if_not_installed("callr")

# Runs a generated script in a fresh R without sideview: "clean" or the stop message.
run_script <- function(code, objects = list()) {
  callr::r(function(code, objects) {
    e <- new.env(parent = globalenv())
    list2env(objects, e)
    tryCatch({
      eval(parse(text = code), e)
      "clean"
    }, error = function(err) conditionMessage(err))
  }, args = list(code, objects))
}

code_card <- function(name, data, ...) {
  new_sideview_card(id = paste0("id_", name), name = name, type = "grid", data = data, ...)
}

code_lines <- function(code) strsplit(code, "\n", fixed = TRUE)[[1]]

code_map <- function() {
  sv_spec_map(
    variables = list(sheet = "Vars", dataset = "Domain", variable = "Var Name",
                     label = "Description", type = "Data Type", codelist = "CT",
                     key = "Key Order", core = "Mandatory"),
    codelists = list(sheet = "Terms", codelist = "List", code = "Value", decode = "Meaning"))
}

code_adsl <- function() {
  data.frame(USUBJID = c("a", "b", "c"), SEX = c("M", "F", "M"), AGE = c(30, 41, 52),
             stringsAsFactors = FALSE)
}

code_redcap <- function() {
  d <- sv_spec_redcap_data()
  d$sex[3] <- "1"
  d
}

# Clean, one bad value, then bad value + missing variable + duplicated key.
expect_script_layout <- function(spec, name, data, bad_var, bad_value, drop_var,
                                 objects = list()) {
  run <- function(d) {
    code <- sv_spec_code(list(code_card(name, d)), spec)
    expect_silent(parse(text = code))
    run_script(code, c(objects, stats::setNames(list(d), name)))
  }
  expect_identical(run(data), "clean")

  d1 <- data
  d1[[bad_var]][1] <- bad_value
  msg <- run(d1)
  expect_match(msg, "^1 spec check[(]s[)] failed")
  expect_match(msg, paste0(name, ": codelists"), fixed = TRUE)
  expect_match(msg, bad_var, fixed = TRUE)

  d3 <- rbind(d1, d1[2, , drop = FALSE])
  d3 <- d3[setdiff(names(d3), drop_var)]
  msg <- run(d3)
  expect_match(msg, "^3 spec check[(]s[)] failed")
  expect_match(msg, paste0(name, ": variables"), fixed = TRUE)
  expect_match(msg, paste0(name, ": keys"), fixed = TRUE)
}

test_that("the P21 script reads, checks and stops once", {
  s <- suppressWarnings(sv_spec(metacore::metacore_example("p21_mock.xlsx")))
  code <- sv_spec_code(list(code_card("dm", sv_spec_dm(s$metacore))), s)
  expect_match(code, "^# Spec check: p21_mock[.]xlsx [(]P21[)]\n# Needs metacore and metatools\n")
  expect_match(code, "spec <- metacore::spec_to_metacore(", fixed = TRUE)
  expect_match(code, 'dm_spec <- metacore::select_dataset(spec, "DM", verbose = "silent")', fixed = TRUE)
  expect_match(code, 'spec_check("dm: variables", metatools::check_variables(dm, dm_spec))', fixed = TRUE)
  expect_match(code, 'spec_check("dm: keys", metatools::check_unique_keys(dm, dm_spec))', fixed = TRUE)
  expect_match(code, "if (length(problems)) stop(", fixed = TRUE)
  expect_script_layout(s, "dm", sv_spec_dm(s$metacore), "SEX", "Mlae", "ARM")
})

test_that("the define.xml script checks a synthetic ADSL", {
  s <- suppressWarnings(sv_spec(metacore::metacore_example("ADaM_define_CDISC_pilot3.xml")))
  a <- sv_spec_table(s$metacore, "ADSL", 3L)
  plan <- sv_spec_ct_plan(s$metacore, "ADSL", names(a))$plan
  bad <- names(plan)[1]
  keys <- sv_spec_keys_of(s$metacore, "ADSL")
  drop <- utils::tail(setdiff(names(a), c(keys, bad)), 1)
  code <- sv_spec_code(list(code_card("adsl", a)), s)
  expect_match(code, "spec <- metacore::define_to_metacore(", fixed = TRUE)
  expect_script_layout(s, "adsl", a, bad, "zzz-not-a-code", drop)
})

test_that("the REDCap scripts (csv and xlsx) check data with the ignore list", {
  d <- withr::local_tempdir()
  f <- sv_spec_redcap(d)
  s <- sv_spec(f[["csv"]])
  code <- sv_spec_code(list(code_card("redcap", code_redcap())), s)
  expect_match(code, "# Needs metacore and metatools\n", fixed = TRUE)
  expect_match(code, "sv_read_redcap <- function", fixed = TRUE)
  expect_match(code, "dplyr::select(redcap, -dplyr::any_of(ignore))", fixed = TRUE)
  expect_script_layout(s, "redcap", code_redcap(), "sex", "3", "age")

  x <- file.path(d, "dict.xlsx")
  writexl::write_xlsx(utils::read.csv(f[["csv"]], check.names = FALSE,
                                      colClasses = "character"), x)
  sx <- sv_spec(x, keys = c("record_id", "redcap_event_name"))
  code <- sv_spec_code(list(code_card("redcap", code_redcap())), sx)
  expect_match(code, "# Needs metacore, metatools and readxl\n", fixed = TRUE)
  expect_match(code, 'keys = c("record_id", "redcap_event_name")', fixed = TRUE)
  expect_script_layout(sx, "redcap", code_redcap(), "sex", "3", "age")
})

test_that("the template map script checks data", {
  d <- withr::local_tempdir()
  t <- sv_spec_template(d)
  s <- sv_spec(t[["xlsx"]], map = code_map())
  code <- sv_spec_code(list(code_card("adsl", code_adsl())), s)
  expect_match(code, "# Needs metacore, metatools and readxl\n", fixed = TRUE)
  expect_match(code, "sv_read_spec_map <- function", fixed = TRUE)
  expect_match(code, "spec <- sv_read_spec_map(", fixed = TRUE)
  expect_script_layout(s, "adsl", code_adsl(), "SEX", "X", "AGE")
})

test_that("a metacore symbol is written as is", {
  mc <- suppressWarnings(sv_spec(metacore::metacore_example("p21_mock.xlsx")))$metacore
  s <- sv_spec(mc)
  code <- sv_spec_code(list(code_card("dm", sv_spec_dm(mc))), s)
  expect_match(code, "\nspec <- mc\n", fixed = TRUE)
  expect_script_layout(s, "dm", sv_spec_dm(mc), "SEX", "Mlae", "ARM", objects = list(mc = mc))
})

test_that("a metacore expression that is not a symbol gets a placeholder", {
  s <- sv_spec(suppressWarnings(sv_spec(metacore::metacore_example("p21_mock.xlsx")))$metacore)
  code <- sv_spec_code(list(code_card("dm", sv_spec_dm(s$metacore))), s)
  expect_match(code, "\nspec <- NULL # replace NULL with your metacore object\n", fixed = TRUE)
  expect_silent(parse(text = code))
})

test_that("the REDCap and map scripts read the spec like sv_spec(), without sideview", {
  d <- withr::local_tempdir()
  f <- sv_spec_redcap(d)
  t <- sv_spec_template(d)
  specs <- list(sv_spec(f[["csv"]], forms = "separate", values = "label"),
                sv_spec(t[["xlsx"]], map = code_map()),
                sv_spec(t[["csv"]], map = sv_spec_map(variables = code_map()$variables)))
  for (s in specs) {
    code <- sv_spec_code(list(), s)
    got <- callr::r(function(code) {
      e <- new.env(parent = globalenv())
      eval(parse(text = code), e)
      list(ds_vars = e$spec$ds_vars, value_spec = e$spec$value_spec,
           codelist = e$spec$codelist, ignore = e$ignore,
           sideview = "sideview" %in% loadedNamespaces())
    }, args = list(code))
    expect_false(got$sideview)
    expect_equal(got$ds_vars, s$metacore$ds_vars)
    expect_equal(got$value_spec, s$metacore$value_spec)
    expect_equal(got$codelist, s$metacore$codelist)
    expect_identical(if (is.null(got$ignore)) character() else got$ignore, s$ignore)
  }
})

test_that("sv_spec_script_fns names every sideview function the readers call", {
  skip_if_not_installed("codetools")
  fns <- sv_spec_script_fns()
  ns <- asNamespace("sideview")
  for (fn in fns) {
    expect_true(exists(fn, envir = ns, inherits = FALSE), info = fn)
    used <- codetools::findGlobals(get(fn, envir = ns), merge = FALSE)$functions
    ours <- used[vapply(used, function(u) exists(u, envir = ns, inherits = FALSE), logical(1))]
    expect_true(all(ours %in% fns), info = paste(fn, "calls", paste(setdiff(ours, fns), collapse = ", ")))
  }
  src <- test_path("..", "..", "R", "spec_read.R")
  skip_if_not(file.exists(src), "package sources not available")
  hdr <- grep("^#   ", readLines(src, warn = FALSE), value = TRUE)
  listed <- trimws(unlist(strsplit(sub("^#   ", "", hdr), ",")))
  expect_setequal(listed[nzchar(listed)], fns)
})

test_that("fails-on-this-cut marks sit above the failing calls only", {
  s <- suppressWarnings(sv_spec(metacore::metacore_example("p21_mock.xlsx")))
  dm <- sv_spec_dm(s$metacore)
  dm$SEX[2] <- "Mlae"
  code <- sv_spec_code(list(code_card("dm", dm)), s)
  ln <- code_lines(code)
  i <- grep('spec_check("dm: codelists"', ln, fixed = TRUE)
  expect_identical(ln[i - 1L], "# fails on this cut: SEX: 1 value(s) not allowed")
  expect_length(grep("# fails on this cut", ln, fixed = TRUE), 1L)

  dm2 <- rbind(sv_spec_dm(s$metacore), sv_spec_dm(s$metacore)[1, ])
  dm2 <- cbind(dm2[setdiff(names(dm2), c("ARM", "ARMCD"))], EXTRA = 1)
  ln <- code_lines(sv_spec_code(list(code_card("dm", dm2)), s))
  i <- grep('spec_check("dm: variables"', ln, fixed = TRUE)
  expect_identical(ln[i - 1L], "# fails on this cut: 2 missing, 1 extra")
  i <- grep('spec_check("dm: keys"', ln, fixed = TRUE)
  expect_identical(ln[i - 1L], "# fails on this cut: 2 rows share a key")
  i <- grep('spec_check("dm: codelists"', ln, fixed = TRUE)
  expect_false(grepl("fails on this cut", ln[i - 1L]))

  ln <- code_lines(sv_spec_code(list(code_card("dm", dm2[setdiff(names(dm2), "USUBJID")])), s))
  i <- grep('spec_check("dm: keys"', ln, fixed = TRUE)
  expect_identical(ln[i - 1L], "# fails on this cut: keys missing: USUBJID")
})

test_that("the fails-on-this-cut count is every distinct bad value, past the cap of 20", {
  s <- suppressWarnings(sv_spec(metacore::metacore_example("p21_mock.xlsx")))
  dm <- sv_spec_table(s$metacore, "DM", 30L)
  dm$SEX <- sprintf("bad%02d", seq_len(nrow(dm)))
  ln <- code_lines(sv_spec_code(list(code_card("dm", dm)), s))
  i <- grep('spec_check("dm: codelists"', ln, fixed = TRUE)
  expect_identical(ln[i - 1L], "# fails on this cut: SEX: 30 value(s) not allowed")
})

test_that("script names never overwrite a card's object or the script's own names", {
  s <- suppressWarnings(sv_spec(metacore::metacore_example("p21_mock.xlsx"),
                                match = c(dm_spec = "DM")))
  clean <- sv_spec_dm(s$metacore)
  bad <- clean
  bad$SEX[2] <- "Mlae"
  cards <- list(code_card("dm", clean), code_card("dm_spec", bad))
  code <- sv_spec_code(cards, s)
  expect_silent(parse(text = code))
  ln <- code_lines(code)
  lhs <- sub(" <- .*", "", grep("^[A-Za-z_.][A-Za-z0-9_.]* <- ", ln, value = TRUE))
  expect_false(any(c("dm", "dm_spec") %in% lhs))
  expect_match(code, "metatools::check_variables(dm, dm_1_spec)", fixed = TRUE)
  expect_match(code, "metatools::check_variables(dm_spec, dm_spec_spec)", fixed = TRUE)
  msg <- run_script(code, list(dm = clean, dm_spec = bad))
  expect_match(msg, "^1 spec check[(]s[)] failed")
  expect_match(msg, "dm_spec: codelists", fixed = TRUE)
  expect_identical(sv_spec_code_var("dm", character(), "dm_spec"), "dm_1")
  expect_identical(sv_spec_code_var("dm", "dm", character()), "dm_1")
  expect_identical(sv_spec_code_var("dm", character(), c("dm_data", "dm_1_spec")), "dm_2")
  expect_identical(sv_spec_code_var("spec", character(), c("spec", "problems")), "spec")
})

test_that("unmatched and errored cards get a comment and no check", {
  s <- suppressWarnings(sv_spec(metacore::metacore_example("p21_mock.xlsx")))
  cards <- list(code_card("dm", sv_spec_dm(s$metacore)), code_card("other", data.frame(x = 1)))
  code <- sv_spec_code(cards, s)
  ln <- code_lines(code)
  expect_true("# other: no dataset in the spec" %in% ln)
  expect_length(grep("other", ln[grepl("spec_check(", ln, fixed = TRUE)], fixed = TRUE), 0L)
  expect_length(grep("other_spec", ln, fixed = TRUE), 0L)

  f <- sv_spec_findings(cards, s)
  f[["id_dm"]] <- list(state = "error", message = "boom")
  ln <- code_lines(sv_spec_code(cards, s, findings = f))
  expect_true("# dm: not checked (boom)" %in% ln)
  expect_length(grep("spec_check(\"dm", ln, fixed = TRUE), 0L)

  expect_identical(sv_spec_code(cards, NULL), "")
})

test_that("value-level codelists are omitted with a comment", {
  s <- suppressWarnings(sv_spec(metacore::metacore_example("SDTM_spec_CDISC_pilot.xlsx")))
  d <- sv_spec_table(s$metacore, "QSHI")
  code <- sv_spec_code(list(code_card("qshi", d)), s)
  expect_silent(parse(text = code))
  expect_match(code, "# QSORRES: several codelists (value-level), not checked\n", fixed = TRUE)
  expect_match(code, 'metatools::check_ct_data(qshi, qshi_spec, omit_vars = c("QSORRES"))', fixed = TRUE)
})

test_that("a spec without keys writes the skip comment", {
  dir <- withr::local_tempdir()
  t <- sv_spec_template(dir)
  v <- utils::read.csv(t[["csv"]], check.names = FALSE, colClasses = "character")
  v[["Key Order"]] <- NA_character_
  xl <- file.path(dir, "nokey.xlsx")
  terms <- data.frame(List = "SEX", Value = c("M", "F"), Meaning = c("Male", "Female"))
  writexl::write_xlsx(list(Vars = v, Terms = terms), xl)
  s <- sv_spec(xl, map = code_map())
  code <- sv_spec_code(list(code_card("adsl", code_adsl())), s)
  expect_match(code, "# ADSL: no keys in the spec, key check skipped", fixed = TRUE)
  expect_false(grepl("check_unique_keys", code, fixed = TRUE))
  expect_silent(parse(text = code))
})

test_that("a lazy card is collected with a comment", {
  skip_if_not_installed("duckdb")
  s <- suppressWarnings(sv_spec(metacore::metacore_example("p21_mock.xlsx")))
  dm <- sv_spec_dm(s$metacore)
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "dm", dm)
  lazy <- code_card("dm", dm, is_lazy = TRUE, source = dplyr::tbl(con, "dm"),
                    code_ref = "dm_db")
  code <- sv_spec_code(list(lazy), s)
  expect_silent(parse(text = code))
  expect_match(code, "# reads the whole table into memory\n", fixed = TRUE)
  expect_match(code, "dplyr::collect(dm_db)", fixed = TRUE)
})

test_that("a path with spaces, a quote, a non-ASCII letter and backslashes reads", {
  d <- withr::local_tempdir()
  t <- sv_spec_template(d)
  p <- tempfile("sp ec 'x' é", tmpdir = d, fileext = ".xlsx")
  file.copy(t[["xlsx"]], p)
  p <- normalizePath(p, winslash = "\\")
  s <- sv_spec(p, map = code_map())
  code <- sv_spec_code(list(code_card("adsl", code_adsl())), s)
  expect_silent(parse(text = code))
  expect_identical(run_script(code, list(adsl = code_adsl())), "clean")
})

test_that("coloured metacore messages (RStudio) are filtered and stored plain", {
  skip_if_not_installed("metacore")
  skip_if_not_installed("readxl")
  skip_if_not_installed("writexl")
  withr::local_options(cli.num_colors = 256, crayon.enabled = TRUE)
  files <- sv_spec_template(withr::local_tempdir())
  map <- sv_spec_map(
    variables = list(sheet = "Vars", dataset = "Domain", variable = "Var Name",
                     codelist = "CT", key = "Key Order"),
    codelists = list(sheet = "Terms", codelist = "List", code = "Value"))
  expect_no_warning(sv_spec(files[["xlsx"]], layout = "map", map = map))

  env <- new.env()
  eval(parse(text = sv_spec_code_check_fn()), env)
  capture.output(env$spec_check("x", warning("\033[31mred\033[39m text")))
  expect_equal(env$problems, "x: red text")
})
