# Missing-value counts behind the header badge: sv_na_counts(), its lazy twin and the card payload.

sv_na_df <- function() {
  df <- data.frame(
    n = c(1, NA, NaN, Inf, 5),
    s = c("a", "", "NA", NA, " \t"),
    f = factor(c("x", "", NA, "x", "y")),
    d = as.Date(c("2024-01-01", NA, "2024-01-03", "2024-01-04", "2024-01-05")),
    i = c(1L, NA, 3L, 4L, 5L),
    stringsAsFactors = FALSE)
  df[['a "b c']] <- c(NA, NA, "  ", "z", "\f")
  df
}

sv_na_want <- function() {
  list(n = list(na = 2L), s = list(na = 1L, blank = 2L), f = list(na = 1L, blank = 1L),
       d = list(na = 1L), i = list(na = 1L), `a "b c` = list(na = 2L, blank = 1L))
}

sv_na_duck <- function(df, env = parent.frame()) {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(if (DBI::dbIsValid(con)) DBI::dbDisconnect(con, shutdown = TRUE), envir = env)
  DBI::dbWriteTable(con, "t", df)
  dplyr::tbl(con, "t")
}

test_that("sv_na_counts() counts what is.na() counts, and blanks in text columns", {
  expect_identical(sv_na_counts(sv_na_df()), sv_na_want())
  df <- data.frame(id = 1:3)
  df$l <- list(1:2, NA, "a")
  expect_identical(sv_na_counts(df)$l, list(na = 1L))
  expect_identical(sv_na_counts(sv_na_df()[0, ])$s, list(na = 0L, blank = 0L))
})

test_that("sv_na_counts() takes text that is not valid UTF-8", {
  x <- c("caf\xe9", " ", NA)
  Encoding(x) <- "UTF-8"
  expect_identical(sv_na_counts(data.frame(x = x))$x, list(na = 1L, blank = 1L))
})

test_that("sv_na_counts() counts an SPSS declared-missing value", {
  skip_if_not_installed("haven")
  df <- data.frame(v = haven::labelled_spss(c(1, 99, NA), na_values = 99),
                   s = haven::labelled_spss(c("a", "z", " "), na_values = "z"))
  expect_identical(sv_na_counts(df), list(v = list(na = 2L), s = list(na = 1L, blank = 1L)))
})

test_that("the lazy counts equal the in-memory ones on duckdb and arrow, also with 0 rows", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  df <- sv_na_df()
  duck <- sv_na_duck(df)
  expect_equal(sv_lazy_na_counts(duck), sv_na_want())
  expect_equal(sv_lazy_na_counts(dplyr::filter(duck, i == -1L)), sv_na_counts(df[0, ]))
  skip_if_not_installed("arrow")
  expect_equal(sv_lazy_na_counts(arrow::arrow_table(df)), sv_na_want())
  expect_equal(sv_lazy_na_counts(arrow::arrow_table(df[0, ])), sv_na_counts(df[0, ]))
})

test_that("the lazy counts take one aggregate query for the whole card, also a wide one", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  wide <- as.data.frame(stats::setNames(
    lapply(1:400, function(j) if (j %% 2) c(NA, 2) else c("", NA)), paste0("c", 1:400)))
  duck <- sv_na_duck(wide)
  seen <- character()
  real <- dplyr::collect
  testthat::local_mocked_bindings(collect = function(x, ...) {
    if (inherits(x, "tbl_lazy")) seen <<- c(seen, as.character(dbplyr::sql_render(x)))
    real(x, ...)
  }, .package = "dplyr")
  # a LIMIT 0 read gets the column classes; the rest reads rows
  queries <- function() sum(!grepl("LIMIT 0", seen))
  expect_equal(sv_lazy_na_counts(duck), sv_na_counts(wide))
  expect_identical(queries(), 1L)
  skip_if_not_installed("arrow")
  seen <- character()
  expect_equal(sv_lazy_na_counts(arrow::arrow_table(wide)), sv_na_counts(wide))
  expect_identical(queries(), 1L)
})

test_that("the lazy counts hold for awkward column names and every column kind", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  df <- data.frame(
    dbl = c(1, NA, NaN, Inf, -Inf), int = c(1L, NA, 3L, 4L, 5L), big = c(1, NA, 3, 4, 5),
    dec = c(1.5, NA, 2, NA, 3), lgl = c(TRUE, NA, FALSE, NA, TRUE), chr = c("a", "", NA, " \t\r\n", "\f"),
    fct = factor(c("x", "", NA, " ", "y")), date = as.Date("2024-01-01") + c(0, NA, 2, 3, NA),
    time = as.POSIXct("2024-01-01", tz = "UTC") + c(NA, 1, 2, 3, 4), stringsAsFactors = FALSE)
  odd <- c('a "b" c', "it's", "100%", "%s %d", "two words", "select", "a.b", "back\\slash", ".sv_na1", "1a", "order")
  for (j in seq_along(odd)) df[[odd[j]]] <- if (j %% 2) c(NA, NaN, j, NA, 1) else c("", NA, "  ", "z", NA)
  df[["\u00e9\u03bb"]] <- c(NA, "\u00e9", " ", "", NA)
  duck <- sv_na_duck(df)
  con <- dbplyr::remote_con(duck)
  DBI::dbExecute(con, paste("CREATE TABLE u AS SELECT * REPLACE",
                            "(CAST(big AS BIGINT) AS big, CAST(dec AS DECIMAL(10, 2)) AS dec) FROM t"))
  u <- dplyr::tbl(con, "u")
  want <- sv_na_counts(df)
  expect_identical(want$dbl, list(na = 2L))
  expect_identical(want$fct, list(na = 1L, blank = 2L))
  got <- sv_lazy_na_counts(u, rows = TRUE)
  expect_equal(attr(got, "rows"), 5L)
  attr(got, "rows") <- NULL
  expect_identical(got, want)
  # a query with its own steps: grouped and sorted
  q <- dplyr::arrange(dplyr::group_by(dplyr::filter(u, int > 2L), lgl), dbl)
  expect_identical(sv_lazy_na_counts(q), sv_na_counts(df[which(df$int > 2L), ]))
  skip_if_not_installed("arrow")
  expect_identical(sv_lazy_na_counts(arrow::arrow_table(df)), want)
})

# dbplyr takes about 10 s to build a summarise() of 400 columns: the card would not open meanwhile
test_that("the lazy counts write their aggregate query themselves", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  wide <- as.data.frame(stats::setNames(
    lapply(1:400, function(j) if (j %% 2) c(NA, 2) else c("", NA)), paste0("c", 1:400)))
  duck <- sv_na_duck(wide)
  testthat::local_mocked_bindings(summarise = function(...) stop("summarise() was called"),
                                  .package = "dplyr")
  expect_equal(sv_lazy_na_counts(duck), sv_na_counts(wide))
  skip_if_not_installed("arrow")
  expect_equal(sv_lazy_na_counts(arrow::arrow_table(wide)), sv_na_counts(wide))
})

sv_na_late <- function() data.frame(x = c(1:50, rep(NA, 10)), y = c(rep("a", 55), rep("", 5)))

test_that("a lazy card reports the whole table, a lost link the preview", {
  df <- sv_na_late()
  duck <- sv_na_duck(df)
  card <- sv_normalize(duck, name = "t")
  p <- sv_card_payload(card)
  expect_equal(p$naCounts, list(x = list(na = 10L, pct = 16.7), y = list(na = 0L, blank = 5L)))
  expect_null(p$naBasis)
  # a module sends 500 rows: the counts stay those of the table
  expect_equal(sv_card_payload(card, 5L)$naCounts, p$naCounts)
  html <- as.character(render_card_tag(card))
  expect_match(html, "10 missing values (16.7%)", fixed = TRUE)
  expect_false(grepl("preview rows only", html, fixed = TRUE))

  DBI::dbDisconnect(dbplyr::remote_con(duck), shutdown = TRUE)
  lost <- sv_card_payload(card)
  expect_identical(lost$naBasis, "preview")
  expect_equal(lost$naCounts$x, list(na = 0L))
})

test_that("a lazy card without duckdb says its counts are of the preview", {
  duck <- sv_na_duck(data.frame(x = c(NA, 2:60)))
  card <- sv_normalize(duck, name = "t")
  withr::local_options(sideview.use_duckdb = FALSE)
  expect_identical(sv_card_payload(card)$naBasis, "preview")
  expect_match(as.character(render_card_tag(card)), "1 missing values (2.0%), preview rows only", fixed = TRUE)
})

test_that("a widget with capped rows reports the counts of the whole table", {
  w <- suppressMessages(sideview_widget(t = sv_na_late(), max_rows = 5))
  card <- w$x$cards[[1]]
  expect_identical(nrow(card$data), 5L)
  expect_equal(card$naCounts, list(x = list(na = 10L, pct = 16.7), y = list(na = 0L, blank = 5L)))
  expect_null(card$naBasis)
})

test_that("the badge is a button with its count, blanks in the title, and none without NA", {
  df <- data.frame(n = c(1, NA, NaN, Inf, 5, 6), s = c("a", "", "NA", NA, "b", " "), ok = c("", 1:5),
                   big = c(1, rep(NA, 5)))
  df[['a "<b']] <- c(NA, 2:6)
  html <- as.character(render_card_tag(sv_normalize(df, name = "t")))
  expect_match(html, '<button type="button" class="sideview-na-badge" data-action="na-filter"', fixed = TRUE)
  expect_match(html, 'title="2 missing values (33.3%)"', fixed = TRUE)
  expect_match(html, 'aria-label="2 missing values in n. Show these rows"', fixed = TRUE)
  expect_match(html, 'title="1 missing values (16.7%) + 2 blank"', fixed = TRUE)
  expect_match(html, 'class="sideview-na-badge is-high"', fixed = TRUE)
  expect_match(html, 'aria-label="1 missing values in a &quot;&lt;b. Show these rows"', fixed = TRUE)
  expect_false(grepl("in ok\\.", html))
})

test_that("R works out the badge percentage and sends it, a tie as round() gives it", {
  df <- data.frame(a = c(rep(NA, 23), 24:80), b = c(rep(NA, 49), 50:80), ok = 1:80)
  p <- sv_card_payload(sv_normalize(df, name = "t"))
  expect_identical(p$naCounts$a$pct, round(23 / 80 * 100, 1))
  expect_identical(p$naCounts$b$pct, round(49 / 80 * 100, 1))
  expect_null(p$naCounts$ok$pct)
  expect_equal(p$naRows, 80)
})

test_that("a grouped lazy table is counted whole, and its percentage stays within 100", {
  df <- sv_na_late()
  # one group of 1 row and one of 59: a per-group row count would give 1000%
  df$g <- c(1, rep(2, 59))
  duck <- dplyr::group_by(sv_na_duck(df), g)
  p <- sv_card_payload(sv_normalize(duck, name = "t"))
  expect_null(p$naBasis)
  expect_identical(p$naCounts$x, list(na = 10L, pct = 16.7))
  expect_equal(p$naRows, 60)
  expect_equal(sv_lazy_na_counts(duck)$x, list(na = 10L))
  skip_if_not_installed("arrow")
  arw <- dplyr::group_by(arrow::arrow_table(df), g)
  expect_equal(sv_lazy_na_counts(arw)$x, list(na = 10L))
  q <- sv_card_payload(sv_normalize(arw, name = "q"))
  expect_null(q$naBasis)
  expect_identical(q$naCounts$x, list(na = 10L, pct = 16.7))
})

test_that("counting an arrow card reads the factor levels only for a table the session keeps", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("arrow")
  card <- sv_normalize(arrow::arrow_table(data.frame(f = factor(c("a", NA)))), name = "t")
  scans <- 0L
  real <- sv_lazy_dictionary_levels
  testthat::local_mocked_bindings(sv_lazy_dictionary_levels = function(...) {
    scans <<- scans + 1L
    real(...)
  })
  expect_identical(sv_card_na(card)$counts$f$na, 1L)
  expect_identical(scans, 0L)
  env <- sv_lazy_env()
  withr::defer(sv_lazy_close(env))
  expect_identical(sv_card_na(card, env)$counts$f$na, 1L)
  expect_identical(scans, 1L)
  # the cached table still has its levels
  expect_identical(attr(sv_lazy_tbl(card$source, env, card$id), "sv_factors")$f$levels, "a")
})

test_that("the browser counts a list column's missing cells as is.na() does", {
  df <- data.frame(id = 1:7)
  df$l <- list(NULL, 1:2, NA, "a", list(NA), Inf, NaN)
  want <- which(is.na(df$l))
  expect_identical(want, c(3L, 7L))
  expect_equal(sv_na_counts(df)$l$na, 2)
  expect_equal(sv_column_profile(df$l)$n_missing, 2)
  expect_identical(sv_rows_order(df, filter = list(col = "l", op = "is_na", val = "")), want)
  js <- function(df) run_pipeline_js(paste(wire_js(df, "d"),
    "out = {n: P.columnProfile(d.l, 'list').n_missing,",
    "is_na: P.filterRows(d, {l: 'list'}, {col: 'l', op: 'is_na', val: ''}),",
    "not_na: P.filterRows(d, {l: 'list'}, {col: 'l', op: 'not_na', val: ''}),",
    "any: P.filterRows(d, {id: 'integer', l: 'list'}, {op: 'any_na'})};"))
  got <- js(df)
  expect_equal(got$n, 2)
  expect_equal(unlist(got$is_na) + 1, want)
  expect_equal(unlist(got$not_na) + 1, setdiff(1:7, want))
  expect_equal(unlist(got$any) + 1, want)
  # a column with nothing but NULL has no missing cell
  none <- data.frame(id = 1:2)
  none$l <- list(NULL, NULL)
  expect_equal(js(none)$n, 0)
  expect_equal(sv_na_counts(none)$l$na, 0 * length(sv_na_counts(none)$l$na))
  # the server-rendered cell of a gadget card carries the same mark
  cells <- regmatches(html <- as.character(sv_rows_html(df, "l", 7)), gregexpr("<td[^>]*>", html))[[1]]
  expect_identical(which(grepl("data-na=\"1\"", cells, fixed = TRUE)), want)
  # other cards go out as before, byte for byte
  plain <- list(data = sv_na_df())
  expect_identical(sv_encode_card(plain)$data$s, plain$data$s)
  whole <- data.frame(id = 1:2)
  whole$l <- list(1:2, NA)
  expect_identical(sv_encode_card(list(data = whole))$data, whole)
})
