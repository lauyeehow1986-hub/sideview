test_that("an in-memory dm card is written by its code_ref", {                     # Review Focus 1
  out <- run_pipeline_js("
    const p = new P.Pipeline({ pipe: '%>%' });
    p.setTables({
      ae: { codeRef: 'dm::pull_tbl(my_dm, ae)', dm: { expr: 'my_dm' } },
      dm: { codeRef: 'dm::pull_tbl(my_dm, dm)', dm: { expr: 'my_dm' } }
    });
    p.addJoinKeys('ae', 'dm', [{ left: 'USUBJID', right: 'USUBJID' }], 'left_join');
    out = p.compose();")
  expect_match(out, "dm::pull_tbl(my_dm, ae) %>%", fixed = TRUE)
  expect_match(out, "dplyr::left_join(dm::pull_tbl(my_dm, dm)", fixed = TRUE)
  expect_parses(out)

  # the code needs nothing but the user's dm
  skip_if_not_installed("dm")
  env <- new.env(parent = baseenv())
  env$my_dm <- sv_dm_fixture()
  env$`%>%` <- dplyr::`%>%`
  res <- eval(parse(text = out), envir = env)
  expect_s3_class(res, "data.frame")
  expect_identical(nrow(res), nrow(sv_cdisc_fixtures()$ae))
})

test_that("a card with no dm and a different codeRef that is not lazy composes by its name", {
  out <- run_pipeline_js("
    const p = new P.Pipeline({ pipe: '%>%' });
    p.setTables({ ae: { codeRef: 'something_else(ae)' }, dm: {} });
    p.addJoinKeys('ae', 'dm', [{ left: 'USUBJID', right: 'USUBJID' }], 'left_join');
    out = p.compose();")
  expect_match(out, "ae %>%", fixed = TRUE)
  expect_false(grepl("something_else", out, fixed = TRUE))
  expect_parses(out)
})

test_that("a dm card made without an expression is written by its table name", {
  out <- run_pipeline_js("
    const p = new P.Pipeline({ pipe: '%>%' });
    p.setTables({ 'lab results': { codeRef: 'lab results', dm: { expr: null } } });
    out = { dm: p.tables['lab results'].dm, ref: p.refFor('lab results') };")
  expect_null(out$dm$expr)
  expect_identical(out$ref, "`lab results`")
})

test_that("Pipeline.tables holds the dm fields, with defaults", {
  out <- run_pipeline_js("
    const p = new P.Pipeline({});
    p.setTables({
      a: {},
      b: { dm: { expr: 'my_dm' }, dmKeys: { pk: ['id'], fks: [] },
           source: { id: 'duckdb:1', label: 'duckdb' }, derived: true, tabular: false,
           colNames: ['id', 'x'] }
    });
    out = p.tables;")
  a <- out$a
  expect_null(a$dm)
  expect_null(a$dmKeys)
  expect_identical(a$source, list(id = "memory", label = "memory"))
  expect_false(a$derived)
  expect_true(a$tabular)
  expect_identical(a$colNames, list())
  expect_false(a$partial)
  b <- out$b
  expect_identical(b$dm, list(expr = "my_dm"))
  expect_identical(b$dmKeys, list(pk = list("id"), fks = list()))
  expect_identical(b$source, list(id = "duckdb:1", label = "duckdb"))
  expect_true(b$derived)
  expect_false(b$tabular)
  expect_identical(b$colNames, list("id", "x"))
})

test_that("setTables with only dmKeys changed reports a change", {
  out <- run_pipeline_js("
    const p = new P.Pipeline({});
    const meta = k => ({ ae: { codeRef: 'dm::pull_tbl(my_dm, ae)', dm: { expr: 'my_dm' },
                               dmKeys: { pk: k, fks: [] } } });
    out = { first: p.setTables(meta(['a'])), same: p.setTables(meta(['a'])),
            keys: p.setTables(meta(['a', 'b'])) };")
  expect_true(out$first)
  expect_false(out$same)
  expect_true(out$keys)
})

test_that("auto-clean code takes an in-memory table written as a call", {
  disc <- sv_detect_discrepancies(c("male", "Female"), c("Male", "Female"))
  ref <- "dm::pull_tbl(my_dm, ae)"
  plain <- sv_auto_clean_rules(disc, df_name = ref, col = "AESEV", df_is_code = TRUE)
  expect_match(plain, "dplyr::mutate(dm::pull_tbl(my_dm, ae), ", fixed = TRUE)
  expect_false(grepl("collect", plain, fixed = TRUE))
  expect_false(grepl("`dm::", plain, fixed = TRUE))
  expect_parses(plain)

  piped <- sv_auto_clean_rules(disc, df_name = ref, col = "AESEV", pipe = TRUE, df_is_code = TRUE)
  expect_match(piped, "dm::pull_tbl(my_dm, ae) %>% dplyr::mutate(", fixed = TRUE)
  expect_false(grepl("collect", piped, fixed = TRUE))
  expect_false(grepl("`dm::", piped, fixed = TRUE))
  expect_parses(piped)
})

# The engine fills Pipeline.tables from the card elements, in the widget and in the gadget.
sv_dm_table_js <- "(() => {
  const eng = document.querySelector('.sideview-container')._sideviewInstance;
  const t = eng.pipeline.tables['%s'];
  return { dm: t.dm, dmKeys: t.dmKeys, source: t.source, derived: t.derived,
           tabular: t.tabular, colNames: t.colNames, ref: eng.pipeline.refFor('%s') };
})()"

test_that("the widget fills Pipeline.tables from its cards, and column names survive a rename", {
  skip_if_no_browser()
  skip_if_not_installed("dm")
  dir <- withr::local_tempdir()
  file <- file.path(dir, "dm.html")
  my_dm <- sv_dm_fixture()
  w <- sideview_widget(my_dm)
  suppressMessages(save_sideview(w, file, selfcontained = FALSE))
  url <- paste0("file:///", gsub("\\\\", "/", normalizePath(file)))
  b <- sv_open_page(url, wait_for = "!!document.querySelector('.sideview-card .sideview-col-port')")
  withr::defer(try(b$close(), silent = TRUE))
  expect_true(attr(b, "sv_ready"))

  ae <- sv_js(b, sprintf(sv_dm_table_js, "ae", "ae"))
  expect_identical(ae$ref, "dm::pull_tbl(my_dm, ae)")
  expect_identical(ae$dm, list(expr = "my_dm"))
  expect_identical(unlist(ae$dmKeys$pk), c("STUDYID", "USUBJID", "AESEQ"))
  expect_identical(ae$source$id, "memory")
  expect_false(ae$derived)
  expect_true(ae$tabular)
  expect_identical(unlist(ae$colNames), names(sv_cdisc_fixtures()$ae))

  renamed <- sv_js(b, "(() => {
    const eng = document.querySelector('.sideview-container')._sideviewInstance;
    const card = Array.from(eng.cards.values()).find(c => c.name === 'ae');
    const vt = card.virtualTable || card.element._virtualTable;
    vt.renameColumn('USUBJID', 'SUBJ');
    eng.syncTableMeta();
    return { now: vt.colNames, meta: eng.pipeline.tables.ae.colNames };
  })()")
  expect_true("SUBJ" %in% unlist(renamed$now))
  expect_identical(unlist(renamed$meta), names(sv_cdisc_fixtures()$ae))

  added <- sv_js(b, "(() => {
    const eng = document.querySelector('.sideview-container')._sideviewInstance;
    eng.addCard({ id: 'derived_1', name: 'derived_1', type: 'grid', derived: true, dims: [0, 2],
                  columns: [{ name: 'a' }, { name: 'b' }], data: { a: [], b: [] } }, 9);
    eng.addCard({ id: 'pretty', name: 'pretty', type: 'html', dims: [1, 1], columns: [],
                  html_content: '<table></table>',
                  dataSource: { id: 'x', label: '<b>x</b>' } }, 10);
    const pick = n => eng.pipeline.tables[n];
    return { derived: pick('derived_1'), pretty: pick('pretty') };
  })()")
  expect_true(added$derived$derived)
  expect_true(added$derived$tabular)
  expect_identical(unlist(added$derived$colNames), c("a", "b"))
  expect_false(added$pretty$tabular)
  expect_false(added$pretty$derived)
  expect_identical(added$pretty$source, list(id = "x", label = "<b>x</b>"))
  expect_length(attr(b, "sv_errors")(), 0)
})

test_that("the gadget fills Pipeline.tables, including a table with no rows", {
  skip_if_no_browser()
  skip_if_not_installed("dm")
  app <- sv_start_app("
    my_dm <- dm::dm(visits = visits, empty = data.frame(id = integer(), note = character()))
    sideview(my_dm, run = FALSE)")
  withr::defer(app$proc$kill())
  b <- sv_open_page(app$url)
  withr::defer(try(b$close(), silent = TRUE))
  expect_true(attr(b, "sv_ready"))

  visits <- sv_js(b, sprintf(sv_dm_table_js, "visits", "visits"))
  expect_identical(visits$ref, "dm::pull_tbl(my_dm, visits)")
  expect_identical(visits$dm, list(expr = "my_dm"))
  expect_identical(visits$source$id, "memory")
  expect_true(visits$tabular)
  expect_identical(unlist(visits$colNames), c("visit_id", "pid", "sbp"))

  empty <- sv_js(b, sprintf(sv_dm_table_js, "empty", "empty"))
  expect_true(empty$tabular)
  expect_identical(unlist(empty$colNames), c("id", "note"))
  expect_length(attr(b, "sv_errors")(), 0)
})
