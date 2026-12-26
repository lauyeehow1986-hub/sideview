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

# ---- dmCode(): the data model as dm code -----------------------------------------------------------

# Run dmCode() on hand-made cards. `body` sets `cards`, `steps` and `res` (one join-check result
# per step, null or absent: not checked).
dm_js <- function(body, pipe = "%>%") {
  res <- run_pipeline_js(paste0("
    const card = (name, columns, extra) => Object.assign({ name: name, code_ref: P.ident(name),
      source: { id: 'memory', label: 'memory' }, tabular: true, derived: false, partial: false,
      is_lazy: false, lazy_source: null, dm_keys: null, columns: columns }, extra || {});
    const keys = (pk, uks, fks) => ({ pk: pk || null, uks: uks || [], fks: fks || [] });
    const fk = (cols, table, refs) => ({ cols: cols, ref_table: table, ref_cols: refs });
    let nextId = 0;
    const join = (a, b, pairs, extra) => Object.assign({ id: ++nextId, kind: 'join', table: a,
      right: b, type: 'left_join', enabled: true,
      by: pairs.map(p => ({ left: p[0], right: p[1] })) }, extra || {});
    const uniq = (dx, dy, nx, ny) => ({ dup_keys_x: dx, dup_keys_y: dy, na_x: nx || 0, na_y: ny || 0 });
    let cards = [], steps = [], res = [];
    ", body, "
    const checks = {};
    steps.forEach((s, i) => { if (res[i]) checks[P.Pipeline.prototype.joinSig.call(null, s)] = res[i]; });
    out = P.dmCode(cards, checks, { steps: steps, pipe: '", pipe, "' });"))
  res$notes <- as.character(unlist(res$notes))
  if (nzchar(res$code)) expect_parses(res$code)
  res
}

dm_lines <- function(...) paste(c(...), collapse = " %>%\n  ")

# ae and dm joined on USUBJID, with `check` as the join check's reply
ae_dm <- function(check, extra = "") {
  dm_js(paste0("
    cards = [card('ae', ['USUBJID', 'AESEQ']), card('dm', ['USUBJID', 'AGE'])];
    steps = [join('ae', 'dm', [['USUBJID', 'USUBJID']])];
    res = [", check, "];", extra))
}

test_that("a hand-drawn join makes the unique side the parent", {
  out <- run_pipeline_js("
    const cards = [
      { name: 'ae', code_ref: 'ae', source: { id: 'memory', label: 'memory' }, tabular: true, columns: ['USUBJID', 'AESEQ'] },
      { name: 'dm', code_ref: 'dm_tbl', source: { id: 'memory', label: 'memory' }, tabular: true, columns: ['USUBJID', 'AGE'] }];
    const steps = [{ id: 1, kind: 'join', table: 'ae', right: 'dm', type: 'left_join', enabled: true,
                     by: [{ left: 'USUBJID', right: 'USUBJID' }] }];
    const sig = P.Pipeline.prototype.joinSig.call(null, steps[0]);
    out = P.dmCode(cards, { [sig]: { dup_keys_x: 3, dup_keys_y: 0, na_x: 0, na_y: 0 } }, { steps, pipe: '%>%' });")
  expect_parses(out$code)
  expect_identical(out$code, paste0(
    "dm::dm(ae, dm = dm_tbl) %>%\n  dm::dm_add_pk(dm, USUBJID) %>%\n  dm::dm_add_fk(ae, USUBJID, dm)"))
  expect_length(out$notes, 0)
})

test_that("when only the left table is unique the foreign key points at it", {
  out <- ae_dm("uniq(0, 2)")
  expect_identical(out$code, dm_lines("dm::dm(ae, dm)", "dm::dm_add_pk(ae, USUBJID)",
                                      "dm::dm_add_fk(dm, USUBJID, ae)"))
  expect_length(out$notes, 0)
})

test_that("when both sides are unique the right table is the parent", {
  expect_identical(ae_dm("uniq(0, 0)")$code,
                   dm_lines("dm::dm(ae, dm)", "dm::dm_add_pk(dm, USUBJID)",
                            "dm::dm_add_fk(ae, USUBJID, dm)"))
})

test_that("a join with no unique side gives no foreign key, in a note above the code", {
  out <- ae_dm("uniq(1, 2)")
  expect_identical(out$notes, "ae ~ dm: neither side has one row per key, so no foreign key")
  expect_identical(out$code, paste0(
    "# ae ~ dm: neither side has one row per key, so no foreign key\ndm::dm(ae, dm)"))
})

test_that("a join that was not checked gives no foreign key", {
  out <- ae_dm("null")
  expect_identical(out$notes, "ae ~ dm: the join has not been checked, so no foreign key")
  expect_identical(out$code, paste0("# ", out$notes, "\ndm::dm(ae, dm)"))
})

test_that("a failed join check gives no foreign key", {
  out <- ae_dm("{ error: 'Not in dm: USUBJID' }")
  expect_identical(out$notes, "ae ~ dm: the join check failed, so no foreign key")
  expect_identical(out$code, paste0("# ", out$notes, "\ndm::dm(ae, dm)"))
})

test_that("a preview on either side leaves the parent unknown", {
  for (side in c("ae", "dm")) {
    out <- ae_dm("uniq(1, 0)",
                 sprintf("cards.find(c => c.name === '%s').partial = true;", side))
    note <- sprintf("%s is a preview here, so the parent side is unknown", side)
    expect_identical(out$notes, note)
    expect_identical(out$code, paste0("# ", note, "\ndm::dm(ae, dm)"))
  }
})

test_that("a check that R answered from preview rows leaves the parent unknown", {
  for (side in c("ae", "dm")) {
    out <- ae_dm(sprintf("Object.assign(uniq(1, 0), { preview_tables: ['%s'] })", side))
    note <- sprintf("%s is a preview here, so the parent side is unknown", side)
    expect_identical(out$notes, note)
    expect_identical(out$code, paste0("# ", note, "
dm::dm(ae, dm)"))
  }
})

test_that("a key that is not a column of the table itself gives no foreign key", {
  out <- dm_js("
    cards = [card('ae', ['USUBJID']), card('dm', ['USUBJID'])];
    steps = [join('ae', 'dm', [['SUBJ', 'USUBJID']])];
    res = [uniq(1, 0)];")
  expect_identical(out$notes, "ae ~ dm: SUBJ is not a column of ae itself, so no foreign key")
  expect_identical(out$code, paste0("# ", out$notes, "\ndm::dm(ae, dm)"))
  right <- dm_js("
    cards = [card('ae', ['USUBJID']), card('dm', ['USUBJID'])];
    steps = [join('ae', 'dm', [['USUBJID', 'USUBJID'], ['USUBJID', 'ID']])];
    res = [uniq(1, 0)];")
  expect_identical(right$notes, "ae ~ dm: ID is not a column of dm itself, so no foreign key")
})

test_that("semi and anti joins count, and the join type does not matter", {
  for (type in c("semi_join", "anti_join", "full_join")) {
    out <- dm_js(sprintf("
      cards = [card('ae', ['USUBJID']), card('dm', ['USUBJID'])];
      steps = [join('ae', 'dm', [['USUBJID', 'USUBJID']], { type: '%s' })];
      res = [uniq(1, 0)];", type))
    expect_match(out$code, "dm::dm_add_fk(ae, USUBJID, dm)", fixed = TRUE)
  }
})

test_that("a disabled step, other step kinds and a join with no key pairs give nothing", {
  out <- dm_js("
    cards = [card('ae', ['USUBJID']), card('dm', ['USUBJID'])];
    steps = [join('ae', 'dm', [['USUBJID', 'USUBJID']], { enabled: false }),
             join('dm', 'ae', []),
             { id: 99, kind: 'filter', table: 'ae', enabled: true, conds: [] }];
    res = [uniq(1, 0), uniq(1, 0)];")
  expect_identical(out$code, "dm::dm(ae, dm)")
  expect_length(out$notes, 0)
})

test_that("derived and non-tabular cards, and joins to them, are ignored", {
  out <- dm_js("
    cards = [card('ae', ['USUBJID']), card('ae_unmatched', ['USUBJID'], { derived: true }),
             card('pretty', [], { tabular: false, source: { id: 'db:1', label: 'DuckDB' } }),
             card('dm', ['USUBJID'])];
    steps = [join('ae_unmatched', 'dm', [['USUBJID', 'USUBJID']]),
             join('ae', 'pretty', [['USUBJID', 'USUBJID']])];
    res = [uniq(1, 0), uniq(1, 0)];")
  expect_identical(out$code, "dm::dm(ae, dm)")
  expect_length(out$notes, 0)
})

test_that("a join-derived parent with missing keys keeps its key, with a note", {
  out <- dm_js("
    cards = [card('lb', ['STUDYID', 'USUBJID']), card('dm', ['STUDYID', 'USUBJID'])];
    steps = [join('lb', 'dm', [['STUDYID', 'STUDYID'], ['USUBJID', 'USUBJID']])];
    res = [uniq(2, 0, 0, 1)];")
  note <- paste0("dm: the key STUDYID, USUBJID has missing values; ",
                 "dm::dm_examine_constraints() will report it")
  expect_identical(out$notes, note)
  expect_identical(out$code, paste0("# ", note, "\n", dm_lines(
    "dm::dm(lb, dm)", "dm::dm_add_pk(dm, c(STUDYID, USUBJID))",
    "dm::dm_add_fk(lb, c(STUDYID, USUBJID), dm)")))
  # the left side as parent reads na_x; missing values on the child say nothing
  left <- dm_js("
    cards = [card('ae', ['id']), card('dm', ['id'])];
    steps = [join('ae', 'dm', [['id', 'id']])];
    res = [uniq(0, 2, 3, 0)];")
  expect_identical(left$notes,
    "ae: the key id has missing values; dm::dm_examine_constraints() will report it")
  expect_length(ae_dm("uniq(2, 0, 5, 0)")$notes, 0)
})

# ---- a join-derived key with child rows that have no parent row ------------------------------------

orphan_note <- function(child = "ch", parent = "p") {
  sprintf("%s: some keys have no row in %s; dm::dm_examine_constraints() will report it", child, parent)
}

# What dmCode() writes for one join of the data frames `ch` (child) and `p` (parent, one row per key),
# from the reply of each check: in memory, on duckdb and the browser's twin. `swap` draws the join
# from the parent to the child, so that the child is the check's y. Every check must give the same
# notes. The code from the in-memory check is run, and `fails` says whether dm reports the foreign key.
dm_orphan_run <- function(ch, p, by, swap = FALSE, rule = NULL) {
  tables <- if (swap) list(p = p, ch = ch) else list(ch = ch, p = p)
  x <- tables[[1]]
  y <- tables[[2]]
  by_xy <- stats::setNames(by, by)
  checks <- list(memory = sv_join_diagnostics_json(sv_join_diagnostics(x, y, by_xy, rule = rule)))
  if (requireNamespace("duckdb", quietly = TRUE) && requireNamespace("dbplyr", quietly = TRUE)) {
    con <- DBI::dbConnect(duckdb::duckdb())
    on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
    DBI::dbWriteTable(con, "x", x)
    DBI::dbWriteTable(con, "y", y)
    checks$lazy <- sv_join_diagnostics_json(
      sv_join_diagnostics(dplyr::tbl(con, "x"), dplyr::tbl(con, "y"), by_xy, rule = rule))
  }
  json <- function(v) {
    as.character(jsonlite::toJSON(v, auto_unbox = TRUE, null = "null", na = "null", Date = "ISO8601"))
  }
  step <- list(id = 1, kind = "join", table = names(tables)[1], right = names(tables)[2],
               type = "left_join", enabled = TRUE,
               by = lapply(by, function(col) list(left = col, right = col)))
  step$rule <- rule
  cards <- lapply(names(tables), function(n) {
    list(name = n, code_ref = n, source = list(id = "memory", label = "memory"), tabular = TRUE,
         columns = as.list(names(tables[[n]])))
  })
  types <- function(df) lapply(df, function(v) class(v)[1])
  res <- run_pipeline_js(sprintf("
    const step = %s, cards = %s, replies = %s;
    replies.browser = P.joinDiagnostics(%s, %s, step.by,
      { rule: step.rule, xTypes: %s, yTypes: %s });
    out = {};
    Object.keys(replies).forEach(k => {
      out[k] = P.dmCode(cards, { [P.Pipeline.prototype.joinSig.call(null, step)]: replies[k] },
                        { steps: [step], pipe: '%%>%%' });
    });",
    json(step), json(cards), json(checks),
    json(lapply(x, as.list)), json(lapply(y, as.list)), json(types(x)), json(types(y))))
  notes <- lapply(res, function(r) as.character(unlist(r$notes)))
  for (k in names(notes)) expect_identical(notes[[k]], notes$memory, info = paste(k, "check"))
  env <- new.env(parent = baseenv())
  env$ch <- ch
  env$p <- p
  env$`%>%` <- dplyr::`%>%`
  built <- eval(parse(text = res$memory$code), env)
  found <- as.data.frame(dm::dm_examine_constraints(built))
  fk <- found[found$kind == "FK", ]
  expect_identical(nrow(fk), 1L)
  list(notes = notes$memory, fails = !fk$is_key, checks = names(notes))
}

test_that("the orphan note appears exactly when dm_examine_constraints() fails the join's key", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("dm")
  num <- function(...) data.frame(id = c(...))
  two <- function(a, b) data.frame(a = a, b = b)
  ab <- c("a", "b")
  cases <- list(
    "all child keys found" = list(num(1, 1, 2), num(1, 2, 3), "id", FALSE),
    "one orphan" = list(num(1, 2, 9), num(1, 2, 3), "id", TRUE),
    "missing child key only" = list(num(1, 2, NA), num(1, 2, 3), "id", FALSE),
    "missing child key and an orphan" = list(num(1, NA, 9), num(1, 2), "id", TRUE),
    "missing key on both sides" = list(num(1, NA, NA), num(1, NA), "id", FALSE),
    # the child's missing keys have a partner here, and must not be taken off the unmatched rows
    "missing keys on both sides and an orphan" = list(num(1, NA, NA, 9), num(1, NA), "id", TRUE),
    "missing parent key and an orphan" = list(num(1, 9), num(1, NA), "id", TRUE),
    "compound, all found" = list(two(1:2, 1:2), two(1:3, 1:3), ab, FALSE),
    "compound, orphan" = list(two(c(1, 1), c(1, 2)), two(1:2, 1:2), ab, TRUE),
    "compound, partly missing child key only" = list(two(c(1, 9), c(1, NA)), two(1:2, 1:2), ab, FALSE),
    "compound, partly missing child key and an orphan" =
      list(two(c(1, 9, 9), c(1, NA, 9)), two(1:2, 1:2), ab, TRUE),
    "compound, missing parts on both sides, no orphan" =
      list(two(c(1, 1), c(1, NA)), two(c(1, 2), c(1, NA)), ab, FALSE),
    "compound, more orphans than missing child keys" =
      list(two(c(1, 8, 9), c(NA, 8, 9)), two(c(2, 1), c(NA, 1)), ab, TRUE))
  for (name in names(cases)) {
    case <- cases[[name]]
    for (swap in c(FALSE, TRUE)) {
      ch <- case[[1]]
      # with both sides unique the right table is the parent: a swapped join needs a child that repeats
      if (swap && !anyDuplicated(ch)) ch <- rbind(ch, ch[1L, , drop = FALSE])
      run <- dm_orphan_run(ch, case[[2]], case[[3]], swap = swap)
      expect_identical(run$fails, case[[4]], info = paste(name, swap))
      expect_identical(orphan_note() %in% run$notes, case[[4]], info = paste(name, swap))
    }
  }
})

test_that("with a date rule, a row the rule drops is not taken for an orphan", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("dm")
  day <- function(...) as.Date("2026-01-01") + c(...)
  p <- data.frame(id = c(1, 2), from = day(0, 0), to = day(10, 10))
  rule <- list(shape = "between", xCol = "d", yFrom = "from", yTo = "to")
  for (case in list(
    list(data.frame(id = c(1, 1, 2), d = day(1, 50, 60)), FALSE),   # keys found, rows outside the range
    list(data.frame(id = c(1, 1, 9), d = day(1, 50, 2)), TRUE),     # an orphan beside a dropped row
    list(data.frame(id = c(1, 1, NA), d = day(1, 50, 2)), FALSE),   # a missing key
    list(data.frame(id = c(1, NA, 9), d = day(1, 2, 50)), TRUE))) {
    run <- dm_orphan_run(case[[1]], p, "id", rule = rule)
    expect_identical(run$fails, case[[2]])
    expect_identical(orphan_note() %in% run$notes, case[[2]])
  }
})

test_that("with several key columns and missing parts on both sides an orphan can go unseen", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("dm")
  # one (1, NA) child row has a partner in the parent; the counts cannot tell such a row from one
  # with none, so each is taken to have none: the note is never wrong, but here it is not written
  run <- dm_orphan_run(data.frame(a = c(1, 1, 9), b = c(NA, NA, 9)),
                       data.frame(a = c(1, 1), b = c(NA, 1)), c("a", "b"))
  expect_true(run$fails)
  expect_false(orphan_note() %in% run$notes)
})

test_that("the orphan note names the child, and a check without the counts gives none", {
  out <- dm_js("
    cards = [card('dm', ['id']), card('ae', ['id'])];
    steps = [join('dm', 'ae', [['id', 'id']])];
    res = [Object.assign(uniq(0, 2), { n_x: 3, matched_x: 3, n_y: 6, matched_y: 5 })];")
  expect_identical(out$notes, orphan_note("ae", "dm"))
  expect_identical(out$code, paste0("# ", out$notes, "\n", dm_lines(
    "dm::dm(dm, ae)", "dm::dm_add_pk(dm, id)", "dm::dm_add_fk(ae, id, dm)")))
  expect_length(ae_dm("uniq(2, 0)")$notes, 0)
})

test_that("a second key set on a join-derived parent becomes a unique key", {
  out <- dm_js("
    cards = [card('ae', ['USUBJID']), card('lb', ['SUBJID']), card('dm', ['USUBJID', 'SUBJID'])];
    steps = [join('ae', 'dm', [['USUBJID', 'USUBJID']]), join('lb', 'dm', [['SUBJID', 'SUBJID']])];
    res = [uniq(1, 0), uniq(1, 0)];")
  expect_identical(out$code, dm_lines(
    "dm::dm(ae, lb, dm)", "dm::dm_add_pk(dm, USUBJID)", "dm::dm_add_uk(dm, SUBJID)",
    "dm::dm_add_fk(ae, USUBJID, dm)",
    "dm::dm_add_fk(lb, SUBJID, dm, ref_columns = SUBJID)"))
})

test_that("key sets are compared ignoring order and the pairs follow the written key", {
  out <- dm_js("
    cards = [card('ae', ['a', 'b']), card('lb', ['x', 'y']), card('dm', ['a', 'b'])];
    steps = [join('ae', 'dm', [['a', 'a'], ['b', 'b']]), join('lb', 'dm', [['y', 'b'], ['x', 'a']])];
    res = [uniq(1, 0), uniq(1, 0)];")
  expect_identical(out$code, dm_lines(
    "dm::dm(ae, lb, dm)", "dm::dm_add_pk(dm, c(a, b))",
    "dm::dm_add_fk(ae, c(a, b), dm)", "dm::dm_add_fk(lb, c(x, y), dm)"))
  # against a unique key too: written once, referenced in its order
  uk <- dm_js("
    cards = [card('ae', ['id']), card('lb', ['a', 'b']), card('mh', ['p', 'q']),
             card('dm', ['id', 'a', 'b'])];
    steps = [join('ae', 'dm', [['id', 'id']]), join('lb', 'dm', [['a', 'a'], ['b', 'b']]),
             join('mh', 'dm', [['q', 'b'], ['p', 'a']])];
    res = [uniq(1, 0), uniq(1, 0), uniq(1, 0)];")
  expect_identical(uk$code, dm_lines(
    "dm::dm(ae, lb, mh, dm)", "dm::dm_add_pk(dm, id)", "dm::dm_add_uk(dm, c(a, b))",
    "dm::dm_add_fk(ae, id, dm)",
    "dm::dm_add_fk(lb, c(a, b), dm, ref_columns = c(a, b))",
    "dm::dm_add_fk(mh, c(p, q), dm, ref_columns = c(a, b))"))
})

test_that("a join on a declared unique key of a parent with no primary key adds no key", {
  # the join references the columns of the declared unique key, so the parent gets no other key
  out <- dm_js("
    cards = [card('ae', ['SUBJID']),
             card('dm', ['SUBJID'], { dm_keys: keys(null, [['SUBJID']]) })];
    steps = [join('ae', 'dm', [['SUBJID', 'SUBJID']])];
    res = [uniq(1, 0)];")
  expect_identical(out$code, dm_lines(
    "dm::dm(ae, dm)", "dm::dm_add_uk(dm, SUBJID)",
    "dm::dm_add_fk(ae, SUBJID, dm, ref_columns = SUBJID)"))
})

test_that("the same foreign key from two joins is written once", {
  out <- dm_js("
    cards = [card('ae', ['USUBJID']), card('dm', ['USUBJID'])];
    steps = [join('ae', 'dm', [['USUBJID', 'USUBJID']]), join('dm', 'ae', [['USUBJID', 'USUBJID']])];
    res = [uniq(1, 0), uniq(0, 1)];")
  expect_identical(out$code, dm_lines(
    "dm::dm(ae, dm)", "dm::dm_add_pk(dm, USUBJID)", "dm::dm_add_fk(ae, USUBJID, dm)"))
})

test_that("keys are written in card order: primary, unique, then foreign by child and parent", {
  out <- dm_js("
    cards = [card('v', ['pid', 'sid']), card('p', ['pid']), card('s', ['sid'])];
    steps = [join('v', 's', [['sid', 'sid']]), join('v', 'p', [['pid', 'pid']])];
    res = [uniq(1, 0), uniq(1, 0)];")
  expect_identical(out$code, dm_lines(
    "dm::dm(v, p, s)", "dm::dm_add_pk(p, pid)", "dm::dm_add_pk(s, sid)",
    "dm::dm_add_fk(v, pid, p)", "dm::dm_add_fk(v, sid, s)"))
})

test_that("a declared foreign key between two tables stands for every join between them", {
  cards <- "
    cards = [card('ae', ['USUBJID', 'SITE'], { dm_keys: keys(null, [],
               [fk(['USUBJID'], 'dm', ['USUBJID'])]) }),
             card('dm', ['USUBJID', 'SITE'], { dm_keys: keys(['USUBJID']) })];"
  declared <- dm_lines("dm::dm(ae, dm)", "dm::dm_add_pk(dm, USUBJID)",
                       "dm::dm_add_fk(ae, USUBJID, dm)")
  # a join containing the declared key, a join on other columns, and one the other way round
  steps <- c(
    "join('ae', 'dm', [['USUBJID', 'USUBJID'], ['SITE', 'SITE']])" =
      "ae ~ dm: the declared key is used; the drawn join on (USUBJID, SITE) is left out",
    "join('ae', 'dm', [['SITE', 'SITE']])" =
      "ae ~ dm: the declared key is used; the drawn join on (SITE) is left out",
    "join('dm', 'ae', [['SITE', 'USUBJID']])" =
      "dm ~ ae: the declared key is used; the drawn join on (SITE = USUBJID) is left out")
  for (step in names(steps)) {
    out <- dm_js(paste0(cards, "steps = [", step, "]; res = [uniq(1, 0)];"))
    expect_identical(out$notes, steps[[step]])
    expect_identical(out$code, paste0("# ", steps[[step]], "\n", declared))
    unchecked <- dm_js(paste0(cards, "steps = [", step, "];"))
    expect_identical(unchecked$notes, steps[[step]])
  }
})

test_that("a join on the pairs of a declared key leaves nothing out, in either direction and any order", {
  cards <- "
    cards = [card('ae', ['s', 'u', 'x'], { dm_keys: keys(null, [],
               [fk(['s', 'u'], 'dm', ['STUDYID', 'USUBJID']), fk(['x'], 'dm', ['USUBJID'])]) }),
             card('dm', ['STUDYID', 'USUBJID'], { dm_keys: keys(['STUDYID', 'USUBJID']) })];"
  declared <- dm_js(cards)
  for (step in c("join('ae', 'dm', [['s', 'STUDYID'], ['u', 'USUBJID']])",
                 "join('ae', 'dm', [['u', 'USUBJID'], ['s', 'STUDYID']])",
                 "join('dm', 'ae', [['USUBJID', 'u'], ['STUDYID', 's']])",
                 "join('ae', 'dm', [['x', 'USUBJID']])")) {
    # a check that would give both notes of a join-derived key
    out <- dm_js(paste0(cards, "steps = [", step, "];
      res = [Object.assign(uniq(1, 0, 0, 2), { n_x: 5, matched_x: 1, n_y: 5, matched_y: 1 })];"))
    expect_length(out$notes, 0)
    expect_identical(out$code, declared$code)
  }
  # the same columns paired the other way is another key; two declared keys are named in the plural
  swapped <- dm_js(paste0(cards, "steps = [join('ae', 'dm', [['s', 'USUBJID'], ['u', 'STUDYID']])];"))
  expect_identical(swapped$notes, paste0("ae ~ dm: the declared keys are used; ",
    "the drawn join on (s = USUBJID, u = STUDYID) is left out"))
})

test_that("a drawn join is left out with a note when the declared key itself could not be written", {
  out <- dm_js("
    cards = [card('ae', ['SITE'], { dm_keys: keys(null, [], [fk(['GONE'], 'dm', ['SITE'])]) }),
             card('dm', ['SITE'])];
    steps = [join('ae', 'dm', [['SITE', 'SITE']])];
    res = [uniq(1, 0)];")
  expect_identical(out$notes, c(
    "ae: GONE is no longer a column, so that key is left out",
    "ae ~ dm: these tables have a declared key, so the drawn join on (SITE) is left out"))
})

test_that("a declared foreign key from a table to itself is written", {
  out <- dm_js("
    cards = [card('people', ['id', 'boss_id'], { dm_keys: keys(['id'], [],
               [fk(['boss_id'], 'people', ['id'])]) })];")
  expect_identical(out$code, dm_lines(
    "dm::dm(people)", "dm::dm_add_pk(people, id)", "dm::dm_add_fk(people, boss_id, people)"))
})

test_that("declared keys are written as declared, with ref_columns off the primary key", {
  out <- dm_js("
    cards = [card('ae', ['s', 'a', 'b'], { dm_keys: keys(null, [],
               [fk(['s'], 'dm', ['SUBJID']), fk(['b', 'a'], 'lb', ['b', 'a'])]) }),
             card('dm', ['USUBJID', 'SUBJID'], { dm_keys: keys(['USUBJID'], [['SUBJID']]) }),
             card('lb', ['a', 'b'], { dm_keys: keys(['a', 'b']) })];")
  expect_identical(out$code, dm_lines(
    "dm::dm(ae, dm, lb)", "dm::dm_add_pk(dm, USUBJID)", "dm::dm_add_pk(lb, c(a, b))",
    "dm::dm_add_uk(dm, SUBJID)",
    "dm::dm_add_fk(ae, s, dm, ref_columns = SUBJID)",
    "dm::dm_add_fk(ae, c(b, a), lb, ref_columns = c(b, a))"))
  expect_length(out$notes, 0)
})

test_that("a declared foreign key to a parent with no primary key adds none", {
  out <- dm_js("
    cards = [card('ae', ['USUBJID'], { dm_keys: keys(null, [],
               [fk(['USUBJID'], 'dm', ['USUBJID'])]) }),
             card('dm', ['USUBJID'], { dm_keys: keys() })];")
  expect_identical(out$code, dm_lines(
    "dm::dm(ae, dm)", "dm::dm_add_fk(ae, USUBJID, dm, ref_columns = USUBJID)"))
  expect_length(out$notes, 0)
})

test_that("a declared foreign key to a table that is not on the canvas is left out with a note", {
  note <- "ae: the foreign key to dm is left out because dm is not on the canvas"
  for (extra in c("", ", card('dm', ['USUBJID'], { derived: true })")) {
    out <- dm_js(paste0("
      cards = [card('ae', ['USUBJID'], { dm_keys: keys(null, [],
                 [fk(['USUBJID'], 'dm', ['USUBJID'])]) })", extra, "];"))
    expect_identical(out$notes, note)
    expect_identical(out$code, paste0("# ", note, "\ndm::dm(ae)"))
  }
})

test_that("a declared key naming a column that is gone is left out with a note", {
  out <- dm_js("
    cards = [card('ae', ['USUBJID'], { dm_keys: keys(['USUBJID', 'AESEQ'], [['SPID']],
               [fk(['SITE'], 'dm', ['SITE'])]) }),
             card('dm', ['USUBJID', 'SITE']),
             card('lb', ['USUBJID'], { dm_keys: keys(null, [],
               [fk(['USUBJID'], 'dm', ['OLD'])]) })];")
  expect_identical(out$notes, c(
    "ae: AESEQ is no longer a column, so that key is left out",
    "ae: SPID is no longer a column, so that key is left out",
    "ae: SITE is no longer a column, so that key is left out",
    "dm: OLD is no longer a column, so that key is left out"))
  expect_identical(out$code, paste0(paste0("# ", out$notes, collapse = "\n"), "\ndm::dm(ae, dm, lb)"))
})

test_that("tables on mixed sources give no code and say which are where", {
  out <- dm_js("
    cards = [card('ae', ['id']), card('lb', ['id'], { source: { id: 'db:1', label: 'PostgreSQL' } }),
             card('dm', ['id'])];")
  expect_identical(out$code, "")
  expect_identical(out$notes, paste0("A dm needs all tables on one source: ",
                                     "ae, dm are in memory; lb is in PostgreSQL."))
  arrow <- dm_js("
    cards = [card('ae', ['id']),
             card('lb', ['id'], { is_lazy: true, lazy_source: 'arrow',
                                  source: { id: 'arrow', label: 'Arrow' } })];")
  expect_identical(arrow$code, "")
  expect_identical(arrow$notes, paste0("A dm needs all tables on one source: ",
                                       "ae is in memory; lb is in Arrow."))
})

test_that("two database connections with one label are two sources", {
  out <- dm_js("
    cards = [card('a', ['id'], { source: { id: 'db:1', label: 'DuckDB' } }),
             card('b', ['id'], { source: { id: 'db:2', label: 'DuckDB' } })];")
  expect_identical(out$code, "")
  expect_identical(out$notes,
    "A dm needs all tables on one source: a is in DuckDB; b is in DuckDB.")
})

test_that("Arrow tables are never written", {
  out <- dm_js("
    const a = { is_lazy: true, lazy_source: 'arrow', source: { id: 'arrow', label: 'Arrow' } };
    cards = [card('ae', ['id'], a), card('lb', ['id'], a)];")
  expect_identical(out$code, "")
  expect_identical(out$notes, "A dm cannot be written for Arrow tables: ae, lb are in Arrow.")
  one <- dm_js("cards = [card('ae', ['id'], { source: { id: 'arrow', label: 'Arrow' } })];")
  expect_identical(one$notes, "A dm cannot be written for Arrow tables: ae is in Arrow.")
})

test_that("a lazy card with no data source of its own is not taken to be in memory", {
  # ready-made and module cards carry no data_source, so the pipeline's default says "memory"
  arrow <- dm_js("cards = [card('ae', ['id'], { is_lazy: true, lazy_source: 'arrow' })];")
  expect_identical(arrow$code, "")
  expect_identical(arrow$notes, "A dm cannot be written for Arrow tables: ae is in Arrow.")
  mixed <- dm_js("
    cards = [card('ae', ['id']), card('lb', ['id'], { is_lazy: true, lazy_source: 'duckdb' })];")
  expect_identical(mixed$code, "")
  expect_identical(mixed$notes,
    "A dm needs all tables on one source: ae is in memory; lb is in duckdb.")
  alone <- dm_js("
    cards = [card('lb', ['id'], { is_lazy: true, lazy_source: 'duckdb',
                                  code_ref: 'dplyr::tbl(con, \"lb\")' })];")
  expect_identical(alone$code, "dm::dm(lb = dplyr::tbl(con, \"lb\"))")
  expect_length(alone$notes, 0)
})

test_that("the pipe, and table and column names that need backticks", {
  out <- dm_js("
    cards = [card('lab results', ['subject id', 'if']), card('2nd', ['subject id', 'if'])];
    steps = [join('lab results', '2nd', [['subject id', 'subject id'], ['if', 'if']])];
    res = [uniq(1, 0)];", pipe = "|>")
  expect_identical(out$code, paste(c(
    "dm::dm(`lab results`, `2nd`)", "dm::dm_add_pk(`2nd`, c(`subject id`, `if`))",
    "dm::dm_add_fk(`lab results`, c(`subject id`, `if`), `2nd`)"), collapse = " |>\n  "))
  skip_if_not_installed("dm")
  env <- new.env(parent = baseenv())
  x <- data.frame(`subject id` = 1:2, `if` = 1:2, check.names = FALSE)
  assign("lab results", x, env)
  assign("2nd", x, env)
  built <- eval(parse(text = out$code), env)
  expect_identical(names(built), c("lab results", "2nd"))
})

test_that("with no tables there is no code", {
  none <- dm_js("cards = [];")
  expect_identical(none$code, "")
  expect_length(none$notes, 0)
  only_derived <- dm_js("cards = [card('d', ['a'], { derived: true })];")
  expect_identical(only_derived$code, "")
})

test_that("a name with a newline cannot break out of a note", {
  out <- dm_js("
    const bad = 'a\\nstop(1)\\r';
    cards = [card(bad, ['id']), card('dm', ['id'])];
    steps = [join(bad, 'dm', [['id', 'id']])];")
  expect_identical(out$notes, "a stop(1)  ~ dm: the join has not been checked, so no foreign key")
  lines <- strsplit(out$code, "\n", fixed = TRUE)[[1]]
  expect_identical(lines[1], paste0("# ", out$notes))
  # one comment line, then only the dm() call with the name inside its backticks
  parsed <- parse(text = out$code)
  expect_length(parsed, 1L)
  expect_identical(deparse(parsed[[1]][[1]]), "dm::dm")
})

test_that("the pipeline composes the dm code from its own tables, steps and pipe", {
  out <- run_pipeline_js("
    const p = new P.Pipeline({ pipe: '|>' });
    p.setTables({
      ae: { colNames: ['USUBJID'], codeRef: 'ignored' },
      dm: { colNames: ['USUBJID'], codeRef: 'dm::pull_tbl(my_dm, dm)', dm: { expr: 'my_dm' } },
      derived_1: { colNames: ['USUBJID'], derived: true },
      pretty: { tabular: false }
    });
    p.addJoinKeys('ae', 'dm', [{ left: 'USUBJID', right: 'USUBJID' }], 'left_join');
    p.addJoinKeys('derived_1', 'dm', [{ left: 'USUBJID', right: 'USUBJID' }], 'left_join');
    p.addJoinKeys('ae', 'pretty', [{ left: 'USUBJID', right: 'USUBJID' }], 'left_join');
    const joins = p.dmJoins();
    const checks = { [p.joinSig(joins[0])]: { dup_keys_x: 1, dup_keys_y: 0, na_x: 0, na_y: 0 } };
    out = { joins: joins.map(s => [s.table, s.right]), card: p.dmCards()[1],
            result: p.dmCode(checks), none: p.dmCode() };
    p.toggle(joins[0].id);
    out.off = p.dmJoins().length;")
  expect_identical(out$joins, list(list("ae", "dm")))
  expect_identical(out$card$name, "dm")
  expect_identical(out$card$code_ref, "dm::pull_tbl(my_dm, dm)")
  expect_false(out$card$is_lazy)
  expect_null(out$card$lazy_source)
  expect_identical(out$card$columns, list("USUBJID"))
  expect_identical(out$result$code, paste(c(
    "dm::dm(ae, dm = dm::pull_tbl(my_dm, dm))", "dm::dm_add_pk(dm, USUBJID)",
    "dm::dm_add_fk(ae, USUBJID, dm)"), collapse = " |>\n  "))
  expect_parses(out$result$code)
  expect_parses(out$none$code)
  expect_identical(out$none$notes,
                   list("ae ~ dm: the join has not been checked, so no foreign key"))
  expect_identical(out$off, 0L)
})

# ---- round trip: the composed code builds a dm with the original's keys ------------------------------

expect_round_trip <- function(original) {
  res <- sv_dm_code_for(original, "my_dm")
  expect_parses(res$code)
  env <- new.env(parent = baseenv())
  env$my_dm <- original
  env$`%>%` <- dplyr::`%>%`
  built <- eval(parse(text = res$code), env)
  expect_identical(sv_dm_keyset(built), sv_dm_keyset(original))
  expect_identical(names(built), names(original))
  invisible(res)
}

test_that("the fixture dm round-trips with every key", {
  skip_if_not_installed("dm")
  original <- sv_dm_fixture()
  res <- expect_round_trip(original)
  expect_length(res$notes, 0)
  keys <- sv_dm_keyset(original)
  expect_identical(sum(grepl("^queries[|].*staff", keys$fk)), 2L)
  expect_length(keys$uk, 1L)
})

test_that("a foreign key to a parent with no primary key round-trips with no key added", {
  skip_if_not_installed("dm")
  p <- data.frame(id = 1:3); k <- data.frame(pid = 1:3)
  original <- dm::dm_add_fk(dm::dm(p = p, k = k), k, pid, p, ref_columns = id)
  expect_round_trip(original)
  expect_length(sv_dm_keyset(original)$pk, 0)
})

test_that("a dm of zero-row tables round-trips", {                                 # Review Focus 4
  skip_if_not_installed("dm")
  p <- data.frame(id = integer()); k <- data.frame(pid = integer())
  original <- dm::dm_add_fk(dm::dm_add_pk(dm::dm(p = p, k = k), p, id), k, pid, p)
  expect_round_trip(original)
})

test_that("a duckdb-backed dm round-trips with no notes", {
  skip_on_cran() # slow: the "slow tests" CI job runs it
  skip_if_not_installed("dm")
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  con <- DBI::dbConnect(duckdb::duckdb())
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  f <- sv_cdisc_fixtures()
  DBI::dbWriteTable(con, "dm", f$dm)
  DBI::dbWriteTable(con, "ae", f$ae)
  d <- dm::dm(dm = dplyr::tbl(con, "dm"), ae = dplyr::tbl(con, "ae"))
  d <- dm::dm_add_pk(d, dm, c(STUDYID, USUBJID))
  d <- dm::dm_add_uk(d, dm, SUBJID)
  d <- dm::dm_add_pk(d, ae, c(STUDYID, USUBJID, AESEQ))
  original <- dm::dm_add_fk(d, ae, c(STUDYID, USUBJID), dm)
  res <- expect_round_trip(original)
  expect_length(res$notes, 0)
})

# ---- a unique key on the primary key's own columns -------------------------------------------------

test_that("a declared unique key on the primary key's columns is written before the primary keys", {
  res <- dm_js("
    cards = [card('ae', ['aeid'], { dm_keys: keys(['aeid']) }),
             card('p', ['id', 'code'], { dm_keys: keys(['id'], [['code'], ['id']]) })];")
  expect_identical(res$code, dm_lines(
    "dm::dm(ae, p)",
    "dm::dm_add_uk(p, id)",
    "dm::dm_add_pk(ae, aeid)",
    "dm::dm_add_pk(p, id)",
    "dm::dm_add_uk(p, code)"))
  expect_length(res$notes, 0)
})

test_that("a unique key with the primary key's columns in another order is also written first", {
  res <- dm_js("cards = [card('p', ['a', 'b'], { dm_keys: keys(['a', 'b'], [['b', 'a']]) })];")
  expect_identical(res$code, dm_lines(
    "dm::dm(p)",
    "dm::dm_add_uk(p, c(b, a))",
    "dm::dm_add_pk(p, c(a, b))"))
})

test_that("a dm with a unique key added before the primary key on the same column round-trips", {
  skip_if_not_installed("dm")
  p <- data.frame(id = 1:3); k <- data.frame(pid = 1:3)
  original <- dm::dm_add_pk(dm::dm_add_uk(dm::dm(p = p, k = k), p, id), p, id)
  original <- dm::dm_add_fk(original, k, pid, p)
  expect_length(sv_dm_keyset(original)$uk, 1)
  res <- expect_round_trip(original)
  expect_length(res$notes, 0)
})

test_that("a dm with a unique key on the primary key's columns in another order round-trips", {
  skip_if_not_installed("dm")
  p <- data.frame(a = 1:3, b = 4:6)
  original <- dm::dm_add_uk(dm::dm_add_pk(dm::dm(p = p), p, c(a, b)), p, c(b, a))
  expect_length(sv_dm_keyset(original)$uk, 1)
  expect_round_trip(original)
})

# ---- joins dm would refuse as foreign keys ----------------------------------------------------------

# Evaluate the composed code over `tables`, giving the dm it builds
run_dm_code <- function(code, tables) {
  env <- list2env(tables, parent = baseenv())
  env$`%>%` <- dplyr::`%>%`
  eval(parse(text = code), env)
}

test_that("a join that uses a parent column twice adds no foreign key and no key", {
  res <- dm_js("
    cards = [card('staff', ['staff_id']), card('queries', ['raised_by', 'closed_by'])];
    steps = [join('queries', 'staff', [['raised_by', 'staff_id'], ['closed_by', 'staff_id']])];
    res = [uniq(3, 0, 0, 1)];")
  note <- "queries ~ staff: the join uses a column twice, so no foreign key"
  expect_identical(res$notes, note)
  expect_identical(res$code, paste0("# ", note, "\ndm::dm(staff, queries)"))
  skip_if_not_installed("dm")
  built <- run_dm_code(res$code, list(staff = data.frame(staff_id = 1:2),
    queries = data.frame(raised_by = c(1L, 2L, 2L), closed_by = c(2L, 2L, 1L))))
  expect_identical(names(built), c("staff", "queries"))
})

test_that("a join that uses a child column twice adds no foreign key and no key", {
  res <- dm_js("
    cards = [card('ae', ['a']), card('p', ['x', 'y'])];
    steps = [join('ae', 'p', [['a', 'x'], ['a', 'y']])];
    res = [uniq(3, 0)];")
  note <- "ae ~ p: the join uses a column twice, so no foreign key"
  expect_identical(res$notes, note)
  expect_identical(res$code, paste0("# ", note, "\ndm::dm(ae, p)"))
  skip_if_not_installed("dm")
  built <- run_dm_code(res$code, list(ae = data.frame(a = 1:2), p = data.frame(x = 1:2, y = 1:2)))
  expect_identical(nrow(dm::dm_get_all_pks(built)), 0L)
})

test_that("a second foreign key on the same columns to other parent columns is left out whole", {
  res <- dm_js("
    cards = [card('ae', ['a']), card('p', ['id', 'code'])];
    steps = [join('ae', 'p', [['a', 'id']]), join('p', 'ae', [['code', 'a']])];
    res = [uniq(3, 0), uniq(0, 3, 1, 0)];")
  note <- "p ~ ae: ae(a) already has a foreign key to p, so this one is left out"
  # no unique key on p(code), and no missing-values note for the key that is not written
  expect_identical(res$notes, note)
  expect_identical(res$code, paste0("# ", note, "\n", dm_lines(
    "dm::dm(ae, p)",
    "dm::dm_add_pk(p, id)",
    "dm::dm_add_fk(ae, a, p)")))
  skip_if_not_installed("dm")
  built <- run_dm_code(res$code, list(ae = data.frame(a = 1:2),
    p = data.frame(id = 1:2, code = 1:2)))
  expect_identical(nrow(dm::dm_get_all_fks(built)), 1L)
  expect_identical(nrow(dm::dm_get_all_uks(built)), 1L)
})

test_that("the left-out note names every child column of a composite key", {
  res <- dm_js("
    cards = [card('ae', ['a', 'b']), card('p', ['x', 'y', 'z', 'w'])];
    steps = [join('ae', 'p', [['a', 'x'], ['b', 'y']]), join('ae', 'p', [['a', 'z'], ['b', 'w']])];
    res = [uniq(3, 0), uniq(3, 0)];")
  expect_identical(res$notes,
    "ae ~ p: ae(a, b) already has a foreign key to p, so this one is left out")
  expect_false(grepl("dm_add_uk", res$code, fixed = TRUE))
})

# dm 1.1.2 compares the child columns in order, so the same columns turned round are another key
test_that("the same child columns in another order may have a second foreign key", {
  res <- dm_js("
    cards = [card('ae', ['a', 'b']), card('p', ['x', 'y', 'z', 'w'])];
    steps = [join('ae', 'p', [['a', 'x'], ['b', 'y']]), join('ae', 'p', [['b', 'z'], ['a', 'w']])];
    res = [uniq(3, 0), uniq(3, 0)];")
  expect_length(res$notes, 0)
  expect_identical(res$code, dm_lines(
    "dm::dm(ae, p)",
    "dm::dm_add_pk(p, c(x, y))",
    "dm::dm_add_uk(p, c(z, w))",
    "dm::dm_add_fk(ae, c(a, b), p)",
    "dm::dm_add_fk(ae, c(b, a), p, ref_columns = c(z, w))"))
  skip_if_not_installed("dm")
  built <- run_dm_code(res$code, list(ae = data.frame(a = 1:2, b = 1:2),
    p = data.frame(x = 1:2, y = 1:2, z = 1:2, w = 1:2)))
  expect_identical(nrow(dm::dm_get_all_fks(built)), 2L)
})
