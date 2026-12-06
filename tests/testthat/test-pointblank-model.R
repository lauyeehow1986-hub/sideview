# dmModel(): the data model as a structure, which dmCode() and pointblankCode() both write from.

sv_dm_model_for <- function(x, body = "out = p.dmModel({});") {
  meta <- list()
  for (card in sv_dm_cards(x, NULL)) {
    p <- sv_card_payload(card)
    meta[[p$name]] <- list(lazy = p$lazy, codeRef = p$codeRef, dm = p$dm, dmKeys = p$dmKeys,
                           source = p$dataSource, derived = FALSE,
                           tabular = is.data.frame(card$data),
                           colNames = as.list(names(card$data)))
  }
  json <- jsonlite::toJSON(meta, auto_unbox = TRUE, null = "null")
  run_pipeline_js(sprintf("const p = new P.Pipeline({ pipe: '%%>%%' });\np.setTables(%s);\n%s",
                          json, body))
}

sv_model_table <- function(out, name) {
  hit <- Filter(function(t) identical(t$name, name), out$tables)
  hit[[1]]
}

test_that("dmModel lists the keys of a dm, with the declared foreign keys", {
  out <- sv_dm_model_for(sv_dm_fixture())
  expect_identical(vapply(out$tables, function(t) t$name, ""),
                   c("dm", "ae", "lab results", "staff", "queries"))
  ae <- sv_model_table(out, "ae")
  expect_length(ae$fks, 1)
  fk <- ae$fks[[1]]
  expect_identical(fk$child, "ae")
  expect_identical(fk$parent, "dm")
  expect_identical(unlist(fk$cols), c("STUDYID", "USUBJID"))
  expect_true(fk$declared)
  expect_null(fk$orphans)
  dm <- sv_model_table(out, "dm")
  expect_identical(unlist(dm$pk), c("STUDYID", "USUBJID"))
  expect_identical(lapply(dm$uks, unlist), list("SUBJID"))
  expect_length(sv_model_table(out, "queries")$fks, 2)
  expect_true(all(vapply(sv_model_table(out, "queries")$fks, function(f) f$parent == "staff", NA)))
})

test_that("a check under a declared key's sig gives its orphan count; a preview gives none", {
  chk <- "{n_x: 4, matched_x: 3, na_x: 0, n_y: 3, matched_y: 3, na_y: 0, dup_keys_x: 0, dup_keys_y: 0}"
  body <- function(extra = "") sprintf("
    %s
    const sig = P.Pipeline.prototype.joinSig({ table: 'ae', right: 'dm',
      by: [{ left: 'STUDYID', right: 'STUDYID' }, { left: 'USUBJID', right: 'USUBJID' }] });
    const checks = {}; checks[sig] = %s;
    out = p.dmModel(checks);", extra, chk)
  out <- sv_dm_model_for(sv_dm_fixture(), body())
  fk <- sv_model_table(out, "ae")$fks[[1]]
  expect_identical(fk$orphans, 1L)
  expect_true(fk$exact)
  out <- sv_dm_model_for(sv_dm_fixture(), body("p.tables.dm.partial = true;"))
  expect_null(sv_model_table(out, "ae")$fks[[1]]$orphans)
})

test_that("dmOrphanCount is not exact with missing key parts on both sides of a wide key", {
  out <- run_pipeline_js("
    const chk = { n_x: 5, matched_x: 3, na_x: 1, n_y: 5, matched_y: 3, na_y: 1 };
    out = { wide: P.dmOrphanCount(chk, true, 2), one: P.dmOrphanCount(chk, true, 1) };")
  expect_false(out$wide$exact)
  expect_true(out$one$exact)
  expect_gte(out$wide$n, 0)
})

test_that("a foreign key between tables on different sources is left out, with a note", {
  out <- run_pipeline_js("
    const p = new P.Pipeline({ pipe: '%>%' });
    p.setTables({
      a: { source: { id: 'memory' }, colNames: ['k', 'x'] },
      b: { source: { id: 'duckdb:1', label: 'duckdb' }, colNames: ['k', 'y'] }
    });
    p.addJoinKeys('a', 'b', [{ left: 'k', right: 'k' }], 'left_join');
    const step = p.steps.filter(function (s) { return s.kind === 'join'; })[0];
    const checks = {};
    checks[p.joinSig(step)] = { n_x: 3, matched_x: 3, na_x: 0, n_y: 3, matched_y: 3, na_y: 0,
      dup_keys_x: 1, dup_keys_y: 0 };
    out = { model: p.dmModel(checks), code: p.dmCode(checks).code };")
  expect_length(out$model$tables, 2)
  b <- sv_model_table(out$model, "b")
  expect_identical(unlist(b$pk), "k")
  for (t in out$model$tables) expect_length(t$fks, 0)
  texts <- vapply(out$model$notes, function(n) n$text, "")
  expect_true("a: the key to b is left out because the two tables are on different sources" %in% texts)
  expect_identical(out$code, "")
})

test_that("two Arrow cards are different sources", {
  out <- run_pipeline_js("
    const p = new P.Pipeline({ pipe: '%>%' });
    p.setTables({
      a: { lazy: 'arrow', colNames: ['k'], dmKeys: { pk: ['k'], uks: [], fks: [] } },
      b: { lazy: 'arrow', colNames: ['k'],
           dmKeys: { pk: null, uks: [], fks: [{ cols: ['k'], ref_table: 'a', ref_cols: ['k'] }] } }
    });
    out = p.dmModel({});")
  expect_length(sv_model_table(out, "b")$fks, 0)
  texts <- vapply(out$notes, function(n) n$text, "")
  expect_identical(texts, "b: the key to a is left out because the two tables are on different sources")
  expect_false(out$notes[[1]]$dm)
})
