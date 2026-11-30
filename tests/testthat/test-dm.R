# Reading a `dm` object (the dm package): one card per table, its keys on the cards (E3).

dm_card_names <- function(cards) vapply(cards, function(cd) cd$name, "")
dm_tables <- c("dm", "ae", "lab results", "staff", "queries")

test_that("a dm is expanded before the table-list check: `def` is never a card", {
  d <- sv_dm_fixture()
  app <- sideview(d, run = FALSE)
  names_ <- dm_card_names(app$cards)
  expect_identical(names_, dm_tables)
  expect_false("def" %in% names_)
  expect_false(sv_is_table_list(d))
})

test_that("cards carry code_ref, dm_keys and a memory data source", {
  cards <- sv_dm_cards(sv_dm_fixture(), "d")
  by <- stats::setNames(cards, vapply(cards, function(cd) cd$name, ""))
  expect_identical(by$ae$code_ref, "dm::pull_tbl(d, ae)")
  expect_identical(by$`lab results`$code_ref, "dm::pull_tbl(d, `lab results`)")
  expect_identical(by$dm$dm_keys$pk, c("STUDYID", "USUBJID"))
  expect_identical(by$dm$dm_keys$uks, list("SUBJID"))      # explicit only: no PK or implicit rows
  expect_length(by$queries$dm_keys$fks, 2L)
  expect_identical(by$ae$dm_keys$fks[[1]],
                   list(cols = c("STUDYID", "USUBJID"), ref_table = "dm", ref_cols = c("STUDYID", "USUBJID")))
  expect_null(by$queries$dm_keys$pk)
  expect_identical(by$ae$data_source$id, "memory")
  expect_identical(by$ae$data_source$label, "memory")
  expect_identical(by$ae$dm, list(expr = "d"))
  # the code reference runs against the user's object
  env <- list2env(list(d = sv_dm_fixture()))
  for (cd in cards) expect_s3_class(eval(parse(text = cd$code_ref), env), "data.frame")
})

test_that("sideview() and sideview_widget() name the dm by the expression passed", {
  d <- sv_dm_fixture()
  expect_identical(sideview(d, run = FALSE)$cards[[2]]$code_ref, "dm::pull_tbl(d, ae)")
  # the dm's own argument name is ignored
  app <- sideview(study = d, run = FALSE)
  expect_identical(dm_card_names(app$cards), dm_tables)
  expect_identical(app$cards[[2]]$code_ref, "dm::pull_tbl(d, ae)")
  expect_identical(sideview_widget(d)$x$cards[[2]]$codeRef, "dm::pull_tbl(d, ae)")
})

test_that("save_sideview() names the dm by the expression passed, not its own argument", {
  d <- sv_dm_fixture()
  seen <- NULL
  testthat::local_mocked_bindings(saveWidget = function(widget, file, ...) {
    seen <<- widget
    file.create(file)
  }, .package = "htmlwidgets")
  out <- withr::local_tempfile(fileext = ".html")
  save_sideview(d, out)
  expect_identical(dm_card_names(seen$x$cards), dm_tables)
  expect_identical(seen$x$cards[[2]]$codeRef, "dm::pull_tbl(d, ae)")
})

test_that("an expression that cannot name the dm falls back to the table name", {   # Review Focus 2
  expect_null(sv_dm_expr(quote(.)))
  expect_null(sv_dm_expr(sv_dm_fixture()))
  expect_identical(sv_dm_expr(quote(make_dm(1))), "make_dm(1)")
  d <- sv_dm_fixture()
  for (app in list(do.call(sideview, list(d, run = FALSE)), sideview(list(d), run = FALSE))) {
    expect_identical(app$cards[[2]]$code_ref, "ae")
    expect_null(app$cards[[2]]$dm$expr)
  }
  for (w in list(do.call(sideview_widget, list(d)), sideview_widget(list(d)),
                 sideview_widget(list(study = d)))) {
    expect_identical(w$x$cards[[2]]$codeRef, "ae")
    expect_null(w$x$cards[[2]]$dm$expr)
  }
})

test_that("sv_dm_expr() takes one short line that can be run again", {
  expect_identical(sv_dm_expr(quote(my_dm)), "my_dm")
  expect_identical(sv_dm_expr(as.name("my dm")), "`my dm`")
  expect_identical(sv_dm_expr(quote(study$dm)), "study$dm")
  expect_null(sv_dm_expr(NULL))
  expect_null(sv_dm_expr("d"))
  expect_null(sv_dm_expr(quote(..1)))
  expect_null(sv_dm_expr(quote(make_dm(..1))))
  expect_null(sv_dm_expr(quote(function(x) { x; x })))
  expect_null(sv_dm_expr(call("make_dm", strrep("a", 200))))
})

test_that("a table name that is not syntactic gives a code reference that parses", {
  testthat::skip_if_not_installed("dm")
  tables <- stats::setNames(list(data.frame(id = 1), data.frame(id = 2)), c("if", "a`b"))
  d <- dm::new_dm(tables)
  cards <- sv_dm_cards(d, "d")
  expect_identical(cards[[1]]$code_ref, "dm::pull_tbl(d, `if`)")
  for (i in 1:2) {
    expect_identical(eval(parse(text = cards[[i]]$code_ref), list(d = d))$id, i + 0)
  }
})

test_that("a zoomed dm is refused", {                                              # Review Focus 3
  z <- dm::dm_zoom_to(sv_dm_fixture(), ae)
  expect_error(sideview(z, run = FALSE), "dm_update_zoomed\\(\\) or dm::dm_discard_zoomed\\(\\)")
  expect_error(sideview_widget(z), "This dm is zoomed in on a table")
})

test_that("a dm sits beside other tables", {
  d <- sv_dm_fixture()
  app <- sideview(d, extra = mtcars, run = FALSE)
  expect_identical(dm_card_names(app$cards), c(dm_tables, "extra"))
  expect_null(app$cards[[6]]$dm_keys)
  expect_identical(app$cards[[6]]$data_source$id, "memory")
})

clash_message <- function(tables) {
  paste0("Table names must be unique when a dm object is given. More than one table is named ",
         tables, ". Rename the tables and try again.")
}

test_that("a dm table and another table with the same name are refused", {
  d <- sv_dm_fixture()
  msg <- clash_message("'ae'")
  expect_error(sideview(d, ae = mtcars, run = FALSE), msg, fixed = TRUE)
  expect_error(sideview(ae = mtcars, d, run = FALSE), msg, fixed = TRUE)
  expect_error(sideview_widget(d, ae = mtcars), msg, fixed = TRUE)
  expect_error(sideview_widget(ae = mtcars, d), msg, fixed = TRUE)
  expect_error(sideview_widget(list(study = d, ae = mtcars)), msg, fixed = TRUE)
  expect_error(save_sideview(list(d, ae = mtcars), withr::local_tempfile(fileext = ".html")),
               msg, fixed = TRUE)
})

test_that("two dm objects with a table name in common are refused", {
  d <- sv_dm_fixture()
  d2 <- dm::dm(ae = sv_cdisc_fixtures()$ae)
  msg <- clash_message("'ae'")
  expect_error(sideview(d, d2, run = FALSE), msg, fixed = TRUE)
  expect_error(sideview_widget(d, d2), msg, fixed = TRUE)
  expect_error(save_sideview(list(d, d2), withr::local_tempfile(fileext = ".html")),
               msg, fixed = TRUE)
  # every name in common is listed
  both <- clash_message(paste0("'", dm_tables, "'", collapse = ", "))
  expect_error(sideview(d, d, run = FALSE), both, fixed = TRUE)
  expect_error(sideview_widget(d, d), both, fixed = TRUE)
})

test_that("two dm objects with different table names are read together", {
  d <- sv_dm_fixture()
  other <- dm::dm(visits = data.frame(id = 1), sites = data.frame(id = 2))
  expected <- c(dm_tables, "visits", "sites")
  expect_identical(dm_card_names(sideview(d, other, run = FALSE)$cards), expected)
  expect_identical(dm_card_names(sideview_widget(d, other)$x$cards), expected)
})

test_that("without a dm, two tables with one name are accepted as before", {
  expect_identical(dm_card_names(sideview(ae = mtcars, ae = iris, run = FALSE)$cards), c("ae", "ae"))
  expect_identical(dm_card_names(sideview_widget(ae = mtcars, ae = iris)$x$cards), c("ae", "ae"))
})

test_that("the widget and the gadget carry the keys; state and options never do", {
  d <- sv_dm_fixture()
  w <- sideview_widget(d)
  json <- vapply(w$x$cards, function(cd) {
    as.character(jsonlite::toJSON(cd$dmKeys, auto_unbox = TRUE, null = "null"))
  }, "")
  names(json) <- dm_card_names(w$x$cards)
  expect_match(json[["dm"]], '"pk":["STUDYID","USUBJID"]', fixed = TRUE)
  expect_match(json[["dm"]], '"uks":[["SUBJID"]]', fixed = TRUE)
  expect_match(json[["queries"]], '"cols":["raised_by"]', fixed = TRUE)
  expect_match(json[["queries"]], '"ref_cols":["staff_id"]', fixed = TRUE)
  expect_match(json[["queries"]], '"pk":null', fixed = TRUE)
  expect_match(json[["staff"]], '"pk":["staff_id"],"uks":[],"fks":[]', fixed = TRUE)
  expect_identical(w$x$cards[[1]]$dm, list(expr = "d"))
  expect_identical(w$x$cards[[1]]$dataSource, list(id = "memory", label = "memory"))
  # one spelling on the wire
  expect_false(any(c("dm_keys", "data_source") %in% names(w$x$cards[[1]])))
  expect_false(grepl("dmKeys", jsonlite::toJSON(w$x$options, auto_unbox = TRUE, null = "null",
                                                force = TRUE), fixed = TRUE))

  app <- sideview(d, run = FALSE)
  expect_match(as.character(sideview_ui(app$cards)), "data-dm-keys=", fixed = TRUE)
  attrs <- render_card_tag(app$cards[[5]])$attribs
  expect_identical(jsonlite::fromJSON(attrs[["data-dm-keys"]], simplifyVector = FALSE)$fks[[1]],
                   list(cols = list("raised_by"), ref_table = "staff", ref_cols = list("staff_id")))
  expect_identical(attrs[["data-dm"]], '{"expr":"d"}')
  expect_identical(attrs[["data-source"]], '{"id":"memory","label":"memory"}')
  no_expr <- render_card_tag(do.call(sideview, list(d, run = FALSE))$cards[[1]])
  expect_identical(no_expr$attribs[["data-dm"]], '{"expr":null}')
  plain <- render_card_tag(sideview(mtcars, run = FALSE)$cards[[1]])
  expect_null(plain$attribs[["data-dm"]])
  expect_null(plain$attribs[["data-dm-keys"]])

  # a state never holds them, whether its cards come from R or from the wire
  for (cards in list(app$cards, w$x$cards)) {
    txt <- sv_state_json(new_sideview_state(cards = cards))
    expect_false(grepl("dmKeys|dm_keys|dataSource|data_source", txt))
    expect_false(grepl('"dm":{', txt, fixed = TRUE))
  }
})

test_that("each database connection is its own data source", {
  testthat::skip_if_not_installed("duckdb")
  testthat::skip_if_not_installed("dbplyr")
  open <- function() {
    con <- DBI::dbConnect(duckdb::duckdb(), tempfile(fileext = ".duckdb"))
    DBI::dbWriteTable(con, "a", data.frame(id = 1:3))
    DBI::dbWriteTable(con, "b", data.frame(id = 1:3))
    con
  }
  one <- open()
  on.exit(DBI::dbDisconnect(one, shutdown = TRUE), add = TRUE)
  two <- open()
  on.exit(DBI::dbDisconnect(two, shutdown = TRUE), add = TRUE)
  a <- sv_data_source(dplyr::tbl(one, "a"))
  b <- sv_data_source(dplyr::tbl(one, "b"))
  other <- sv_data_source(dplyr::tbl(two, "a"))
  expect_match(a$id, "^db:[0-9]+$")
  expect_identical(a, b)
  expect_identical(sv_data_source(one), a)
  expect_false(identical(a$id, other$id))
  expect_identical(c(a$label, other$label), c("DuckDB", "DuckDB"))
  # computed from the object before it is normalised
  expect_identical(sv_normalize_arg(dplyr::tbl(one, "a"), "a")$data_source, a)
  expect_identical(sv_normalize_arg(one, "a", "one")$data_source, a)
  # a dm on database tables: lazy cards, one source
  if (requireNamespace("dm", quietly = TRUE)) {
    cards <- sv_dm_cards(dm::dm(a = dplyr::tbl(one, "a"), b = dplyr::tbl(one, "b")), "dd")
    expect_identical(lapply(cards, function(cd) cd$data_source), list(a, a))
    expect_true(all(vapply(cards, function(cd) isTRUE(cd$is_lazy), NA)))
    expect_identical(cards[[1]]$code_ref, "dm::pull_tbl(dd, a)")
  }
})

test_that("data sources: collected objects, Arrow, and the names of database systems", {
  expect_identical(sv_data_source(mtcars), list(id = "memory", label = "memory"))
  expect_identical(sv_data_source(table(c("a", "b"))), list(id = "memory", label = "memory"))
  fake <- function(cl) structure(list(), class = cl)
  expect_identical(vapply(list(fake("PqConnection"), fake("SQLiteConnection"), fake("OraConnection")),
                          sv_dbms_label, ""),
                   c("PostgreSQL", "SQLite", "OraConnection"))
  testthat::skip_if_not_installed("arrow")
  expect_identical(sv_data_source(arrow::arrow_table(mtcars)), list(id = "arrow", label = "Arrow"))
  expect_identical(sv_data_source(dplyr::filter(arrow::arrow_table(mtcars), .data$cyl > 4)),
                   list(id = "arrow", label = "Arrow"))
})

test_that("functions that read tables one by one refuse a dm and say what to pass", {
  d <- sv_dm_fixture()
  msg <- "A dm object is not read here: pass dm::dm_get_tables(x)."
  expect_error(sv_codebook(d), msg, fixed = TRUE)
  expect_error(sv_codebook(list(d)), msg, fixed = TRUE)
  expect_error(sv_describe(d), msg, fixed = TRUE)
  expect_error(sv_describe(mtcars, d), msg, fixed = TRUE)
  expect_error(sv_stack_check(d), msg, fixed = TRUE)
  expect_error(sv_stack(d, mtcars), msg, fixed = TRUE)
  expect_error(sv_compare(d, mtcars), msg, fixed = TRUE)
  # and the advice works
  expect_identical(unique(sv_codebook(dm::dm_get_tables(d))$table), dm_tables)
})
