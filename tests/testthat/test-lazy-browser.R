# Real-browser tests for lazy (duckdb / arrow) cards: the card uses the whole table when
# it can, and says so when it only holds a preview. Set SIDEVIEW_SHOT_DIR to also save
# screenshots (nothing is written otherwise).

sv_big_code <- '
set.seed(1)
big_df <- data.frame(id = 1:200000, x = round(rnorm(200000), 4))
'

# The same values in the test process.
sv_big_x <- function() {
  set.seed(1)
  round(rnorm(200000), 4)
}

sv_shot <- function(b, name) {
  dir <- Sys.getenv("SIDEVIEW_SHOT_DIR", "")
  if (!nzchar(dir)) return(invisible(NULL))
  b$screenshot(file.path(dir, paste0(name, ".png")), selector = "html")
  invisible(NULL)
}

# A real mouse click at the centre of the element a JS expression returns.
sv_click <- function(b, el_js) {
  p <- sv_js(b, sprintf("(() => {
    const el = %s;
    el.scrollIntoView({ block: 'nearest', inline: 'nearest' });
    const r = el.getBoundingClientRect();
    const x = r.x + r.width / 2, y = r.y + r.height / 2;
    const hit = document.elementFromPoint(x, y);
    return { x: x, y: y, ok: hit === el || el.contains(hit) };
  })()", el_js))
  testthat::expect_true(p$ok)
  for (type in c("mouseMoved", "mousePressed", "mouseReleased")) {
    b$Input$dispatchMouseEvent(type = type, x = p$x, y = p$y, button = "left",
                               clickCount = if (type == "mouseMoved") 0 else 1)
  }
  invisible(p)
}

sv_lazy_helpers_js <- paste0("
  const sleep = ms => new Promise(r => setTimeout(r, ms));
  const sv = window._sideviewInstance;
  const q = s => document.querySelector(s);
  const until = async (f, ms) => { for (let t = 0; t < ms; t += 50) { if (f()) return true; await sleep(50); } return false; };
  const setVal = (el, v) => { el.value = v; el.dispatchEvent(new Event('input', {bubbles: true})); el.dispatchEvent(new Event('change', {bubbles: true})); };
")

sv_with_app <- function(app_expr) {
  skip_if_no_browser()
  app <- sv_start_app(app_expr)
  b <- sv_open_page(app$url)
  withr::defer({
    try(b$close(), silent = TRUE)
    try(app$proc$kill(), silent = TRUE)
  }, envir = parent.frame())
  b
}

test_that("lazy duckdb card uses the whole table", {
  skip_if_no_browser()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  x <- sv_big_x()
  b <- sv_with_app('{
    con <- DBI::dbConnect(duckdb::duckdb())
    set.seed(1)
    DBI::dbWriteTable(con, "big", data.frame(id = 1:200000, x = round(rnorm(200000), 4)))
    big <- dplyr::tbl(con, "big")
    sideview(patients, big, run = FALSE)
  }')
  expect_true(attr(b, "sv_ready"))
  card <- sv_card_js("big")

  badge <- sv_js(b, sprintf("%s.querySelector('.sideview-badge:not(.sideview-badge-type)').textContent", card))
  expect_match(badge, "200000|200,000")
  expect_false(grepl("First", badge))
  expect_identical(sv_js(b, sprintf("%s.dataset.rowsBasis", card)), "full")

  # A real click on the header sort button: ascending, then descending.
  btn <- sprintf("%s.querySelector('[data-action=\"sort-col\"][data-col-name=\"x\"]')", card)
  sv_click(b, btn)
  Sys.sleep(1.5)
  sv_click(b, btn)
  ok <- sv_js(b, paste0("(async () => {", sv_lazy_helpers_js, sprintf("
    const c = %s;
    const firstCell = () => { const r = c.querySelector('tbody tr[data-row-index]'); return r ? r.cells[1].textContent.trim() : null; };
    await until(() => firstCell() === %s, 8000);
    return firstCell();
  })()", card, jsonlite::toJSON(as.character(max(x)), auto_unbox = TRUE))))
  expect_identical(ok, as.character(max(x)))
  sv_click(b, btn)                                    # reset
  Sys.sleep(1)

  # Filter x > 2 from the header filter popover.
  sv_click(b, sprintf("%s.querySelector('[data-action=\"filter-col\"][data-col-name=\"x\"]')", card))
  sv_js(b, paste0("(() => {", sv_lazy_helpers_js, "
    const pop = q('.sideview-filter-popover');
    setVal(pop.querySelector('.sideview-filter-select'), 'gt');
    setVal(pop.querySelector('.sideview-filter-input'), '2');
    return true;
  })()"))
  sv_click(b, "document.querySelector('.sideview-filter-popover .sideview-filter-apply')")
  r <- sv_js(b, paste0("(async () => {", sv_lazy_helpers_js, sprintf("
    const vt = %s._virtualTable;
    await until(() => vt.remote && vt.remote.count < 200000 && vt.remote.blocks[0], 8000);
    return { count: vt.remote.count, total: vt.remote.total };
  })()", card)))
  expect_equal(r$count, sum(x > 2))
  expect_equal(r$total, 200000)

  # The inspector profiles the whole column, with no "first N rows" note.
  sv_click(b, sprintf("%s.querySelector('th[data-col-name=\"x\"] [data-action=\"inspect-col\"]')", card))
  p <- sv_js(b, paste0("(async () => {", sv_lazy_helpers_js, "
    await until(() => q('.sideview-inspect-stats'), 10000);
    const pane = q('[data-pane=\"inspect\"]');
    return { prof: sv.colProfiles[JSON.stringify(['big', 'x'])], note: !!pane.querySelector('.sideview-basis-note') };
  })()"))
  expect_equal(p$prof$n, 200000)
  expect_equal(p$prof$stats$median, stats::median(x), tolerance = 1e-12)
  expect_false(p$note)
  sv_shot(b, "lazy-full-card-inspector")

  # The discrepancy summary compares the rows R holds (the preview) and says so,
  # even for a card whose other checks use the whole table.
  d <- sv_js(b, paste0("(async () => {", sv_lazy_helpers_js, "
    Shiny.setInputValue('discrepancy_check', { table1: 'patients', col1: 'age', table2: 'big', col2: 'id' },
                        { priority: 'event' });
    await until(() => q('.sideview-discrepancy-card .sideview-btn-auto-clean'), 8000);
    const n = q('.sideview-discrepancy-card .sideview-basis-note');
    const btn = q('.sideview-discrepancy-card .sideview-btn-auto-clean');
    return { note: n ? n.textContent : null, title: btn ? btn.title : null };
  })()"))
  expect_identical(d$note, "Based on the first 50 rows")
  expect_identical(d$title, "Cleanups suggested from the first 50 rows")

  expect_length(attr(b, "sv_errors")(), 0)
})

test_that("preview-only labels", {
  skip_if_no_browser()
  skip_if_not_installed("arrow")
  x <- sv_big_x()
  b <- sv_with_app('{
    options(sideview.use_duckdb = FALSE)
    set.seed(1)
    big <- arrow::arrow_table(id = 1:200000, x = round(rnorm(200000), 4))
    sideview(patients, big, run = FALSE)
  }')
  expect_true(attr(b, "sv_ready"))
  card <- sv_card_js("big")
  badge <- sv_js(b, sprintf("%s.querySelector('.sideview-badge:not(.sideview-badge-type)').textContent", card))
  expect_identical(badge, "First 50 of 200,000 rows")
  expect_identical(sv_js(b, sprintf("%s.dataset.rowsBasis", card)), "preview")

  sv_click(b, sprintf("%s.querySelector('th[data-col-name=\"x\"] [data-action=\"inspect-col\"]')", card))
  p <- sv_js(b, paste0("(async () => {", sv_lazy_helpers_js, "
    await until(() => q('.sideview-inspect-stats'), 10000);
    const note = q('[data-pane=\"inspect\"] .sideview-basis-note');
    return { n: sv.colProfiles[JSON.stringify(['big', 'x'])].n, note: note ? note.textContent : null };
  })()"))
  expect_equal(p$n, 50)
  expect_identical(p$note, "Based on the first 50 rows")
  sv_shot(b, "preview-only-badge-and-banner")

  # A join check on a preview-only card carries the banner too.
  r <- sv_js(b, paste0("(async () => {", sv_lazy_helpers_js, "
    sv.pipeline.add({ kind: 'join', table: 'patients', right: 'big', type: 'left_join',
                      by: [{ left: 'age', right: 'id' }] });
    q('.sideview-drawer-tabs [data-tab=\"discrepancy\"]').click();
    await until(() => q('.sideview-joincheck .sideview-basis-note'), 10000);
    const n = q('.sideview-joincheck .sideview-basis-note');
    return n ? n.textContent : null;
  })()"))
  expect_identical(r, "Based on the first 50 rows")

  # Auto Map suggestions involving the preview card say what they were based on.
  m <- sv_js(b, paste0("(async () => {", sv_lazy_helpers_js, "
    sv.renderSuggestedSplines({ candidates: [{ from_table: 'patients', from_col: 'age',
                                               to_table: 'big', to_col: 'id', confidence: 0.9 }] });
    await until(() => [...document.querySelectorAll('.sideview-toast')].some(t => /Suggested joins/.test(t.textContent)), 5000);
    const path = sv.suggestedConnections.length ? sv.suggestedConnections[0].path : null;
    const tip = path && (path.querySelector('title') || (path._svHit && path._svHit.querySelector('title')));
    return { title: tip ? tip.textContent : null, basis: path ? path.dataset.basis : null,
             toasts: [...document.querySelectorAll('.sideview-toast')].map(t => t.textContent) };
  })()"))
  expect_match(m$title, "Based on the first 50 rows", fixed = TRUE)
  expect_identical(m$basis, "preview")
  expect_true(any(grepl("Suggested joins: based on the first 50 rows.", unlist(m$toasts), fixed = TRUE)))

  # The gadget toolbar's Auto Map button asks R and always answers with a toast.
  sv_js(b, "document.querySelectorAll('.sideview-toast').forEach(t => t.remove())")
  sv_click(b, "document.querySelector('.sideview-toolbar [data-action=\"suggest-mappings\"]')")
  a <- sv_js(b, paste0("(async () => {", sv_lazy_helpers_js, "
    await until(() => document.querySelector('.sideview-toast'), 10000);
    return [...document.querySelectorAll('.sideview-toast')].map(t => t.textContent);
  })()"))
  expect_true(any(grepl("Suggested joins|No suggested joins found", unlist(a))))
  expect_length(attr(b, "sv_errors")(), 0)
})

test_that("a lost connection turns a full card into a preview card", {
  skip_if_no_browser()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  b <- sv_with_app('{
    con <- DBI::dbConnect(duckdb::duckdb())
    DBI::dbWriteTable(con, "big", data.frame(id = 1:200000, x = seq_len(200000) / 7))
    big <- dplyr::tbl(con, "big")
    app <- sideview(patients, big, run = FALSE)
    # the test can close the connection from the browser
    server <- app$serverFuncSource()
    app$serverFuncSource <- function() function(input, output, session) {
      server(input, output, session)
      shiny::observeEvent(input$kill_con, DBI::dbDisconnect(con, shutdown = TRUE))
    }
    app
  }')
  expect_true(attr(b, "sv_ready"))
  card <- sv_card_js("big")
  expect_identical(sv_js(b, sprintf("%s.dataset.rowsBasis", card)), "full")

  sv_js(b, "Shiny.setInputValue('kill_con', 1, { priority: 'event' }); true")
  Sys.sleep(1)
  btn <- sprintf("%s.querySelector('[data-action=\"sort-col\"][data-col-name=\"x\"]')", card)
  sv_click(b, btn)
  r <- sv_js(b, paste0("(async () => {", sv_lazy_helpers_js, sprintf("
    const c = %s;
    await until(() => c.dataset.rowsBasis === 'preview', 10000);
    const badge = c.querySelector('.sideview-badge:not(.sideview-badge-type)');
    const toasts = [...document.querySelectorAll('.sideview-toast')].map(t => t.textContent);
    return { basis: c.dataset.rowsBasis, badge: badge.textContent, toasts: toasts };
  })()", card)))
  expect_identical(r$basis, "preview")
  expect_identical(r$badge, "First 50 of 200,000 rows")
  expect_true(any(grepl("Lost the link to big; showing the first 50 rows.", unlist(r$toasts), fixed = TRUE)))

  # The inspector now carries the banner, and the app keeps answering.
  sv_click(b, sprintf("%s.querySelector('th[data-col-name=\"x\"] [data-action=\"inspect-col\"]')", card))
  n <- sv_js(b, paste0("(async () => {", sv_lazy_helpers_js, "
    await until(() => q('[data-pane=\"inspect\"] .sideview-basis-note'), 10000);
    return q('[data-pane=\"inspect\"] .sideview-basis-note').textContent;
  })()"))
  expect_identical(n, "Based on the first 50 rows")
  sv_shot(b, "lost-link-fallback")
  expect_length(attr(b, "sv_errors")(), 0)
})

test_that("a saved widget labels a lazy card as a preview and says so in the inspector", {
  skip_if_no_browser()
  skip_if_not_installed("arrow")
  env <- new.env()
  eval(parse(text = sv_fixture_code), envir = env)
  env$big <- arrow::arrow_table(id = 1:5000, x = seq_len(5000) / 8)
  env$wide <- data.frame(id = 1:12345)
  dir <- withr::local_tempdir()
  file <- file.path(dir, "lazy.html")
  w <- local(sideview_widget(patients, big, wide, max_rows = Inf), envir = env)
  suppressMessages(save_sideview(w, file, selfcontained = FALSE))
  url <- paste0("file:///", gsub("\\\\", "/", normalizePath(file)))
  b <- sv_open_page(url, wait_for = "!!document.querySelector('.sideview-card .sideview-col-port')")
  withr::defer(try(b$close(), silent = TRUE))
  expect_true(attr(b, "sv_ready"))

  card <- sv_card_js("big")
  r <- sv_js(b, sprintf("(() => ({
    badge: %s.querySelector('.sideview-badge-dims').textContent,
    basis: %s.dataset.rowsBasis, rows: %s.dataset.tableRows,
    patients: %s.querySelector('.sideview-badge-dims').textContent,
    patientsBasis: %s.dataset.rowsBasis
  }))()", card, card, card, sv_card_js("patients"), sv_card_js("patients")))
  expect_identical(r$badge, "First 50 of 5,000 rows")
  expect_identical(r$basis, "preview")
  expect_identical(r$rows, "5000")
  expect_identical(r$patients, "200 \u00d7 4")                 # a data frame card is unchanged
  expect_identical(r$patientsBasis, "full")
  # a data frame card's badge has thousands separators (M4)
  expect_identical(sv_js(b, sprintf("%s.querySelector('.sideview-badge-dims').textContent", sv_card_js("wide"))),
                   "12,345 × 1")
  # an unknown row count (R NA, sent as null) shows "?", not "0"
  expect_identical(sv_js(b, "(() => { const eng = document.querySelector('.sideview-container')._sideviewInstance;
    eng.addCard({ id: 'unknown_rows', name: 'unknown_rows', dims: [null, 2], columns: [], data: {} }, 9);
    return document.querySelector('.sideview-card[data-card-id=\"unknown_rows\"] .sideview-badge-dims').textContent; })()"),
    "? × 2")

  # The codebook of a lazy card reports the whole table's size and the rows profiled (I4).
  csv <- sv_js(b, "(() => { const eng = document.querySelector('.sideview-container')._sideviewInstance;
    eng.exportCodebook(); return eng.lastCodebookCsv; })()")
  cb <- utils::read.csv(text = csv, stringsAsFactors = FALSE)
  expect_equal(cb$n[cb$table == "big"], c(5000, 5000))
  expect_equal(cb$rows_profiled[cb$table == "big"], c(50, 50))
  expect_equal(cb$n[cb$table == "patients"], rep(200, 4))
  expect_equal(cb$rows_profiled[cb$table == "patients"], rep(200, 4))

  sv_click(b, sprintf("%s.querySelector('th[data-col-name=\"x\"] [data-action=\"inspect-col\"]')", card))
  note <- sv_js(b, paste0("(async () => {", sv_lazy_helpers_js, "
    await until(() => q('.sideview-inspect-stats'), 8000);
    const n = q('[data-pane=\"inspect\"] .sideview-basis-note');
    return n ? n.textContent : null;
  })()"))
  expect_identical(note, "Based on the first 50 rows")

  # No note on a data frame card.
  sv_js(b, paste0("(async () => {", sv_lazy_helpers_js, "
    setVal(q('[data-pane=\"inspect\"] [data-inspect=\"table\"]'), 'patients'); await sleep(100); return true; })()"))
  none <- sv_js(b, paste0("(async () => {", sv_lazy_helpers_js, "
    await until(() => q('[data-pane=\"inspect\"] .sideview-inspect-stats'), 8000);
    return !q('[data-pane=\"inspect\"] .sideview-basis-note'); })()"))
  expect_true(none)
  expect_length(attr(b, "sv_errors")(), 0)
})

test_that("list paging of a lazy card asks R for windows", {
  skip_if_no_browser()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  x <- sv_big_x()
  b <- sv_with_app('{
    con <- DBI::dbConnect(duckdb::duckdb())
    set.seed(1)
    DBI::dbWriteTable(con, "big", data.frame(id = 1:200000, x = round(rnorm(200000), 4)))
    big <- dplyr::tbl(con, "big")
    sideview(patients, big, run = FALSE)
  }')
  expect_true(attr(b, "sv_ready"))
  sv_js(b, "(() => { window.__reqs = []; const f = Shiny.setInputValue;
    Shiny.setInputValue = function (n, v, o) { if (n === 'sideview_rows_request') window.__reqs.push(v); return f.apply(this, arguments); };
    return true; })()")
  sv_js(b, "window._sideviewInstance.setView('list'); true")
  sec <- "document.querySelector('.sideview-listview [data-sv-table=\"big\"]')"
  expect_identical(sv_js(b, sprintf("%s.querySelector('table').getAttribute('aria-rowcount')", sec)), "200001")
  btn <- function(label) sprintf("[...%s.querySelectorAll('button')].find(b => b.textContent === '%s')", sec, label)
  first_rows <- function() sv_js(b, sprintf("[...%s.querySelectorAll('tbody tr')].map(tr => ({ i: tr.getAttribute('aria-rowindex'), c: [...tr.cells].map(td => td.textContent) }))", sec))
  # A page can span two 200-row blocks (two requests): wait for every row, not just the first.
  page_loaded <- function(index) sprintf("(() => { const t = [...%s.querySelectorAll('tbody tr')]; return t.length === 25 && t[0].getAttribute('aria-rowindex') === '%d' && t.every(r => r.cells[0].textContent !== '\u2026'); })()", sec, index)
  # Go to row 176 (block 0), then Next crosses into block 1: a window request
  set_row <- function(n) sv_js(b, sprintf("(() => { const i = %s.querySelector('input[type=number]');
    i.value = '%d'; i.dispatchEvent(new Event('input', { bubbles: true })); return true; })()", sec, n))
  set_row(176)
  sv_js(b, sprintf("%s.click(); true", btn("Go")))
  n0 <- sv_js(b, "window.__reqs.length")
  sv_js(b, sprintf("%s.click(); true", btn("Next rows")))
  expect_true(sv_wait_js(b, page_loaded(202)))
  expect_gt(sv_js(b, "window.__reqs.length"), n0)
  rows <- first_rows()
  expect_equal(length(rows), 25)
  expect_identical(vapply(rows, function(r) r$c[[1]], ""), as.character(201:225))
  expect_identical(vapply(rows, function(r) r$c[[2]], ""), as.character(x[201:225]))
  # far away: Go to row 4000
  set_row(4000)
  sv_js(b, sprintf("%s.click(); true", btn("Go")))
  expect_true(sv_wait_js(b, page_loaded(4001)))
  rows <- first_rows()
  expect_identical(vapply(rows, function(r) r$c[[1]], ""), as.character(4000:4024))
  expect_identical(vapply(rows, function(r) r$c[[2]], ""), as.character(x[4000:4024]))
  # every request is a window, never the whole table
  reqs <- sv_js(b, "window.__reqs.map(r => r.limit)")
  expect_true(all(unlist(reqs) <= 200))
  expect_length(attr(b, "sv_errors")(), 0)
})

test_that("a lazy card's list view states no counts taken from its 50-row preview", {
  skip_if_no_browser()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  b <- sv_with_app('{
    con <- DBI::dbConnect(duckdb::duckdb())
    DBI::dbWriteTable(con, "gaps", data.frame(id = 1:2000, y = c(1:60, rep(NA, 1940)), g = c(rep("a", 60), rep(NA, 1940))))
    gaps <- dplyr::tbl(con, "gaps")
    sideview(patients, gaps, run = FALSE)
  }')
  expect_true(attr(b, "sv_ready"))
  sv_js(b, "window._sideviewInstance.setView('list'); true")
  t <- sv_js(b, "[...document.querySelectorAll('.sideview-listview [data-sv-table=\"gaps\"] .sideview-lv-col-text')].map(e => e.textContent)")
  expect_length(t, 3)
  expect_false(any(grepl("missing|values", unlist(t))))
})

test_that("the drawer's is missing / is not missing filters write code for the card's engine", {
  skip_if_no_browser()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  b <- sv_with_app('{
    con <- DBI::dbConnect(duckdb::duckdb())
    DBI::dbWriteTable(con, "big", data.frame(x = c(1, NA, NaN, 4)))
    big <- dplyr::tbl(con, "big")
    mem <- data.frame(x = c(1, NA, NaN, 4))
    sideview(mem, big, run = FALSE)
  }')
  expect_true(attr(b, "sv_ready"))
  sv_js(b, "document.querySelector('.sideview-drawer').classList.remove('collapsed'); true")
  Sys.sleep(0.4)
  sv_stk_click(b, ".sideview-drawer-tabs [data-tab=\"filter\"]")
  pane <- "document.querySelector('[data-pane=\"filter\"]')"
  set <- function(field, value) sv_js(b, sprintf(
    "(() => { const e = %s.querySelector('[data-field=\"%s\"]'); e.value = '%s';
       e.dispatchEvent(new Event('change', {bubbles: true})); return e.value; })()", pane, field, value))
  built <- function(table, op) {
    sv_js(b, "window._sideviewInstance.pipeline.clear(); true")
    sv_stk_click(b, ".sideview-drawer-tabs [data-tab=\"filter\"]")
    expect_identical(set("table", table), table)
    expect_identical(set("col", "x"), "x")
    expect_identical(set("op", op), op)
    sv_stk_click(b, "[data-pane=\"filter\"] [data-builder-action=\"submit\"]")
    expect_true(sv_wait_js(b, "window._sideviewInstance.pipeline.steps.length === 1"))
    sv_js(b, "window._sideviewInstance.generatedCode")
  }
  expect_match(built("mem", "is_na"), "dplyr::filter(is.na(x))", fixed = TRUE)
  expect_match(built("mem", "not_na"), "dplyr::filter(!is.na(x))", fixed = TRUE)
  expect_match(built("big", "is_na"), "dplyr::filter(is.na(x) | isnan(x))", fixed = TRUE)
  expect_match(built("big", "not_na"), "dplyr::filter(!(is.na(x) | isnan(x)))", fixed = TRUE)
  expect_identical(attr(b, "sv_errors")(), character())
})
