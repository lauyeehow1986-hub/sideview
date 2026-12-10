# Slow file: skipped for CRAN (NOT_CRAN not true). The "slow tests" CI job runs it
# (.github/scripts/run-lazy-tests.R), so it is still tested on every push.
skip_on_cran()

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
  testthat::skip_if_not_installed("dm")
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
  testthat::skip_if_not_installed("dm")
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

# ---- sv_suggest_mappings(): the dm's foreign keys ----

dm_rows <- function(res) {
  res <- as.data.frame(res)
  res[res$kind %in% "dm", ]
}

test_that("a dm gives one row per key column pair, grouped per foreign key", {
  d <- sv_dm_fixture()
  res <- as.data.frame(sv_suggest_mappings(d))
  r <- res[res$kind %in% "dm", ]
  expect_identical(nrow(r), 6L)   # 2 + 2 + 1 + 1
  expect_setequal(unique(r$group[r$from_table == "queries"]),
                  c("dm:queries~staff#1", "dm:queries~staff#2"))
  expect_true(all(r$confidence == 1))
  expect_identical(r$reason[r$from_table == "ae"][1],
                   "Foreign key in d: ae(STUDYID, USUBJID) to dm(STUDYID, USUBJID)")
  # a declared key beats every inferred row for the same two tables
  pair <- function(a, b) res[(res$from_table == a & res$to_table == b) | (res$from_table == b & res$to_table == a), ]
  expect_true(all(pair("ae", "dm")$kind == "dm"))
  expect_identical(res$kind[seq_len(6)], rep("dm", 6))
  # the child is on the left, column by column
  ae <- r[r$from_table == "ae", ]
  expect_identical(ae$from_col, c("STUDYID", "USUBJID"))
  expect_identical(ae$to_col, c("STUDYID", "USUBJID"))
  expect_identical(ae$to_table, c("dm", "dm"))
  expect_identical(ae$group, rep("dm:ae~dm#1", 2))
  # without the keys those two tables do get a CDISC suggestion
  plain <- as.data.frame(sv_suggest_mappings(dm::dm_get_tables(d)))
  expect_true("cdisc:ae~dm" %in% plain$group)
  expect_false("cdisc:ae~dm" %in% res$group)
})

test_that("zero-row dm tables keep their suggested keys", {                        # Review Focus 4
  testthat::skip_if_not_installed("dm")
  p <- data.frame(id = integer()); k <- data.frame(pid = integer())
  d <- dm::dm_add_fk(dm::dm_add_pk(dm::dm(p = p, k = k), p, id), k, pid, p)
  res <- as.data.frame(sv_suggest_mappings(d))
  expect_identical(res$kind, "dm")
})

test_that("a self-referencing foreign key gives no row", {
  testthat::skip_if_not_installed("dm")
  people <- data.frame(id = 1:3, boss_id = c(1L, 1L, 2L))
  other <- data.frame(x = c("a", "b"))
  d <- dm::dm(people = people, other = other)
  d <- dm::dm_add_pk(d, people, id)
  d <- dm::dm_add_fk(d, people, boss_id, people)
  expect_length(sv_dm_cards(d)[[1]]$dm_keys$fks, 1L)
  expect_silent(res <- sv_suggest_mappings(d))
  expect_identical(nrow(dm_rows(res)), 0L)
})

test_that("a foreign key whose parent is not among the cards gives no row", {
  testthat::skip_if_not_installed("dm")
  cards <- sv_dm_cards(sv_dm_fixture(), "d")
  res <- dm_rows(sv_suggest_mappings(Filter(function(cd) cd$name != "dm", cards)))
  expect_setequal(res$to_table, "staff")
  expect_null(sv_dm_mapping_rows(cards["ae" == dm_card_names(cards)]))
  expect_null(sv_dm_mapping_rows(sv_normalize_cards(list(a = mtcars))))
})

test_that("a one-table dm gives the empty result", {
  testthat::skip_if_not_installed("dm")
  res <- sv_suggest_mappings(dm::dm(a = data.frame(id = 1:3)))
  expect_s3_class(res, "sv_mappings")
  expect_identical(as.data.frame(res), as.data.frame(.empty_mappings_result()))
})

test_that("cards give the same rows as their dm, and without an expression say `the dm`", {
  d <- sv_dm_fixture()
  res <- sv_suggest_mappings(d)
  # what Auto Map does: dm, CDISC and heuristic rows together
  expect_identical(sv_suggest_mappings(sv_dm_cards(d, "d")), res)
  # module cards have no expression
  anon <- dm_rows(sv_suggest_mappings(sv_dm_cards(d)))
  expect_identical(anon$reason[1],
                   "Foreign key in the dm: ae(STUDYID, USUBJID) to dm(STUDYID, USUBJID)")
  # neither does a dm in a list or one placed in the call
  expect_identical(dm_rows(sv_suggest_mappings(list(d))), anon)
  expect_identical(dm_rows(do.call(sv_suggest_mappings, list(d))), anon)
})

test_that("a dm is read from `...` and from a list, beside other tables", {
  d <- sv_dm_fixture()
  extra <- data.frame(staff_id = 1:3, site = c("A", "B", "C"))
  for (res in list(sv_suggest_mappings(d, extra = extra),
                   sv_suggest_mappings(list(extra = extra), d),
                   sv_suggest_mappings(list(d, extra = extra)),
                   sv_suggest_mappings(extra, d))) {
    res <- as.data.frame(res)
    expect_identical(nrow(dm_rows(res)), 6L)
    expect_identical(res$kind[seq_len(6)], rep("dm", 6))
    expect_false(any(c(res$from_table, res$to_table) == "def"))
    # the other table still gets heuristic rows
    expect_true(any(is.na(res$kind) & res$from_col == "staff_id" & res$to_col == "staff_id"))
  }
})

test_that("cdisc = FALSE and min_confidence = 1 keep the dm rows, and the result prints", {
  d <- sv_dm_fixture()
  all_rows <- dm_rows(sv_suggest_mappings(d))
  expect_identical(dm_rows(sv_suggest_mappings(d, cdisc = FALSE)), all_rows)
  strict <- sv_suggest_mappings(d, min_confidence = 1)
  expect_identical(dm_rows(strict), all_rows)
  expect_output(print(sv_suggest_mappings(d)), "Group dm:queries~staff#2: .*Foreign key in d")
})

test_that("foreign keys in both directions between two tables are numbered together", {
  testthat::skip_if_not_installed("dm")
  d <- dm::dm(a = data.frame(a_id = 1:2, b_id = 1:2), b = data.frame(b_id = 1:2, a_id = 1:2))
  d <- dm::dm_add_pk(dm::dm_add_pk(d, a, a_id), b, b_id)
  d <- dm::dm_add_fk(dm::dm_add_fk(d, b, a_id, a), a, b_id, b)
  res <- as.data.frame(sv_suggest_mappings(d))
  expect_identical(res$group, c("dm:a~b#1", "dm:b~a#2"))
  # neither direction gets an inferred row
  expect_identical(res$kind, c("dm", "dm"))
})

test_that("a foreign key also replaces the SUPP merge suggestion of its two tables", {
  testthat::skip_if_not_installed("dm")
  f <- sv_cdisc_fixtures()
  tables <- list(ae = f$ae, suppae = f$suppae)
  expect_true("supp" %in% sv_suggest_mappings(tables)$kind)
  d <- dm::dm_add_fk(dm::dm(ae = f$ae, suppae = f$suppae), suppae, c(STUDYID, USUBJID), ae,
                     c(STUDYID, USUBJID))
  res <- as.data.frame(sv_suggest_mappings(d))
  expect_identical(res$kind, c("dm", "dm"))
})

test_that("sv_suggest_mappings() refuses clashing table names when a dm is given", {
  testthat::skip_if_not_installed("dm")
  d <- dm::dm(p = data.frame(id = 1:3), k = data.frame(pid = 1:3))
  d <- dm::dm_add_fk(dm::dm_add_pk(d, p, id), k, pid, p)
  other <- data.frame(pid = 1:3, id = 1:3)
  msg <- clash_message("'p'")
  expect_error(sv_suggest_mappings(d, p = other), msg, fixed = TRUE)       # `cards`
  expect_error(sv_suggest_mappings(list(p = other), d), msg, fixed = TRUE) # `...`
  expect_error(sv_suggest_mappings(list(d, p = other)), msg, fixed = TRUE) # list element
  expect_error(sv_suggest_mappings(list(p = other, d)), msg, fixed = TRUE)
  # the same dm twice would give each foreign key two groups
  expect_error(sv_suggest_mappings(d, d), clash_message("'p', 'k'"), fixed = TRUE)
  # also when the clashing name belongs to a table without rows, or the dm holds one table
  expect_error(sv_suggest_mappings(d, p = other[0, ]), msg, fixed = TRUE)
  expect_error(sv_suggest_mappings(dm::dm(p = other), p = other), msg, fixed = TRUE)
})

test_that("sv_suggest_mappings() takes clashing names as before when no dm object is passed", {
  testthat::skip_if_not_installed("dm")
  df <- data.frame(id = 1:3)
  expect_s3_class(sv_suggest_mappings(list(a = df, a = df)), "sv_mappings")
  # Auto Map passes cards that came from a dm: the canvas has already checked their names
  cards <- sv_dm_cards(sv_dm_fixture(), "d")
  extra <- sv_normalize(sv_cdisc_fixtures()$ae, name = "ae")
  expect_s3_class(sv_suggest_mappings(c(cards, list(extra))), "sv_mappings")
})

test_that("a foreign key whose columns the cards lack gives no row and hides nothing", {
  testthat::skip_if_not_installed("dm")
  d <- dm::dm(p = data.frame(id = 1:3, site_id = 1:3), k = data.frame(pid = 1:3, site_id = 1:3))
  d <- dm::dm_add_fk(dm::dm_add_pk(d, p, id), k, pid, p)
  cards <- sv_dm_cards(d, "d")
  expect_identical(sv_suggest_mappings(cards)$kind, "dm")
  inferred <- function(res) {
    expect_false("dm" %in% res$kind)
    expect_true(any(res$from_col == "site_id" & res$to_col == "site_id"))
  }
  # the parent was replaced by a table without `id`; the child keeps its keys
  swapped <- cards
  swapped[[1]] <- sv_normalize(data.frame(site_id = 1:3), name = "p")
  expect_null(sv_dm_mapping_rows(swapped))
  inferred(sv_suggest_mappings(swapped))
  # the child lacks its own key column
  swapped <- cards
  swapped[[2]]$data <- data.frame(site_id = 1:3)
  expect_null(sv_dm_mapping_rows(swapped))
  inferred(sv_suggest_mappings(swapped))
})

test_that("one missing column drops the whole key, and a dropped key takes no group number", {
  testthat::skip_if_not_installed("dm")
  cards <- sv_dm_cards(sv_dm_fixture(), "d")
  names(cards) <- dm_card_names(cards)
  cards$dm$data$USUBJID <- NULL
  cards$queries$data$raised_by <- NULL
  rows <- sv_dm_mapping_rows(unname(cards))
  expect_identical(rows$from_table, "queries")
  expect_identical(rows$group, "dm:queries~staff#1")
  expect_identical(rows$from_col, "closed_by")
})

test_that("a foreign key running against a CDISC suggestion replaces it too", {
  testthat::skip_if_not_installed("dm")
  f <- sv_cdisc_fixtures()
  expect_true("cdisc:ae~dm" %in% sv_suggest_mappings(list(dm = f$dm, ae = f$ae))$group)
  d <- dm::dm_add_fk(dm::dm(dm = f$dm, ae = f$ae), dm, c(STUDYID, USUBJID), ae, c(STUDYID, USUBJID))
  res <- as.data.frame(sv_suggest_mappings(d))
  expect_identical(res$group, rep("dm:dm~ae#1", 2))
})

test_that("lazy cards still have the column names the foreign keys are checked against", {
  testthat::skip_if_not_installed("dm")
  testthat::skip_if_not_installed("duckdb")
  testthat::skip_if_not_installed("dbplyr")
  con <- DBI::dbConnect(duckdb::duckdb())
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  DBI::dbWriteTable(con, "p", data.frame(id = 1:3))
  DBI::dbWriteTable(con, "k", data.frame(pid = 1:3))
  d <- dm::dm(p = dplyr::tbl(con, "p"), k = dplyr::tbl(con, "k"))
  d <- dm::dm_add_fk(dm::dm_add_pk(d, p, id), k, pid, p)
  expect_identical(sv_suggest_mappings(d)$kind, "dm")
})

test_that("the auto-clean reply for an in-memory dm card reads the table from the dm", {
  testthat::skip_if_not_installed("dm")
  cards <- sv_dm_cards(sv_dm_fixture(), "my_dm")
  disc <- sv_detect_discrepancies(c("male", "Female"), c("Male", "Female"))
  shiny::testServer(sideview_server(cards), {
    for (pipe in c(FALSE, TRUE)) {
      session$setInputs(apply_auto_clean = list(discrepancy = disc, table = "ae",
                                                col = "AESEV", pipe = pipe))
      msgs <- Filter(function(m) m$type == "sideview_code_update", session$userData$custom_messages)
      code <- msgs[[length(msgs)]]$message$code
      expect_match(code, "dm::pull_tbl(my_dm, ae)", fixed = TRUE)
      expect_false(grepl("`dm::", code, fixed = TRUE))
      expect_false(grepl("collect", code, fixed = TRUE))
      expect_parses(code)
    }
  })
})

# --- keys drawn when the canvas opens -------------------------------------------

test_that("the widget carries the dm's keys as suggestions to draw on open", {
  w <- sideview_widget(sv_dm_fixture())
  rows <- w$x$options$suggestions
  expect_length(rows, 6L)
  expect_true(all(vapply(rows, function(r) identical(r$kind, "dm"), TRUE)))
  expect_setequal(unique(vapply(rows, function(r) r$group, "")),
                  c("dm:ae~dm#1", "dm:lab results~dm#1", "dm:queries~staff#1", "dm:queries~staff#2"))
  json <- as.character(jsonlite::toJSON(w$x$options, auto_unbox = TRUE, null = "null", force = TRUE))
  expect_match(json, '"suggestions":[{', fixed = TRUE)
  expect_null(sideview_widget(mtcars, iris)$x$options$suggestions)
})

test_that("the gadget sends the dm's keys once, after the first flush, with open = TRUE", {
  testthat::skip_if_not_installed("dm")
  cards <- sv_dm_cards(sv_dm_fixture(), "d")
  sent <- function(session) Filter(function(m) m$type == "sideview_suggested_mappings",
                                   session$userData$custom_messages)
  shiny::testServer(sideview_server(cards), {
    session$flushReact()
    m <- sent(session)
    expect_length(m, 1L)
    expect_true(m[[1]]$message$open)
    expect_identical(m[[1]]$message$count, 6L)
    # one list per row, as in the Auto Map reply
    expect_length(m[[1]]$message$candidates, 6L)
    expect_true(all(vapply(m[[1]]$message$candidates, function(r) identical(r$kind, "dm"), TRUE)))
    expect_null(m[[1]]$message$ns)
    session$setInputs(sideview_highlight_changed = list())
    session$flushReact()
    expect_length(sent(session), 1L)
  })
  shiny::testServer(sideview_server(sideview(mtcars, iris, run = FALSE)$cards), {
    session$flushReact()
    expect_length(sent(session), 0L)
  })
})

# --- module mode ----------------------------------------------------------------

sv_dm_msgs <- function(session, type = NULL) {
  all <- session$userData$custom_messages
  if (is.null(type)) all else Filter(function(m) identical(m$type, type), all)
}
sv_dm_tables <- c("dm", "ae", "lab results", "staff", "queries")
sv_dm_alone <- "Pass a dm to `cards` on its own; add other tables with sv_add_card()."
sv_dm_one_at_a_time <- "Add the tables one at a time, or pass the dm to sideviewServer()."

test_that("module: a dm is one card per table, and its keys follow the cards once the canvas is ready", {
  d <- sv_dm_fixture()
  shiny::testServer(sideviewServer, args = list(id = "m", cards = d), {
    px <- session$getReturned()
    expect_identical(px$cards(), sv_dm_tables)
    expect_length(sv_dm_msgs(session, "sideview_suggested_mappings"), 0L)
    session$setInputs(sideview_ready = list(nonce = 1))
    all <- sv_dm_msgs(session)
    types <- vapply(all, function(m) m$type, "")
    # the five cards, then what was queued, then the keys
    expect_identical(types, c(rep("sideview_card_add", 5L), "sideview_llm", "sideview_code_style",
                              "sideview_suggested_mappings"))
    cards <- lapply(all[1:5], function(m) m$message$card)
    expect_identical(vapply(cards, function(cd) cd$name, ""), sv_dm_tables)
    expect_identical(vapply(cards, function(cd) cd$codeRef, ""), sv_dm_tables)
    expect_true(all(vapply(cards, function(cd) !is.null(cd$dmKeys), TRUE)))
    expect_true(all(vapply(cards, function(cd) is.null(cd$dm$expr), TRUE)))
    expect_true(all(vapply(cards, function(cd) identical(cd$dataSource$id, "memory"), TRUE)))
    keys <- all[[8]]$message
    expect_true(keys$open)
    expect_identical(keys$count, 6L)
    expect_length(keys$candidates, 6L)
    expect_true(all(vapply(keys$candidates, function(r) identical(r$kind, "dm"), TRUE)))
    expect_match(keys$candidates[[1]]$reason, "^Foreign key in the dm: ")
    expect_identical(keys$ns, session$ns(""))
    # a second ready is a new canvas: it gets the keys as it opens, too
    session$setInputs(sideview_ready = list(nonce = 2))
    again <- sv_dm_msgs(session, "sideview_suggested_mappings")
    expect_length(again, 2L)
    expect_true(again[[2]]$message$open)
  })
})

test_that("module: a canvas without a dm gets no keys", {
  shiny::testServer(sideviewServer, args = list(id = "m", cards = list(a = mtcars, b = iris)), {
    px <- session$getReturned()
    session$setInputs(sideview_ready = list(nonce = 1))
    sv_add_card(px, mtcars, "c")
    sv_replace_card(px, "a", iris)
    sv_remove_card(px, "b")
    expect_length(sv_dm_msgs(session, "sideview_suggested_mappings"), 0L)
  })
})

test_that("module: the snapshot's dm_code is read back by proxy$dm_code(), within the size cap", {
  d <- sv_dm_fixture()
  shiny::testServer(sideviewServer, args = list(id = "m", cards = d), {
    px <- session$getReturned()
    expect_identical(px$dm_code(), "")
    session$setInputs(sideview_ready = list(nonce = 1))
    n0 <- length(sv_dm_msgs(session))
    session$setInputs(sideview_snapshot = list(code = "", pipeline = "[]", dm_code = "dm::dm(ae)"))
    expect_identical(px$dm_code(), "dm::dm(ae)")
    expect_length(sv_dm_msgs(session), n0)
    session$setInputs(sideview_snapshot = list(code = "x", pipeline = "[]"))
    expect_identical(px$dm_code(), "")
    session$setInputs(sideview_snapshot = list(code = "x", pipeline = "[]", dm_code = "dm::dm(dm)"))
    # over 1 MB with dm_code counted: the whole snapshot is dropped
    expect_warning(
      session$setInputs(sideview_snapshot = list(code = strrep("a", 5e5), pipeline = "[]",
                                                 dm_code = strrep("b", 6e5))),
      "dropped (over 1 MB)", fixed = TRUE
    )
    expect_identical(px$dm_code(), "dm::dm(dm)")
    expect_identical(px$code(), "x")
  })
})

test_that("sv_parse_snapshot() takes dm_code as text only", {
  expect_identical(sv_parse_snapshot(list(code = "a", dm_code = "stop('never run')"))$dm_code,
                   "stop('never run')")
  for (bad in list(NULL, 1, c("a", "b"), NA_character_, list("a"))) {
    expect_identical(sv_parse_snapshot(list(code = "a", dm_code = bad))$dm_code, "")
  }
})

test_that("module: `cards` takes a dm only on its own", {
  d <- sv_dm_fixture()
  expect_error(shiny::testServer(sideviewServer, args = list(id = "m", cards = list(d, mtcars)), {}),
               sv_dm_alone, fixed = TRUE)
  expect_error(sv_normalize_cards(list(a = d, b = d)), sv_dm_alone, fixed = TRUE)
  # a list holding the dm and nothing else is the dm
  expect_identical(vapply(sv_normalize_cards(list(x = d)), function(cd) cd$name, ""), sv_dm_tables)
  expect_error(sv_normalize_cards(dm::dm_zoom_to(d, ae)), "zoomed in on a table")
})

test_that("module: the verbs take one table, not a dm", {
  d <- sv_dm_fixture()
  shiny::testServer(sideviewServer, args = list(id = "m", cards = list(a = mtcars)), {
    px <- session$getReturned()
    expect_error(sv_add_card(px, d, "x"), sv_dm_one_at_a_time, fixed = TRUE)
    expect_error(sv_replace_card(px, "a", d), sv_dm_one_at_a_time, fixed = TRUE)
    expect_identical(px$ctl$store$names(), "a")
  })
})

test_that("module: a reactive dm whose keys change sends the child again, then the new keys", {
  d <- sv_dm_fixture()
  rv <- shiny::reactiveVal(d)
  shiny::testServer(sideviewServer, args = list(id = "m", cards = rv), {
    session$setInputs(sideview_ready = list(nonce = 1))
    session$flushReact()
    expect_length(sv_dm_msgs(session, "sideview_card_replace"), 0L)
    expect_length(sv_dm_msgs(session, "sideview_suggested_mappings"), 1L)
    n0 <- length(sv_dm_msgs(session))

    rv(dm::dm_rm_fk(d, queries, closed_by, staff))
    session$flushReact()
    new <- sv_dm_msgs(session)[-seq_len(n0)]
    expect_identical(vapply(new, function(m) m$type, ""),
                     c("sideview_card_replace", "sideview_suggested_mappings"))
    expect_identical(new[[1]]$message$card$name, "queries")
    expect_length(new[[1]]$message$card$dmKeys$fks, 1L)
    expect_false(new[[2]]$message$open)
    expect_identical(new[[2]]$message$count, 5L)
    expect_length(new[[2]]$message$candidates, 5L)
    expect_identical(new[[2]]$message$ns, session$ns(""))

    # keys that did not change are not sent again
    n1 <- length(sv_dm_msgs(session))
    rv(dm::dm_rm_fk(d, queries, closed_by, staff))
    session$flushReact()
    expect_length(sv_dm_msgs(session), n1)

    # no key left on the canvas: an empty list, so the browser drops what it drew
    rv(list(ae = mtcars))
    session$flushReact()
    keys <- sv_dm_msgs(session, "sideview_suggested_mappings")
    expect_length(keys, 3L)
    expect_false(keys[[3]]$message$open)
    expect_identical(keys[[3]]$message$count, 0L)
    expect_identical(keys[[3]]$message$candidates, list())
  })
})

test_that("module: verbs that change the keys send them, after the card message", {
  d <- sv_dm_fixture()
  shiny::testServer(sideviewServer, args = list(id = "m", cards = d), {
    px <- session$getReturned()
    # before ready nothing is sent or queued: the keys are read when the canvas opens
    expect_identical(sv_remove_card(px, "lab results"), px)
    session$setInputs(sideview_ready = list(nonce = 1))
    keys <- sv_dm_msgs(session, "sideview_suggested_mappings")
    expect_length(keys, 1L)
    expect_identical(keys[[1]]$message$count, 4L)
    last_types <- function(n) vapply(utils::tail(sv_dm_msgs(session), n), function(m) m$type, "")

    sv_remove_card(px, "staff")
    expect_identical(last_types(2L), c("sideview_card_remove", "sideview_suggested_mappings"))
    last <- utils::tail(sv_dm_msgs(session), 1L)[[1]]$message
    expect_false(last$open)
    expect_identical(last$count, 2L)

    # a plain table over the child: its keys go with it
    sv_replace_card(px, "ae", sv_cdisc_fixtures()$ae)
    expect_identical(last_types(2L), c("sideview_card_replace", "sideview_suggested_mappings"))
    expect_identical(utils::tail(sv_dm_msgs(session), 1L)[[1]]$message$count, 0L)

    n0 <- length(sv_dm_msgs(session, "sideview_suggested_mappings"))
    sv_add_card(px, mtcars, "cars")
    expect_length(sv_dm_msgs(session, "sideview_suggested_mappings"), n0)
  })
})

test_that("module: the first keys a ready canvas gets open it, also when the dm comes late", {
  d <- sv_dm_fixture()
  rv <- shiny::reactiveVal(NULL)
  late <- shiny::reactive({
    shiny::req(rv())
  })
  shiny::testServer(sideviewServer, args = list(id = "m", cards = late), {
    session$setInputs(sideview_ready = list(nonce = 1))
    session$flushReact()
    expect_length(sv_dm_msgs(session, "sideview_suggested_mappings"), 0L)
    rv(d)
    session$flushReact()
    keys <- sv_dm_msgs(session, "sideview_suggested_mappings")
    expect_length(keys, 1L)
    expect_true(keys[[1]]$message$open)
    expect_identical(utils::tail(sv_dm_msgs(session), 1L)[[1]]$type, "sideview_suggested_mappings")
    rv(dm::dm_rm_fk(d, queries, closed_by, staff))
    session$flushReact()
    expect_false(sv_dm_msgs(session, "sideview_suggested_mappings")[[2]]$message$open)
  })
})

test_that("module: a dm with no foreign key has opened the canvas, so keys added later are an update", {
  testthat::skip_if_not_installed("dm")
  bare <- dm::dm(staff = data.frame(staff_id = 1:3),
                 queries = data.frame(query_id = 1:3, raised_by = 1:3))
  rv <- shiny::reactiveVal(bare)
  shiny::testServer(sideviewServer, args = list(id = "m", cards = rv), {
    session$setInputs(sideview_ready = list(nonce = 1))
    session$flushReact()
    expect_length(sv_dm_msgs(session, "sideview_suggested_mappings"), 0L)
    keyed <- dm::dm_add_fk(dm::dm_add_pk(bare, staff, staff_id), queries, raised_by, staff)
    rv(keyed)
    session$flushReact()
    keys <- sv_dm_msgs(session, "sideview_suggested_mappings")
    expect_length(keys, 1L)
    expect_false(keys[[1]]$message$open)
  })
})

test_that("module: a reactive that becomes a mixed list keeps the old cards and warns once", {
  d <- sv_dm_fixture()
  rv <- shiny::reactiveVal(d)
  shiny::testServer(sideviewServer, args = list(id = "m", cards = rv), {
    px <- session$getReturned()
    session$setInputs(sideview_ready = list(nonce = 1))
    session$flushReact()
    n0 <- length(sv_dm_msgs(session))
    expect_warning({
      rv(list(d, mtcars))
      session$flushReact()
    }, sv_dm_alone, fixed = TRUE)
    expect_no_warning({
      rv(list(d, iris))
      session$flushReact()
    })
    expect_identical(px$cards(), sv_dm_tables)
    expect_length(sv_dm_msgs(session), n0)
    # the canvas follows `cards` again once it can be read
    rv(list(a = mtcars))
    session$flushReact()
    expect_identical(px$cards(), "a")
  })
})

test_that("module: a reactive that starts as a mixed list warns once and starts empty", {
  d <- sv_dm_fixture()
  rv <- shiny::reactiveVal(list(d, mtcars))
  warned <- testthat::capture_warnings(
    shiny::testServer(sideviewServer, args = list(id = "m", cards = rv), {
      px <- session$getReturned()
      expect_length(px$cards(), 0L)
      session$flushReact()
      expect_length(px$cards(), 0L)
    })
  )
  expect_length(warned, 1L)
  expect_match(warned[1], "sideviewServer(\"m\")", fixed = TRUE)
  expect_match(warned[1], sv_dm_alone, fixed = TRUE)
})

test_that("module: every card knows where its rows are, from the object that was passed", {
  testthat::skip_if_not_installed("duckdb")
  testthat::skip_if_not_installed("dbplyr")
  con1 <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con1, shutdown = TRUE))
  con2 <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con2, shutdown = TRUE))
  for (con in list(con1, con2)) DBI::dbWriteTable(con, "t", data.frame(id = 1:3))
  one <- sv_data_source(dplyr::tbl(con1, "t"))$id
  two <- sv_data_source(dplyr::tbl(con2, "t"))$id
  expect_false(identical(one, two))
  ready_lazy <- sv_normalize(dplyr::tbl(con2, "t"), name = "ready_lazy")
  expect_null(ready_lazy[["data_source"]])
  # a ready-made card with no source object: nothing to judge by
  plain <- new_sideview_card(name = "plain", data = data.frame(id = 1:3))
  cards <- list(mem = mtcars, one = dplyr::tbl(con1, "t"), ready_lazy, plain)
  ids <- function(px, nms) {
    lapply(stats::setNames(nm = nms), function(n) px$ctl$store$get(n)[["data_source"]]$id)
  }
  want <- list(mem = "memory", one = one, ready_lazy = two, plain = NULL)

  shiny::testServer(sideviewServer, args = list(id = "m", cards = cards), {
    px <- session$getReturned()
    expect_identical(ids(px, names(want)), want)
    session$setInputs(sideview_ready = list(nonce = 1))
    sent <- lapply(sv_dm_msgs(session, "sideview_card_add"), function(m) m$message$card)
    expect_identical(lapply(sent, function(cd) cd$dataSource$id), unname(want))
    expect_identical(sent[[2]]$dataSource$label, "DuckDB")

    sv_add_card(px, dplyr::tbl(con2, "t"), "added")
    sv_add_card(px, ready_lazy, "added_ready")
    sv_add_card(px, plain, "added_plain")
    expect_identical(ids(px, c("added", "added_ready", "added_plain")),
                     list(added = two, added_ready = two, added_plain = NULL))
    sv_replace_card(px, "added", dplyr::tbl(con1, "t"))
    sv_replace_card(px, "added_ready", mtcars)
    sv_replace_card(px, "added_plain", ready_lazy)
    expect_identical(ids(px, c("added", "added_ready", "added_plain")),
                     list(added = one, added_ready = "memory", added_plain = two))
  })

  rv <- shiny::reactiveVal(cards)
  shiny::testServer(sideviewServer, args = list(id = "m", cards = rv), {
    px <- session$getReturned()
    session$setInputs(sideview_ready = list(nonce = 1))
    session$flushReact()
    expect_identical(ids(px, names(want)), want)
    expect_length(sv_dm_msgs(session, "sideview_card_replace"), 0L)
    rv(c(cards, list(late = dplyr::tbl(con2, "t"))))
    session$flushReact()
    expect_identical(ids(px, "late"), list(late = two))
    expect_length(sv_dm_msgs(session, "sideview_card_replace"), 0L)
  })
})
