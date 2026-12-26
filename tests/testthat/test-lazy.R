# Tests that take more than about a second call skip_on_cran(): they compare many
# cases against the in-memory results. The "slow tests" CI job runs this whole file
# (.github/scripts/run-lazy-tests.R). Do the same for a new slow test.

# Lazy (arrow / duckdb) cards keep their source so later code can use the whole
# A lazy profile names its column; an in-memory one is given a bare vector and has no name.
lazy_noname <- function(p) {
  p$name <- NULL
  p
}

# table. The source is an R object and must never reach the browser or a file.

if (!"package:sideview" %in% search()) {
  r_files <- list.files(c("R", "../R", "../../R"), pattern = "\\.[Rr]$", full.names = TRUE)
  for (f in r_files) source(f)
}

lazy_fixture <- function(env = parent.frame()) {
  df <- data.frame(id = 1:120, grp = rep(c("a", "b", "c"), 40), stringsAsFactors = FALSE)
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE), envir = env)
  DBI::dbWriteTable(con, "v", df)
  list(df = df, con = con)
}

# A SUPP check without the two fields that differ by design between the twins (rule 2 decides
# `ok` and `reason` on lazy data); `combine_supp$prep` stays and must be equal.
supp_prep_only <- function(chk) {
  if (!is.null(chk$combine_supp)) chk$combine_supp <- list(prep = chk$combine_supp$prep)
  chk
}

test_that("lazy cards keep their source", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  fx <- lazy_fixture()

  d <- sv_normalize(dplyr::tbl(fx$con, "v"), name = "v")
  expect_s3_class(d$source, "tbl_duckdb_connection")
  expect_identical(d$code_ref, "v")
  expect_true(d$is_lazy)
  expect_identical(d$lazy_source, "duckdb")

  a <- sv_normalize(arrow::arrow_table(fx$df), name = "a")
  expect_s3_class(a$source, "ArrowTabular")
  expect_identical(a$code_ref, "a")
  expect_identical(a$lazy_source, "arrow")

  p <- sv_normalize(fx$df)
  expect_null(p$source)
  expect_identical(p$code_ref, p$name)

  mock <- sv_normalize(structure(list(data = fx$df, dims = c(1000L, 2L)),
                                 class = c("tbl_duckdb_connection", "tbl_lazy_mock")),
                       name = "m")
  expect_null(mock$source)
  expect_true(mock$is_lazy)
})

test_that("a whole connection gets a tbl() code_ref", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  fx <- lazy_fixture()
  con <- fx$con

  card <- sv_normalize(con, name = "con")
  expect_identical(card$code_ref, 'dplyr::tbl(con, "v")')
  expect_s3_class(card$source, "tbl_duckdb_connection")
  expect_identical(card$name, "con")
  expect_true(!is.null(parse(text = card$code_ref)))

  # the argument expression is passed in by the callers
  card2 <- sv_normalize(con, name = "x", expr = "db$con")
  expect_identical(card2$code_ref, 'dplyr::tbl(db$con, "v")')

  # a table name with a quote and a backslash is written as an R string that parses
  odd <- "we\"ird\\name"
  DBI::dbWriteTable(con, odd, data.frame(a = 1:3))
  card3 <- sv_normalize(con, name = odd, expr = "con")
  expect_identical(card3$code_ref, 'dplyr::tbl(con, "we\\"ird\\\\name")')
  call <- parse(text = card3$code_ref)[[1]]
  expect_identical(call[[3]], odd)
  expect_identical(nrow(dplyr::collect(eval(call))), 3L)
})

test_that("source is never serialised", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  fx <- lazy_fixture()

  w <- sideview_widget(v = dplyr::tbl(fx$con, "v"))
  card <- w$x$cards[[1]]
  expect_null(card$source)
  expect_identical(card$lazy, "duckdb")
  expect_identical(card$totalRows, nrow(fx$df))
  expect_identical(card$codeRef, "v")

  json <- jsonlite::toJSON(w$x, auto_unbox = TRUE, force = TRUE)
  expect_false(grepl('"source"', json, fixed = TRUE))

  # a state built from the R cards themselves, which do carry `source`
  cards <- list(sv_normalize(dplyr::tbl(fx$con, "v"), name = "v"),
                sv_normalize(arrow::arrow_table(fx$df), name = "a"))
  expect_true(all(vapply(cards, function(cd) !is.null(cd$source), logical(1))))
  st <- new_sideview_state(cards = cards)
  txt <- sv_state_json(st)
  expect_false(grepl('"source"', txt, fixed = TRUE))
  expect_match(txt, '"name":"v"', fixed = TRUE)
  rds <- withr::local_tempfile(fileext = ".rds")
  sv_save_state(st, rds)
  back <- readRDS(rds)
  expect_true(all(vapply(back$cards, function(cd) is.null(cd$source), logical(1))))
  jsn <- withr::local_tempfile(fileext = ".json")
  sv_save_state(st, jsn)
  expect_false(any(grepl('"source"', readLines(jsn), fixed = TRUE)))

  # a whole connection takes its code_ref from the argument expression
  wc <- sideview_widget(visits = fx$con)
  expect_identical(wc$x$cards[[1]]$name, "visits")
  expect_identical(wc$x$cards[[1]]$codeRef, 'dplyr::tbl(fx$con, "v")')
  con <- fx$con
  wc2 <- sideview_widget(con)
  expect_identical(wc2$x$cards[[1]]$codeRef, 'dplyr::tbl(con, "v")')

  wa <- sideview_widget(a = arrow::arrow_table(fx$df))
  expect_null(wa$x$cards[[1]]$source)
  expect_identical(wa$x$cards[[1]]$lazy, "arrow")

  wp <- sideview_widget(p = fx$df)
  expect_null(wp$x$cards[[1]]$lazy)
})

test_that("sv_card_is_lazy respects the option", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  fx <- lazy_fixture()

  d <- sv_normalize(dplyr::tbl(fx$con, "v"), name = "v")
  a <- sv_normalize(arrow::arrow_table(fx$df), name = "a")
  expect_true(sv_has_duckdb())
  expect_true(sv_card_is_lazy(d))
  expect_true(sv_card_is_lazy(a))
  expect_false(sv_card_is_lazy(sv_normalize(fx$df)))

  withr::local_options(sideview.use_duckdb = FALSE)
  expect_false(sv_has_duckdb())
  expect_false(sv_card_is_lazy(d))
  expect_false(sv_card_is_lazy(a))
})

test_that("private connection opens once and closes", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  e <- sv_lazy_env()
  expect_null(e$con)
  expect_identical(e$tbls, list())
  withr::defer(sv_lazy_close(e))

  c1 <- sv_lazy_con(e)
  expect_true(DBI::dbIsValid(c1))
  c2 <- sv_lazy_con(e)
  expect_s4_class(c1, "duckdb_connection")
  expect_identical(c1, c2)

  sv_lazy_close(e)
  expect_null(e$con)
  expect_false(DBI::dbIsValid(c1))
  expect_no_error(sv_lazy_close(e))
})

test_that("sv_lazy_tbl converts arrow and caches by key", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  fx <- lazy_fixture()
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))

  a <- arrow::arrow_table(fx$df)
  t1 <- sv_lazy_tbl(a, e, key = "a")
  expect_s3_class(t1, "tbl_duckdb_connection")
  expect_equal(as.data.frame(dplyr::collect(t1)), fx$df)

  t2 <- sv_lazy_tbl(a, e, key = "a")
  expect_identical(t2, t1)
  expect_identical(e$tbls[["a"]], t1)

  # a duckdb tbl is returned as is
  d <- dplyr::tbl(fx$con, "v")
  expect_identical(sv_lazy_tbl(d, e), d)
})

test_that("arrow dictionary columns reach duckdb decoded", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  # duckdb's arrow scan points the NULL rows of a dictionary column one past the
  # end of the dictionary and reads that slot: a heap over-read that segfaults R
  # when the dictionary ends at a page boundary. Dictionaries must never reach it.
  df <- data.frame(id = 1:6, f = factor(c("u", "v", NA, "uv", NA, "u")), s = c("a", NA, "b"),
                   stringsAsFactors = FALSE)
  at <- arrow::arrow_table(df, g = arrow::DictionaryArray$create(c(0L, 1L, NA, 2L, 0L, NA), c(10L, 20L, 30L)))
  is_dict <- function(x) vapply(arrow::schema(x)$fields, function(f) inherits(f$type, "DictionaryType"), logical(1))
  expect_true(any(is_dict(at)))

  dec <- expect_no_warning(sv_lazy_decode_dictionaries(at))
  expect_false(any(is_dict(dec)))
  expect_identical(arrow::schema(dec)$names, arrow::schema(at)$names)
  expect_identical(arrow::schema(dec)$GetFieldByName("f")$type$ToString(), "string")
  expect_identical(arrow::schema(dec)$GetFieldByName("g")$type$ToString(), "int32")
  got <- as.data.frame(dplyr::collect(dec))
  expect_identical(got$f, as.character(df$f))
  expect_identical(got$g, c(10L, 20L, NA, 30L, 10L, NA))

  # no dictionary: handed over as is (zero-copy)
  plain <- arrow::arrow_table(df[c("id", "s")])
  expect_identical(sv_lazy_decode_dictionaries(plain), plain)

  # sv_lazy_tbl() hands duckdb the decoded object, for tables and datasets
  dir <- withr::local_tempfile()
  arrow::write_dataset(at, dir)
  real_to_duckdb <- arrow::to_duckdb
  seen <- NULL
  local_mocked_bindings(
    to_duckdb = function(.data, ...) {
      seen <<- .data
      real_to_duckdb(.data, ...)
    },
    .package = "arrow"
  )
  for (src in list(at, arrow::open_dataset(dir))) {
    seen <- NULL
    e <- sv_lazy_env()
    tb <- expect_no_warning(sv_lazy_tbl(src, e))
    expect_false(any(is_dict(seen)))
    res <- dplyr::collect(dplyr::arrange(tb, id))
    expect_identical(res$f, as.character(df$f))
    sv_lazy_close(e)
  }
})

test_that("attach/detach leaves the connection clean", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  fx <- lazy_fixture()
  before <- DBI::dbListTables(fx$con)

  at <- sv_lazy_attach(fx$df, fx$con)
  expect_match(at$name, "^sv_tmp_[0-9a-f]{8}$")
  expect_s3_class(at$tbl, "tbl_duckdb_connection")
  expect_equal(as.data.frame(dplyr::collect(at$tbl)), fx$df)
  sv_lazy_detach(fx$con, at$name)
  expect_identical(DBI::dbListTables(fx$con), before)

  # arrow tables registered by to_duckdb() on a user connection are undone too
  skip_if_not_installed("arrow")
  tb <- arrow::to_duckdb(arrow::arrow_table(fx$df), con = fx$con, auto_disconnect = FALSE)
  nm <- as.character(dbplyr::remote_name(tb))
  sv_lazy_detach_arrow(fx$con, nm)
  expect_identical(DBI::dbListTables(fx$con), before)
})

test_that("attach names do not touch the user's RNG stream", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  fx <- lazy_fixture()
  set.seed(1)
  x <- runif(1)
  set.seed(1)
  a1 <- sv_lazy_attach(fx$df, fx$con)
  a2 <- sv_lazy_attach(fx$df, fx$con)
  y <- runif(1)
  expect_identical(x, y)
  expect_false(identical(a1$name, a2$name))
  sv_lazy_detach(fx$con, a1$name)
  sv_lazy_detach(fx$con, a2$name)
})

# ---- full-table row windows -------------------------------------------------

rows_fixture <- function() {
  set.seed(42)
  n <- 300L
  nm <- c(NA, " a", "A", "a", "b\t", "ab", "Ba", "b", "c1", "a.b", "50%", "x(y)", "q[1]*")
  x <- round(rnorm(n), 1)
  x[c(5, 17, 80, 250)] <- NA
  x[c(10, 11, 12)] <- 0.5
  x[c(30, 31)] <- NaN # R treats NaN as missing, duckdb as the largest number
  x[40] <- -Inf
  df <- data.frame(
    id = seq_len(n),
    name = nm[(seq_len(n) - 1L) %% length(nm) + 1L],
    x = x,
    d = as.Date("2020-01-01") + (seq_len(n) * 7L) %% 90L,
    ok = c(TRUE, FALSE, NA, TRUE, TRUE)[(seq_len(n) - 1L) %% 5L + 1L],
    w = c(0, 10, 100, 130, 2.5, NA, 40, 55.5, 7)[(seq_len(n) - 1L) %% 9L + 1L],
    f = factor(c("u", "v", NA, "uv")[(seq_len(n) - 1L) %% 4L + 1L]),
    stringsAsFactors = FALSE
  )
  df$d[c(3, 9)] <- NA
  df
}

rows_specs <- function() {
  sorts <- c(list(NULL), unlist(lapply(c("id", "name", "x", "d", "ok", "w"), function(cn) {
    list(list(col = cn, dir = "asc"), list(col = cn, dir = "desc"))
  }), recursive = FALSE))
  filters <- list(
    NULL,
    list(col = "name", op = "contains", val = "a"),
    list(col = "id", op = "contains", val = "1"),
    list(col = "x", op = "equals", val = "0.5"),
    list(col = "x", op = "not_equals", val = "0.5"),
    list(col = "x", op = "gt", val = "0.5"),
    list(col = "x", op = "gte", val = "0.5"),
    list(col = "x", op = "lt", val = "0.5"),
    list(col = "x", op = "lte", val = "0.5"),
    list(col = "name", op = "equals", val = ""),
    list(col = "id", op = "gt", val = "250"),
    list(col = "id", op = "equals", val = "7"),
    list(col = "x", op = "equals", val = "abc"),
    # contains matches the text R would give: Date, logical, whole-valued double, factor
    list(col = "d", op = "contains", val = "-01"),
    list(col = "ok", op = "contains", val = "TRUE"),
    list(col = "ok", op = "contains", val = "RU"),
    list(col = "ok", op = "contains", val = "true"),
    list(col = "w", op = "contains", val = "0"),
    list(col = "w", op = "contains", val = "."),
    list(col = "x", op = "contains", val = "N"),
    list(col = "x", op = "contains", val = "Inf"),
    list(col = "f", op = "contains", val = "u"),
    list(col = "d", op = "equals", val = "2020-01-08"),
    # contains is a plain substring match, never a pattern
    list(col = "name", op = "contains", val = "."),
    list(col = "name", op = "contains", val = "%"),
    list(col = "name", op = "contains", val = "("),
    list(col = "name", op = "contains", val = "[1]*"),
    list(col = "name", op = "contains", val = "")
  )
  offsets <- c(0L, 10L, 295L)
  specs <- list()
  for (s in sorts) for (f in filters) for (o in offsets) {
    specs[[length(specs) + 1L]] <- list(sort = s, filter = f, offset = o, limit = 20L)
  }
  specs
}

test_that("lazy row windows equal in-memory windows", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  df <- rows_fixture()
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  con <- sv_lazy_con(e)
  DBI::dbWriteTable(con, "rw", df)
  # the arrow grid runs over 3000 scans in one process: before sv_lazy_tbl()
  # decoded dictionaries, the factor `f` crashed R in about half of the runs
  arrow_src <- arrow::arrow_table(df)
  sources <- list(
    duckdb = sv_lazy_tbl(dplyr::tbl(con, "rw"), e),
    arrow = sv_lazy_tbl(arrow_src, e)
  )
  for (specs_name in names(sources)) {
    tbl <- sources[[specs_name]]
    for (req in rows_specs()) {
      got <- sv_lazy_rows_window(tbl, req)
      want <- sv_rows_window(df, req)
      label <- paste(specs_name, jsonlite::toJSON(req, auto_unbox = TRUE, null = "null"))
      expect_equal(got, want, tolerance = 1e-12, label = label)
    }
  }
})

test_that("lazy sorts do not depend on the database's null order", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("stringr")
  df <- rows_fixture()
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  con <- sv_lazy_con(e)
  DBI::dbWriteTable(con, "rw", df)
  DBI::dbExecute(con, "SET default_null_order = 'NULLS_FIRST'")
  tbl <- dplyr::tbl(con, "rw")
  for (cn in c("name", "x", "d")) for (dir in c("asc", "desc")) {
    req <- list(sort = list(col = cn, dir = dir), offset = 0L, limit = 300L)
    expect_equal(sv_lazy_rows_window(tbl, req), sv_rows_window(df, req), tolerance = 1e-12,
                 label = paste(cn, dir))
  }
})

test_that("lazy row windows clamp and memoise like the in-memory path", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("stringr")
  df <- rows_fixture()
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  con <- sv_lazy_con(e)
  DBI::dbWriteTable(con, "rw", df)
  tbl <- dplyr::tbl(con, "rw")

  for (req in list(list(offset = -5, limit = 0), list(offset = 3, limit = 99999),
                   list(), list(offset = "7", limit = "4"),
                   # an unknown sort column is still ignored; an unknown filter column is refused (below)
                   list(sort = list(col = "nope", dir = "asc")))) {
    expect_equal(sv_lazy_rows_window(tbl, req), sv_rows_window(df, req), tolerance = 1e-12)
  }

  cache <- new.env()
  req <- list(filter = list(col = "x", op = "gt", val = "0.5"), offset = 0L, limit = 10L)
  w1 <- sv_lazy_rows_window(tbl, req, cache)
  expect_equal(cache$total, w1$total)
  cache$total <- 12345L # a memoised total is trusted for the same spec
  w2 <- sv_lazy_rows_window(tbl, utils::modifyList(req, list(offset = 10L)), cache)
  expect_equal(w2$total, 12345L)
  w3 <- sv_lazy_rows_window(tbl, list(offset = 0L, limit = 10L), cache)
  expect_equal(w3$total, nrow(df))
})

test_that("lazy row windows handle zero-row tables", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("stringr")
  df <- rows_fixture()[0, ]
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  con <- sv_lazy_con(e)
  DBI::dbWriteTable(con, "rw0", df)
  tbl <- dplyr::tbl(con, "rw0")
  for (req in list(list(offset = 0L, limit = 20L),
                   list(sort = list(col = "x", dir = "desc"),
                        filter = list(col = "name", op = "contains", val = "a"),
                        offset = 0L, limit = 20L))) {
    got <- sv_lazy_rows_window(tbl, req)
    expect_identical(got$total, 0L)
    expect_identical(got$row_ids, integer(0))
    expect_equal(got, sv_rows_window(df, req), tolerance = 1e-12)
  }
})

# Factors whose levels are not in alphabetical order, plus filter values that do not
# parse as the column's type.
level_fixture <- function() {
  n <- 60L
  v <- c("high", "low", NA, "mid", "low", "high", "mid")[(seq_len(n) - 1L) %% 7L + 1L]
  data.frame(
    id = seq_len(n),
    lv = factor(v, levels = c("low", "mid", "high")),
    o = factor(v, levels = c("low", "mid", "high"), ordered = TRUE),
    ok = c(TRUE, FALSE, NA)[(seq_len(n) - 1L) %% 3L + 1L],
    d = as.Date("2020-01-01") + seq_len(n),
    stringsAsFactors = FALSE
  )
}

level_specs <- function(what = c("sorts", "filters")) {
  sorts <- c(list(NULL), unlist(lapply(c("lv", "o"), function(cn) {
    list(list(col = cn, dir = "asc"), list(col = cn, dir = "desc"))
  }), recursive = FALSE))
  filters <- list(
    NULL,
    list(col = "lv", op = "equals", val = "mid"),
    list(col = "lv", op = "not_equals", val = "mid"),
    list(col = "lv", op = "contains", val = "i"),
    list(col = "lv", op = "gt", val = "low"),        # unordered: no rows, as in R
    list(col = "o", op = "gt", val = "low"),         # ordered: by level
    list(col = "o", op = "lte", val = "mid"),
    list(col = "o", op = "gt", val = "zzz"),         # not a level: no rows
    list(col = "o", op = "equals", val = "zzz"),
    list(col = "ok", op = "equals", val = "yes"),    # not a logical: compared as text
    list(col = "ok", op = "not_equals", val = "yes"),
    list(col = "ok", op = "equals", val = "TRUE"),
    list(col = "ok", op = "gt", val = "FALSE"),
    list(col = "d", op = "equals", val = "abc"),     # not a date: no rows, no error
    list(col = "d", op = "gt", val = "abc"),
    list(col = "d", op = "lt", val = ""),
    list(col = "d", op = "gte", val = "2020-02-01"),
    list(col = "d", op = "equals", val = "2020-1-5")
  )
  if (!"sorts" %in% what) sorts <- list(NULL)
  if (!"filters" %in% what) filters <- list(NULL)
  specs <- list()
  for (s in sorts) for (f in filters) for (o in c(0L, 7L)) {
    specs[[length(specs) + 1L]] <- list(sort = s, filter = f, offset = o, limit = 25L)
  }
  specs
}

level_sources <- function(e) {
  df <- level_fixture()
  con <- sv_lazy_con(e)
  # duckdb has no ordered ENUM: an ordered factor comes back as a plain factor
  df_db <- df
  df_db$o <- factor(df$o, levels = levels(df$o), ordered = FALSE)
  DBI::dbWriteTable(con, "lv", df_db, overwrite = TRUE)
  list(
    arrow = list(tbl = sv_lazy_tbl(arrow::arrow_table(df), e), df = df),
    duckdb = list(tbl = dplyr::tbl(con, "lv"), df = df_db)
  )
}

test_that("lazy windows sort factors by their levels, not their text", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  sources <- level_sources(e)
  for (nm in names(sources)) {
    for (req in level_specs("sorts")) {
      label <- paste(nm, jsonlite::toJSON(req, auto_unbox = TRUE, null = "null"))
      expect_equal(sv_lazy_rows_window(sources[[nm]]$tbl, req), sv_rows_window(sources[[nm]]$df, req),
                   tolerance = 1e-12, label = label)
    }
  }
  # low, mid, high (text order would be high, low, mid)
  w <- sv_lazy_rows_window(sources$arrow$tbl, list(sort = list(col = "o", dir = "asc"), limit = 60L))
  expect_identical(unique(w$columns$o), c("low", "mid", "high", NA))
})

test_that("lazy filters match R on values that do not parse as the column type", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  sources <- level_sources(e)
  for (nm in names(sources)) {
    for (req in level_specs()) {
      label <- paste(nm, jsonlite::toJSON(req, auto_unbox = TRUE, null = "null"))
      got <- sv_lazy_rows_window(sources[[nm]]$tbl, req)
      want <- suppressWarnings(sv_rows_window(sources[[nm]]$df, req))  # '>' on a factor warns
      expect_equal(got, want, tolerance = 1e-12, label = label)
    }
  }
  # no error either: a Date filter on "abc" is an empty window
  w <- sv_lazy_rows_window(sources$duckdb$tbl, list(filter = list(col = "d", op = "equals", val = "abc")))
  expect_identical(w$total, 0L)
})

test_that("a lazy row total past the integer range stays a number", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  con <- sv_lazy_con(e)
  DBI::dbExecute(con, "CREATE VIEW huge AS SELECT range AS id FROM range(3000000000)")
  w <- sv_lazy_rows_window(dplyr::tbl(con, "huge"), list(offset = 0L, limit = 3L))
  expect_identical(w$total, 3e9)
  expect_identical(w$row_ids, 0:2)
  expect_identical(w$columns$id, c("0", "1", "2"))
  # a window near row 2^31: the offset + limit sum must not overflow
  w <- expect_no_warning(sv_lazy_rows_window(dplyr::tbl(con, "huge"),
                                             list(offset = 2147483000, limit = 2000L)))
  expect_length(w$row_ids, 2000L)
  expect_identical(w$columns$id[1], "2147483000")
})

big_rows_table <- function(con, n = 5e6) {
  DBI::dbExecute(con, sprintf(
    "CREATE TABLE big AS SELECT range AS id, (range * 7919) %% 1000003 AS k,
       'n' || (range %% 997) AS s FROM range(%.0f)", n))
  dplyr::tbl(con, "big")
}

test_that("a sorted window of a 5M-row table is under 1 s (duckdb and arrow)", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  con <- sv_lazy_con(e)
  duck <- big_rows_table(con)
  arrow_src <- arrow::arrow_table(dplyr::collect(duck))
  sources <- list(duckdb = duck, arrow = sv_lazy_tbl(arrow_src, e))
  for (nm in names(sources)) {
    tbl <- sources[[nm]]
    cache <- new.env()
    first <- sv_lazy_rows_window(tbl, list(offset = 0L, limit = 200L), cache)  # counts once
    expect_identical(first$total, 5000000L)
    for (req in list(
      list(sort = list(col = "k", dir = "asc"), offset = 0L, limit = 200L),
      list(sort = list(col = "s", dir = "desc"), offset = 1000L, limit = 200L),
      list(offset = 4999800L, limit = 200L)
    )) {
      t <- system.time(w <- sv_lazy_rows_window(tbl, req, cache))[["elapsed"]]
      label <- paste(nm, jsonlite::toJSON(req, auto_unbox = TRUE))
      expect_lt(t, 1, label = label)
      # stable and numbered by table order: id is the 0-based row number
      expect_identical(as.numeric(w$columns$id), as.numeric(w$row_ids), label = label)
      expect_length(w$row_ids, 200L)
    }
    # ties keep table order; a repeated request gives the same rows
    req <- list(sort = list(col = "s", dir = "asc"), offset = 0L, limit = 50L)
    a <- sv_lazy_rows_window(tbl, req, cache)
    b <- sv_lazy_rows_window(tbl, req, cache)
    expect_identical(a, b)
    expect_true(all(unique(a$columns$s) == "n0"))
    expect_identical(a$row_ids, as.integer(seq(0, by = 997, length.out = 50)))
  }
})

test_that("lazy requests never collect more rows than they show", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  n <- 5000L
  df <- data.frame(id = seq_len(n), g = rep(c("a", "b", "c", "d", "e"), n / 5),
                   x = round(sin(seq_len(n)), 3), stringsAsFactors = FALSE)
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  con <- sv_lazy_con(e)
  DBI::dbWriteTable(con, "spy", df)
  DBI::dbWriteTable(con, "spy2", df[seq(1, n, by = 2), ])
  sizes <- integer(0)
  real_collect <- dplyr::collect
  testthat::local_mocked_bindings(
    collect = function(x, ...) {
      out <- real_collect(x, ...)
      if (is.data.frame(out)) sizes <<- c(sizes, nrow(out))
      out
    },
    .package = "dplyr"
  )
  limit <- 40L
  top_n <- 10L
  bins <- 20L
  for (tbl in list(dplyr::tbl(con, "spy"), sv_lazy_tbl(arrow::arrow_table(df), e))) {
    for (req in list(list(offset = 100L, limit = limit),
                     list(sort = list(col = "x", dir = "desc"), offset = 4000L, limit = limit),
                     list(filter = list(col = "g", op = "equals", val = "b"), offset = 10L, limit = limit))) {
      sv_lazy_rows_window(tbl, req)
    }
    sv_lazy_column_profile(tbl, "x", top_n = top_n, bins = bins, con_env = e)
    sv_lazy_column_profile(tbl, "g", top_n = top_n, bins = bins, con_env = e)
  }
  sv_join_diagnostics(dplyr::tbl(con, "spy"), dplyr::tbl(con, "spy2"), by = c(id = "id"))
  sv_codebook(spy = dplyr::tbl(con, "spy"), top_n = top_n)
  expect_gt(length(sizes), 10L)   # the spy saw the calls
  expect_lte(max(sizes), max(limit, top_n, bins))
})

test_that("lazy filter expressions are language objects that parse", {
  ex <- sv_lazy_filter_expr("a b", "contains", "x\"y", numeric = FALSE)
  expect_true(is.language(ex))
  expect_true(!is.null(parse(text = paste(deparse(ex), collapse = " "))))
  expect_error(sv_lazy_filter_expr("a", "bogus", "1", FALSE), "Unknown filter operator")
})

# ---------------------------------------------------------------------------
# Join check over the whole tables
# ---------------------------------------------------------------------------

join_scenarios <- function() {
  list(
    # whitespace / case / leading-zero near-misses, NA keys, duplicates, different key names
    text = list(
      x = data.frame(
        pid = c("P1", " P1", "p1", "P1\t", "007", NA, "A", "A", "B", "0", "00", "Q", "R", "S", "T"),
        v = seq_len(15), stringsAsFactors = FALSE
      ),
      y = data.frame(
        patient_id = c("P1", "P1", "7", "A", "A", NA, NA, "C", "0", "12", "B", "0", "D"),
        w = seq_len(13), stringsAsFactors = FALSE
      ),
      by = c(pid = "patient_id")
    ),
    # two-column key with NA in either part
    pair = list(
      x = data.frame(
        site = c(1L, 1L, 2L, NA, NA, 3L, 3L, 4L, 5L, 6L, 7L, 8L),
        code = c("a", "b", NA, "a", NA, "z", "z", "q", "r", "s", "t", "u"),
        stringsAsFactors = FALSE
      ),
      y = data.frame(
        site = c(1L, 1L, 1L, 2L, NA, NA, 3L, 9L),
        code = c("a", "a", "b", NA, "a", "a", "z", "q"),
        stringsAsFactors = FALSE
      ),
      by = c("site", "code")
    ),
    # doubles: NaN is missing in R, and duckdb sorts it high
    dbl = list(
      x = data.frame(k = c(1, 2.5, NaN, NA, Inf, 3, 3, 10, 11, 12, 13)),
      y = data.frame(k = c(1, NaN, NA, NA, 3, 3, 2.5, -Inf, 99)),
      by = "k"
    ),
    # a factor against text, with NA
    fct = list(
      x = data.frame(f = factor(c("u", "v", NA, "w", "u", "z")), stringsAsFactors = TRUE),
      y = data.frame(f = c("u", "u", "w", NA, "q"), stringsAsFactors = FALSE),
      by = "f"
    ),
    # a number against text: dplyr would refuse the join, the counts still agree
    mixed = list(
      x = data.frame(id = c(1L, 2L, 3L, 4L, 5L, NA)),
      y = data.frame(id = c("1", "2", "2", "x", NA), stringsAsFactors = FALSE),
      by = "id"
    ),
    # only one side is text, and trimming it would match the numbers
    mixed_ws = list(
      x = data.frame(id = c(" 1", "2 ", "3", NA), stringsAsFactors = FALSE),
      y = data.frame(id = c(1, 2, 2, 4, NA)),
      by = "id"
    )
  )
}

# one side as a data frame, a table on the shared duckdb connection, or an arrow table
join_side <- function(df, how, con, name) {
  switch(how,
    df = df,
    duckdb = {
      DBI::dbWriteTable(con, name, df, overwrite = TRUE)
      dplyr::tbl(con, name)
    },
    arrow = arrow::arrow_table(df)
  )
}

join_combos <- function() {
  g <- expand.grid(x = c("df", "duckdb", "arrow"), y = c("df", "duckdb", "arrow"),
                   stringsAsFactors = FALSE)
  g[!(g$x == "df" & g$y == "df"), ]
}

test_that("lazy join diagnostics equal in-memory", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  fx <- lazy_fixture()
  combos <- join_combos()
  scenarios <- join_scenarios()
  for (nm in names(scenarios)) {
    sc <- scenarios[[nm]]
    want <- sv_join_diagnostics(sc$x, sc$y, sc$by, x_name = "left", y_name = "right")
    for (i in seq_len(nrow(combos))) {
      got <- sv_join_diagnostics(
        join_side(sc$x, combos$x[i], fx$con, "jx"),
        join_side(sc$y, combos$y[i], fx$con, "jy"),
        sc$by, x_name = "left", y_name = "right"
      )
      expect_equal(got, want, tolerance = 1e-12,
                   label = paste(nm, combos$x[i], "x", combos$y[i]))
    }
  }
})

test_that("the lazy join check finds the near-miss fixes and the samples", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("stringr")
  fx <- lazy_fixture()
  sc <- join_scenarios()$text
  d <- sv_join_diagnostics(join_side(sc$x, "duckdb", fx$con, "jx"),
                           join_side(sc$y, "df", fx$con, "jy"), sc$by, sample_n = 3L)
  expect_setequal(vapply(d$hints, `[[`, "", "fix"), c("trim", "case", "zeros"))
  expect_length(d$unmatched_x, 3L)
  expect_equal(d, sv_join_diagnostics(sc$x, sc$y, sc$by, sample_n = 3L), tolerance = 1e-12)
})

test_that("the lazy join check handles zero-row and all-NA keys", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  fx <- lazy_fixture()
  chr <- function(...) data.frame(k = c(...), stringsAsFactors = FALSE)
  cases <- list(
    zero_x = list(x = data.frame(k = character(0), v = integer(0), stringsAsFactors = FALSE),
                  y = chr("a", "b", NA)),
    zero_y = list(x = chr("a", NA), y = chr(NA)[0, , drop = FALSE]),
    zero_both = list(x = chr(NA)[0, , drop = FALSE], y = chr(NA)[0, , drop = FALSE]),
    all_na = list(x = chr(NA_character_, NA_character_),
                  y = chr(NA_character_, NA_character_, NA_character_)),
    all_na_num = list(x = data.frame(k = c(NA_real_, NaN)), y = data.frame(k = c(NaN, NA_real_, 1)))
  )
  combos <- join_combos()
  for (nm in names(cases)) {
    cs <- cases[[nm]]
    want <- sv_join_diagnostics(cs$x, cs$y, "k")
    for (i in seq_len(nrow(combos))) {
      got <- sv_join_diagnostics(join_side(cs$x, combos$x[i], fx$con, "jx"),
                                 join_side(cs$y, combos$y[i], fx$con, "jy"), "k")
      expect_equal(got, want, tolerance = 1e-12, label = paste(nm, combos$x[i], "x", combos$y[i]))
    }
  }
})

test_that("tables on different connections give the message", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  fx1 <- lazy_fixture()
  fx2 <- lazy_fixture()
  msg <- "These tables are on different duckdb connections; join check unavailable."
  err <- tryCatch(
    sv_join_diagnostics(dplyr::tbl(fx1$con, "v"), dplyr::tbl(fx2$con, "v"), "id"),
    error = function(e) e
  )
  expect_s3_class(err, "sv_lazy_cross_con")
  expect_identical(conditionMessage(err), msg)
  expect_error(sv_lazy_join_diagnostics(dplyr::tbl(fx1$con, "v"), dplyr::tbl(fx2$con, "v"), "id"),
               class = "sv_lazy_cross_con")
  # two tbls on the one connection are fine
  d <- sv_join_diagnostics(dplyr::tbl(fx1$con, "v"), dplyr::tbl(fx1$con, "v"), "id")
  expect_identical(d$matched_x, 120L)
})

test_that("a join check leaves the user's connection clean", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  fx <- lazy_fixture()
  tbl_v <- dplyr::tbl(fx$con, "v")
  before <- sort(DBI::dbListTables(fx$con))

  d1 <- sv_join_diagnostics(tbl_v, arrow::arrow_table(fx$df), "id")
  expect_identical(sort(DBI::dbListTables(fx$con)), before)
  d2 <- sv_join_diagnostics(tbl_v, fx$df, "id")
  expect_identical(sort(DBI::dbListTables(fx$con)), before)
  d3 <- sv_join_diagnostics(fx$df, arrow::arrow_table(fx$df), "id")
  d4 <- sv_join_diagnostics(arrow::arrow_table(fx$df), tbl_v, "id")
  expect_identical(sort(DBI::dbListTables(fx$con)), before)
  expect_equal(d1, d2, tolerance = 1e-12)
  expect_equal(d3, d4, tolerance = 1e-12)

  # a failure half way through still puts everything back
  testthat::local_mocked_bindings(
    sv_lazy_join_scalars = function(...) stop("boom")
  )
  expect_error(sv_join_diagnostics(tbl_v, arrow::arrow_table(fx$df), "id"), "boom")
  expect_error(sv_join_diagnostics(tbl_v, fx$df, "id"), "boom")
  expect_identical(sort(DBI::dbListTables(fx$con)), before)
  # a missing column is refused before anything is placed
  expect_error(sv_join_diagnostics(tbl_v, fx$df, "nope"), "Not in")
  expect_identical(sort(DBI::dbListTables(fx$con)), before)
})

test_that("the join check on private tables leaves the shared connection empty", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  df <- data.frame(id = 1:5)
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  d <- sv_lazy_join_diagnostics(arrow::arrow_table(df), df, "id", con_env = e)
  expect_identical(d$matched_x, 5L)
  expect_false(is.null(e$con))
  expect_length(DBI::dbListTables(e$con), 0L)
  expect_true(sv_is_lazy_input(arrow::arrow_table(df)))
  expect_false(sv_is_lazy_input(df))
})

# ---- join check with a date rule (sideview 0.4.0) ---------------------------------

# The unmatched samples as sets: with sample_n above their length both list every key.
rule_check_sorted <- function(d) {
  d$unmatched_x <- sort(d$unmatched_x)
  d$unmatched_y <- sort(d$unmatched_y)
  d
}

test_that("the lazy rule check equals the in-memory one", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  fx <- lazy_fixture()
  n_checked <- 0L
  for (kind in c("Date", "date-time", "numeric")) for (seed in 1:2) {
    t <- rule_tables(kind, seed)
    x <- t$x[c("id", "xd", "xe")]
    combos <- list(c("duckdb", "duckdb"), c("arrow", "arrow"))
    # date-times reach duckdb as TIMESTAMP (a duckdb table) and TIMESTAMPTZ (Arrow, tz = "UTC")
    if (kind == "date-time") combos <- c(combos, list(c("duckdb", "arrow")))
    for (rule in rule_cases()) {
      want <- sv_join_diagnostics(x, t$y, "id", sample_n = 50L, rule = rule)
      for (cb in combos) {
        gc()
        got <- sv_join_diagnostics(join_side(x, cb[1], fx$con, "rx"), join_side(t$y, cb[2], fx$con, "ry"),
                                   "id", sample_n = 50L, rule = rule)
        lab <- paste(kind, seed, rule$shape, rule$from, rule$inclusive, cb[1], "x", cb[2])
        expect_equal(rule_check_sorted(got), rule_check_sorted(want), tolerance = 1e-12, label = lab)
        n_checked <- n_checked + 1L
      }
    }
  }
  expect_equal(n_checked, 2L * 9L * (2L + 3L + 2L))
  # on plain tables the samples also come in the in-memory order (first row), cut at sample_n
  t <- rule_tables("Date", 1)
  x <- t$x[c("id", "xd", "xe")]
  for (rule in rule_cases()[c(1, 2, 3, 8)]) {
    want <- sv_join_diagnostics(x, t$y, "id", sample_n = 3L, rule = rule)
    for (cb in list(c("duckdb", "duckdb"), c("arrow", "arrow"))) {
      gc()
      got <- sv_join_diagnostics(join_side(x, cb[1], fx$con, "rx"), join_side(t$y, cb[2], fx$con, "ry"),
                                 "id", sample_n = 3L, rule = rule)
      expect_equal(got, want, tolerance = 1e-12, label = paste("ordered", rule$shape, cb[1], "x", cb[2]))
    }
  }
})

# A derived lazy table (a join) is numbered by ROW_NUMBER() OVER () in a different order in
# each query, so the check must never match row tags across two queries.
rule_derived <- function(con, df, name) {
  df$.j <- seq_len(nrow(df))
  DBI::dbWriteTable(con, paste0(name, "_a"), df, overwrite = TRUE)
  DBI::dbWriteTable(con, paste0(name, "_b"), data.frame(.j = df$.j, z = 1L), overwrite = TRUE)
  dplyr::select(dplyr::inner_join(dplyr::tbl(con, paste0(name, "_a")), dplyr::tbl(con, paste0(name, "_b")), by = ".j"),
                dplyr::all_of(setdiff(names(df), ".j")))
}

test_that("the lazy rule check of a derived (joined) table equals the in-memory one", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  fx <- lazy_fixture()
  for (kind in c("Date", "date-time")) {
    t <- rule_tables(kind, 1)
    x <- t$x[c("id", "xd", "xe")]
    xl <- rule_derived(fx$con, x, "dx")
    yl <- rule_derived(fx$con, t$y, "dy")
    rules <- if (kind == "Date") rule_cases() else rule_cases()[c(3, 6, 9)]
    for (rule in rules) {
      want <- sv_join_diagnostics(x, t$y, "id", sample_n = 50L, rule = rule)
      got <- sv_join_diagnostics(xl, yl, "id", sample_n = 50L, rule = rule)
      expect_equal(rule_check_sorted(got), rule_check_sorted(want), tolerance = 1e-12,
                   label = paste("derived", kind, rule$shape, rule$from, rule$inclusive))
    }
  }
})

test_that("a big derived table lists only unmatched keys, run in parallel (slow)", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  # 2M rows on 8 threads: enough for a join's row order to change between queries
  con <- DBI::dbConnect(duckdb::duckdb())
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  DBI::dbExecute(con, "SET threads = 8")
  n <- 2e6
  set.seed(1)
  d0 <- as.Date("2020-01-01")
  x <- data.frame(id = sprintf("p%07d", seq_len(n)), d = d0 + sample(0:2000, n, TRUE))
  y <- data.frame(id = x$id, e = x$d + sample(c(-30:30, 100, -100), n, TRUE))
  xl <- rule_derived(con, x, "bx")
  yl <- rule_derived(con, y, "by")
  gap <- as.numeric(y$e - x$d)
  # one row per id on each side, so a row is unmatched exactly when its own pair fails the rule
  cases <- list(
    list(rule = list(shape = "window", xCol = "d", yCol = "e", from = -38, to = 38), lone = abs(gap) > 38),
    list(rule = list(shape = "before", xCol = "d", yCol = "e"), lone = gap > 0)
  )
  for (cs in cases) {
    truth <- sort(x$id[cs$lone])
    got <- sv_join_diagnostics(xl, yl, "id", sample_n = length(truth) + 10L, rule = cs$rule)
    expect_equal(got$matched_x, n - length(truth))
    expect_identical(sort(got$unmatched_x), truth)
    expect_identical(sort(got$unmatched_y), truth)
  }
})

test_that("the lazy rule check keeps nearest-match ties, never matches NA and lists samples in order", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  fx <- lazy_fixture()
  d0 <- as.Date("2024-01-10")
  # visit "a " needs trimming; NA key and NA date never match; a and d each tie on their nearest lab
  visits <- data.frame(id = c("a", "a ", "b", NA, "c", "d", "e", "f", "g"),
                       visit_date = d0 + c(0, 1, 0, 0, NA, 5, 0, 0, 0), stringsAsFactors = FALSE)
  labs <- data.frame(id = c("a", "a", "a", "b", NA, "c", "d", "d", "h"),
                     lab_date = d0 + c(-3, -3, -9, NA, 0, 0, 5, 5, 0), stringsAsFactors = FALSE)
  before <- list(shape = "before", xCol = "visit_date", yCol = "lab_date")
  win <- list(shape = "window", xCol = "visit_date", yCol = "lab_date", from = -4, to = 0)
  as_time <- function(df, col) {
    df[[col]] <- as.POSIXct(as.character(df[[col]]), tz = "UTC") + 8 * 3600
    df
  }
  want <- sv_join_diagnostics(visits, labs, "id", rule = before)
  # the ties are kept: visit a gets both labs of day -3, visit d both of day 5
  expect_identical(want$relationship, "one-to-many")
  expect_equal(c(want$matched_x, want$matched_y, want$rows$inner_join), c(2, 4, 4))
  expect_identical(want$unmatched_x, c("a ", "b", "NA", "c", "e"))
  expect_identical(vapply(want$hints, `[[`, "", "fix"), "trim")
  for (rule in list(before, win)) for (tm in c(FALSE, TRUE)) {
    v <- if (tm) as_time(visits, "visit_date") else visits
    l <- if (tm) as_time(labs, "lab_date") else labs
    want <- sv_join_diagnostics(v, l, "id", rule = rule, x_name = "visits", y_name = "labs")
    for (cb in list(c("duckdb", "duckdb"), c("arrow", "arrow"), c("df", "duckdb"), c("arrow", "duckdb"))) {
      gc()
      got <- sv_join_diagnostics(join_side(v, cb[1], fx$con, "rv"), join_side(l, cb[2], fx$con, "rl"), "id",
                                 rule = rule, x_name = "visits", y_name = "labs")
      expect_equal(got, want, tolerance = 1e-12, label = paste(rule$shape, tm, cb[1], "x", cb[2]))
    }
  }
})

test_that("a lazy rule check refuses a bad rule and leaves the user's connection clean", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  fx <- lazy_fixture()
  d0 <- as.Date("2024-01-10")
  visits <- data.frame(id = 1:3, visit_date = d0)
  labs <- data.frame(id = c(1, 1, 2), lab_date = d0 + c(-2, 2, 40))
  DBI::dbWriteTable(fx$con, "visits", visits)
  tv <- dplyr::tbl(fx$con, "visits")
  win7 <- list(shape = "window", xCol = "visit_date", yCol = "lab_date", from = -7, to = 7)
  bad <- function(...) utils::modifyList(win7, list(...))
  for (r in list(bad(from = 7.5), bad(from = 9, to = 7), bad(yCol = "nope"), list(shape = "zig"))) {
    msg <- tryCatch(sv_join_diagnostics(visits, labs, "id", rule = r), error = conditionMessage)
    expect_error(sv_join_diagnostics(tv, labs, "id", rule = r), msg, fixed = TRUE)
    expect_error(sv_join_diagnostics(visits, arrow::arrow_table(labs), "id", rule = r), msg, fixed = TRUE)
  }
  before <- sort(DBI::dbListTables(fx$con))
  d1 <- sv_join_diagnostics(tv, labs, "id", rule = win7)
  d2 <- sv_join_diagnostics(tv, arrow::arrow_table(labs), "id", rule = win7)
  expect_identical(sort(DBI::dbListTables(fx$con)), before)
  want <- sv_join_diagnostics(visits, labs, "id", rule = win7)
  expect_equal(d1, want, tolerance = 1e-12)
  expect_equal(d2, want, tolerance = 1e-12)
  expect_identical(d1$rule_kind, "Date")
  expect_equal(c(d1$rule_dropped_x, d1$rule_dropped_y), c(1, 1))
})

test_that("lazy counts stay integer until they pass the integer range", {
  expect_identical(sv_lazy_count(5), 5L)
  expect_identical(sv_lazy_count(3e9), 3e9)
})

profile_columns <- function() {
  i <- seq_len(300)
  list(
    num_outliers = c(rep(10, 6), 11, 12, 12, 13, 14, 15, 15, 15, 500, NA, 1000, NA),
    num_special = c(1.5, 2.25, NaN, Inf, -Inf, NA, 0.1 + 0.2, 1 / 3, 7, 7, 7),
    num_wide = sin(i) * 10^((i %% 7) - 3),
    num_constant = rep(7, 5),
    num_one = 42,
    num_few = c(3, 3, 1, 2, 2, 2, NA, 5, 5, 4),
    int_key = 1:25,
    int_ties = c(1L, 2L, 2L, 3L, 3L, 3L, NA, 90000L),
    chr_messy = c(" x", "X", "x\t", "", NA, "x", "x", "Y", "y ", "y"),
    chr_numtext = c("1", "2.5", " 3", NA, "-4e2", ".5", "7."),
    chr_key = sprintf("P%03d", 1:30),
    chr_many = rep(letters, 1:26),
    chr_same = rep("a", 4),
    date = as.Date("2024-01-01") + c(0, 10, 20, 30, 30, NA, 365, 4000),
    datetime = as.POSIXct("2024-03-01 08:30:00", tz = "UTC") + c(0, 3600, 86400, NA, 90000, 5),
    datetime_sgt = as.POSIXct("2024-03-01 08:30:00", tz = "Asia/Singapore") + c(0, 3600, 86400, NA, 90000, 5),
    datetime_sgt_midnight = as.POSIXct("2024-03-01 00:00:00", tz = "Asia/Singapore") + c(0, 86400, NA),
    factor = factor(c("a", "b", NA, "a", "c", "a", "b b")),
    ordered = factor(c("lo", "hi", NA, "lo", "mid"), levels = c("lo", "mid", "hi"), ordered = TRUE),
    num_all_inf = c(Inf, -Inf, Inf, NA),
    num_sd_overflow = c(1e-300, 1e300, 5, 6, 7),
    lgl = c(TRUE, FALSE, TRUE, NA, TRUE),
    lgl_na = rep(NA, 4),
    num_na = rep(NA_real_, 3),
    chr_na = rep(NA_character_, 3),
    zero_num = numeric(0),
    zero_chr = character(0),
    zero_date = as.Date(character(0))
  )
}

profile_source <- function(x, how, con, name) {
  df <- data.frame(c = x, stringsAsFactors = FALSE)
  switch(how,
    duckdb = {
      DBI::dbWriteTable(con, name, df, overwrite = TRUE)
      dplyr::tbl(con, name)
    },
    arrow = arrow::arrow_table(df)
  )
}

test_that("lazy column profile equals in-memory", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  fx <- lazy_fixture()
  cols <- profile_columns()
  for (nm in names(cols)) {
    for (how in c("duckdb", "arrow")) {
      x <- cols[[nm]]
      want <- sv_column_profile(x)
      if (how == "duckdb") {
        # duckdb has no stored zone (a timestamp comes back as UTC instants) and no
        # ordered enum, so those columns are compared as duckdb gives them
        if (inherits(x, "POSIXct")) attr(x, "tzone") <- "UTC"
        want <- sv_column_profile(x)
        if (is.ordered(x)) want$class <- "factor"
      }
      src <- profile_source(cols[[nm]], how, fx$con, "pc")
      got <- sv_column_profile(src, column = "c")
      expect_equal(lazy_noname(got), want, tolerance = 1e-12, label = paste(nm, how))
    }
  }
})

test_that("lazy column profile keeps the factor class and the time zone of Arrow", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  cols <- profile_columns()
  prof <- function(x) sv_column_profile(arrow::arrow_table(data.frame(c = x)), column = "c")
  expect_identical(prof(cols$factor)$class, "factor")
  expect_identical(prof(cols$ordered)$class, "ordered")
  expect_identical(prof(cols$datetime_sgt)$stats$min, "2024-03-01 08:30:00")
  expect_identical(prof(cols$datetime_sgt_midnight)$stats$min, "2024-03-01")
  # a dataset and a query on it read the same schema
  ds <- arrow::InMemoryDataset$create(data.frame(c = cols$ordered, k = 1))
  expect_identical(sv_column_profile(ds, column = "c")$class, "ordered")
  expect_identical(sv_column_profile(dplyr::filter(ds, k == 1), column = "c")$class, "ordered")
})

test_that("lazy standard deviation does not fail where R overflows", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  fx <- lazy_fixture()
  x <- c(1e-300, 1e300, 5, 6, 7)
  expect_identical(sv_column_profile(x)$stats$sd, Inf)
  for (how in c("duckdb", "arrow")) {
    got <- sv_column_profile(profile_source(x, how, fx$con, "pc"), column = "c")
    expect_identical(got$stats$sd, Inf)
  }
  # large but not overflowing: the scaled fallback agrees with R
  y <- c(-3e153, 4e153, 1e153, 0)
  fx2 <- profile_source(y, "duckdb", fx$con, "pc")
  fin <- dplyr::rename(fx2, .sv_v = c)
  expect_equal(sv_lazy_sd_scaled(fin, min(y), max(y)), stats::sd(y), tolerance = 1e-12)
})

test_that("lazy column profile follows top_n and bins", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  fx <- lazy_fixture()
  cols <- profile_columns()
  for (nm in c("num_wide", "num_few", "chr_many", "chr_messy", "date")) {
    for (how in c("duckdb", "arrow")) {
      src <- profile_source(cols[[nm]], how, fx$con, "pc")
      for (top_n in c(2L, 5L)) {
        for (bins in c(4L, 33L)) {
          expect_equal(
            lazy_noname(sv_column_profile(src, top_n = top_n, bins = bins, column = "c")),
            sv_column_profile(cols[[nm]], top_n = top_n, bins = bins),
            tolerance = 1e-12, label = paste(nm, how, top_n, bins)
          )
        }
      }
    }
  }
})

test_that("lazy column profile picks a column of a wider table", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  fx <- lazy_fixture()
  tb <- dplyr::tbl(fx$con, "v")
  expect_equal(lazy_noname(sv_column_profile(tb, column = "grp")), sv_column_profile(fx$df$grp))
  expect_equal(lazy_noname(sv_column_profile(arrow::arrow_table(fx$df), column = "id")),
               sv_column_profile(fx$df$id))
  expect_error(sv_column_profile(tb, column = "nope"), "Not in")
  # a profile run on a shared connection leaves it empty
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  p <- sv_lazy_column_profile(arrow::arrow_table(fx$df), "grp", con_env = e)
  expect_equal(lazy_noname(p), sv_column_profile(fx$df$grp))
  expect_length(DBI::dbListTables(e$con), 0L)
})

test_that("lazy codebook equals in-memory", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  fx <- lazy_fixture()
  lazy <- sv_codebook(v = dplyr::tbl(fx$con, "v"), a = arrow::arrow_table(fx$df))
  expect_equal(lazy, sv_codebook(v = fx$df, a = fx$df), tolerance = 1e-12)
  expect_identical(lazy$rows_profiled, lazy$n)
  # one lazy table is one table, not a list of tables
  one <- sv_codebook(dplyr::tbl(fx$con, "v"))
  expect_identical(one$column, c("id", "grp"))
  expect_equal(one, sv_codebook(fx$df)[, names(one)], tolerance = 1e-12, ignore_attr = TRUE)
  # the user's connection is left as it was
  expect_identical(DBI::dbListTables(fx$con), "v")
  # progress, one call per column, across lazy tables
  seen <- character(0)
  sv_codebook(v = dplyr::tbl(fx$con, "v"), a = arrow::arrow_table(fx$df),
              progress = function(table, j, n_cols) seen <<- c(seen, sprintf("%s %d/%d", table, j, n_cols)))
  expect_identical(seen, c("v 1/2", "v 2/2", "a 1/2", "a 2/2"))
  # a lazy table in the list form, next to a data frame
  mixed <- sv_codebook(list(v = dplyr::tbl(fx$con, "v"), d = fx$df))
  expect_identical(mixed$table, c("v", "v", "d", "d"))
  expect_error(sv_codebook(1:3), "not a data frame or lazy table")
})

test_that("lazy input needs column", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  fx <- lazy_fixture()
  expect_error(sv_column_profile(dplyr::tbl(fx$con, "v")), "Give `column`")
  expect_error(sv_column_profile(arrow::arrow_table(fx$df)), "Give `column`")
})

test_that("lazy issue texts count tabs and newlines as whitespace", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  fx <- lazy_fixture()
  x <- c("a\t", "b", "c\n", " d", "e\r", "F", "f\t")
  for (how in c("duckdb", "arrow")) {
    got <- sv_column_profile(profile_source(x, how, fx$con, "pc"), column = "c")
    expect_identical(got$issues, sv_column_profile(x)$issues)
    expect_match(got$issues[1], "^5 values have leading or trailing spaces")
  }
})

# ---------------------------------------------------------------------------
# Time zones: duckdb keeps the instant, not the zone
# ---------------------------------------------------------------------------

tz_rows_df <- function(tz) {
  utc <- as.POSIXct(c(
    "2024-03-01 00:30:00",   # 08:30 in Singapore
    "2024-03-01 16:00:00",   # local midnight in Singapore
    "2024-03-01 23:59:59",
    NA,
    "2024-11-03 05:30:00",   # 01:30 EDT, the first of two 01:30 in New York
    "2024-11-03 06:30:00",   # 01:30 EST, the second
    "2024-11-03 06:00:00",   # 01:00 EST: earlier on the clock, later in time
    "2024-03-10 07:30:00",   # 03:30 EDT, after the spring-forward gap
    "2024-07-04 12:00:00.5"
  ), tz = "UTC")
  attr(utc, "tzone") <- tz
  data.frame(id = seq_along(utc), t = utc)
}

tz_row_requests <- function() {
  ops <- c("equals", "not_equals", "gt", "gte", "lt", "lte")
  vals <- c("2024-03-01 08:30:00", "2024-03-01", "2024-11-03 01:30:00", "garbage", "")
  reqs <- list()
  for (v in c("08:30", "01:30", "2024-11-03", ".5", "00:00", "03:30:00", "2024", "T", "")) {
    reqs[[length(reqs) + 1L]] <- list(filter = list(col = "t", op = "contains", val = v))
  }
  for (op in ops) for (v in vals) {
    reqs[[length(reqs) + 1L]] <- list(filter = list(col = "t", op = op, val = v))
  }
  for (dir in c("asc", "desc")) {
    reqs[[length(reqs) + 1L]] <- list(sort = list(col = "t", dir = dir))
    reqs[[length(reqs) + 1L]] <- list(sort = list(col = "t", dir = dir),
                                      filter = list(col = "t", op = "contains", val = "01:"))
  }
  lapply(reqs, function(r) c(r, list(offset = 0L, limit = 50L)))
}

test_that("Arrow time zones survive the row window: display, filters and sort", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  for (tz in c("Asia/Singapore", "America/New_York")) {
    df <- tz_rows_df(tz)
    tbl <- sv_lazy_tbl(arrow::arrow_table(df), e)
    expect_identical(attr(tbl, "sv_tz"), c(t = tz))
    for (req in tz_row_requests()) {
      expect_equal(sv_lazy_rows_window(tbl, req), sv_rows_window(df, req), tolerance = 1e-12,
                   label = paste(tz, jsonlite::toJSON(req, auto_unbox = TRUE, null = "null")))
    }
  }

  sgt <- tz_rows_df("Asia/Singapore")
  w <- sv_lazy_rows_window(sv_lazy_tbl(arrow::arrow_table(sgt), e), list(offset = 0L, limit = 3L))
  # local midnight shows as the date alone, as.character() does
  expect_identical(w$columns$t, c("2024-03-01 08:30:00", "2024-03-02", "2024-03-02 07:59:59"))
  hit <- sv_lazy_rows_window(
    sv_lazy_tbl(arrow::arrow_table(sgt), e),
    list(filter = list(col = "t", op = "contains", val = "08:30"), offset = 0L, limit = 10L)
  )
  expect_identical(hit$row_ids, 0L)

  # a sort is by instant, not by the clock text: 01:00 EST comes between the two 01:30
  ny <- tz_rows_df("America/New_York")
  s <- sv_lazy_rows_window(sv_lazy_tbl(arrow::arrow_table(ny), e),
                           list(sort = list(col = "t", dir = "asc"), filter = list(col = "t", op = "contains", val = "01:"),
                                offset = 0L, limit = 10L))
  expect_identical(s$row_ids, c(4L, 6L, 5L))
  expect_identical(s$columns$t, c("2024-11-03 01:30:00", "2024-11-03 01:00:00", "2024-11-03 01:30:00"))
})

test_that("a duckdb timestamp has no stored zone and is shown as UTC", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("stringr")
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  con <- sv_lazy_con(e)
  df <- tz_rows_df("America/New_York")
  DBI::dbWriteTable(con, "tzd", df)
  tbl <- sv_lazy_tbl(dplyr::tbl(con, "tzd"), e)
  expect_null(attr(tbl, "sv_tz"))
  utc <- df
  attr(utc$t, "tzone") <- "UTC"
  for (req in tz_row_requests()) {
    expect_equal(sv_lazy_rows_window(tbl, req), sv_rows_window(utc, req), tolerance = 1e-12,
                 label = jsonlite::toJSON(req, auto_unbox = TRUE, null = "null"))
  }
})

test_that("the SQL text of a timestamp equals as.character() of the POSIXct", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  set.seed(7)
  for (tz in c("Asia/Singapore", "America/New_York", "Europe/London", "UTC")) {
    t <- c(as.numeric(as.POSIXct("1950-01-01", tz = "UTC")) + round(runif(150, 0, 2.2e9)),
           as.numeric(as.POSIXct("2024-11-03 04:30:00", tz = "UTC")) + seq(0, 14400, by = 900),
           as.numeric(as.POSIXct("2024-03-01", tz = tz)) + c(0, 86400, 0.5, 0.123456), -1e9 + 0.5, NA)
    x <- as.POSIXct(t, origin = "1970-01-01", tz = tz)
    tb <- sv_lazy_tbl(arrow::arrow_table(data.frame(c = x)), e)
    got <- dplyr::collect(dplyr::mutate(tb, .t = !!sv_lazy_tz_text_expr(rlang::sym("c"), tz)))$.t
    want <- as.character(x)
    want[is.na(x)] <- NA_character_
    expect_identical(got, want, label = tz)
    # an expression narrowed to the data's own range gives the same text
    narrow <- dplyr::collect(dplyr::mutate(
      tb, .t = !!sv_lazy_tz_text_expr(rlang::sym("c"), tz, sv_lazy_us_range(tb, "c"))
    ))$.t
    expect_identical(narrow, want, label = paste(tz, "narrow"))
  }
  # one segment, and a range that straddles a single transition
  ny <- as.POSIXct(c("2024-01-10 12:00:00", "2024-01-11 01:30:00"), tz = "America/New_York")
  edge <- list(ny, as.POSIXct(c("2024-03-10 06:59:59", "2024-03-10 07:00:00"), tz = "UTC") |>
                 (\(v) { attr(v, "tzone") <- "America/New_York"; v })())
  for (x in edge) {
    tb <- sv_lazy_tbl(arrow::arrow_table(data.frame(c = x)), e)
    r <- sv_lazy_us_range(tb, "c")
    got <- dplyr::collect(dplyr::mutate(tb, .t = !!sv_lazy_tz_text_expr(rlang::sym("c"), "America/New_York", r)))$.t
    expect_identical(got, as.character(x))
  }
})

test_that("the lazy join check shows and compares Arrow time zones as R does", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  fx <- lazy_fixture()
  tz <- "Asia/Singapore"
  k <- as.POSIXct(c("2024-03-01 08:30:00", "2024-03-01 09:30:00", "2024-03-02 00:00:00", "2024-03-03 10:00:00"), tz = tz)
  x <- data.frame(k = k, v = 1:4)
  # the same instants in the same zone, one missing: both sides keep the zone
  y <- data.frame(k = k[c(1, 2)], w = 1:2)
  want <- sv_join_diagnostics(x, y, "k", sample_n = 5L)
  expect_identical(want$unmatched_x, c("2024-03-02", "2024-03-03 10:00:00"))
  for (how in c("df", "arrow")) {
    got <- sv_join_diagnostics(join_side(x, "arrow", fx$con, "jx"), join_side(y, how, fx$con, "jy"),
                               "k", sample_n = 5L)
    expect_equal(got, want, tolerance = 1e-12, label = how)
  }
  # keys of different types are compared as the text R gives for the time
  ychr <- data.frame(k = c("2024-03-01 08:30:00", "2024-03-02", "zzz"), w = 1:3)
  want_chr <- sv_join_diagnostics(x, ychr, "k")
  expect_equal(want_chr$matched_x, 2L)
  for (how in c("df", "duckdb", "arrow")) {
    got <- sv_join_diagnostics(join_side(x, "arrow", fx$con, "jx"), join_side(ychr, how, fx$con, "jy"), "k")
    expect_equal(got, want_chr, tolerance = 1e-12, label = how)
  }
  got <- sv_join_diagnostics(join_side(ychr, "duckdb", fx$con, "jc"), join_side(x, "arrow", fx$con, "jx"), "k")
  expect_equal(got, sv_join_diagnostics(ychr, x, "k"), tolerance = 1e-12)
})

test_that("a direct lazy codebook row closes the connection it opened", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  fx <- lazy_fixture()
  orig <- sv_lazy_close
  closed <- list()
  testthat::local_mocked_bindings(sv_lazy_close = function(con_env) {
    closed[[length(closed) + 1L]] <<- !is.null(con_env$con)
    orig(con_env)
  })
  row <- sv_codebook_row("a", "grp", 2, list(tbl = arrow::arrow_table(fx$df), column = "grp"), 5)
  expect_equal(row$n, 120)
  # one close, and it found an open connection (the arrow table needed one)
  expect_identical(closed, list(TRUE))
})

test_that("sv_codebook shares one private connection and always closes it", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  fx <- lazy_fixture()
  orig_close <- sv_lazy_close
  orig_con <- sv_lazy_con
  orig_env <- sv_lazy_env
  envs <- list()
  cons <- list()
  closes <- 0L
  testthat::local_mocked_bindings(
    sv_lazy_env = function() {
      e <- orig_env()
      envs[[length(envs) + 1L]] <<- e
      e
    },
    sv_lazy_con = function(con_env) {
      con <- orig_con(con_env)
      cons[[length(cons) + 1L]] <<- con
      con
    },
    sv_lazy_close = function(con_env) {
      closes <<- closes + 1L
      orig_close(con_env)
    }
  )
  a <- arrow::arrow_table(fx$df)
  b <- arrow::arrow_table(fx$df)
  sv_codebook(a = a, b = b)
  # one env for the whole call, one connection reused for every column of both tables
  expect_length(envs, 1L)
  expect_gt(length(cons), 1L)
  expect_true(all(vapply(cons, identical, logical(1), cons[[1]])))
  expect_identical(closes, 1L)
  expect_null(envs[[1]]$con)

  # and on an error halfway through
  envs <- list(); cons <- list(); closes <- 0L
  expect_error(
    sv_codebook(a = a, b = b, progress = function(table, j, n_cols) if (table == "b") stop("boom")),
    "boom")
  expect_length(envs, 1L)
  expect_gt(length(cons), 0L)
  expect_identical(closes, 1L)
  expect_null(envs[[1]]$con)
})

test_that("join check on 1M-row duckdb tables stays interactive (under 15 s)", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  # synthetic keys: ids overlap by 80%, with repeats, a text key and a few NAs
  DBI::dbExecute(con, "CREATE TABLE big_x AS SELECT CAST(range AS BIGINT) AS id,
    'k' || CAST(range % 250000 AS VARCHAR) AS code,
    CASE WHEN range % 1000 = 0 THEN NULL ELSE range % 97 END AS v
    FROM range(1000000)")
  DBI::dbExecute(con, "CREATE TABLE big_y AS SELECT CAST(range + 200000 AS BIGINT) AS id,
    'k' || CAST(range % 300000 AS VARCHAR) AS code,
    range % 13 AS w
    FROM range(1000000)")
  x <- dplyr::tbl(con, "big_x")
  y <- dplyr::tbl(con, "big_y")
  elapsed <- system.time(
    res_id <- sv_join_diagnostics(x, y, by = "id", x_name = "big_x", y_name = "big_y")
  )[["elapsed"]]
  elapsed_code <- system.time(
    res_code <- sv_join_diagnostics(x, y, by = "code", x_name = "big_x", y_name = "big_y")
  )[["elapsed"]]
  expect_identical(res_id$n_x, 1000000L)
  expect_identical(res_id$n_y, 1000000L)
  expect_identical(res_id$matched_x, 800000L)
  # The bound guards against a collect-to-R or quadratic regression, which takes minutes
  # on 1M rows. It was 5 s, but this machine measures 7 s for the text key and the
  # number moves with load and CPU, so it carries a margin of about 2x over that.
  expect_lt(elapsed, 15)
  expect_lt(elapsed_code, 15)
})

test_that("BIGINT, HUGEINT and DECIMAL columns work in the join check, profile and row window", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  # duckdb hands a BIGINT to R as a double, but dbplyr's is.nan() would PRINTF it
  DBI::dbExecute(con, "CREATE TABLE ints AS SELECT CAST(range AS BIGINT) AS a,
    CAST(range AS HUGEINT) AS b, CAST(range AS DECIMAL(10,2)) AS d FROM range(25)")
  tb <- dplyr::tbl(con, "ints")
  df <- dplyr::collect(tb)
  for (cn in c("a", "b", "d")) {
    expect_equal(sv_join_diagnostics(tb, tb, by = cn)[c("n_x", "matched_x", "distinct_x")],
                 sv_join_diagnostics(df, df, by = cn)[c("n_x", "matched_x", "distinct_x")], tolerance = 1e-12)
    expect_equal(lazy_noname(sv_column_profile(tb, column = cn)), sv_column_profile(df[[cn]]), tolerance = 1e-12)
    for (op in c("contains", "gt", "equals")) {
      req <- list(offset = 0L, limit = 30L, sort = list(col = cn, dir = "desc"),
                  filter = list(col = cn, op = op, value = "2"), version = 1L)
      expect_equal(sv_lazy_rows_window(tb, req, new.env())$total, sv_rows_window(df, req, new.env())$total)
    }
  }
})

cdisc_lazy_skip <- function() {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
}

test_that("lazy CDISC tables get the in-memory tag", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  cdisc_lazy_skip()
  f <- sv_cdisc_fixtures()
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  for (nm in c("ae", "labs", "ts", "adsl", "adlb", "bw")) {
    DBI::dbWriteTable(con, nm, f[[nm]])
    expect_equal(sv_cdisc_detect(dplyr::tbl(con, nm), nm), sv_cdisc_detect(f[[nm]], nm), info = nm)
    expect_equal(sv_cdisc_detect(arrow::arrow_table(f[[nm]]), nm), sv_cdisc_detect(f[[nm]], nm),
                 info = paste("arrow", nm))
  }
  expect_false(is.null(sv_cdisc_detect(dplyr::tbl(con, "ae"), "ae")))
  # ADaM tables that keep SDTM-prefixed columns: the lazy twin agrees (ADaM wins)
  for (case in list(c("adlb", "adlb_pfx"), c("adae", "adae_pfx"), c("advs", "advs_pfx"))) {
    DBI::dbWriteTable(con, paste0(case[1], "_p"), f[[case[2]]])
    lazy <- sv_cdisc_detect(dplyr::tbl(con, paste0(case[1], "_p")), case[1])
    expect_equal(lazy, sv_cdisc_detect(f[[case[2]]], case[1]), info = case[1])
    expect_identical(lazy$standard, "ADaM", info = case[1])
    expect_equal(sv_cdisc_detect(arrow::arrow_table(f[[case[2]]]), case[1]), lazy, info = case[1])
  }
  # duplicated USUBJID, and a NA, give the in-memory answer
  d <- f$adsl; d$USUBJID[2] <- d$USUBJID[1]
  DBI::dbWriteTable(con, "adsl_dup", d)
  expect_equal(sv_cdisc_detect(dplyr::tbl(con, "adsl_dup"), "adsl"), sv_cdisc_detect(d, "adsl"))
})

test_that("lazy detection runs at most two small queries", {
  cdisc_lazy_skip()
  f <- sv_cdisc_fixtures()
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  for (nm in c("ae", "adsl")) DBI::dbWriteTable(con, nm, f[[nm]])
  DBI::dbWriteTable(con, "mtcars", mtcars)
  calls <- character()
  real <- sv_cdisc_lazy_query
  local_mocked_bindings(sv_cdisc_lazy_query = function(tbl, kind, ...) {
    calls <<- c(calls, kind)
    real(tbl, kind, ...)
  })
  sv_cdisc_detect(dplyr::tbl(con, "adsl"), "adsl")
  expect_equal(sum(calls == "domain"), 0); expect_equal(sum(calls == "adsl"), 1)
  calls <- character()
  sv_cdisc_detect(dplyr::tbl(con, "ae"), "ae")
  expect_equal(sum(calls == "domain"), 1); expect_equal(sum(calls == "adsl"), 0)
  calls <- character()
  sv_cdisc_detect(dplyr::tbl(con, "mtcars"), "mtcars")
  expect_length(calls, 0)
})

test_that("a zero-row lazy table is tagged", {
  cdisc_lazy_skip()
  f <- sv_cdisc_fixtures()
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "ae", f$ae[0, ])
  tag <- sv_cdisc_detect(dplyr::tbl(con, "ae"), "ae")
  expect_equal(tag$domain, "AE")
})

test_that("lazy CDISC detection matches in-memory on messy DOMAIN, RDOMAIN, factors and empty tables", {
  skip_on_cran()
  cdisc_lazy_skip()
  f <- sv_cdisc_fixtures()
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  as_lazy <- function(d, nm) list(duckdb = {DBI::dbWriteTable(con, nm, d); dplyr::tbl(con, nm)},
                                  arrow = arrow::arrow_table(d))
  check <- function(d, nm, label) {
    lz <- as_lazy(d, paste0("t_", label))
    mem <- sv_cdisc_detect(d, nm)
    for (k in names(lz)) expect_equal(sv_cdisc_detect(lz[[k]], nm), mem, info = paste(k, label))
    mem
  }
  # the normalised value set itself, after clean(), equals the in-memory one
  vals <- function(x) { x <- toupper(trimws(as.character(x))); sort(unique(x[!is.na(x) & nzchar(x)])) }
  for (v in list(c("AE", "ae", "LB", "AE"), c("	AE", "AE", "ae
", "LB", "
LB"), c("AE", " ae ", "	")))  {
    dd <- data.frame(DOMAIN = v, RDOMAIN = rev(v), stringsAsFactors = FALSE)
    lz <- as_lazy(dd, paste0("vals_", sample.int(1e9, 1)))
    for (k in names(lz)) for (kind in c("domain", "rdomain")) {
      got <- vals(sv_cdisc_lazy_query(lz[[k]], kind))
      want <- vals(dd[[if (kind == "domain") "DOMAIN" else "RDOMAIN"]])
      if (length(want) > 2) want <- want[1:2]
      if (length(unique(want)) <= 2) expect_equal(got, want, info = paste(k, kind, paste(v, collapse = "|")))
    }
  }
  d <- f$ae[1:5, ]; d$DOMAIN <- c("	AE", "AE", "ae
", "AE", "
AE")
  expect_equal(check(d, "x", "ws")$domain, "AE")
  # case/whitespace variants must not use up the two slots
  d <- f$ae[1:4, ]; d$DOMAIN <- c("AE", "ae", " Ae ", "AE")
  expect_equal(check(d, "x", "case")$domain, "AE")
  d$DOMAIN <- c("AE", "ae", "LB", "AE")
  check(d, "x", "twodomains")
  d$DOMAIN <- c("AE", NA, "", " ")
  check(d, "x", "withna")
  d$DOMAIN <- factor(c("AE", "ae", NA, "AE"))
  check(d, "x", "factor")
  # RDOMAIN parity
  s <- f$suppae; s <- s[rep(1:nrow(s), length.out = 4), ]
  s$RDOMAIN <- c("AE", "ae", " AE", NA)
  check(s, "x", "rdomain")
  s$RDOMAIN <- c("AE", "ae", "LB", "AE")
  check(s, "x", "rdomain2")
  s$RDOMAIN <- factor(c("AE", "ae", NA, "AE"))
  check(s, "x", "rdomain_factor")
  # zero-row ADSL
  expect_equal(check(f$adsl[0, ], "adsl", "adsl0")$domain, "ADSL")
})

# ---- sv_lazy_supp_check: the lazy twin of sv_supp_check ----------------------

supp_lazy_cases <- function() {
  f <- sv_cdisc_fixtures()
  dbl <- f$ae
  dbl$AESEQ <- as.numeric(dbl$AESEQ)
  nop <- f$ae
  nop$USUBJID <- NULL
  na_ae <- f$ae
  na_ae$USUBJID[2] <- NA
  na_s <- f$suppae
  na_s$USUBJID[2] <- NA
  na_s$IDVARVAL[3] <- NA
  na_grp <- f$ae_grp
  na_grp$AEGRPID[1] <- NA
  na_grp_s <- f$suppae_grp
  na_grp_s$IDVARVAL[1] <- "NA"
  odd <- c("1e3", "0x10", "Inf", "", " 1 ", "+.5", "1.", "NaN", "1e", "1,5")
  odd_s <- f$suppae[rep(1, length(odd)), ]
  odd_s$IDVARVAL <- odd
  odd_s$QNAM <- paste0("Q", seq_along(odd))
  odd_p <- f$ae
  odd_p$AESEQ <- c(1, 16, 1000, 0.5)
  p_plan <- sv_supp_check(f$ae, f$suppae2)$plan
  p_plan$qnams <- p_plan$qnams[-1]
  # 1e999 overflows to Inf, "Inf" / "NaN" are not decimals: all bad, never orphans
  nonfin <- c("1e999", "-1e999", "1E400", "Inf", "-Inf", "NaN", "NA", "2")
  nonfin_s <- f$suppae[rep(1, length(nonfin)), ]
  nonfin_s$IDVARVAL <- nonfin
  nonfin_s$QNAM <- paste0("Q", seq_along(nonfin))
  nonfin_p <- f$ae
  nonfin_p$AESEQ <- c(1, 2, 3, 4)
  # an NA QNAM counts as the text "NA"
  na_q <- f$suppae2
  na_q$QNAM[2] <- NA
  # NA in numeric / character parent keys and in the SUPP values (duckdb NULL vs R NA)
  na_num <- f$ae
  na_num$AESEQ[2] <- NA
  na_dbl <- na_num
  na_dbl$AESEQ <- as.numeric(na_dbl$AESEQ)
  na_dbl$AESEQ[3] <- NaN
  na_num_s <- f$suppae
  na_num_s <- na_num_s[rep(seq_len(nrow(na_num_s)), length.out = 4), ]
  na_num_s$IDVARVAL <- c("1", "NA", NA, "2")
  na_num_s$QNAM <- paste0("Q", 1:4)
  na_study <- f$ae
  na_study$STUDYID[1] <- NA
  na_study_s <- f$suppae
  na_study_s$STUDYID[1] <- NA
  na_chr_s <- f$suppae_grp
  na_chr_s$IDVARVAL[2] <- NA
  list(
    ok = list(f$ae, f$suppae),
    two_levels = list(f$ae, f$suppae2),
    character_key = list(f$ae_grp, f$suppae_grp),
    repeat_after_conversion = list(f$ae, f$supp_repeat),
    orphans = list(f$ae, f$supp_orphan),
    clash = list(f$ae, f$supp_clash),
    two_level = list(f$ae, f$supp_two_level),
    bad_integer = list(f$ae, f$supp_bad),
    bad_double = list(dbl, f$supp_bad),
    odd_double = list(odd_p, odd_s),
    missing_qnam = list(f$ae, f$supp_noqnam),
    missing_parent_col = list(f$ae, f$suppae_grp),
    missing_parent_usubjid = list(nop, f$suppae),
    no_studyid_supp = list(f$ae, f$suppae_nostudy),
    no_studyid_parent = list(f$ae_nostudy, f$suppae),
    na_idvar = list(f$ae, f$supp_na_idvar),
    na_keys = list(na_ae, na_s),
    nonfinite_double = list(nonfin_p, nonfin_s),
    nonfinite_integer = list(f$ae, nonfin_s),
    na_qnam = list(f$ae, na_q),
    na_numeric_key_int = list(na_num, na_num_s),
    na_numeric_key_dbl = list(na_dbl, na_num_s),
    na_studyid = list(na_study, na_study_s),
    na_idvarval_character = list(f$ae_grp, na_chr_s),
    na_character_key = list(na_grp, na_grp_s),
    mixed_rdomain_warns = list(f$ae, rbind(f$suppae, f$suppbw), "suppae"),
    suppqual = list(f$ae, f$suppqual, "suppqual", "AE"),
    suppqual_no_rows = list(f$ae, f$suppqual, "suppqual", "LB"),
    suppbw_other_parent = list(f$bw, rbind(f$suppqual, f$suppbw), "suppqual", "BW"),
    no_rdomain_col = list(f$ae, f$suppae[, setdiff(names(f$suppae), "RDOMAIN")]),
    no_qlabel = list(f$ae, f$suppae[, setdiff(names(f$suppae), "QLABEL")]),
    unsupported_type = list(transform(f$ae, AESTDTC = as.Date(AESTDTC)),
                            data.frame(STUDYID = "SV-001", RDOMAIN = "AE", USUBJID = "SV-001-001",
                                       IDVAR = "AESTDTC", IDVARVAL = "2024-01-02", QNAM = "X",
                                       QLABEL = "x", QVAL = "Y", stringsAsFactors = FALSE)),
    drift = list(f$ae, f$suppae2, "suppae", NULL, p_plan)
  )
}

test_that("lazy supp check equals in-memory", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  fx <- lazy_fixture()
  cases <- supp_lazy_cases()
  # parent as arrow, parent as duckdb, lazy SUPP with a plain parent, both lazy
  combos <- list(c("arrow", "df"), c("duckdb", "df"), c("df", "arrow"), c("df", "duckdb"),
                 c("arrow", "arrow"), c("duckdb", "duckdb"), c("arrow", "duckdb"),
                 c("duckdb", "arrow"))
  for (nm in names(cases)) {
    a <- cases[[nm]]
    sn <- if (length(a) > 2) a[[3]] else "suppae"
    rd <- if (length(a) > 3) a[[4]] else NULL
    pl <- if (length(a) > 4) a[[5]] else NULL
    want <- sv_supp_check(a[[1]], a[[2]], parent_name = "ae", supp_name = sn, rdomain = rd, plan = pl)
    want <- supp_prep_only(want)
    for (cb in combos) {
      got <- sv_lazy_supp_check(join_side(a[[1]], cb[1], fx$con, "sp"),
                                join_side(a[[2]], cb[2], fx$con, "ss"),
                                parent_name = "ae", supp_name = sn,
                                rdomain = if (is.null(rd)) sub("^SUPP", "", toupper(sn)) else rd,
                                plan = pl)
      expect_equal(supp_prep_only(got), want, tolerance = 1e-12, label = paste(nm, cb[1], "x", cb[2]))
    }
  }
})

test_that("lazy supp check says combine_supp() needs data frames, and flags prep as memory does", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  fx <- lazy_fixture()
  f <- sv_cdisc_fixtures()
  kind_name <- c(duckdb = "a duckdb table", arrow = "an Arrow table")
  combos <- list(c("arrow", "df"), c("duckdb", "df"), c("df", "arrow"), c("df", "duckdb"),
                 c("arrow", "arrow"), c("duckdb", "duckdb"))
  for (nm in c("cs_ok", "cs_na_idvar", "cs_suppqual", "cs_clash", "cs_two_level")) {
    a <- f[[nm]]
    want <- sv_supp_check(a[[1]], a[[2]], parent_name = "ae", supp_name = "suppae", rdomain = "AE")
    for (cb in combos) {
      got <- sv_lazy_supp_check(join_side(a[[1]], cb[1], fx$con, "sp"), join_side(a[[2]], cb[2], fx$con, "ss"),
                                parent_name = "ae", supp_name = "suppae", rdomain = "AE")
      lab <- paste(nm, cb[1], "x", cb[2])
      expect_equal(got$combine_supp$prep, want$combine_supp$prep, tolerance = 1e-12, label = lab)
      expect_false(got$combine_supp$ok, label = lab)
      if (identical(got$status, "error")) {
        # rule 1 comes before rule 2
        expect_identical(got$combine_supp$reason, want$combine_supp$reason, label = lab)
        expect_match(got$combine_supp$reason, "^The merge stops: ", label = lab)
      } else {
        # the table named is the parent if it is lazy, else the SUPP card
        tbl <- if (cb[1] != "df") c("ae", cb[1]) else c("suppae", cb[2])
        expect_identical(got$combine_supp$reason,
                         paste0("combine_supp() needs data frames: ", tbl[1], " is ", kind_name[[tbl[2]]]),
                         label = lab)
      }
    }
  }
  # the flags are what the fixtures say, so the comparison above is not vacuous
  mem_prep <- function(nm, sn = "suppae") {
    sv_supp_check(f[[nm]][[1]], f[[nm]][[2]], "ae", sn, rdomain = "AE")$combine_supp$prep
  }
  expect_true(mem_prep("cs_ok")$idvar_na)    # the subject-level row has IDVAR ""
  expect_false(mem_prep("cs_int")$idvar_na)
  expect_false(mem_prep("cs_ok")$rdomain)
  expect_true(sv_supp_check(f$cs_suppqual[[1]], f$cs_suppqual[[2]], "ae", "suppqual", rdomain = "AE")$combine_supp$prep$rdomain)
  got <- sv_lazy_supp_check(join_side(f$cs_suppqual[[1]], "duckdb", fx$con, "sp"),
                            join_side(f$cs_suppqual[[2]], "duckdb", fx$con, "ss"),
                            parent_name = "ae", supp_name = "suppqual", rdomain = "AE")
  expect_true(got$combine_supp$prep$rdomain)
  expect_false(got$combine_supp$prep$idvar_na)
  # a check that cannot run has no combine_supp, as in memory
  err <- sv_lazy_supp_check(join_side(f$ae, "duckdb", fx$con, "sp"),
                            join_side(f$supp_noqnam, "duckdb", fx$con, "ss"),
                            parent_name = "ae", supp_name = "suppae", rdomain = "AE")
  expect_null(err$combine_supp)
})

test_that("lazy supp check: a factor QNAM or a parent IDVARVAL keeps the data-frame reason, prep as memory", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  fx <- lazy_fixture()
  f <- sv_cdisc_fixtures()
  p <- f$cs_ok[[1]]
  s <- f$cs_ok[[2]]
  p_idv <- p
  p_idv$IDVARVAL <- rep_len(c("a", "b", "c"), nrow(p_idv))
  cases <- list(
    factor_qnam = list(p, transform(s, QNAM = factor(QNAM)),
                       "suppae QNAM is a factor, so combine_supp() would label the wrong columns"),
    factor_qlabel = list(p, transform(s, QLABEL = factor(QLABEL)),
                         "suppae QLABEL is a factor, so combine_supp() would set factor labels"),
    parent_idvarval = list(p_idv, s, "ae has an IDVARVAL column, which combine_supp() would drop"))
  kind_name <- c(duckdb = "a duckdb table", arrow = "an Arrow table")
  combos <- list(c("arrow", "df"), c("duckdb", "df"), c("df", "arrow"), c("df", "duckdb"),
                 c("arrow", "arrow"), c("duckdb", "duckdb"))
  for (nm in names(cases)) {
    a <- cases[[nm]]
    want <- sv_supp_check(a[[1]], a[[2]], parent_name = "ae", supp_name = "suppae", rdomain = "AE")
    # in memory the new rule says no
    expect_false(want$combine_supp$ok, label = nm)
    expect_identical(want$combine_supp$reason, a[[3]], label = nm)
    for (cb in combos) {
      got <- sv_lazy_supp_check(join_side(a[[1]], cb[1], fx$con, "sp"), join_side(a[[2]], cb[2], fx$con, "ss"),
                                parent_name = "ae", supp_name = "suppae", rdomain = "AE")
      lab <- paste(nm, cb[1], "x", cb[2])
      expect_equal(supp_prep_only(got), supp_prep_only(want), tolerance = 1e-12, label = lab)
      # lazy data never reaches the rule: rule 2 decides first
      expect_false(got$combine_supp$ok, label = lab)
      tbl <- if (cb[1] != "df") c("ae", cb[1]) else c("suppae", cb[2])
      expect_identical(got$combine_supp$reason,
                       paste0("combine_supp() needs data frames: ", tbl[1], " is ", kind_name[[tbl[2]]]),
                       label = lab)
    }
  }
})

test_that("the pharmaverse grouped and IDVARVAL guards pass a lazy parent", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  fx <- lazy_fixture()
  f <- sv_cdisc_fixtures()
  p <- f$cs_ok[[1]]
  s <- f$cs_ok[[2]]
  chk <- sv_supp_check(p, s, parent_name = "ae", supp_name = "suppae", rdomain = "AE")
  expect_true(chk$combine_supp$ok)
  for (pipe in c("%>%", "|>")) {
    code <- supp_compose(sv_supp_check_json(chk), pipe = pipe, style = "pharmaverse", combine = "chk.combine_supp")
    lines <- strsplit(code, "\n", fixed = TRUE)[[1]]
    open <- which(lines == "local({")[1]
    q <- which(startsWith(lines, "  q <- "))[1]
    expect_true(!is.na(open) && !is.na(q) && q > open + 1L, label = pipe)
    # the guards before the guards' own copy of the SUPP, then a marker: they must not stop
    head_code <- paste(c(lines[seq_len(q - 1L)], "  'passed'", "})"), collapse = "\n")
    expect_match(head_code, "combine_supp() and the dplyr code treat differently", fixed = TRUE)
    expect_match(head_code, "has an IDVARVAL column", fixed = TRUE)
    DBI::dbWriteTable(fx$con, "gp", p, overwrite = TRUE)
    lazies <- list(duckdb = dplyr::tbl(fx$con, "gp"),
                   duckdb_grouped = dplyr::group_by(dplyr::tbl(fx$con, "gp"), USUBJID),
                   arrow = arrow::arrow_table(p),
                   arrow_grouped = dplyr::group_by(arrow::arrow_table(p), USUBJID))
    for (nm in names(lazies)) {
      env <- list2env(list(ae = lazies[[nm]], suppae = s), parent = globalenv())
      env$`%>%` <- dplyr::`%>%`
      # no stop and no warning (names() of a tbl_lazy warns, so the IDVARVAL guard must not call it)
      got <- tryCatch(eval(parse(text = head_code), envir = env), error = function(e) conditionMessage(e),
                      warning = function(w) paste("warning:", conditionMessage(w)))
      expect_identical(got, "passed", label = paste(pipe, nm))
    }
  }
})

test_that("lazy supp check reads a float32 key as the double it collects to, like memory", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  f <- sv_cdisc_fixtures()
  ae <- data.frame(STUDYID = "SV-001", USUBJID = paste0("U", 1:4), AESEQ = c(0.1, 0.5, 16777217, 2.25),
                   stringsAsFactors = FALSE)
  s <- f$suppae[rep(1, 4), ]
  s$USUBJID <- ae$USUBJID
  s$IDVARVAL <- c("0.1", "0.5", "16777217", "2.25")
  s$QNAM <- paste0("Q", 1:4)
  f32 <- arrow::Table$create(ae, schema = arrow::schema(STUDYID = arrow::utf8(), USUBJID = arrow::utf8(),
                                                       AESEQ = arrow::float32()))
  want <- sv_supp_check(as.data.frame(f32), s, "ae", "suppae", rdomain = "AE")
  # float32 values are not the doubles they were written as: 0.1 and 16777217 do not match
  expect_identical(c(want$n_matched, want$n_orphan), c(2L, 2L))
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbExecute(con, paste("CREATE TABLE ae32 AS SELECT STUDYID, USUBJID, AESEQ::FLOAT AS AESEQ FROM",
                            "(SELECT 'SV-001' AS STUDYID, 'U1' AS USUBJID, 0.1 AS AESEQ UNION ALL",
                            "SELECT 'SV-001', 'U2', 0.5 UNION ALL SELECT 'SV-001', 'U3', 16777217 UNION ALL",
                            "SELECT 'SV-001', 'U4', 2.25)"))
  for (p in list(f32, dplyr::tbl(con, "ae32"))) {
    got <- sv_lazy_supp_check(p, s, "ae", "suppae", rdomain = "AE", con_env = sv_lazy_env())
    expect_equal(got$n_matched, want$n_matched)
    expect_equal(got$n_orphan, want$n_orphan)
    expect_equal(got$orphan_samples, want$orphan_samples)
  }
})

test_that("lazy supp check compares a full-precision IDVARVAL to a float32 key at full precision", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  f <- sv_cdisc_fixtures()
  ae <- data.frame(STUDYID = "SV-001", USUBJID = c("U1", "U2"), AESEQ = c(0.1, 0.5),
                   stringsAsFactors = FALSE)
  s <- f$suppae[rep(1, 2), ]
  s$USUBJID <- ae$USUBJID
  # the double float32 0.1 widens to, written out in full (more than the 15 digits R prints)
  s$IDVARVAL <- c("0.10000000149011612", "0.5")
  s$QNAM <- c("Q1", "Q2")
  f32 <- arrow::Table$create(ae, schema = arrow::schema(STUDYID = arrow::utf8(), USUBJID = arrow::utf8(),
                                                       AESEQ = arrow::float32()))
  want <- sv_supp_check(as.data.frame(f32), s, "ae", "suppae", rdomain = "AE")
  expect_identical(want$n_matched, 2L)
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbExecute(con, paste("CREATE TABLE ae32 AS SELECT 'SV-001' AS STUDYID, USUBJID, AESEQ::FLOAT AS AESEQ",
                            "FROM (SELECT 'U1' AS USUBJID, 0.1 AS AESEQ UNION ALL SELECT 'U2', 0.5)"))
  for (p in list(f32, dplyr::tbl(con, "ae32"))) {
    got <- sv_lazy_supp_check(p, s, "ae", "suppae", rdomain = "AE", con_env = sv_lazy_env())
    expect_identical(got$n_matched, 2L)
    expect_identical(got$n_orphan, 0L)
  }
})

test_that("an int64 key past the integer range is a double key in memory and on arrow", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("arrow")
  skip_if_not_installed("bit64")
  f <- sv_cdisc_fixtures()
  ae <- data.frame(STUDYID = "SV-001", USUBJID = c("U1", "U2"), AESEQ = c(3e9, 7),
                   stringsAsFactors = FALSE)
  s <- f$suppae[rep(1, 2), ]
  s$USUBJID <- ae$USUBJID
  s$IDVARVAL <- c("3000000000", "7")
  s$QNAM <- c("Q1", "Q2")
  i64 <- arrow::Table$create(ae, schema = arrow::schema(STUDYID = arrow::utf8(), USUBJID = arrow::utf8(),
                                                       AESEQ = arrow::int64()))
  mem <- as.data.frame(i64)
  expect_true(inherits(mem$AESEQ, "integer64"))
  want <- sv_supp_check(mem, s, "ae", "suppae", rdomain = "AE")
  expect_identical(c(want$n_matched, want$n_orphan, want$bad_idvarval$n), c(2L, 0L, 0L))
  got <- sv_lazy_supp_check(i64, s, "ae", "suppae", rdomain = "AE", con_env = sv_lazy_env())
  expect_identical(c(got$n_matched, got$n_orphan, got$bad_idvarval$n), c(2L, 0L, 0L))
  ty <- function(chk) vapply(chk$plan$idvars, function(e) e$type, "")
  expect_identical(ty(want), "double")
  expect_identical(ty(got), "double")
  # an int64 column whose values all fit collects to integer, but stays a double key on arrow
  small <- arrow::Table$create(ae[2, ], schema = i64$schema)
  got2 <- sv_lazy_supp_check(small, s[2, ], "ae", "suppae", rdomain = "AE", con_env = sv_lazy_env())
  expect_identical(ty(got2), "double")
})

test_that("lazy supp check follows sample_n and a larger parent", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  fx <- lazy_fixture()
  f <- sv_cdisc_fixtures()
  s <- f$supp_orphan[rep(2, 8), ]
  s$QNAM <- paste0("Q", 1:8)
  want <- sv_supp_check(f$ae, s, parent_name = "ae", supp_name = "suppae", sample_n = 3L)
  want <- supp_prep_only(want)
  for (how in c("arrow", "duckdb")) {
    got <- sv_lazy_supp_check(join_side(f$ae, how, fx$con, "sp"), join_side(s, how, fx$con, "ss"),
                              parent_name = "ae", supp_name = "suppae", rdomain = "AE", sample_n = 3L)
    expect_equal(supp_prep_only(got), want, tolerance = 1e-12, label = how)
    expect_identical(nrow(got$preview), 3L)
  }
})

test_that("lazy supp check never collects the parent", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  n <- 5000L
  f <- sv_cdisc_fixtures()
  usub <- sprintf("S-%04d", seq_len(n))
  parent <- data.frame(STUDYID = "ST", DOMAIN = "AE", USUBJID = usub, AESEQ = 1L,
                       AETERM = "x", stringsAsFactors = FALSE)
  supp <- data.frame(STUDYID = "ST", RDOMAIN = "AE", USUBJID = usub[c(1, 7, 4000)],
                     IDVAR = "AESEQ", IDVARVAL = "1", QNAM = "AETRTEM", QLABEL = "T", QVAL = "Y",
                     stringsAsFactors = FALSE)
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  con <- sv_lazy_con(e)
  DBI::dbWriteTable(con, "spy_p", parent)
  DBI::dbWriteTable(con, "spy_s", supp)
  sizes <- integer(0)
  real_collect <- dplyr::collect
  testthat::local_mocked_bindings(
    collect = function(x, ...) {
      out <- real_collect(x, ...)
      if (is.data.frame(out)) sizes <<- c(sizes, nrow(out))
      out
    },
    .package = "dplyr"
  )
  sample_n <- 5L
  for (p in list(dplyr::tbl(con, "spy_p"), sv_lazy_tbl(arrow::arrow_table(parent), e))) {
    got <- sv_lazy_supp_check(p, dplyr::tbl(con, "spy_s"), parent_name = "ae", supp_name = "suppae",
                              rdomain = "AE", sample_n = sample_n, con_env = e)
    expect_identical(got$n_parent, n)
    expect_identical(got$n_matched, 3L)
  }
  expect_gt(length(sizes), 4L)   # the spy saw the calls
  expect_lte(max(sizes), max(nrow(supp), sample_n))
})

test_that("lazy join says the same", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  fx <- lazy_fixture()
  for (nm in c("text", "pair")) {
    sc <- join_scenarios()[[nm]]
    want <- sv_say_join(sv_join_diagnostics(sc$x, sc$y, sc$by, x_name = "patients", y_name = "visits"),
                        "patients", "visits")
    for (kind in c("duckdb", "arrow")) {
      got <- sv_say_join(
        sv_lazy_join_diagnostics(join_side(sc$x, kind, fx$con, "jx"), join_side(sc$y, kind, fx$con, "jy"),
                                 sc$by, x_name = "patients", y_name = "visits"),
        "patients", "visits")
      expect_identical(got, want, label = paste(nm, kind))
    }
  }
})

test_that("lazy join says the same with special names and singular counts", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  fx <- lazy_fixture()
  x <- stats::setNames(data.frame(c("a", "b", NA), stringsAsFactors = FALSE), "visit date")
  y <- stats::setNames(data.frame(c("a", "a", "z"), stringsAsFactors = FALSE), "\u60a3\u8005")
  by <- stats::setNames("\u60a3\u8005", "visit date")
  nm <- c("pat<ients>", "a \"b\"")
  want <- sv_say_join(sv_join_diagnostics(x, y, by, x_name = nm[1], y_name = nm[2]), nm[1], nm[2])
  expect_true("1 row of pat<ients> has a missing key." %in% want)
  for (kind in c("duckdb", "arrow")) {
    got <- sv_say_join(
      sv_lazy_join_diagnostics(join_side(x, kind, fx$con, "jx"), join_side(y, kind, fx$con, "jy"),
                               by, x_name = nm[1], y_name = nm[2]), nm[1], nm[2])
    expect_identical(got, want, label = kind)
  }
})

# ---- classes and sentences of the lazy twins (Task 6) ----

test_that("lazy supp checks and profiles carry the classes and read as the in-memory ones do", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  skip_if_not_installed("stringr")
  fx <- lazy_fixture()
  f <- sv_cdisc_fixtures()
  cases <- list(clean = list(f$ae, f$suppae), orphan = list(f$ae, f$supp_orphan),
                bad = list(f$ae, f$supp_bad), clash = list(f$ae, f$supp_clash),
                error = list(f$ae, f$supp_noqnam))
  for (nm in names(cases)) {
    a <- cases[[nm]]
    want <- sv_supp_check(a[[1]], a[[2]], parent_name = "ae", supp_name = "suppae")
    want <- supp_prep_only(want)
    for (how in c("arrow", "duckdb")) {
      got <- sv_lazy_supp_check(join_side(a[[1]], how, fx$con, "sp"), join_side(a[[2]], how, fx$con, "ss"),
                                parent_name = "ae", supp_name = "suppae", rdomain = "AE")
      expect_s3_class(got, "sv_supp_check")
      expect_identical(sv_say_supp(got, "ae", "suppae"), sv_say_supp(want, "ae", "suppae"),
                       info = paste(nm, how))
      got <- supp_prep_only(got)
      expect_identical(capture.output(print(got)), capture.output(print(want)), info = paste(nm, how))
      expect_identical(sv_supp_check_json(got), sv_supp_check_json(want), info = paste(nm, how))
    }
  }
  cols <- list(num = c(54, 61, 47, 999, NA), txt = c(" Male", "male", "Female", NA),
               key = sprintf("P%03d", 1:6), dt = as.Date("2024-01-01") + c(0, 10, NA))
  for (nm in names(cols)) {
    df <- data.frame(c = cols[[nm]], stringsAsFactors = FALSE)
    want <- sv_column_profile(df$c)
    for (src in list(arrow::arrow_table(df), profile_source(df$c, "duckdb", fx$con, "pc_say"))) {
      got <- sv_column_profile(src, column = "c")
      expect_s3_class(got, "sv_column_profile")
      expect_identical(got$name, "c")
      expect_identical(sv_say_profile(got, "c"), sv_say_profile(want, "c"), info = nm)
      named <- want
      named$name <- "c"
      expect_identical(capture.output(print(got)), capture.output(print(named)), info = nm)
    }
  }
})

test_that("supp ops over duckdb and Arrow equal the in-memory rows", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  fx <- lazy_fixture()
  f <- sv_cdisc_fixtures()
  big <- 3000000000
  u <- c(f$ae$USUBJID, "SV-001-005")
  parent <- data.frame(STUDYID = "SV-001", USUBJID = u, AESEQ = c(1, 2, 3, big, 5), AETERM = "x",
                       stringsAsFactors = FALSE)
  mk <- function(usubjid, idvar, idvarval, qnam) {
    data.frame(STUDYID = "SV-001", RDOMAIN = "AE", USUBJID = usubjid, IDVAR = idvar, IDVARVAL = idvarval,
               QNAM = qnam, QLABEL = qnam, QVAL = "Y", stringsAsFactors = FALSE)
  }
  filler <- data.frame(STUDYID = "SV-001", USUBJID = sprintf("F-%04d", 1:2000), AESEQ = 1, AETERM = "x",
                       stringsAsFactors = FALSE)
  parent <- rbind(parent, filler)
  s <- rbind(mk(u[1], "AESEQ", "1", "Q1"), mk(u[2], "AESEQ", "99", "Q2"), mk(u[4], "AESEQ", "3000000000", "Q3"),
             mk(u[3], "AESEQ", "x", "Q4"), mk(u[3], "AESEQ", "1e999", "Q5"), mk("SV-001-999", "", "", "Q6"),
             mk(u[2], "", "", "Q7"), mk(u[4], "AESEQ", "3000000001", "Q8"))
  s <- rbind(s, transform(s[1, ], RDOMAIN = "CM", QNAM = "Q9"))
  s$QORIG <- "CRF"
  s <- s[, c("QORIG", setdiff(names(s), "QORIG"))]
  i64 <- arrow::Table$create(parent, schema = arrow::schema(
    STUDYID = arrow::utf8(), USUBJID = arrow::utf8(), AESEQ = arrow::int64(), AETERM = arrow::utf8()))
  parent_i <- parent
  parent_i$AESEQ <- as.integer(c(1, 2, 3, 4, 5, rep(1, 2000)))
  i64_small <- arrow::Table$create(parent_i, schema = arrow::schema(
    STUDYID = arrow::utf8(), USUBJID = arrow::utf8(), AESEQ = arrow::int64(), AETERM = arrow::utf8()))
  DBI::dbWriteTable(fx$con, "sdp", parent, overwrite = TRUE)
  DBI::dbWriteTable(fx$con, "sds", s, overwrite = TRUE)
  parents <- list(duckdb = dplyr::tbl(fx$con, "sdp"), arrow_int64 = i64, arrow_small = i64_small)
  supps <- list(df = s, duckdb = dplyr::tbl(fx$con, "sds"))

  # the parent is never collected in full: no collect() may return as many rows as the parent
  sizes <- integer(0)
  real_collect <- dplyr::collect
  testthat::local_mocked_bindings(
    collect = function(x, ...) {
      out <- real_collect(x, ...)
      if (is.data.frame(out)) sizes <<- c(sizes, nrow(out))
      out
    },
    .package = "dplyr"
  )
  for (pn in names(parents)) {
    pdf <- if (pn == "arrow_small") transform(parent_i, AESEQ = as.numeric(AESEQ)) else parent
    plan <- sv_supp_check(pdf, s, "ae", "suppae", rdomain = "AE")$plan
    for (what in c("orphans", "bad_idvarval")) {
      want <- sv_supp_orphans(pdf, s, rdomain = "AE", what = what)
      for (sn in names(supps)) {
        got <- sv_supp_orphans(parents[[pn]], supps[[sn]], rdomain = "AE", what = what)
        expect_s3_class(got, "data.frame")
        expect_identical(names(got), names(s))
        expect_equal(got, want, tolerance = 1e-12, label = paste(pn, sn, what))
      }
    }
    chk <- sv_supp_check(pdf, s, "ae", "suppae", rdomain = "AE")
    expect_equal(nrow(sv_supp_orphans(pdf, s, rdomain = "AE")), chk$n_orphan)
  }
  expect_gt(length(sizes), 4L)   # the spy saw the calls
  expect_lt(max(sizes), 1000L)
})

# ---- derived cards: unmatched / outside_window over lazy tables (D1 task 3) ----

derive_arr <- function(d) {
  d <- as.data.frame(d, stringsAsFactors = FALSE)
  d <- d[do.call(order, unname(as.list(d))), , drop = FALSE]
  rownames(d) <- NULL
  d
}

test_that("lazy unmatched equals in-memory over duckdb, Arrow and mixed inputs", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  fx <- lazy_fixture()
  n_checked <- 0L
  rules <- c(list(NULL), rule_cases()[c(1, 3)])
  for (kind in c("Date", "date-time")) {
    t <- rule_tables(kind, 11)
    x <- t$x[c("id", "xd", "xe")]
    hows <- c("df", "duckdb", "arrow")
    for (hx in hows) for (hy in hows) {
      if (hx == "df" && hy == "df") next
      for (rule in rules) for (side in c("x", "y")) for (op in c("unmatched", "outside_window")) {
        if (is.null(rule) && op == "outside_window") next
        args <- list(by = sv_derive_by_pairs("id"), rule = rule, side = side)
        want <- sv_derive_rows(op, list(x = x, y = t$y), args)
        gc()
        r <- sv_derive_rows(op, list(x = join_side(x, hx, fx$con, "dx"), y = join_side(t$y, hy, fx$con, "dy")), args)
        expect_true(inherits(r, "tbl_lazy"))
        lab <- paste(kind, hx, hy, rule$shape, side, op)
        expect_equal(derive_arr(dplyr::collect(r)), derive_arr(want), tolerance = 1e-12, label = lab)
        expect_identical(names(dplyr::collect(utils::head(r, 0L))), names(want), label = lab)
        n_checked <- n_checked + 1L
        sv_lazy_release(r, list(con = NULL))
      }
    }
  }
  expect_gt(n_checked, 100L)
})

test_that("building a lazy derived card never collects", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  con <- sv_lazy_con(e)
  n <- 4000L
  ae <- data.frame(id = rep(seq_len(n), 2L), v = seq_len(2L * n))
  dm <- data.frame(id = seq_len(n - 5L))
  DBI::dbWriteTable(con, "dg_ae", ae)
  DBI::dbWriteTable(con, "dg_dm", dm)
  card <- function(nm, src, df) {
    structure(list(id = nm, name = nm, data = utils::head(df, 3L), source = src), class = "sideview_card")
  }
  inputs <- list(ae = card("ae", dplyr::tbl(con, "dg_ae"), ae), dm = card("dm", arrow::arrow_table(dm), dm))
  src <- sv_derived_source("unmatched", list(by = sv_derive_by_pairs("id"), side = "x"), inputs)
  expect_s3_class(src, "sv_derived_source")
  sizes <- integer(0)
  real_collect <- dplyr::collect
  testthat::local_mocked_bindings(
    collect = function(x, ...) {
      out <- real_collect(x, ...)
      if (is.data.frame(out)) sizes <<- c(sizes, nrow(out))
      out
    },
    .package = "dplyr"
  )
  tb <- sv_lazy_tbl(src, e, "ae_unmatched_dm")
  cnt <- dplyr::collect(dplyr::count(tb))$n
  expect_equal(as.numeric(cnt), 10)
  expect_identical(sv_lazy_tbl(src, e, "ae_unmatched_dm"), tb)   # cached by key
  expect_lt(max(sizes, 0L), 100L)
  expect_true(sv_card_is_lazy(card("d", src, ae)))
})

test_that("release runs cleanup", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  con <- sv_lazy_con(e)
  ae <- data.frame(id = c(1, 2, 3, 9))
  dm <- data.frame(id = c(1, 2, 3))
  inputs <- list(ae = structure(list(id = "ae", data = ae, source = NULL), class = "sideview_card"),
                 dm = structure(list(id = "dm", data = dm, source = arrow::arrow_table(dm)), class = "sideview_card"))
  sv_lazy_tbl(inputs$dm$source, e, "dm")   # the input's cached view stays; only the placement goes
  before <- DBI::dbListTables(con)
  src <- sv_derived_source("unmatched", list(by = sv_derive_by_pairs("id"), side = "x"), inputs)
  tb <- sv_lazy_tbl(src, e, "k")
  expect_true(is.function(attr(tb, "sv_cleanup")))
  expect_gt(length(DBI::dbListTables(con)), length(before))
  expect_equal(dplyr::collect(tb)$id, 9)
  sv_lazy_release(tb, e)
  expect_identical(sort(DBI::dbListTables(con)), sort(before))
})

test_that("a lazy derived card serves from R, sends no source, and forget evicts it (D1 task 5)", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "va", data.frame(id = 1:120, grp = rep(c("a", "b", "c"), 40), stringsAsFactors = FALSE))
  DBI::dbWriteTable(con, "vb", data.frame(id = 1:100, v = 1:100))
  by <- list(list(x = "id", y = "id"))
  shiny::testServer(sideviewServer,
    args = list(id = "cv", cards = list(va = dplyr::tbl(con, "va"), vb = dplyr::tbl(con, "vb"))), {
    px <- session$getReturned()
    session$setInputs(sideview_ready = list(nonce = 1))
    session$setInputs(derive_request = list(id = "l1", op = "unmatched", inputs = list("va", "vb"),
                                            args = list(by = by, side = "x")))
    adds <- Filter(function(m) identical(m$type, "sideview_card_add"), session$userData$custom_messages)
    m <- adds[[length(adds)]]$message
    expect_identical(m$request_id, "l1")
    expect_identical(m$card$name, "va_unmatched_vb")
    expect_identical(m$card$lazy, "duckdb")
    expect_identical(m$card$totalRows, 20L)
    expect_lte(nrow(m$card$data), 50L)
    expect_null(m$card$source)
    expect_false(grepl('"source"', jsonlite::toJSON(m$card, auto_unbox = TRUE, force = TRUE), fixed = TRUE))
    card <- px$ctl$store$get("va_unmatched_vb")
    expect_s3_class(card$source, "sv_derived_source")
    expect_true(card$is_lazy)
    env <- session$userData$sv_lazy_env
    expect_false(is.null(env$tbls[[card$id]]))
    # side y, from the same inputs: the rows of vb that va does not have
    session$setInputs(derive_request = list(id = "l2", op = "unmatched", inputs = list("va", "vb"),
                                            args = list(by = by, side = "y")))
    expect_true(px$ctl$store$has("vb_unmatched_va"))
    session$setInputs(derive_forget = list(name = "va_unmatched_vb"))
    expect_false(px$ctl$store$has("va_unmatched_vb"))
    expect_null(env$tbls[[card$id]])
  })
})

test_that("a derive_request after a lost link falls back to the preview rows with one toast (D1 task 5)", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "va", data.frame(id = 1:120, grp = rep(c("a", "b", "c"), 40), stringsAsFactors = FALSE))
  DBI::dbWriteTable(con, "vb", data.frame(id = 1:100, v = 1:100))
  by <- list(list(x = "id", y = "id"))
  shiny::testServer(sideviewServer,
    args = list(id = "cv", cards = list(va = dplyr::tbl(con, "va"), vb = dplyr::tbl(con, "vb"))), {
    px <- session$getReturned()
    session$setInputs(sideview_ready = list(nonce = 1))
    DBI::dbExecute(con, "DROP TABLE va")
    session$setInputs(derive_request = list(id = "f1", op = "unmatched", inputs = list("va", "vb"),
                                            args = list(by = by, side = "x")))
    toasts <- Filter(function(m) identical(m$type, "sideview_toast"), session$userData$custom_messages)
    expect_length(toasts, 1L)
    card <- px$ctl$store$get("va_unmatched_vb")
    expect_false(is.null(card))
    # built in memory from the previews (the basis the offers used), not from the lost table
    expect_false(isTRUE(card$is_lazy))
    expect_null(card$source)
    expect_identical(card$dims[1], nrow(card$data))
  })
})

test_that("derive validation judges lazy key kinds from a 0-row query (D1 task 5 fix)", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "va", data.frame(id = 1:120, grp = rep(c("a", "b", "c"), 40), stringsAsFactors = FALSE))
  DBI::dbWriteTable(con, "vb", data.frame(id = 1:100, v = 1:100))
  store <- sv_card_store(sv_normalize_cards(list(va = dplyr::tbl(con, "va"), vb = dplyr::tbl(con, "vb"))))
  con_env <- sv_lazy_env()
  withr::defer(sv_lazy_close(con_env))
  req <- function(x, y) list(id = "k", op = "unmatched", inputs = list("va", "vb"),
                             args = list(by = list(list(x = x, y = y)), side = "x"))
  expect_null(sv_derive_validate(req("id", "id"), store, con_env))
  expect_match(sv_derive_validate(req("grp", "id"), store, con_env), "dplyr will refuse", fixed = TRUE)
  expect_match(sv_derive_validate(req("nope", "id"), store, con_env), "Not in va", fixed = TRUE)
  # the types come from a 0-row collect: a card whose preview is cut away still answers
  card <- store$get("va")
  card$data <- card$data[0L, , drop = FALSE]
  store$replace("va", card)
  expect_null(sv_derive_validate(req("id", "id"), store, con_env))
  expect_match(sv_derive_validate(req("grp", "id"), store, con_env), "dplyr will refuse", fixed = TRUE)
})

# ---- D2: lazy stack (duckdb / Arrow tables stacked with one union_all) ----
# Known deviation (see sv_lazy_text_expr()): a num cast to chr reads "1e+05" in R and "100000" in duckdb, so the
# fixtures use whole numbers and ordinary decimals.

stk_need <- function(kinds) {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("DBI")
  skip_if_not_installed("stringr")
  if ("arrow" %in% kinds) skip_if_not_installed("arrow")
}

# The input objects of a stack: one shared duckdb connection, data frames, or Arrow tables.
stk_objs <- function(tables, kinds, env = parent.frame()) {
  stk_need(kinds)
  con <- NULL
  out <- list()
  for (i in seq_along(tables)) {
    nm <- names(tables)[i]
    out[[nm]] <- switch(kinds[[i]],
      df = tables[[i]],
      arrow = arrow::arrow_table(tables[[i]]),
      duckdb = {
        if (is.null(con)) {
          con <- DBI::dbConnect(duckdb::duckdb())
          withr::defer(DBI::dbDisconnect(con, shutdown = TRUE), envir = env)
        }
        DBI::dbWriteTable(con, nm, tables[[i]])
        dplyr::tbl(con, nm)
      })
  }
  out
}

# Rows as plain, comparable values (no labels, a factor as text, a time as seconds), sorted.
stk_norm <- function(df) {
  df <- as.data.frame(dplyr::collect(df), stringsAsFactors = FALSE)
  for (cn in names(df)) {
    attr(df[[cn]], "label") <- NULL  # a lazy table carries no labels: the card takes them from the plan
    if (is.factor(df[[cn]])) df[[cn]] <- as.character(df[[cn]])
    if (inherits(df[[cn]], "POSIXct")) df[[cn]] <- as.numeric(df[[cn]])
  }
  df <- dplyr::arrange(df, dplyr::across(dplyr::everything()))
  rownames(df) <- NULL
  df
}

stk_cols <- function(chk) {
  lapply(chk$columns, function(c) c[c("name", "types", "target", "targets", "cast", "na", "status")])
}

# Lazy and in-memory stack of the same tables (all of them data frames for the in-memory side).
stk_expect_same <- function(tables, kinds, cast = NULL, rename = NULL, info = "") {
  # labels live in memory only: a duckdb input has none
  for (i in seq_along(tables)) if (kinds[[i]] == "duckdb") for (cn in names(tables[[i]])) attr(tables[[i]][[cn]], "label") <- NULL
  objs <- stk_objs(tables, kinds, env = parent.frame())
  want_chk <- sv_stack_check(tables, cast = cast, rename = rename)
  chk <- sv_stack_check(objs, cast = cast, rename = rename)
  want <- sv_stack(tables, check = want_chk)
  got <- sv_stack(objs, check = chk)
  expect_true(inherits(got, "tbl_lazy"), info = info)
  expect_equal(stk_norm(got), stk_norm(want), tolerance = 1e-12, info = info)
  expect_equal(as.numeric(dplyr::pull(dplyr::count(got), "n")), nrow(want), info = info)
  expect_equal(names(dplyr::collect(utils::head(got, 0L))), names(want), info = info)
  expect_equal(stk_cols(chk), stk_cols(want_chk), info = info)
  expect_equal(chk$kept_labels, want_chk$kept_labels, info = info)
  expect_equal(chk$n_rows, want_chk$n_rows, info = info)
  invisible(list(got = got, want = want, chk = chk, want_chk = want_chk, objs = objs))
}

stk_tables <- function() {
  a <- data.frame(id = 1:4, age = c(34, 51, NA, 60), sex = c("F", "M", "F", NA),
                  visit = as.Date(c("2024-01-02", "2024-02-03", NA, "2024-03-04")),
                  wt = c(60.5, 72, 80.25, NA), flag = c(TRUE, FALSE, NA, TRUE), stringsAsFactors = FALSE)
  attr(a$age, "label") <- "Age in years"
  b <- data.frame(id = c("5", "6", "7x"), age = 1:3, sex = c("M", "M", "F"),
                  visit = as.POSIXct(c("2024-04-01 08:30:00", "2024-04-02 00:00:00", NA), tz = "UTC"),
                  note = c("n1", NA, "n3"), stringsAsFactors = FALSE)
  c3 <- data.frame(id = 8:9, age = c(70, 71), sex = c("F", "F"),
                   visit = as.Date(c("2024-05-01", "2024-05-02")), note = c("a", "b"),
                   flag = c(FALSE, FALSE), grp = factor(c("g1", "g2")), stringsAsFactors = FALSE)
  list(w1 = a, w2 = b, w3 = c3)
}

test_that("lazy stack equals in-memory stack", {
  skip_on_cran()
  tb <- stk_tables()
  sets <- list(list(c("duckdb", "duckdb"), 2), list(c("arrow", "arrow"), 2), list(c("df", "duckdb"), 2),
               list(c("arrow", "df", "duckdb"), 3))
  for (s in sets) {
    stk_expect_same(tb[seq_len(s[[2]])], s[[1]], info = paste(s[[1]], collapse = "/"))
  }
  # a chosen type, and a rename that merges a near-miss, agree too
  stk_expect_same(tb[1:2], c("duckdb", "arrow"), cast = c(age = "chr"), info = "cast fix")
  t2 <- tb[1:2]
  names(t2$w2)[names(t2$w2) == "age"] <- "Age"
  stk_expect_same(t2, c("arrow", "duckdb"), rename = c(Age = "age"), info = "rename fix")
})

stk_pair <- function(subject, partner, to, kinds = c("duckdb", "duckdb"), info = "") {
  # the partner holds the target type so that `to` is offered; the cast fix chooses it
  tabs <- list(p = data.frame(V = partner, stringsAsFactors = FALSE),
               s = data.frame(V = subject, stringsAsFactors = FALSE))
  stk_expect_same(tabs, kinds, cast = c(V = to), info = info)
}

test_that("each cast rule agrees lazily", {
  skip_on_cran()
  chr_num <- c("12", " 12 ", "\t12", "1e5", "0x1A", "Inf", "", "1e999", NA, "5.", ".5", "+3", "-.5e-2",
               "1E5", "1e+3", "1d3", "1,5", "\f7\v")
  chr_int <- c("12", " 12 ", "\t12", "1e5", "0x1A", "Inf", "", "2147483647", "2147483648", "-2147483647",
               "+5", "12.0", NA, "99999999999999999999")
  num_int <- c(1, 2.5, NaN, 3e9, NA, 2147483647, 2147483648, -2147483647, Inf, -Inf, 0)
  ny <- as.POSIXct(c("2024-03-10 01:30:00", "2024-07-04 00:00:00", "2024-11-03 23:59:59", NA), tz = "America/New_York")
  utc <- as.POSIXct(c("2024-01-01 00:00:00", "2024-06-30 23:59:59.75", NA), tz = "UTC")
  for (k in list(c("duckdb", "duckdb"), c("arrow", "df"))) {
    kk <- paste(k, collapse = "/")
    stk_pair(chr_num, 1.5, "num", k, paste("chr->num", kk))
    stk_pair(chr_int, 1L, "int", k, paste("chr->int", kk))
    stk_pair(num_int, 1L, "int", k, paste("num->int", kk))
    stk_pair(c(0, 1, 2, NaN, NA, 0.5, -0), TRUE, "lgl", k, paste("num->lgl", kk))
    stk_pair(c(0L, 1L, 2L, NA), TRUE, "lgl", k, paste("int->lgl", kk))
    stk_pair(c("TRUE", "FALSE", "true", "T", "", NA, " TRUE"), TRUE, "lgl", k, paste("chr->lgl", kk))
    stk_pair(c(TRUE, FALSE, NA), 1L, "int", k, paste("lgl->int", kk))
    stk_pair(c(TRUE, FALSE, NA), 1.5, "num", k, paste("lgl->num", kk))
    stk_pair(c(1L, NA, -7L), 1.5, "num", k, paste("int->num", kk))
    stk_pair(c(TRUE, FALSE, NA), "a", "chr", k, paste("lgl->chr", kk))
    stk_pair(c(1L, NA, -7L), "a", "chr", k, paste("int->chr", kk))
    stk_pair(c(1, 2.5, NaN, Inf, -Inf, NA, 100.25, 42, -0.5), "a", "chr", k, paste("num->chr", kk))
    stk_pair(as.Date(c("2024-01-01", NA, "1999-12-31")), "a", "chr", k, paste("date->chr", kk))
    stk_pair(utc, "a", "chr", k, paste("dttm->chr utc", kk))
    stk_pair(as.Date(c("2024-01-01", NA)), 1.5, "chr", k, paste("date->chr 2", kk))
    stk_pair(ny, as.Date("2024-01-01"), "date", k, paste("dttm->date", kk))
    stk_pair(c("2024-02-29", "2024-02-30", "2024-2-9", "2024-01-01 ", NA, "2024-13-01", "x"),
             as.Date("2024-01-01"), "date", k, paste("chr->date", kk))
    stk_pair(as.Date(c("2024-01-01", NA)), as.POSIXct("2024-01-01 10:00:00", tz = "UTC"), "dttm", k,
             paste("date->dttm", kk))
  }
  # a time in New York to text: its own zone, by the in-memory rule (df holds the zone; Arrow keeps it)
  for (k in list(c("arrow", "df"), c("df", "arrow"))) {
    stk_pair(ny, "a", "chr", k, paste("dttm->chr ny", paste(k, collapse = "/")))
  }
})

test_that("NaN and Inf in casts agree", {
  skip_on_cran()
  x <- c(NaN, Inf, -Inf, 1, 2.5, NA, 0)
  for (to in c("int", "chr", "lgl")) {
    partner <- switch(to, int = 1L, chr = "a", lgl = TRUE)
    r <- stk_pair(x, partner, to, c("duckdb", "duckdb"), paste("num ->", to))
    expect_equal(r$chk$columns[[1]]$na[2], r$want_chk$columns[[1]]$na[2])
  }
  # NaN is missing, so it is not counted: only Inf, -Inf and 2.5 fail to become an integer
  r <- stk_pair(x, 1L, "int", c("duckdb", "duckdb"))
  expect_equal(r$chk$columns[[1]]$na[2], 3L)
})

test_that("time zones and factors survive", {
  skip_on_cran()
  stk_need("arrow")
  ny <- data.frame(id = 1:2, t = as.POSIXct(c("2024-03-10 08:30:00", "2024-07-04 09:00:00"), tz = "America/New_York"),
                   stringsAsFactors = FALSE)
  tk <- data.frame(id = 3:4, t = as.POSIXct(c("2024-03-10 08:30:00", "2024-07-04 09:00:00"), tz = "Asia/Tokyo"),
                   stringsAsFactors = FALSE)
  objs <- stk_objs(list(a = ny, b = tk), c("arrow", "df"))
  chk <- sv_stack_check(objs)
  expect_match(chk$columns[[2]]$status[1], "time zone differs")
  got <- sv_stack(objs, check = chk)
  expect_equal(unname(attr(got, "sv_tz")[["t"]]), "America/New_York")
  want <- sv_stack(a = ny, b = tk)
  expect_equal(sort(as.numeric(dplyr::collect(got)$t)), sort(as.numeric(want$t)))
  req <- list(sort = list(col = "t", dir = "asc"), limit = 10L)
  expect_equal(sv_lazy_rows_window(got, req)$columns$t, sv_rows_window(want, req)$columns$t)
  sv_lazy_release(got, list(con = NULL))

  # two factor inputs: the union of levels, in bind_rows() order, sorting by level
  f1 <- data.frame(id = 1:3, g = factor(c("b", "a", NA), levels = c("b", "a")))
  f2 <- data.frame(id = 4:6, g = factor(c("c", "a", "b"), levels = c("c", "b", "a")))
  for (k in list(c("arrow", "arrow"), c("duckdb", "arrow"), c("df", "duckdb"))) {
    objs <- stk_objs(list(f1 = f1, f2 = f2), k)
    chk <- sv_stack_check(objs)
    expect_equal(chk$columns[[2]]$target, "fct")
    got <- sv_stack(objs, check = chk)
    want <- sv_stack(f1 = f1, f2 = f2)
    expect_equal(attr(got, "sv_factors")$g$levels, levels(want$g))
    for (dir in c("asc", "desc")) {
      req <- list(sort = list(col = "g", dir = dir), limit = 20L)
      expect_equal(sv_lazy_rows_window(got, req)$columns, sv_rows_window(want, req)$columns,
                   info = paste(k, collapse = "/"))
    }
    sv_lazy_release(got, list(con = NULL))
  }
})

test_that("lazy stack is never collected", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  stk_need("arrow")
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  con <- sv_lazy_con(e)
  n <- 3000L
  a <- data.frame(id = seq_len(n), v = as.character(seq_len(n)), x = seq_len(n) / 2)
  b <- data.frame(id = seq_len(n) + n, v = seq_len(n), x = seq_len(n))
  DBI::dbWriteTable(con, "ga", a)
  DBI::dbWriteTable(con, "gb", b)
  sizes <- integer(0)
  real_collect <- dplyr::collect
  testthat::local_mocked_bindings(
    collect = function(x, ...) {
      out <- real_collect(x, ...)
      if (is.data.frame(out)) sizes <<- c(sizes, nrow(out))
      out
    },
    .package = "dplyr"
  )
  tabs <- list(ga = dplyr::tbl(con, "ga"), gb = dplyr::tbl(con, "gb"), gc = arrow::arrow_table(b))
  chk <- sv_stack_check(tabs)
  expect_equal(chk$n_rows, 3L * n)
  expect_equal(chk$columns[[2]]$na[2], 0L)
  tb <- sv_stack(tabs, check = chk)
  expect_equal(as.numeric(dplyr::pull(dplyr::count(tb), "n")), 3 * n)
  w <- sv_lazy_rows_window(tb, list(limit = 10L))
  expect_equal(w$total, 3 * n)
  # the card build: the derived card keeps a recipe, the rows are never collected whole
  store <- sv_card_store(sv_normalize_cards(list(ga = tabs$ga, gb = tabs$gb)))
  card <- sv_derive_card(list(op = "stack", inputs = list("ga", "gb"), args = list()), store, e)
  expect_true(isTRUE(card$is_lazy))
  expect_identical(card$derived$op, "stack")
  expect_equal(card$dims[1], 2 * n)
  expect_s3_class(card$source, "sv_derived_source")
  expect_lt(max(sizes, 0L), 100L)
})

test_that("two duckdb connections are refused", {
  stk_need("duckdb")
  c1 <- DBI::dbConnect(duckdb::duckdb())
  c2 <- DBI::dbConnect(duckdb::duckdb())
  withr::defer({ DBI::dbDisconnect(c1, shutdown = TRUE); DBI::dbDisconnect(c2, shutdown = TRUE) })
  DBI::dbWriteTable(c1, "a", data.frame(v = 1:2))
  DBI::dbWriteTable(c2, "b", data.frame(v = 3:4))
  a <- dplyr::tbl(c1, "a")
  b <- dplyr::tbl(c2, "b")
  expect_error(sv_stack_check(a, b), class = "sv_lazy_cross_con")
  expect_error(sv_stack_check(a, b), "stack", fixed = TRUE)
  expect_error(sv_stack(a, b), class = "sv_lazy_cross_con")
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  expect_error(sv_lazy_place_n(list(a = a, b = b), e), class = "sv_lazy_cross_con")
  # one connection with a data frame: fine, and the placement is undone
  pl <- sv_lazy_place_n(list(a = a, d = data.frame(v = 9L)), e)
  expect_length(pl$tbls, 2L)
  expect_identical(pl$con, c1)
  pl$cleanup()
})

test_that("zero-row lazy input and an all-NA column", {
  skip_on_cran()
  empty <- data.frame(id = integer(0), v = logical(0), stringsAsFactors = FALSE)
  full <- data.frame(id = 1:3, v = c("x", NA, "z"), stringsAsFactors = FALSE)
  allna <- data.frame(id = 4:5, v = c(NA, NA))
  for (k in list(c("duckdb", "duckdb"), c("arrow", "duckdb"), c("duckdb", "arrow"))) {
    kk <- paste(k, collapse = "/")
    r <- stk_expect_same(list(e = empty, f = full), k, info = paste("empty", kk))
    expect_equal(r$chk$n_rows, 3L)
    expect_equal(r$chk$columns[[2]]$na, c(0L, 0L))
    expect_equal(r$chk$columns[[2]]$status, "type differs -> as.character")
    r <- stk_expect_same(list(n = allna, f = full), k, info = paste("all NA", kk))
    expect_equal(r$chk$columns[[2]]$status, "type differs -> as.character")
    expect_equal(r$chk$columns[[2]]$na, c(0L, 0L))
  }
  r <- stk_expect_same(list(e = empty, f = empty), c("duckdb", "duckdb"), info = "both empty")
  expect_equal(r$chk$n_rows, 0L)
})

test_that("the lazy code rebuilds the lazy stack (every placement form)", {
  skip_on_cran()
  stk_need("arrow")
  tb <- stk_tables()
  tb$w1$wt <- NULL
  sets <- list(c("duckdb", "duckdb"), c("arrow", "duckdb"), c("df", "duckdb"), c("arrow", "df"),
               c("arrow", "arrow"), c("df", "arrow", "duckdb"))
  for (k in sets) {
    kk <- paste(k, collapse = "/")
    n <- length(k)
    objs <- stk_objs(tb[seq_len(n)], k)
    # refs: the objects' names in the evaluation environment
    env <- list2env(stats::setNames(objs, paste0("o", seq_len(n))), parent = globalenv())
    args <- stats::setNames(lapply(seq_len(n), function(i) as.name(paste0("o", i))), names(objs))
    chk <- eval(as.call(c(list(as.name("sv_stack_check")), args)), env)
    expect_parses(chk$code, kk)
    expect_false(grepl("collect(", chk$code, fixed = TRUE), info = kk)
    expect_true(grepl("dplyr::union_all(", chk$code, fixed = TRUE), info = kk)
    got <- eval(parse(text = chk$code), env)
    want <- sv_stack(tb[seq_len(n)])
    expect_equal(stk_norm(got), stk_norm(want), tolerance = 1e-12, info = kk)
    kinds <- vapply(objs, function(o) {
      if (inherits(o, "tbl_lazy")) "duckdb" else if (is.data.frame(o)) NA_character_ else "arrow"
    }, "")
    expect_identical(sv_stack_code(chk, paste0("o", seq_len(n)), kinds)$kind, "duckdb")
  }
})

test_that("a lazy derived stack card follows its recipe", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  stk_need("arrow")
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  con <- sv_lazy_con(e)
  DBI::dbWriteTable(con, "r1", data.frame(id = 1:3, v = c(1.5, 2, NA)))
  DBI::dbWriteTable(con, "r2", data.frame(id = c("4", "x"), v = c(3L, 4L), extra = c("e", "f")))
  store <- sv_card_store(sv_normalize_cards(list(r1 = dplyr::tbl(con, "r1"), r2 = dplyr::tbl(con, "r2"))))
  card <- sv_derive_card(list(op = "stack", inputs = list("r1", "r2"),
                              args = list(fixes = list(list(column = "id", action = "cast", to = "chr")))),
                         store, e)
  expect_true(isTRUE(card$is_lazy))
  tb <- sv_lazy_tbl(card$source, e, card$id)
  got <- stk_norm(tb)
  want <- stk_norm(data.frame(source = c("r1", "r1", "r1", "r2", "r2"), id = c("1", "2", "3", "4", "x"),
                              v = c(1.5, 2, NA, 3, 4), extra = c(NA, NA, NA, "e", "f"), stringsAsFactors = FALSE))
  expect_equal(got, want)
  expect_equal(card$derived$args$id_col, "source")
  expect_equal(card$derived$args$plan$n_rows, 5)
  sv_lazy_release(tb, e)
  expect_true(all(c("r1", "r2") %in% DBI::dbListTables(con)))
})

test_that("a zone-aware Arrow time and a date agree lazily, both ways", {
  skip_on_cran()
  stk_need("arrow")
  # 20:00 UTC is the next day in Singapore: the date is the UTC date, in memory and lazily
  sg <- as.POSIXct(c("2024-01-01 20:00:00", "2024-06-30 15:59:59", NA), tz = "UTC")
  attr(sg, "tzone") <- "Asia/Singapore"
  for (k in list(c("df", "arrow"), c("arrow", "arrow"), c("duckdb", "arrow"))) {
    kk <- paste(k, collapse = "/")
    r <- stk_pair(sg, as.Date("2024-01-01"), "date", k, paste("sg dttm->date", kk))
    expect_equal(sort(r$want$V), as.Date(c("2024-01-01", "2024-01-01", "2024-06-30")), info = kk)
    # a date into a Singapore time: midnight UTC, shown in the kept zone
    r <- stk_pair(as.Date(c("2024-01-02", NA)), sg[1], "dttm", rev(k), paste("sg date->dttm", kk))
    expect_true(1704153600 %in% as.numeric(r$want$V), info = kk)
  }
  # the code of the check rebuilds the same rows
  p <- arrow::arrow_table(data.frame(V = as.Date("2024-01-01")))
  s <- arrow::arrow_table(data.frame(V = sg))
  chk <- sv_stack_check(p = p, s = s, cast = c(V = "date"))
  expect_parses(chk$code, "sg code")
  got <- eval(parse(text = chk$code), list2env(list(p = p, s = s), parent = globalenv()))
  want <- sv_stack(p = data.frame(V = as.Date("2024-01-01")), s = data.frame(V = sg),
                   check = sv_stack_check(p = data.frame(V = as.Date("2024-01-01")), s = data.frame(V = sg),
                                          cast = c(V = "date")))
  expect_equal(stk_norm(got), stk_norm(want))
})

test_that("a near-miss name left apart is refused lazily, and merges", {
  skip_on_cran()
  # duckdb reads AGE and Age as one name (it would rename one to Age_1), so a lazy stack refuses to keep them apart
  w1 <- data.frame(id = 1:2, AGE = c(34, 51))
  w2 <- data.frame(id = 3:4, Age = c("29", "40"))
  expect_identical(names(sv_stack(w1 = w1, w2 = w2)), c("source", "id", "AGE", "Age"))
  for (k in list(c("duckdb", "duckdb"), c("arrow", "arrow"), c("df", "duckdb"), c("arrow", "duckdb"))) {
    kk <- paste(k, collapse = "/")
    objs <- stk_objs(list(w1 = w1, w2 = w2), k)
    chk <- sv_stack_check(objs)
    expect_identical(chk$case_clash, c("AGE", "Age"), info = kk)
    expect_true(any(grepl("duckdb reads AGE and Age as one name", sv_say_stack_text(chk), fixed = TRUE)), info = kk)
    expect_error(sv_stack(objs, check = chk), "AGE and Age as one name", fixed = TRUE)
    # merged, the lazy stack equals the in-memory one
    r <- stk_expect_same(list(w1 = w1, w2 = w2), k, rename = c(Age = "AGE"), info = paste("merged", kk))
    expect_null(r$chk$case_clash)
  }
})

# ---- D3: lazy compare (two versions of a duckdb / Arrow table, by key) ----
# Known deviation (decision 7, D2's): number text can read "1e+05" in R and "100000" in duckdb, so `old` and `new`
# of a numeric column are compared after as.numeric(). A lazy card has no order: the twins compare rows sorted. The
# repeated-key sample is the first 5 repeated keys in sorted order (numbers by value, text by C-locale bytes, NA
# last) in both twins, so it is compared in order.

# Rows as plain, comparable values: stk_norm() with every number a double, and the text of a numeric column's
# changed values read back as a number (so "1e+05" and "100000" agree).
cmp_norm <- function(df, num_cols = character(0)) {
  df <- as.data.frame(dplyr::collect(df), stringsAsFactors = FALSE)
  if (all(c("column", "old", "new") %in% names(df))) {
    hit <- df$column %in% num_cols
    for (side in c("old", "new")) {
      v <- df[[side]]
      v[hit] <- as.character(suppressWarnings(as.numeric(v[hit])))
      df[[side]] <- v
    }
  }
  for (cn in names(df)) if (is.integer(df[[cn]])) df[[cn]] <- as.numeric(df[[cn]])
  stk_norm(df)
}

# The repeated-key sample as plain values, in its order
cmp_sample <- function(s) {
  if (!length(s)) return(list())
  keys <- vapply(s, function(k) paste(vapply(k, function(v) {
    if (inherits(v, "POSIXct")) v <- as.numeric(v)
    if (is.factor(v)) v <- as.character(v)
    if (is.integer(v)) v <- as.numeric(v)
    if (is.na(v)) "<NA>" else as.character(v)
  }, ""), collapse = "|"), "")
  unname(keys)
}

# The lazy compare of `old` and `new` (as `kinds`) against the in-memory compare of the data frames: the plan, every
# summary field and the rows of the three cards; the lazy code of each card parses and rebuilds the card.
cmp_expect_same <- function(old, new, by, kinds, info = "") {
  objs <- stk_objs(list(old_t = old, new_t = new), kinds)
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  mp <- sv_compare_plan(old, new, by, "old_t", "new_t")
  mr <- sv_compare_rows(old, new, mp)
  lp <- sv_compare_plan(objs$old_t, objs$new_t, by, "old_t", "new_t", con_env = e)
  expect_true(isTRUE(lp$lazy), info = info)
  strip <- function(p) {
    p$lazy <- NULL
    p$compared <- lapply(p$compared, function(cc) cc[setdiff(names(cc), c("tz_text_old", "tz_text_new"))])
    p$keys <- lapply(p$keys, function(k) k[setdiff(names(k), c("tz_text_old", "tz_text_new"))])
    p
  }
  expect_equal(strip(lp), strip(mp), info = info)
  ls <- sv_lazy_compare(objs$old_t, objs$new_t, lp, e)
  ms <- mr$summary
  expect_setequal(names(ls), names(ms))
  for (f in setdiff(names(ms), "repeated_sample")) {
    expect_equal(ls[[f]], ms[[f]], tolerance = 1e-12, info = paste(info, f))
  }
  expect_equal(cmp_sample(ls$repeated_sample), cmp_sample(ms$repeated_sample), info = paste(info, "sample"))
  num_cols <- vapply(Filter(function(cc) identical(cc$kind, "numeric"), mp$compared), function(cc) cc$name, "")
  kinds_na <- ifelse(kinds == "df", NA_character_, kinds)
  for (op in c("compare_added", "compare_removed", "compare_changed")) {
    want <- cmp_norm(mr[[sub("^compare_", "", op)]], num_cols)
    tb <- sv_lazy_compare(objs$old_t, objs$new_t, lp, e, op)
    expect_s3_class(tb, "tbl_duckdb_connection")
    expect_true(is.function(attr(tb, "sv_cleanup")), info = paste(info, op))
    expect_equal(cmp_norm(tb, num_cols), want, ignore_attr = TRUE, info = paste(info, op))
    sv_lazy_release(tb, e)
    code <- sv_compare_code(lp, c("old_t", "new_t"), kinds_na, op)
    expect_identical(code$kind, "duckdb")
    expect_parses(code$code, label = paste(info, op))
    env <- list2env(objs, parent = globalenv())
    got <- eval(parse(text = code$code), env)
    expect_equal(cmp_norm(got, num_cols), want, ignore_attr = TRUE, info = paste(info, op, "code"))
  }
  invisible(list(lazy = ls, mem = ms, plan = lp))
}

cmp_old <- function() {
  data.frame(
    id = c(1L, 2L, 3L, 4L, 5L, 6L, 7L, 7L),
    sev = c("MILD", "MILD", "SEVERE", "MILD", "MODERATE", "MILD", "MILD", "MILD"),
    dose = c(1, 2.5, NA, 4, 5, 6, 7, 8),
    n = 1:8,
    ok = c(TRUE, FALSE, TRUE, NA, TRUE, TRUE, FALSE, FALSE),
    d = as.Date("2024-01-01") + 0:7,
    arm = factor(c("A", "B", "A", "B", "A", "B", "A", "B")),
    tc = 1:8,
    gone = 11:18,
    stringsAsFactors = FALSE)
}

cmp_new <- function() {
  data.frame(
    id = c(2L, 3L, 4L, 5L, 6L, 8L, 9L, 7L),
    sev = c("MODERATE", "SEVERE", "MILD", "MODERATE", "MILD", "MILD", "SEVERE", "MILD"),
    dose = c(2.5, 3, 4, 5, 6, 1, 2, 7),
    n = c(2, 3, 4, 50, 6, 8, 9, 7),
    ok = c(FALSE, TRUE, NA, FALSE, TRUE, TRUE, FALSE, FALSE),
    d = as.Date("2024-01-01") + c(1, 2, 3, 9, 5, 6, 7, 6),
    arm = c("B", "A", "B", "A", "A", "B", "A", "B"),
    tc = as.character(1:8),
    extra = letters[1:8],
    stringsAsFactors = FALSE)
}

test_that("lazy compare equals in-memory compare", {
  skip_on_cran()
  for (kinds in list(c("duckdb", "duckdb"), c("arrow", "arrow"), c("df", "duckdb"), c("arrow", "df"))) {
    info <- paste(kinds, collapse = "/")
    r <- cmp_expect_same(cmp_old(), cmp_new(), "id", kinds, info)
    # the fixture really exercises the counts
    expect_equal(r$lazy$added, 2L, info = info)
    expect_equal(r$lazy$removed, 1L, info = info)
    expect_gt(r$lazy$changed, 0L)
    expect_equal(r$lazy$repeated_keys, 1L, info = info)
    expect_equal(r$lazy$type_changed, list(list(column = "tc", old = "int", new = "chr")), info = info)
  }
})

test_that("lazy NaN agrees", {
  skip_on_cran()
  old <- data.frame(id = 1:6, x = c(NA, NaN, NA, NA, NaN, 2))
  new <- data.frame(id = 1:6, x = c(NA, NaN, NaN, 1, 1, 2))
  for (kinds in list(c("duckdb", "duckdb"), c("arrow", "arrow"))) {
    info <- paste(kinds, collapse = "/")
    r <- cmp_expect_same(old, new, "id", kinds, info)
    # NaN or NA in both is the same; NaN or NA against 1 is a change; the text of a missing value is NA
    expect_equal(r$lazy$changed, 2L, info = info)
    expect_equal(r$lazy$same, 4L, info = info)
    objs <- stk_objs(list(o = old, n = new), kinds)
    e <- sv_lazy_env()
    withr::defer(sv_lazy_close(e))
    plan <- sv_compare_plan(objs$o, objs$n, "id", "o", "n", con_env = e)
    ch <- as.data.frame(dplyr::collect(sv_lazy_compare(objs$o, objs$n, plan, e, "compare_changed")))
    ch <- ch[order(ch$id), ]
    expect_equal(as.numeric(ch$id), c(4, 5), info = info)
    expect_true(all(is.na(ch$old)), info = info)
    expect_equal(ch$new, c("1", "1"), info = info)
  }
})

test_that("lazy keys: NA, repeats and differing kinds", {
  skip_on_cran()
  # NA on both sides of a key: the rows match (as the join check), never one added plus one removed
  r <- cmp_expect_same(data.frame(k = c(1L, NA, 3L), v = c("a", "b", "c")),
                       data.frame(k = c(1L, NA, 4L), v = c("a", "z", "d")), "k", c("duckdb", "duckdb"), "NA key")
  expect_equal(r$lazy[c("added", "removed", "changed", "same")], list(added = 1L, removed = 1L, changed = 1L, same = 1L))
  # a key repeated in new only: in no card and no count; both identities hold
  r <- cmp_expect_same(data.frame(k = c(7, 1, 2), v = 1:3),
                       data.frame(k = c(7, 7, 1, 2, 3), v = c(9L, 8L, 1L, 5L, 4L)), "k", c("duckdb", "duckdb"), "repeat new")
  s <- r$lazy
  expect_equal(s[c("repeated_keys", "repeated_rows_old", "repeated_rows_new")],
               list(repeated_keys = 1L, repeated_rows_old = 1L, repeated_rows_new = 2L))
  expect_equal(s$n_old, s$removed + s$changed + s$same + s$repeated_rows_old)
  expect_equal(s$n_new, s$added + s$changed + s$same + s$repeated_rows_new)
  expect_equal(cmp_sample(s$repeated_sample), "7")
  # and repeated in old only
  r <- cmp_expect_same(data.frame(k = c(7, 7, 1, 2), v = 1:4),
                       data.frame(k = c(7, 1, 2, 3), v = c(9L, 3L, 5L, 4L)), "k", c("duckdb", "duckdb"), "repeat old")
  expect_equal(r$lazy$repeated_rows_old, 2L)
  expect_equal(r$lazy$repeated_rows_new, 1L)
  # keys of differing kinds join on text; the `_changed` key takes new's values and type
  old <- data.frame(USUBJID = c("S1", "S2", "S4"), AESEQ = c(1L, 2L, 1L), v = c("a", "b", "q"))
  new <- data.frame(USUBJID = c("S1", "S3", "S4"), AESEQ = c("1", "1", "1"), v = c("z", "c", "q"))
  r <- cmp_expect_same(old, new, c("USUBJID", "AESEQ"), c("duckdb", "duckdb"), "text key")
  expect_true(isTRUE(r$plan$keys[[2]]$text))
  expect_equal(r$lazy[c("added", "removed", "changed", "same")], list(added = 1L, removed = 1L, changed = 1L, same = 1L))
  objs <- stk_objs(list(o = old, n = new), c("duckdb", "duckdb"))
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  ch <- dplyr::collect(sv_lazy_compare(objs$o, objs$n, r$plan, e, "compare_changed"))
  expect_type(ch$AESEQ, "character")
  expect_identical(names(ch), c("USUBJID", "AESEQ", "column", "old", "new"))
  ad <- dplyr::collect(sv_lazy_compare(objs$o, objs$n, r$plan, e, "compare_added"))
  expect_identical(names(ad), names(new))
})

test_that("compare: a numeric key against a text key matches in duckdb as in memory", {
  skip_on_cran()
  old <- data.frame(id = c(1, 2, 100000, 1e6, 0.5, 2.25, NA), v = 1:7)
  new <- data.frame(id = c("1", "2", "100000", "1000000", "0.5", "2.25", NA), v = c(1L, 2L, 9L, 4L, 5L, 6L, 7L),
                    stringsAsFactors = FALSE)
  for (kinds in list(c("duckdb", "duckdb"), c("arrow", "arrow"), c(NA_character_, "duckdb"))) {
    kk <- ifelse(is.na(kinds), "df", kinds)
    r <- cmp_expect_same(old, new, "id", kk, paste("numeric against text key", paste(kk, collapse = "/")))
    expect_true(isTRUE(r$plan$keys[[1]]$text))
    expect_equal(r$lazy[c("added", "removed", "changed", "same")], list(added = 0L, removed = 0L, changed = 1L, same = 6L))
    expect_equal(r$mem[c("added", "removed", "changed", "same")], r$lazy[c("added", "removed", "changed", "same")])
  }
})

test_that("the repeated-key sample is the first 5 repeated keys in sorted order", {
  skip_on_cran()
  both <- list(c("duckdb", "duckdb"), c("arrow", "arrow"))
  # 8 repeated numeric keys, first seen out of order, one of them NA (sorted last); the sample is the 5 smallest
  old <- data.frame(k = c(9, 9, 3, 3, 7, 7, NA, NA, 5, 5, 2, 2, 4), v = 1:13)
  new <- data.frame(k = c(8, 8, 1, 1, 4, 6), v = 1:6)
  mem <- sv_compare_rows(old, new, sv_compare_plan(old, new, "k"))$summary
  expect_equal(mem$repeated_keys, 8L)
  expect_identical(cmp_sample(mem$repeated_sample), c("1", "2", "3", "5", "7"))
  for (kinds in both) cmp_expect_same(old, new, "k", kinds, paste("numeric", paste(kinds, collapse = "/")))
  # a two-column key: text by C-locale bytes (capitals first), then the number, NA last
  old <- data.frame(id = c("b", "b", "B", "B", "a", "a", "a", "a", "Z", "Z", "s1", "s1"),
                    seq = c(2L, 2L, 1L, 1L, NA, NA, 1L, 1L, 3L, 3L, 1L, 1L), v = 1:12)
  new <- data.frame(id = c("a", "q"), seq = c(1L, 1L), v = c(5L, 0L))
  mem <- sv_compare_rows(old, new, sv_compare_plan(old, new, c("id", "seq")))$summary
  expect_identical(cmp_sample(mem$repeated_sample), c("B|1", "Z|3", "a|1", "a|<NA>", "b|2"))
  for (kinds in both) cmp_expect_same(old, new, c("id", "seq"), kinds, paste("two keys", paste(kinds, collapse = "/")))
  # keys of differing kinds join on text, so they sort as text ("10" before "2")
  old <- data.frame(k = c(10L, 10L, 2L, 2L, 3L, 3L, 1L, 1L, 20L, 20L, 5L, 5L), v = 1:12)
  new <- data.frame(k = c("1", "4"), v = c(1L, 0L))
  mem <- sv_compare_rows(old, new, sv_compare_plan(old, new, "k"))$summary
  expect_identical(cmp_sample(mem$repeated_sample), c("1", "10", "2", "20", "3"))
  for (kinds in both) cmp_expect_same(old, new, "k", kinds, paste("text key", paste(kinds, collapse = "/")))
  # a factor key sorts by its text, not by its levels
  lv <- rev(letters[1:6])
  old <- data.frame(k = factor(c("c", "c", "a", "a", "f", "f", "b", "b", "e", "e", "d", "d"), levels = lv), v = 1:12)
  new <- data.frame(k = factor(c("a", "b"), levels = lv), v = c(1L, 0L))
  mem <- sv_compare_rows(old, new, sv_compare_plan(old, new, "k"))$summary
  expect_identical(cmp_sample(mem$repeated_sample), c("a", "b", "c", "d", "e"))
  for (kinds in both) cmp_expect_same(old, new, "k", kinds, paste("factor", paste(kinds, collapse = "/")))
})

test_that("date-times become text in their zone", {
  skip_on_cran()
  t1 <- as.POSIXct("2024-01-01 10:00:00", tz = "Asia/Singapore") + c(0, 3600, 7200)
  old <- data.frame(id = 1:3, t = t1)
  new <- data.frame(id = 1:3, t = t1 + c(60, 0, -3600))
  mem <- sv_compare_rows(old, new, sv_compare_plan(old, new, "id"))$changed
  expect_equal(mem$old, c("2024-01-01 10:00:00", "2024-01-01 12:00:00"))
  for (kinds in list(c("arrow", "arrow"), c("arrow", "df"))) {
    info <- paste(kinds, collapse = "/")
    r <- cmp_expect_same(old, new, "id", kinds, info)
    cc <- r$plan$compared[[1]]
    expect_identical(cc$zone_old, "Asia/Singapore")
    expect_false(is.na(cc$tz_text_old))
    expect_identical(cc$tz_text_old, sv_stack_show(sv_stack_lazy_cast("t.old", "dttm", "chr", "Asia/Singapore")))
    objs <- stk_objs(list(o = old, n = new), kinds)
    e <- sv_lazy_env()
    withr::defer(sv_lazy_close(e))
    plan <- sv_compare_plan(objs$o, objs$n, "id", "o", "n", con_env = e)
    ch <- as.data.frame(dplyr::collect(sv_lazy_compare(objs$o, objs$n, plan, e, "compare_changed")))
    ch <- ch[order(ch$id), ]
    expect_identical(ch$old, mem$old, info = info)
    expect_identical(ch$new, mem$new, info = info)
  }
  # an in-memory plan has no tz_text (keys included), so both plans have one shape
  p <- sv_compare_plan(old, new, "id")
  expect_true(is.na(p$compared[[1]]$tz_text_old))
  expect_true(all(c("tz_text_old", "tz_text_new") %in% names(p$keys[[1]])))
})

test_that("lazy compare is never collected", {
  skip_on_cran()
  stk_need("duckdb")
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  con <- sv_lazy_con(e)
  n <- 3000L
  a <- data.frame(id = seq_len(n), v = as.character(seq_len(n)), x = seq_len(n) / 2)
  b <- data.frame(id = seq_len(n) + 100L, v = as.character(seq_len(n) + 100L), x = (seq_len(n) + 100L) / 2)
  b$x[1:10] <- 0
  DBI::dbWriteTable(con, "ca", a)
  DBI::dbWriteTable(con, "cb", b)
  ta <- dplyr::tbl(con, "ca")
  tb <- dplyr::tbl(con, "cb")
  sizes <- integer(0)
  real_collect <- dplyr::collect
  testthat::local_mocked_bindings(
    collect = function(x, ...) {
      out <- real_collect(x, ...)
      if (is.data.frame(out)) sizes <<- c(sizes, nrow(out))
      out
    },
    .package = "dplyr"
  )
  plan <- sv_compare_plan(ta, tb, "id", "ca", "cb", con_env = e)
  s <- sv_lazy_compare(ta, tb, plan, e)
  expect_equal(s[c("n_old", "n_new", "added", "removed", "changed", "same")],
               list(n_old = n, n_new = n, added = 100L, removed = 100L, changed = 10L, same = n - 110L))
  expect_equal(s$per_column, c(v = 0L, x = 10L))
  expect_equal(s$changed_values, 10L)
  # the three cards through the card builder: each keeps a recipe, its rows are never collected whole
  store <- sv_card_store(sv_normalize_cards(list(ca = ta, cb = tb)))
  want <- c(compare_added = 100, compare_removed = 100, compare_changed = 10)
  for (op in names(want)) {
    card <- sv_derive_card(list(op = op, inputs = list("ca", "cb"), args = list(by = "id")), store, e)
    expect_true(isTRUE(card$is_lazy))
    expect_identical(card$derived$op, op)
    expect_s3_class(card$source, "sv_derived_source")
    expect_equal(card$dims[1], want[[op]])
  }
  # sv_compare() is lazy in, lazy out (and suggests the key from a preview)
  r <- sv_compare(ta, tb)
  expect_identical(r$by, "id")
  expect_s3_class(r$added, "tbl_duckdb_connection")
  expect_equal(as.numeric(dplyr::pull(dplyr::count(r$changed), "n")), 10)
  expect_equal(r$n_added, 100L)
  expect_lt(max(sizes, 0L), 100L)
})

test_that("compare: two duckdb connections are refused", {
  stk_need("duckdb")
  c1 <- DBI::dbConnect(duckdb::duckdb())
  c2 <- DBI::dbConnect(duckdb::duckdb())
  withr::defer({ DBI::dbDisconnect(c1, shutdown = TRUE); DBI::dbDisconnect(c2, shutdown = TRUE) })
  DBI::dbWriteTable(c1, "a", data.frame(id = 1:2, v = 1:2))
  DBI::dbWriteTable(c2, "b", data.frame(id = 1:2, v = 3:4))
  a <- dplyr::tbl(c1, "a")
  b <- dplyr::tbl(c2, "b")
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  expect_error(sv_compare_plan(a, b, "id", "a", "b", con_env = e), class = "sv_lazy_cross_con")
  expect_error(sv_compare_plan(a, b, "id", "a", "b", con_env = e),
               "These tables are on different duckdb connections; compare unavailable.", fixed = TRUE)
  expect_error(sv_compare(a, b, by = "id"), class = "sv_lazy_cross_con")
  plan <- sv_compare_plan(data.frame(id = 1:2, v = 1:2), data.frame(id = 1:2, v = 3:4), "id")
  expect_error(sv_lazy_compare(a, b, plan, e), class = "sv_lazy_cross_con")
  expect_error(sv_lazy_compare(a, b, plan, e, "compare_changed"), class = "sv_lazy_cross_con")
  # the stack keeps its own word
  expect_error(sv_lazy_place_n(list(a = a, b = b), e), "stack unavailable", fixed = TRUE)
})

test_that("zero-row lazy version", {
  skip_on_cran()
  k <- c("duckdb", "duckdb")
  # a zero-row old: every new row is added
  r <- cmp_expect_same(data.frame(id = integer(0), v = character(0)),
                       data.frame(id = 1:2, v = c("a", "b")), "id", k, "zero old")
  expect_equal(r$lazy[c("n_old", "added", "removed", "changed", "same")],
               list(n_old = 0L, added = 2L, removed = 0L, changed = 0L, same = 0L))
  # a zero-row new: every old row is removed
  r <- cmp_expect_same(data.frame(id = 1:2, v = c("a", "b")),
                       data.frame(id = integer(0), v = character(0)), "id", k, "zero new")
  expect_equal(r$lazy$removed, 2L)
  # identical versions: all the same
  same <- data.frame(id = 1:4, v = c("a", "b", NA, "d"), x = c(1, NaN, NA, 4))
  r <- cmp_expect_same(same, same, "id", k, "identical")
  expect_equal(r$lazy$same, 4L)
  expect_equal(r$lazy$changed_values, 0L)
  # a factor against the same values as character: compared, not type changed, no changed rows
  r <- cmp_expect_same(data.frame(id = 1:3, f = factor(c("a", "b", "c"))),
                       data.frame(id = 1:3, f = c("a", "b", "c")), "id", k, "factor")
  expect_identical(r$lazy$compared, "f")
  expect_length(r$lazy$type_changed, 0L)
  expect_equal(r$lazy$changed, 0L)
  # no compared column: `_changed` is zero rows with the key, column, old and new
  r <- cmp_expect_same(data.frame(id = 1:3), data.frame(id = 2:4), "id", k, "no compared")
  expect_length(r$lazy$compared, 0L)
  expect_equal(r$lazy$per_column, stats::setNames(integer(0), character(0)))
})

test_that("compare_request answers a lazy card from queries and matches the in-memory reply", {
  skip_on_cran()
  stk_need("duckdb")
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  con <- sv_lazy_con(e)
  n <- 3000L
  a <- data.frame(id = seq_len(n), v = as.character(seq_len(n)), x = seq_len(n) / 2)
  b <- data.frame(id = seq_len(n) + 100L, v = as.character(seq_len(n) + 100L), x = (seq_len(n) + 100L) / 2)
  b$x[1:10] <- 0
  DBI::dbWriteTable(con, "ca", a)
  DBI::dbWriteTable(con, "cb", b)
  ta <- dplyr::tbl(con, "ca")
  tb <- dplyr::tbl(con, "cb")
  reply <- function(app, old, new) {
    out <- NULL
    shiny::testServer(app, {
      session$setInputs(compare_request = list(id = "z1", old = old, new = new, by = list("id")))
      m <- Filter(function(z) identical(z$type, "sideview_compare"), session$userData$custom_messages)
      out <<- m[[length(m)]]$message
    })
    out
  }
  want <- reply(sideview(ca = a, cb = b, run = FALSE), "ca", "cb")
  expect_null(want$error)
  sizes <- integer(0)
  real_collect <- dplyr::collect
  testthat::local_mocked_bindings(
    collect = function(x, ...) {
      out <- real_collect(x, ...)
      if (is.data.frame(out)) sizes <<- c(sizes, nrow(out))
      out
    },
    .package = "dplyr"
  )
  fields <- c("by", "n_old", "n_new", "added", "removed", "changed", "same", "repeated_keys", "per_column",
              "changed_values", "compared", "text", "open")
  for (app in list(sideview(ca = ta, cb = tb, run = FALSE),   # both lazy
                   sideview(ca = a, cb = tb, run = FALSE))) { # a data frame and a lazy card
    r <- reply(app, "ca", "cb")
    expect_null(r$error)
    expect_equal(r[fields], want[fields])
    expect_length(r$code_preview, 3L)
    for (cd in r$code_preview) {
      expect_true(is.character(cd) && length(cd) == 1L)
      expect_false(inherits(try(parse(text = cd), silent = TRUE), "try-error"))
    }
  }
  # the lazy code is the duckdb form, and no whole table came back (previews and samples only)
  r <- reply(sideview(ca = ta, cb = tb, run = FALSE), "ca", "cb")
  expect_match(r$code_preview$added, "duckdb|copy_to|to_duckdb|ca", ignore.case = TRUE)
  expect_true(length(sizes) > 0L)
  expect_lt(max(sizes), n)
})

test_that("compare: lazy cards refuse clashing names and list what is not compared", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("arrow")
  clash <- data.frame(id = 1:2, score = c(1, 2), score.old = c(100, 200))
  keyed <- data.frame(new = 1:2, v = c("a", "b"))
  lst <- data.frame(id = 1:2, v = 1:2); lst$l <- list(c(1, 2), 3)
  lst2 <- lst; lst2$l <- list(c(1, 2), 4)
  for (kinds in list(c("duckdb", "duckdb"), c("arrow", "arrow"))) {
    info <- paste(kinds, collapse = "/")
    objs <- stk_objs(list(o = clash, n = clash), kinds)
    expect_error(sv_compare(objs$o, objs$n, by = "id"), "Rename column score.old", fixed = TRUE, info = info)
    objs <- stk_objs(list(o = keyed, n = keyed), kinds)
    expect_error(sv_compare(objs$o, objs$n, by = "new"), "Column new cannot be a key", fixed = TRUE, info = info)
    r <- cmp_expect_same(lst, lst2, "id", kinds, info)
    expect_equal(r$lazy$not_compared, "l", info = info)
    expect_equal(r$lazy$compared, "v", info = info)
  }
})

# The lazy twin of sv_rule_check(): every case of test-rules.R, plus the `seen`
# corners (Date, all missing, no rows), over duckdb and arrow.
rule_cases <- function() {
  d <- data.frame(
    USUBJID = c("1", "1", "2", NA, NA),
    AGE = c(30, 999, NA, 40, 40),
    SEX = c("M", "Mlae", "F", NA, "M"),
    D = as.Date(c("2024-01-01", "2025-06-01", NA, "2023-12-31", "2024-03-03")),
    stringsAsFactors = FALSE
  )
  both <- data.frame(a = c(NA, 1, NA), b = c(NA, NA, 2))
  big <- data.frame(v = as.character(seq_len(51)))
  big50 <- data.frame(v = as.character(seq_len(50)))
  num <- data.frame(v = c(10, 9, 100, NA))
  int <- data.frame(v = c(3L, 1L, NA, 3L))
  all_na_chr <- data.frame(v = c(NA_character_, NA))
  all_na_num <- data.frame(v = c(NA_real_, NA))
  all_na_lgl <- data.frame(v = c(NA, NA))
  no_rows <- data.frame(v = numeric(0))
  r <- function(...) list(...)
  list(
    list(d, "AGE", r(kind = "range", left = 0, right = 150)),
    list(d, "AGE", r(kind = "range", left = 35, right = NULL)),
    list(d, "AGE", r(kind = "range", left = NULL, right = 100)),
    list(d, "AGE", r(kind = "range", left = NULL, right = NULL)),
    list(d, "D", r(kind = "range", left = "2024-01-01", right = "2024-12-31")),
    list(d, "SEX", r(kind = "in_set", set = c("M", "F"))),
    list(d, "AGE", r(kind = "in_set", set = c(30, 40))),
    list(d, "AGE", r(kind = "in_set", set = numeric(0))),
    list(d, "D", r(kind = "in_set", set = c("2024-01-01", "2023-12-31"))),
    list(d, c("AGE", "SEX"), r(kind = "not_null")),
    list(both, c("a", "b"), r(kind = "not_null")),
    list(d, "USUBJID", r(kind = "distinct")),
    list(d, c("USUBJID", "SEX"), r(kind = "distinct")),
    list(d, "SEX", r(kind = "not_null"), TRUE),
    list(d, "SEX", r(kind = "not_null"), FALSE),
    list(d, "D", r(kind = "not_null"), TRUE),
    list(d, "AGE", r(kind = "not_null"), TRUE),
    list(big, "v", r(kind = "not_null"), TRUE),
    list(big50, "v", r(kind = "not_null"), TRUE),
    list(num, "v", r(kind = "not_null"), TRUE),
    list(int, "v", r(kind = "not_null"), TRUE),
    list(all_na_chr, "v", r(kind = "not_null"), TRUE),
    list(all_na_num, "v", r(kind = "not_null"), TRUE),
    list(all_na_lgl, "v", r(kind = "not_null"), TRUE),
    list(no_rows, "v", r(kind = "not_null"), TRUE),
    list(no_rows, "v", r(kind = "distinct"), TRUE),
    list(no_rows, "v", r(kind = "range", left = 0, right = 1), TRUE)
  )
}

test_that("lazy rule checks equal the in-memory ones (duckdb and arrow)", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  for (i in seq_along(rule_cases())) {
    cs <- rule_cases()[[i]]
    df <- cs[[1]]
    seen <- length(cs) > 3L && isTRUE(cs[[4]])
    want <- sv_rule_check(df, cs[[2]], cs[[3]], seen = seen)
    nm <- paste0("rc", i)
    DBI::dbWriteTable(con, nm, df)
    expect_equal(sv_lazy_rule_check(dplyr::tbl(con, nm), cs[[2]], cs[[3]], seen = seen, con_env = e),
                 want, tolerance = 1e-12, label = paste("duckdb case", i))
    expect_equal(sv_lazy_rule_check(arrow::arrow_table(df), cs[[2]], cs[[3]], seen = seen, con_env = e),
                 want, tolerance = 1e-12, label = paste("arrow case", i))
  }
  # a shared connection is left empty of Arrow views; the user's tables stay
  expect_length(setdiff(DBI::dbListTables(e$con), character(0)), 0L)
  # no connection given: a private one is opened and closed
  d <- rule_cases()[[1]][[1]]
  expect_equal(sv_lazy_rule_check(arrow::arrow_table(d), "AGE", list(kind = "range", left = 0, right = 150)),
               sv_rule_check(d, "AGE", list(kind = "range", left = 0, right = 150)))
})

test_that("lazy rule checks fail like the in-memory ones", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  d <- rule_cases()[[1]][[1]]
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  for (src in list(arrow::arrow_table(d))) {
    expect_error(sv_lazy_rule_check(src, "AGE", list(kind = "bogus"), con_env = e), "Unknown rule kind")
    expect_error(sv_lazy_rule_check(src, "NOPE", list(kind = "not_null"), con_env = e), "NOPE")
    expect_error(sv_lazy_rule_check(src, "SEX", list(kind = "range", left = 0, right = 1), con_env = e),
                 "numeric or Date")
  }
})

test_that("sv_lazy_spec_check matches sv_spec_check on duckdb and arrow", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("metacore")
  skip_if_not_installed("metatools")
  skip_if_not_installed("readxl")
  skip_on_cran()
  s <- suppressWarnings(sv_spec(metacore::metacore_example("p21_mock.xlsx")))
  dm <- sv_spec_dm(s$metacore)
  key <- sv_spec_keys_of(s$metacore, "DM")
  cases <- list(
    clean = dm,
    bad_sex = within(dm, SEX[2] <- "Z"),
    na_empty = within(dm, { RACE[1] <- NA; RACE[2] <- ""; SEX[3] <- NA; SEX[4] <- "" }),
    num_in_text = within(dm, { SEX <- as.numeric(seq_along(SEX)); RACE[1] <- NA }),
    dup_key = rbind(dm, dm[1, ]),
    dup_key_na = { x <- rbind(dm, dm); x[[key[2]]][1:2] <- NA; x },
    dropped_key = dm[setdiff(names(dm), key[1])],
    extra_col = cbind(dm, ZZ = 1),
    no_rows = dm[0, ],
    many_bad = { x <- dm[rep(seq_len(nrow(dm)), 8), ]; x$USUBJID <- paste0("S-", seq_len(nrow(x)))
                 x$SEX <- sprintf("bad%02d", seq_len(nrow(x))); x }
  )
  for (nm in names(cases)) {
    d <- cases[[nm]]
    want <- sv_spec_check(d, s, "DM")
    if (nm == "many_bad") {
      e_sex <- Filter(function(e) e$variable == "SEX", want$ct)[[1]]
      expect_length(e_sex$bad_values, 20L)
      expect_identical(e_sex$n_bad_values, nrow(d))
    }
    con <- DBI::dbConnect(duckdb::duckdb())
    DBI::dbWriteTable(con, "v", d)
    expect_equal(sv_lazy_spec_check(dplyr::tbl(con, "v"), s, "DM"), want,
                 tolerance = 1e-12, label = paste("duckdb", nm))
    DBI::dbDisconnect(con, shutdown = TRUE)
    if (requireNamespace("arrow", quietly = TRUE)) {
      e <- sv_lazy_env()
      expect_equal(sv_lazy_spec_check(arrow::arrow_table(d), s, "DM", con_env = e), want,
                   tolerance = 1e-12, label = paste("arrow", nm))
      expect_equal(sv_lazy_spec_check(arrow::arrow_table(d), s, "DM"), want,
                   tolerance = 1e-12, label = paste("arrow own env", nm))
      sv_lazy_close(e)
    }
  }
  expect_error(sv_lazy_spec_check(dm, s, "NOPE"), "one dataset in the spec")
})

test_that("the generated duckdb join keeps the rows the key check counts", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  left <- data.frame(k = c(1, 2, NA))
  right <- data.frame(k = c(1, NA, NA))
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "l", left)
  DBI::dbWriteTable(con, "r", right)
  meta <- jsonlite::toJSON(list(l = list(lazy = "duckdb", codeRef = 'dplyr::tbl(con, "l")'),
                                r = list(lazy = "duckdb", codeRef = 'dplyr::tbl(con, "r")')),
                           auto_unbox = TRUE)
  d <- sv_lazy_join_diagnostics(dplyr::tbl(con, "l"), dplyr::tbl(con, "r"), "k")
  for (type in c("inner_join", "left_join", "full_join")) {
    code <- run_pipeline_js(sprintf(
      "const p = new P.Pipeline(); p.setPipe('|>'); p.setTables(%s);
       p.addJoinKey('l', 'r', 'k', 'k', '%s'); out = p.compose();", meta, type))
    got <- eval(parse(text = code), list2env(list(con = con), parent = globalenv()))
    expect_identical(nrow(got), as.integer(d$rows[[type]]), label = type)
    expect_identical(nrow(got), nrow(getExportedValue("dplyr", type)(left, right, by = "k")), label = type)
  }
})

# ---- "Missing keys never match" ----

test_that("lazy join diagnostics with NA keys equal in-memory under \"na\" and \"never\"", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  fx <- lazy_fixture()
  x <- data.frame(k = c(1, 2, NA, NA, 3), g = c("a", NA, "a", NA, "c"), stringsAsFactors = FALSE)
  y <- data.frame(k = c(1, NA, NA, NA, 4), g = c("a", NA, "a", "b", "d"), stringsAsFactors = FALSE)
  combos <- join_combos()
  for (by in list("k", c("k", "g"))) {
    for (na in c("na", "never")) {
      want <- sv_join_diagnostics(x, y, by, x_name = "left", y_name = "right", na_matches = na)
      for (i in seq_len(nrow(combos))) {
        got <- sv_join_diagnostics(join_side(x, combos$x[i], fx$con, "jx"), join_side(y, combos$y[i], fx$con, "jy"),
                                   by, x_name = "left", y_name = "right", na_matches = na)
        expect_equal(got, want, tolerance = 1e-12,
                     label = paste(na, paste(by, collapse = ","), combos$x[i], "x", combos$y[i]))
      }
    }
  }
})

test_that("NaN keys on duckdb and arrow: the check counts what the written join does, and says so", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  fx <- lazy_fixture()
  x <- data.frame(k = c(1, NA, NaN), a = 1:3)
  y <- data.frame(k = c(1, NA, NaN), b = 1:3)
  note <- "Some key values are NaN. duckdb and Arrow match NaN to NaN even with na_matches = \"never\"."
  want_na <- sv_join_diagnostics(x, y, "k")
  for (kind in c("duckdb", "arrow")) {
    lx <- join_side(x, kind, fx$con, "nx")
    ly <- join_side(y, kind, fx$con, "ny")
    # parquet-like storage: duckdb must really hold a NaN, not a NULL
    on <- sv_join_diagnostics(lx, ly, "k", na_matches = "never")
    off <- sv_join_diagnostics(lx, ly, "k")
    expect_equal(off, want_na, tolerance = 1e-12, label = kind)
    expect_equal(off$rows$inner_join, 3, info = kind)
    expect_equal(on$rows$inner_join, 2, info = kind)
    expect_equal(c(on$na_x, on$na_y), c(2, 2), info = kind)
    expect_true(note %in% on$warnings, info = kind)
    expect_false(note %in% off$warnings, info = kind)
    for (type in c("inner_join", "left_join", "full_join")) {
      for (na in c("na", "never")) {
        got <- dplyr::collect(getExportedValue("dplyr", type)(lx, ly, by = "k", na_matches = na))
        expect_equal(nrow(got), (if (na == "na") off else on)$rows[[type]], info = paste(kind, type, na))
      }
    }
    # unmatched rows follow the same matching
    for (na in c("na", "never")) {
      args <- list(by = list(list(x = "k", y = "k")), side = "x", na_never = na == "never")
      rows <- dplyr::collect(sv_derive_rows("unmatched", list(x = lx, y = ly), args))
      d <- if (na == "na") off else on
      expect_equal(nrow(rows), d$n_x - d$matched_x, info = paste(kind, na))
    }
  }
  # no NaN key: no warning, whatever the flag
  plain <- data.frame(k = c(1, NA))
  d <- sv_join_diagnostics(join_side(plain, "duckdb", fx$con, "nx"), plain, "k", na_matches = "never")
  expect_false(note %in% d$warnings)
})

test_that("a lazy card does not share a cached count between filters that differ in their options", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "opt", data.frame(s = c("a", NA, "", "x"), n = c(1, NA, Inf, 4)))
  tbl <- dplyr::tbl(con, "opt")
  cache <- new.env(parent = emptyenv())
  total <- function(col, ...) {
    sv_lazy_rows_window(tbl, list(filter = list(col = col, op = "is_na", val = "", ...)), cache)$total
  }
  expect_equal(total("s"), 1)
  expect_equal(total("s", blank = TRUE), 2)
  expect_equal(total("s", sentinels = "x"), 2)
  expect_equal(total("s", sentinels = "a, x"), 3)
  expect_equal(total("n"), 1)
  expect_equal(total("n", inf = TRUE), 2)
  expect_equal(total("n", sentinels = "4"), 2)
  expect_error(total("n", blank = TRUE), class = "sv_filter_refused")
})

test_that("a sentinel matches no date-time, on a lazy card as in memory", {
  skip_if_not_installed("duckdb")
  df <- data.frame(t = as.POSIXct(c("2024-01-01 10:00:00", NA), tz = "UTC"))
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "dt", df)
  req <- list(filter = list(col = "t", op = "is_na", val = "", sentinels = "2024-01-01 10:00:00"))
  expect_equal(sv_rows_window(df, req)$total, 1L)
  expect_equal(sv_lazy_rows_window(dplyr::tbl(con, "dt"), req)$total, 1)
})

test_that("a filter on a column a lazy table does not have is refused as in memory", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  con <- DBI::dbConnect(duckdb::duckdb())
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  DBI::dbWriteTable(con, "t", data.frame(n = c(1, NA, 3)))
  tbl <- dplyr::tbl(con, "t")
  for (op in sv_filter_ops) {
    err <- expect_error(sv_lazy_rows_window(tbl, list(offset = 0, limit = 5,
                                                      filter = list(col = "gone", op = op, val = "1"))),
                        class = "sv_filter_refused")
    expect_identical(conditionMessage(err), "Unknown filter column: gone")
  }
  expect_error(sv_lazy_rows_window(tbl, list(offset = 0, limit = 5, filter = list(op = "is_na", val = ""))),
               "needs a column", fixed = TRUE, class = "sv_filter_refused")
})

test_that("a row-filter preset pages a lazy table too wide for if_any()", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  con <- DBI::dbConnect(duckdb::duckdb())
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  df <- as.data.frame(matrix(2, 4, 1200))
  df[2, 3] <- NA
  df[3, 1200] <- NaN
  DBI::dbWriteTable(con, "w", df)
  for (op in c("any_na", "complete")) {
    req <- list(offset = 0, limit = 10, filter = list(op = op))
    expect_equal(sv_lazy_rows_window(dplyr::tbl(con, "w"), req), sv_rows_window(df, req),
                 tolerance = 1e-12, info = op)
  }
})

test_that("a row-filter preset on a lazy table with no columns keeps what memory keeps", {
  zero <- data.frame(a = 1:3)[, 0, drop = FALSE]
  for (op in c("any_na", "complete")) {
    # no row is incomplete: in memory complete cases are all rows and "any missing" none
    expect_identical(eval(sv_lazy_table_expr(op, zero)), all(sv_table_keep(zero, op)), info = op)
  }
})

test_that("row-filter code on duckdb runs, and keeps NaN, after a mutate overwrites a column", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  con <- DBI::dbConnect(duckdb::duckdb())
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  df <- data.frame(a = c(1, NA, NaN, 4, Inf), s = c("x", "y", "z", "nan", "w"))
  DBI::dbWriteTable(con, "t", df)
  meta <- jsonlite::toJSON(list(t = list(lazy = "duckdb", codeRef = "t", colNames = I(c("a", "s")),
                                         numericCols = I("a"))), auto_unbox = TRUE, null = "null")
  # number made text, number kept a number, text made a number with NaN, number made the text "nan";
  # -a and a - a give duckdb a NaN with the sign bit set, which it writes as "-nan"
  cases <- list(
    text = list(name = "a", expr = "as.character(a)"),
    number = list(name = "a", expr = "a + 1"),
    made = list(name = "s", expr = "a * 1"),
    literal = list(name = "a", expr = "s"),
    negated = list(name = "a", expr = "-a"),
    difference = list(name = "a", expr = "a - a"))
  for (nm in names(cases)) {
    cs <- cases[[nm]]
    mem <- df
    mem[[cs$name]] <- eval(parse(text = cs$expr), df)
    for (op in c("any_na", "complete")) {
      code <- run_pipeline_js(sprintf(paste0(
        "const p = new P.Pipeline(); p.setTables(%s);",
        "p.add({kind:'mutate', table:'t', name:'%s', expr:'%s'});",
        "p.add({kind:'filter', key:'preset', table:'t', source:'header', condCols:[],",
        " conds:[P.rowFilterCondition('%s', null, [], null)], specs:[{op:'%s', header:true}]});",
        "out = p.compose();"), meta, cs$name, cs$expr, op, op))
      got <- eval(parse(text = code), list2env(list(t = dplyr::tbl(con, "t")), parent = globalenv()))
      got <- as.data.frame(dplyr::collect(got))
      expect_identical(nrow(got), nrow(mem[sv_rows_order(mem, filter = list(op = op)), , drop = FALSE]),
                       info = paste(nm, op))
    }
  }
})

test_that("row-filter code on duckdb keeps NaN after a recode of a number column", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  con <- DBI::dbConnect(duckdb::duckdb())
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  df <- data.frame(a = c(1, NA, NaN, 4, Inf))
  DBI::dbWriteTable(con, "t", df)
  meta <- jsonlite::toJSON(list(t = list(lazy = "duckdb", codeRef = "t", colNames = I("a"),
                                         numericCols = I("a"))), auto_unbox = TRUE, null = "null")
  compose <- function(to, op = NULL) {
    run_pipeline_js(paste0(
      sprintf("const p = new P.Pipeline(); p.setTables(%s);", meta),
      sprintf("p.add({kind:'recode', table:'t', col:'a', map:[{from:'1', to:'%s'}], numeric:true});", to),
      if (!is.null(op)) sprintf(paste0(
        "p.add({kind:'filter', key:'preset', table:'t', source:'header', condCols:[],",
        " conds:[P.rowFilterCondition('%s', null, [], null)], specs:[{op:'%s', header:true}]});"), op, op),
      "out = p.compose();"))
  }
  run <- function(code) {
    got <- eval(parse(text = code), list2env(list(t = dplyr::tbl(con, "t")), parent = globalenv()))
    as.data.frame(dplyr::collect(got))
  }
  for (to in c("9", "NaN", "NA")) {
    mem <- df
    mem$a[which(mem$a == 1)] <- suppressWarnings(as.numeric(to))
    for (op in c("any_na", "complete")) {
      expect_identical(nrow(run(compose(to, op))),
                       nrow(mem[sv_rows_order(mem, filter = list(op = op)), , drop = FALSE]),
                       info = paste(to, op))
    }
  }
  # duckdb cannot turn a number column into text this way: the recode fails on its own, preset or not
  expect_error(run(compose("x")), "collect")
  expect_error(run(compose("x", "any_na")), "collect")
})


test_that("a missing-rows card over duckdb and Arrow equals the in-memory rows and stays lazy", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  e <- sv_lazy_env()
  withr::defer(sv_lazy_close(e))
  df <- data.frame(n = c(1, NA, 3, NaN, Inf, 6), s = c("a", "", "NA", NA, "  ", "b"), k = 1:6,
                   f = factor(c("lo", NA, "hi", "lo", "hi", "lo"), levels = c("lo", "hi")),
                   stringsAsFactors = FALSE)
  df$when <- as.POSIXct("2026-01-02 03:04:05", tz = "Asia/Tokyo") + c(0:4, NA)
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "d", df[c("n", "s", "k")])
  inputs <- list(duckdb = dplyr::tbl(con, "d"), arrow = arrow::arrow_table(df))
  for (kind in names(inputs)) {
    store <- sv_card_store(list(sv_normalize(inputs[[kind]], name = "t")))
    for (col in c("n", "s")) {
      want <- sv_derive_rows("missing", list(t = df), list(col = col))$k
      r <- sv_derive_rows("missing", list(t = inputs[[kind]]), list(col = col))
      expect_true(inherits(r, "tbl_lazy"), info = kind)
      expect_identical(sort(dplyr::collect(r)$k), want, info = paste(kind, col))
      card <- sv_derive_card(list(op = "missing", inputs = list("t"), args = list(col = col)), store, e)
      expect_true(sv_card_is_lazy(card), info = kind)
      expect_equal(card$dims[1], length(want), info = paste(kind, col))
      tbl <- sv_lazy_tbl(card$source, e, card$id)
      expect_identical(sort(dplyr::collect(tbl)$k), want, info = paste(kind, col))
    }
  }
  # what duckdb does not keep travels on: factor levels and time zones; releasing the card keeps the source's view
  src <- store$get("t")
  parent <- sv_lazy_tbl(src$source, e, src$id)
  card <- sv_derive_card(list(op = "missing", inputs = list("t"), args = list(col = "n")), store, e)
  tbl <- sv_lazy_tbl(card$source, e, card$id)
  expect_false(is.null(attr(parent, "sv_factors")))
  expect_identical(attr(tbl, "sv_factors"), attr(parent, "sv_factors"))
  expect_identical(attr(tbl, "sv_tz"), attr(parent, "sv_tz"))
  expect_null(attr(tbl, "sv_arrow_views"))
  expect_null(attr(tbl, "sv_cleanup"))
  sv_lazy_release(tbl, e)
  expect_identical(nrow(dplyr::collect(parent)), 6L)
  # the same for an input that is itself a derived table, with temp tables of its own to drop
  store$add(sv_normalize(data.frame(k = 1:6), name = "y"))
  u <- sv_derive_card(list(op = "unmatched", inputs = list("t", "y"),
                           args = list(by = list(list(x = "k", y = "k")), side = "x")), store, e)
  store$add(u)
  unmatched <- sv_lazy_tbl(u$source, e, u$id)
  m <- sv_derive_card(list(op = "missing", inputs = list(u$name), args = list(col = "n")), store, e)
  sv_lazy_release(sv_lazy_tbl(m$source, e, m$id), e)
  expect_identical(nrow(dplyr::collect(unmatched)), 0L)
})

test_that("orphans under \"never\" with NaN keys: the count is the rows without a partner that have a key", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  fx <- lazy_fixture()
  child <- data.frame(k = c(1, 99, NaN, NaN, NA, 98), g = c("a", "a", "a", "b", "a", NA), i = 1:6)
  parent <- data.frame(k = c(1, NaN, NA, 98), g = c("a", "a", "a", NA), p = 1:4)
  orphans <- function(chk, width) {
    run_pipeline_js(sprintf("out = P.dmOrphanCount(%s, true, %d, true);",
                            jsonlite::toJSON(unclass(chk), auto_unbox = TRUE, null = "null", na = "null"), width))$n
  }
  for (by in list("k", c("k", "g"))) {
    # what an orphan is: a child row with a whole key that no parent row has
    whole <- child[!rowSums(is.na(child[by])), ]
    want <- nrow(dplyr::anti_join(whole, parent, by = by, na_matches = "never"))
    expect_equal(want, if (length(by) == 1) 1 else 1)
    mem <- sv_join_diagnostics(child, parent, by, na_matches = "never")
    expect_equal(orphans(mem, length(by)), want)
    expect_null(mem$na_matched_x)
    for (kind in c("duckdb", "arrow")) {
      got <- sv_join_diagnostics(join_side(child, kind, fx$con, "ox"), join_side(parent, kind, fx$con, "oy"),
                                 by, na_matches = "never")
      expect_equal(orphans(got, length(by)), want, info = paste(kind, length(by)))
    }
  }
  # sent only when there are such keys
  plain <- sv_join_diagnostics(join_side(child[c(1, 2, 5), ], "duckdb", fx$con, "px"),
                               join_side(parent[c(1, 3), ], "duckdb", fx$con, "py"), "k", na_matches = "never")
  expect_false(any(c("na_matched_x", "na_matched_y") %in% names(plain)))
  expect_equal(orphans(plain, 1), 1)
})
