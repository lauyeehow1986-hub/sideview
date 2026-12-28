# Real-browser tests of "is missing" / "is not missing" in the header filter popover, with real
# mouse and key input, on a gadget card in memory, a lazy duckdb card and a widget.

sv_miss_code <- '
miss_df <- data.frame(
  n = c(1, NA, NaN, Inf, -99, 5),
  s = c("a", "", "NA", NA, "Unknown", "  "),
  f = factor(c("x", "y", NA, "x", "Unknown", "x")),
  d = as.Date(c("2024-01-01", NA, "2024-01-03", "2024-01-04", "2024-01-05", "2024-01-06")),
  l = c(TRUE, NA, FALSE, TRUE, FALSE, TRUE),
  stringsAsFactors = FALSE)
'

sv_miss_df <- function() {
  env <- new.env()
  eval(parse(text = sv_miss_code), env)
  env$miss_df
}

# The same rows 20 times over, so the duckdb card pages its rows from R.
sv_miss_app <- paste0("local({", sv_miss_code, "
  con <- DBI::dbConnect(duckdb::duckdb())
  DBI::dbWriteTable(con, 'big', data.frame(
    n = rep(miss_df$n, 20), s = rep(miss_df$s, 20), stringsAsFactors = FALSE))
  sideview(mem = miss_df, big = dplyr::tbl(con, 'big'), run = FALSE)
})")

sv_miss_gadget <- function(width = 1400, height = 900, env = parent.frame()) {
  skip_if_no_browser()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  app <- sv_start_app(sv_miss_app)
  b <- sv_open_page(app$url, width = width, height = height)
  withr::defer({
    try(b$close(), silent = TRUE)
    try(app$proc$kill(), silent = TRUE)
  }, envir = env)
  testthat::expect_true(attr(b, "sv_ready"))
  b
}

sv_miss_widget <- function(width = 1400, height = 900, env = parent.frame()) {
  skip_if_no_browser()
  file <- file.path(withr::local_tempdir(.local_envir = env), "w.html")
  suppressMessages(save_sideview(sideview_widget(mem = sv_miss_df()), file, selfcontained = FALSE))
  b <- sv_open_page(paste0("file:///", normalizePath(file, winslash = "/")), width = width, height = height,
                    wait_for = "!!(document.querySelector('.sideview-card') || {})._virtualTable")
  withr::defer(try(b$close(), silent = TRUE), envir = env)
  b
}

sv_miss_engine <- "document.querySelector('.sideview-container')._sideviewInstance"
sv_miss_pop <- "document.querySelector('.sideview-filter-popover')"

sv_miss_card <- function(card) sprintf("document.querySelector('.sideview-card[data-card-name=\"%s\"]')", card)

# Press the column's header filter button.
sv_miss_open <- function(b, card, col) {
  sv_stk_click(b, sprintf(".sideview-card[data-card-name=\"%s\"] .sideview-filter-btn[data-col-name=\"%s\"]", card, col))
  testthat::expect_true(sv_wait_js(b, paste0("!!", sv_miss_pop)), info = col)
}

# Choose "is missing" (End, ArrowUp) or "is not missing" (End) with the keyboard.
sv_miss_choose <- function(b, op) {
  sv_js(b, "document.querySelector('.sideview-filter-select').focus(); true")
  sv_key(b, "End")
  if (op == "is_na") sv_key(b, "ArrowUp")
  testthat::expect_identical(sv_js(b, "document.querySelector('.sideview-filter-select').value"), op)
}

sv_miss_type <- function(b, sel, text) {
  sv_stk_click(b, sel)
  sv_js(b, sprintf("document.querySelector('%s').select(); true", sel))
  b$Input$insertText(text = text)
}

# The popover's optional controls, as the user sees them.
sv_miss_controls <- function(b) {
  sv_js(b, "(() => {
    const p = document.querySelector('.sideview-filter-popover');
    const seen = s => { const e = p.querySelector(s); return !!e && e.getClientRects().length > 0; };
    const box = p.querySelector('.sideview-filter-sentinels');
    return { value: seen('.sideview-filter-input'), blank: seen('.sideview-filter-blank'),
             inf: seen('.sideview-filter-inf'), box: seen('.sideview-filter-sentinels'),
             placeholder: seen('.sideview-filter-sentinels') ? box.placeholder : '',
             labels: [...p.querySelectorAll('label')].filter(l => l.getClientRects().length)
               .map(l => l.textContent.trim()).join('|') };
  })()")
}

# 1-based numbers of the rows a card in memory shows.
sv_miss_rows <- function(b, card) {
  sv_js(b, sprintf("[...%s.querySelectorAll('tbody tr:not(.sideview-virtual-spacer)')]
    .map(r => +r.dataset.rowIndex + 1).join(',')", sv_miss_card(card)))
}

sv_miss_want <- function(df, ...) paste(sv_rows_order(df, filter = list(...)), collapse = ",")

sv_miss_generated <- function(b) sv_js(b, paste0(sv_miss_engine, ".generatedCode"))

# Double-click the column name, type the new one, press Enter.
sv_miss_rename <- function(b, card, col, to) {
  pt <- sv_js(b, sprintf("(() => { const e = %s.querySelector('th[data-col-name=\"%s\"] .sideview-col-name');
    e.scrollIntoView({block: 'nearest', inline: 'nearest'}); const r = e.getBoundingClientRect();
    return {x: r.x + r.width / 2, y: r.y + r.height / 2}; })()", sv_miss_card(card), col))
  for (n in 1:2) for (type in c("mousePressed", "mouseReleased")) {
    b$Input$dispatchMouseEvent(type = type, x = pt$x, y = pt$y, button = "left", clickCount = n)
  }
  testthat::expect_true(sv_wait_js(b, "!!document.querySelector('.sideview-rename-input')"))
  b$Input$insertText(text = to)
  sv_key(b, "Enter", text = "\r")
}

# Press the header Inspect button and wait for the tab to show that column's profile.
sv_miss_inspect <- function(b, card, col) {
  sv_stk_click(b, sprintf(".sideview-card[data-card-name=\"%s\"] .sideview-inspect-btn[data-col-name=\"%s\"]", card, col))
  pane <- "document.querySelector('.sideview-drawer-content > [data-pane=\"inspect\"]')"
  shown <- sprintf("(() => { const p = %s; if (!p) return false;
    const t = p.querySelector('[data-inspect=\"table\"]'), n = p.querySelector('.sideview-inspect-name');
    return !!t && t.value === '%s' && !!n && n.textContent === '%s'; })()", pane, card, col)
  testthat::expect_true(sv_wait_js(b, shown),
                        info = paste(card, col, sv_js(b, sprintf("(%s || {}).textContent", pane))))
  sv_js(b, sprintf("(() => { const p = %s, k = p.querySelector('.sideview-inspect-kind');
    return { kind: k ? k.textContent : '',
             columns: [...p.querySelectorAll('[data-inspect=\"column\"] option')].map(o => o.value).join() }; })()", pane))
}

test_that("every column type offers is missing, with the options its type can take", {
  b <- sv_miss_gadget()
  kinds <- list(n = "number", s = "text", f = "text", d = "other", l = "other")
  for (col in names(kinds)) {
    sv_miss_open(b, "mem", col)
    ops <- unlist(sv_js(b, "[...document.querySelectorAll('.sideview-filter-select option')].map(o => o.value)"))
    expect_true(all(c("is_na", "not_na") %in% ops), info = col)
    for (op in c("is_na", "not_na")) {
      sv_miss_choose(b, op)
      got <- sv_miss_controls(b)
      expect_false(got$value, info = col)
      expect_identical(got[c("blank", "inf", "box")],
                       list(blank = kinds[[col]] == "text", inf = kinds[[col]] == "number",
                            box = kinds[[col]] != "other"), info = col)
      expect_identical(got$placeholder,
                       switch(kinds[[col]], number = "-99, 999", text = "NA, NULL, Unknown", ""), info = col)
      expect_identical(got$labels,
                       switch(kinds[[col]], number = "Also Inf / -Inf|Also these values",
                              text = "Also blank|Also these values", ""), info = col)
    }
    # back to a binary operator the value box returns and the options go
    sv_key(b, "Home")
    got <- sv_miss_controls(b)
    expect_true(got$value, info = col)
    expect_false(got$blank || got$inf || got$box, info = col)
    sv_key(b, "Escape")
    expect_false(sv_js(b, paste0("!!", sv_miss_pop)), info = col)
  }
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("applying is missing filters rows and code, reopening shows it, a bad box applies nothing", {
  b <- sv_miss_gadget()
  df <- sv_miss_df()

  # a date column: the operator alone
  sv_miss_open(b, "mem", "d")
  sv_miss_choose(b, "is_na")
  sv_stk_click(b, ".sideview-filter-apply")
  expect_identical(sv_miss_rows(b, "mem"), sv_miss_want(df, col = "d", op = "is_na"))
  expect_match(sv_miss_generated(b), "dplyr::filter(is.na(d))", fixed = TRUE)

  # text: blank and typed values, applied with Enter in the box
  sv_js(b, sprintf("(() => { const e = %s; e._sent = []; const send = e.send.bind(e);
    e.send = (n, v) => { if (n === 'column_filtered') e._sent.push(v); return send(n, v); }; return true; })()", sv_miss_engine))
  sv_miss_open(b, "mem", "s")
  sv_miss_choose(b, "is_na")
  sv_stk_click(b, ".sideview-filter-blank")
  sv_miss_type(b, ".sideview-filter-sentinels", "NA, Unknown")
  sv_key(b, "Enter", text = "\r")
  expect_false(sv_js(b, paste0("!!", sv_miss_pop)))
  want <- sv_miss_want(df, col = "s", op = "is_na", blank = TRUE, sentinels = "NA, Unknown")
  expect_identical(sv_miss_rows(b, "mem"), want)
  expect_match(sv_miss_generated(b), 'dplyr::filter(is.na(s) | trimws(s) == "" | s %in% c("NA", "Unknown"))', fixed = TRUE)
  sent <- jsonlite::fromJSON(sv_js(b, paste0("JSON.stringify(", sv_miss_engine, "._sent)")), simplifyVector = FALSE)
  expect_length(sent, 1)
  expect_identical(sent[[1]][c("table", "column", "operator", "value", "blank", "sentinels")],
                   list(table = "mem", column = "s", operator = "is_na", value = "", blank = TRUE,
                        sentinels = "NA, Unknown"))
  expect_true(sv_js(b, sprintf("%s.querySelector('.sideview-filter-btn[data-col-name=\"s\"]').classList.contains('active')", sv_miss_card("mem"))))

  sv_miss_open(b, "mem", "s")
  now <- sv_js(b, "(() => { const p = document.querySelector('.sideview-filter-popover');
    return { op: p.querySelector('.sideview-filter-select').value, blank: p.querySelector('.sideview-filter-blank').checked,
             box: p.querySelector('.sideview-filter-sentinels').value }; })()")
  expect_identical(now, list(op = "is_na", blank = TRUE, box = "NA, Unknown"))
  expect_false(sv_miss_controls(b)$value)
  sv_key(b, "Escape")

  # numbers: a box that cannot be read says so and changes nothing
  sv_miss_open(b, "mem", "n")
  sv_miss_choose(b, "not_na")
  sv_stk_click(b, ".sideview-filter-inf")
  rows <- sv_miss_rows(b, "mem")
  code <- sv_miss_generated(b)
  for (bad in list(c("-99, abc", '"abc" is not a number.'), c(" , ,", "Type at least one value."))) {
    sv_miss_type(b, ".sideview-filter-sentinels", bad[1])
    sv_stk_click(b, ".sideview-filter-apply")
    err <- sv_js(b, "(() => { const p = document.querySelector('.sideview-filter-popover');
      if (!p) return null;
      const i = p.querySelector('.sideview-filter-sentinels'), a = p.querySelector('[role=alert]');
      return { text: a.textContent, tied: i.getAttribute('aria-describedby') === a.id && !!a.id,
               invalid: i.getAttribute('aria-invalid') }; })()")
    expect_identical(err, list(text = bad[2], tied = TRUE, invalid = "true"), info = bad[1])
    expect_identical(sv_miss_rows(b, "mem"), rows)
    expect_identical(sv_miss_generated(b), code)
  }
  sv_miss_type(b, ".sideview-filter-sentinels", "-99")
  expect_identical(sv_js(b, "document.querySelector('.sideview-filter-popover [role=alert]').textContent"), "")
  sv_stk_click(b, ".sideview-filter-apply")
  want <- sv_miss_want(df, col = "n", op = "not_na", inf = TRUE, sentinels = "-99")
  expect_identical(sv_miss_rows(b, "mem"), want)
  expect_match(sv_miss_generated(b), "dplyr::filter(!(is.na(n) | is.infinite(n) | n %in% c(-99)))", fixed = TRUE)
  sv_miss_open(b, "mem", "n")
  expect_identical(sv_js(b, "document.querySelector('.sideview-filter-inf').checked"), TRUE)
  expect_identical(sv_js(b, "document.querySelector('.sideview-filter-sentinels').value"), "-99")
  sv_key(b, "Escape")

  # the list view says what the filter keeps
  sentence <- function() {
    sv_js(b, paste0(sv_miss_engine, ".setView('list'); true"))
    out <- sv_js(b, "document.querySelector('.sideview-listview [data-sv-table=\"mem\"] .sideview-lv-filter').textContent")
    sv_js(b, paste0(sv_miss_engine, ".setView('canvas'); true"))
    out
  }
  expect_identical(sentence(), "n is not missing, Inf or -Inf, or one of -99")
  sv_js(b, paste0(sv_miss_engine, ".applyHeaderFilter('mem', {col: 's', op: 'is_na', blank: true, sentinels: 'NA, Unknown'}); true"))
  expect_identical(sentence(), "s is missing, blank or one of NA, Unknown")
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("applyHeaderFilter() works without a popover and refuses what is not there", {
  b <- sv_miss_gadget()
  df <- sv_miss_df()
  call <- function(card, spec) sv_js(b, sprintf("%s.applyHeaderFilter('%s', %s)", sv_miss_engine, card, spec))
  expect_true(call("mem", "{col: 'n', op: 'is_na', blank: true}"))
  expect_identical(sv_miss_rows(b, "mem"), sv_miss_want(df, col = "n", op = "is_na"))
  # an option the column cannot take is left out
  expect_match(sv_miss_generated(b), "dplyr::filter(is.na(n))", fixed = TRUE)
  # a second one replaces the step
  expect_true(call("mem", "{col: 's', op: 'not_na'}"))
  expect_identical(sv_js(b, paste0(sv_miss_engine, ".pipeline.steps.length")), 1L)
  expect_identical(sv_js(b, sprintf("%s.querySelectorAll('.sideview-filter-btn.active').length", sv_miss_card("mem"))), 1L)

  code <- sv_miss_generated(b)
  expect_false(call("gone", "{col: 's', op: 'is_na'}"))
  expect_false(call("mem", "{col: 'gone', op: 'is_na'}"))
  expect_false(call("mem", "{col: 'n', op: 'is_na', sentinels: 'abc'}"))
  expect_false(call("mem", "{col: 'n', op: 'equals', val: ''}"))
  expect_identical(sv_miss_generated(b), code)
  expect_identical(attr(b, "sv_errors")(), character())
})

# Keep a record of the page's rows requests and of R's replies, to say what happened when a lazy card's
# rows do not arrive. It only watches: the request still goes out through the engine's own send().
sv_rows_log_start <- function(b) {
  sv_js(b, paste0("(() => { const e = ", sv_miss_engine, ", send = e.send;
    window.svRowsLog = { sent: [], got: [] };
    e.send = function (name, v) {
      const out = send.apply(this, arguments);
      if (name === 'sideview_rows_request') svRowsLog.sent.push(Object.assign({ sent: out, ms: Math.round(performance.now()) }, v));
      return out;
    };
    jQuery(document).on('shiny:message', function (ev) {
      const m = ev.message && ev.message.custom && ev.message.custom.sideview_rows;
      if (m) svRowsLog.got.push({ card_id: m.card_id, version: m.version, offset: m.offset, total: m.total,
        rows: [].concat(m.row_ids || []).length, error: m.error, ms: Math.round(performance.now()) });
    });
    return true; })()"))
}

sv_rows_log <- function(b, card) {
  sv_js(b, sprintf("(() => { const c = %s, r = c.querySelector('.sideview-table')._virtualTable.remote;
    const mine = x => x.card_id === c.dataset.cardId;
    return JSON.stringify({ card_id: c.dataset.cardId, now_ms: Math.round(performance.now()),
      sent: svRowsLog.sent.filter(mine), got: svRowsLog.got.filter(mine),
      remote: r ? { version: r.version, spec: r.spec, pending: Object.keys(r.pending), loaded: Object.keys(r.blocks)
        .map(k => k + (r.blocks[k].local ? ' (preview)' : '')), count: r.count, total: r.total, active: r.active } : null,
      toasts: [...document.querySelectorAll('.sideview-toast')].map(t => t.textContent.trim()) }, null, 1); })()",
    sv_miss_card(card)))
}

# wait until the card shows `n` rows; only a wait that fails reads and prints the record
sv_wait_rows <- function(b, card, n) {
  ok <- sv_wait_js(b, sprintf("%s.querySelector('.sideview-table')._virtualTable.getRowCount() === %d",
                              sv_miss_card(card), n))
  testthat::expect_true(ok, info = if (ok) card else paste(card, sv_rows_log(b, card), sep = "\n"))
}

test_that("a renamed column keeps its filter, on a card in memory and on a duckdb card", {
  b <- sv_miss_gadget()
  sv_rows_log_start(b)
  df <- sv_miss_df()
  big <- data.frame(n = rep(df$n, 20), s = rep(df$s, 20), stringsAsFactors = FALSE)
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  count <- function(card) sv_js(b, sprintf("%s.querySelector('.sideview-table')._virtualTable.getRowCount()", sv_miss_card(card)))
  rename <- function(card, col, to) sv_miss_rename(b, card, col, to)
  for (card in c("mem", "big")) {
    data <- if (card == "mem") df else big
    want <- sv_miss_want(data, col = "s", op = "is_na", blank = TRUE)
    n_want <- length(sv_rows_order(data, filter = list(col = "s", op = "is_na", blank = TRUE)))
    sv_miss_open(b, card, "s")
    sv_miss_choose(b, "is_na")
    sv_stk_click(b, ".sideview-filter-blank")
    sv_stk_click(b, ".sideview-filter-apply")
    sv_wait_rows(b, card, n_want)
    rename(card, "s", "answer")
    expect_identical(count(card), n_want, info = card)
    # the code as it stands after the rename, before anything is applied again, keeps the card's rows
    expect_match(sv_miss_generated(b), "rename(answer = s)", fixed = TRUE, info = card)
    env <- new.env()
    env$mem <- df
    env$big <- dplyr::copy_to(con, big, "big", overwrite = TRUE)
    # one chain per card, none assigned: run the one that starts from this card
    chain <- Filter(function(e) {
      while (is.call(e)) e <- e[[2]]
      identical(as.character(e), card)
    }, as.list(parse(text = sv_miss_generated(b))))
    expect_length(chain, 1L)
    ran <- as.data.frame(dplyr::collect(eval(chain[[1]], env)))
    kept <- data[sv_rows_order(data, filter = list(col = "s", op = "is_na", blank = TRUE)), ]
    expect_identical(nrow(ran), n_want, info = card)
    expect_true("answer" %in% names(ran), info = card)
    # a database returns the rows in no particular order
    expect_identical(sort(ran$answer, na.last = TRUE), sort(kept$s, na.last = TRUE), info = card)
    expect_identical(sort(ran$n, na.last = TRUE), sort(kept$n, na.last = TRUE), info = card)
    sv_miss_open(b, card, "answer")
    expect_identical(sv_js(b, "document.querySelector('.sideview-filter-select').value"), "is_na", info = card)
    expect_true(sv_js(b, "document.querySelector('.sideview-filter-blank').checked"), info = card)
    sv_stk_click(b, ".sideview-filter-apply")
    sv_wait_rows(b, card, n_want)
    if (card == "mem") expect_identical(sv_miss_rows(b, card), want)
    expect_match(sv_miss_generated(b),
                 if (card == "mem") 'is.na(answer) | trimws(answer) == ""' else "is.na(answer) | stringr::str_detect(answer",
                 fixed = TRUE, info = card)
  }
  # no toast or console error came back from R for the duckdb card's rows
  expect_identical(sv_js(b, "[...document.querySelectorAll('.sideview-toast')].filter(t => /Could not/.test(t.textContent)).length"), 0L)
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("the popover fits and nothing covers its controls, in a widget at each size", {
  # 800x560: the card's popover reaches down to the AI bar
  for (size in list(c(1400, 900), c(800, 560), c(375, 700))) {
    b <- sv_miss_widget(size[1], size[2])
    df <- sv_miss_df()
    for (col in c("n", "s")) {
      sv_miss_open(b, "mem", col)
      sv_miss_choose(b, "is_na")
      # a bad number adds the error line, the tallest the popover gets
      if (col == "n") {
        sv_miss_type(b, ".sideview-filter-sentinels", "abc")
        sv_stk_click(b, ".sideview-filter-apply")
      }
      fit <- sv_js(b, "(() => { const p = document.querySelector('.sideview-filter-popover'), r = p.getBoundingClientRect();
        const covered = [...p.querySelectorAll('button, select, input, label')].filter(e => e.getClientRects().length)
          .filter(e => { const q = e.getBoundingClientRect(), h = document.elementFromPoint(q.x + q.width / 2, q.y + q.height / 2);
            return !h || !(h === e || e.contains(h)); }).map(e => e.className || e.tagName);
        return { inside: r.left >= 0 && r.top >= 0 && r.right <= innerWidth && r.bottom <= innerHeight,
                 covered: covered.join() }; })()")
      expect_identical(fit, list(inside = TRUE, covered = ""), info = paste(col, size[1]))
      sv_key(b, "Escape")
    }
    sv_miss_open(b, "mem", "n")
    sv_miss_choose(b, "is_na")
    sv_stk_click(b, ".sideview-filter-inf")
    sv_miss_type(b, ".sideview-filter-sentinels", "-99")
    sv_stk_click(b, ".sideview-filter-apply")
    expect_identical(sv_miss_rows(b, "mem"), sv_miss_want(df, col = "n", op = "is_na", inf = TRUE, sentinels = "-99"),
                     info = paste(size[1]))
    expect_match(sv_miss_generated(b), "dplyr::filter(is.na(n) | is.infinite(n) | n %in% c(-99))", fixed = TRUE)
    expect_identical(attr(b, "sv_errors")(), character())
  }
})

# Inspect asks by the source name (R's card keeps it) and shows the profile under the new one; a
# profile cached under a name is not shown for another column that takes the name later.
sv_miss_inspect_renamed <- function(b, card) {
  expect_identical(sv_miss_inspect(b, card, "s")$kind, "character")
  sv_miss_rename(b, card, "n", "num")
  got <- sv_miss_inspect(b, card, "num")
  expect_identical(got$kind, "numeric", info = card)
  expect_match(got$columns, "^num,s", info = card)
  # swap: the number column takes the name the text column had
  sv_miss_rename(b, card, "s", "text")
  sv_miss_rename(b, card, "num", "s")
  got <- sv_miss_inspect(b, card, "s")
  expect_identical(got$kind, "numeric", info = card)
  expect_match(got$columns, "^s,text", info = card)
  expect_identical(sv_miss_inspect(b, card, "text")$kind, "character", info = card)
  # the list view's Inspect button asks the same way
  sv_js(b, paste0(sv_miss_engine, ".setView('list'); ", sv_miss_engine, ".listView.render(); true"))
  sv_js(b, sprintf("(() => { const e = %s, st = e.listView.tableState('%s');
    e.listView.onColumnAction(st, 'inspect', 0); return true; })()", sv_miss_engine, card))
  box <- sprintf("%s.listView.tableState('%s').profileBoxes[0].textContent", sv_miss_engine, card)
  expect_true(sv_wait_js(b, paste0(box, ".length > 0"), timeout = 10), info = card)
  expect_false(grepl("No column|Not in ", sv_js(b, box)), info = card)
  sv_js(b, paste0(sv_miss_engine, ".setView('canvas'); true"))
}

test_that("Inspect works on a renamed column, on a card in memory and on a duckdb card", {
  b <- sv_miss_gadget(width = 1800)
  for (card in c("mem", "big")) sv_miss_inspect_renamed(b, card)
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("Inspect works on a renamed column in a widget", {
  b <- sv_miss_widget(width = 1800)
  sv_miss_inspect_renamed(b, "mem")
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("a declared missing value is filtered by its value on a gadget card too", {
  skip_if_no_browser()
  skip_if_not_installed("haven")
  df <- data.frame(v = haven::labelled_spss(c(1, 99, NA, 120), na_values = 99),
                   s = haven::labelled_spss(c("a", "z", "b", NA), na_values = "z"))
  app <- sv_start_app("sideview(dna = data.frame(
    v = haven::labelled_spss(c(1, 99, NA, 120), na_values = 99),
    s = haven::labelled_spss(c('a', 'z', 'b', NA), na_values = 'z')), run = FALSE)")
  b <- sv_open_page(app$url)
  withr::defer({ try(b$close(), silent = TRUE); try(app$proc$kill(), silent = TRUE) })
  for (f in list(c("v", "equals", "99"), c("v", "gt", "50"), c("v", "is_na", ""), c("v", "not_na", ""),
                 c("s", "equals", "z"), c("s", "is_na", ""))) {
    sv_js(b, sprintf("%s.applyHeaderFilter('dna', {col: '%s', op: '%s', val: '%s'})", sv_miss_engine, f[1], f[2], f[3]))
    expect_identical(sv_miss_rows(b, "dna"), sv_miss_want(df, col = f[1], op = f[2], val = f[3]),
                     info = paste(f, collapse = " "))
  }
  expect_identical(attr(b, "sv_errors")(), character())
})

# ---- row-filter presets: rows with any missing value, complete cases only ----------------------

sv_miss_row_btn <- function(card) {
  sprintf(".sideview-card[data-card-name=\"%s\"] .sideview-row-filter-btn", card)
}

# The open menu and where focus is in it.
sv_miss_menu <- function(b) {
  sv_js(b, "(() => { const m = document.querySelector('.sideview-row-filter-menu');
    if (!m) return null;
    const items = [...m.querySelectorAll('[role^=\"menuitem\"]')];
    return { role: m.getAttribute('role'), items: items.map(i => i.textContent.trim()).join('|'),
             focus: items.indexOf(document.activeElement),
             checked: items.map(i => i.getAttribute('aria-checked') || '-').join(''),
             off: items.map(i => i.getAttribute('aria-disabled') === 'true' ? '1' : '0').join('') }; })()")
}

# What the button says about the card.
sv_miss_row_state <- function(b, card) {
  sv_js(b, sprintf("(() => { const x = document.querySelector('%s'), c = %s;
    return { active: x.classList.contains('active'), label: x.getAttribute('aria-label'),
             expanded: x.getAttribute('aria-expanded'), popup: x.getAttribute('aria-haspopup'),
             icon: !!x.querySelector('svg'), focused: document.activeElement === x,
             columns: c.querySelectorAll('.sideview-filter-btn.active').length,
             mark: getComputedStyle(x, '::after').content !== 'none' }; })()",
    sv_miss_row_btn(card), sv_miss_card(card)))
}

sv_miss_pick <- function(b, card, what) {
  sv_stk_click(b, sv_miss_row_btn(card))
  sv_stk_click(b, sprintf(".sideview-row-filter-menu [data-row-filter=\"%s\"]", what))
}

sv_miss_sentence <- function(b, card) {
  sv_js(b, sprintf("document.querySelector('.sideview-listview [data-sv-table=\"%s\"] .sideview-lv-filter').textContent", card))
}

test_that("the row-filter menu works with the keyboard and keeps the rows R keeps", {
  b <- sv_miss_gadget()
  df <- sv_miss_df()
  state <- sv_miss_row_state(b, "mem")
  expect_identical(state[c("active", "label", "popup", "expanded", "icon", "columns", "mark")],
                   list(active = FALSE, label = "Row filters for mem", popup = "menu", expanded = "false",
                        icon = TRUE, columns = 0L, mark = FALSE))
  sv_js(b, sprintf("(() => { const e = %s; e._sent = []; const send = e.send.bind(e);
    e.send = (n, v) => { if (n === 'column_filtered') e._sent.push(v); return send(n, v); }; return true; })()", sv_miss_engine))

  sv_js(b, sprintf("document.querySelector('%s').focus(); true", sv_miss_row_btn("mem")))
  sv_key(b, "Enter", text = "\r")
  expect_identical(sv_miss_menu(b),
                   list(role = "menu", items = "Rows with any missing value|Complete cases only|Clear row filter",
                        focus = 0L, checked = "falsefalse-", off = "001"))
  focus <- function() sv_miss_menu(b)$focus
  for (step in list(list("ArrowDown", 1L), list("ArrowDown", 2L), list("ArrowDown", 0L), list("ArrowUp", 2L),
                    list("Home", 0L), list("End", 2L))) {
    sv_key(b, step[[1]])
    expect_identical(focus(), step[[2]], info = step[[1]])
  }
  sv_key(b, "Escape")
  expect_null(sv_miss_menu(b))
  expect_true(sv_miss_row_state(b, "mem")$focused)

  # apply with Enter
  sv_key(b, "Enter", text = "\r")
  sv_key(b, "Enter", text = "\r")
  expect_null(sv_miss_menu(b))
  expect_identical(sv_miss_rows(b, "mem"), sv_miss_want(df, op = "any_na"))
  expect_match(sv_miss_generated(b), "dplyr::filter(dplyr::if_any(dplyr::everything(), is.na))", fixed = TRUE)
  state <- sv_miss_row_state(b, "mem")
  expect_identical(state[c("active", "label", "focused", "mark")],
                   list(active = TRUE, label = "Row filters for mem: rows with any missing value",
                        focused = TRUE, mark = TRUE))
  sent <- jsonlite::fromJSON(sv_js(b, paste0("JSON.stringify(", sv_miss_engine, "._sent)")), simplifyVector = FALSE)
  expect_identical(sent[[1]][c("table", "operator", "value", "condition")],
                   list(table = "mem", operator = "any_na", value = "",
                        condition = "dplyr::if_any(dplyr::everything(), is.na)"))
  expect_null(sent[[1]]$column)

  # the menu says which preset is on; a click picks the other
  sv_stk_click(b, sv_miss_row_btn("mem"))
  expect_identical(sv_miss_menu(b)[c("checked", "off")], list(checked = "truefalse-", off = "000"))
  sv_stk_click(b, ".sideview-row-filter-menu [data-row-filter=\"complete\"]")
  expect_identical(sv_miss_rows(b, "mem"), sv_miss_want(df, op = "complete"))
  expect_identical(sv_js(b, paste0(sv_miss_engine, ".pipeline.steps.length")), 1L)

  # a column filter replaces the preset, and a preset the column filter
  sv_miss_open(b, "mem", "d")
  sv_miss_choose(b, "is_na")
  sv_stk_click(b, ".sideview-filter-apply")
  expect_identical(sv_miss_rows(b, "mem"), sv_miss_want(df, col = "d", op = "is_na"))
  state <- sv_miss_row_state(b, "mem")
  expect_identical(state[c("active", "label", "columns", "mark")],
                   list(active = FALSE, label = "Row filters for mem", columns = 1L, mark = FALSE))
  sv_miss_pick(b, "mem", "any_na")
  expect_identical(sv_miss_rows(b, "mem"), sv_miss_want(df, op = "any_na"))
  state <- sv_miss_row_state(b, "mem")
  expect_identical(state[c("active", "columns")], list(active = TRUE, columns = 0L))
  expect_identical(sv_js(b, paste0(sv_miss_engine, ".pipeline.steps.length")), 1L)

  # the list view: the same three actions and the sentence
  sv_js(b, paste0(sv_miss_engine, ".setView('list'); true"))
  lv <- function(what) sprintf(".sideview-listview [data-sv-table=\"mem\"] [data-row-filter=\"%s\"]", what)
  expect_identical(sv_miss_sentence(b, "mem"), "rows with any missing value")
  sv_stk_click(b, lv("complete"))
  expect_identical(sv_miss_sentence(b, "mem"), "complete cases only")
  expect_identical(sv_js(b, sprintf("document.querySelector('%s').getAttribute('aria-pressed')", lv("complete"))), "true")
  sv_stk_click(b, lv("clear"))
  expect_identical(sv_miss_sentence(b, "mem"), "")
  sv_js(b, paste0(sv_miss_engine, ".setView('canvas'); true"))
  expect_identical(sv_miss_rows(b, "mem"), paste(1:6, collapse = ","))
  expect_false(grepl("filter(", sv_miss_generated(b), fixed = TRUE))
  expect_false(sv_miss_row_state(b, "mem")$active)

  # saved as the operator alone, restored, and cleared from the menu
  sv_miss_pick(b, "mem", "complete")
  saved <- sv_js(b, paste0("JSON.stringify(", sv_miss_engine, ".getState())"))
  cards <- jsonlite::fromJSON(saved, simplifyVector = FALSE)
  expect_match(saved, "\"filters\":[{\"op\":\"complete\"}]", fixed = TRUE)
  sv_miss_pick(b, "mem", "clear")
  expect_identical(sv_miss_rows(b, "mem"), paste(1:6, collapse = ","))
  sv_js(b, sprintf("%s.applyState(%s); true", sv_miss_engine, saved))
  expect_identical(sv_miss_rows(b, "mem"), sv_miss_want(df, op = "complete"))
  expect_true(sv_miss_row_state(b, "mem")$active)

  # "Clear operations" takes the preset with it
  sv_js(b, paste0(sv_miss_engine, ".clearOperations(); true"))
  expect_false(sv_miss_row_state(b, "mem")$active)

  # junk is refused and nothing changes
  code <- sv_miss_generated(b)
  for (spec in c("{op: 'any_na', col: 'n'}", "{op: 'every'}", "{op: 'complete', val: '1'}")) {
    expect_false(sv_js(b, sprintf("%s.applyHeaderFilter('mem', %s)", sv_miss_engine, spec)), info = spec)
  }
  expect_identical(sv_miss_generated(b), code)
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("a row-filter preset on a duckdb card shows the rows R keeps", {
  b <- sv_miss_gadget()
  df <- sv_miss_df()
  big <- data.frame(n = rep(df$n, 20), s = rep(df$s, 20), stringsAsFactors = FALSE)
  for (op in c("any_na", "complete")) {
    want <- length(sv_rows_order(big, filter = list(op = op)))
    sv_miss_pick(b, "big", op)
    expect_true(sv_wait_js(b, sprintf("%s.querySelector('.sideview-table')._virtualTable.getRowCount() === %d",
                                      sv_miss_card("big"), want)), info = op)
  }
  expect_match(sv_miss_generated(b), "dplyr::if_all(c(n), ~ !isnan(.x))", fixed = TRUE)
  expect_identical(sv_js(b, "[...document.querySelectorAll('.sideview-toast')].filter(t => /Could not/.test(t.textContent)).length"), 0L)
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("the row-filter menu fits and works in a widget at each size", {
  for (size in list(c(1400, 900), c(800, 560), c(375, 700))) {
    b <- sv_miss_widget(size[1], size[2])
    df <- sv_miss_df()
    sv_stk_click(b, sv_miss_row_btn("mem"))
    fit <- sv_js(b, "(() => { const m = document.querySelector('.sideview-row-filter-menu'), r = m.getBoundingClientRect();
      const covered = [...m.querySelectorAll('button')].filter(e => { const q = e.getBoundingClientRect(),
        h = document.elementFromPoint(q.x + q.width / 2, q.y + q.height / 2); return !h || !(h === e || e.contains(h)); }).length;
      return { inside: r.left >= 0 && r.top >= 0 && r.right <= innerWidth && r.bottom <= innerHeight,
               covered: covered }; })()")
    expect_identical(fit, list(inside = TRUE, covered = 0L), info = paste(size[1]))
    sv_stk_click(b, ".sideview-row-filter-menu [data-row-filter=\"any_na\"]")
    expect_identical(sv_miss_rows(b, "mem"), sv_miss_want(df, op = "any_na"), info = paste(size[1]))
    expect_match(sv_miss_generated(b), "dplyr::if_any(dplyr::everything(), is.na)", fixed = TRUE)
    expect_identical(attr(b, "sv_errors")(), character())
  }
})

test_that("a module card has the row-filter menu, and its duckdb card asks R", {
  skip_if_no_browser()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  app <- sv_start_app(paste0("local({", sv_miss_code, "
    con <- DBI::dbConnect(duckdb::duckdb())
    DBI::dbWriteTable(con, 'big', data.frame(n = rep(miss_df$n, 20), s = rep(miss_df$s, 20), stringsAsFactors = FALSE))
    big <- dplyr::tbl(con, 'big')
    shiny::shinyApp(shiny::fluidPage(sideview::sideviewUI('m', height = '700px')),
      function(input, output, session) { sideview::sideviewServer('m', cards = list(mem = miss_df, big = big)) })
  })"))
  withr::defer(try(app$proc$kill(), silent = TRUE))
  b <- sv_open_page(app$url, wait_for = "!!document.querySelector('.sideview-card[data-card-name=\"big\"] .sideview-row-filter-btn')")
  withr::defer(try(b$close(), silent = TRUE))
  df <- sv_miss_df()
  sv_miss_pick(b, "mem", "complete")
  expect_identical(sv_miss_rows(b, "mem"), sv_miss_want(df, op = "complete"))
  big <- data.frame(n = rep(df$n, 20), s = rep(df$s, 20), stringsAsFactors = FALSE)
  sv_miss_pick(b, "big", "any_na")
  want <- length(sv_rows_order(big, filter = list(op = "any_na")))
  expect_true(sv_wait_js(b, sprintf("%s.querySelector('.sideview-table')._virtualTable.getRowCount() === %d",
                                    sv_miss_card("big"), want)))
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("a row-filter preset counts a declared missing value as missing, as R does", {
  skip_if_no_browser()
  skip_if_not_installed("haven")
  df <- data.frame(v = haven::labelled_spss(c(1, 99, NA, 120, 5), na_values = 99),
                   s = haven::labelled_spss(c("a", "b", "c", "z", ""), na_values = "z"))
  app <- sv_start_app("sideview(dna = data.frame(
    v = haven::labelled_spss(c(1, 99, NA, 120, 5), na_values = 99),
    s = haven::labelled_spss(c('a', 'b', 'c', 'z', ''), na_values = 'z')), run = FALSE)")
  gadget <- sv_open_page(app$url)
  file <- file.path(withr::local_tempdir(), "w.html")
  suppressMessages(save_sideview(sideview_widget(dna = df), file, selfcontained = FALSE))
  widget <- sv_open_page(paste0("file:///", normalizePath(file, winslash = "/")),
                         wait_for = "!!(document.querySelector('.sideview-card') || {})._virtualTable")
  withr::defer({ try(gadget$close(), silent = TRUE); try(widget$close(), silent = TRUE)
                 try(app$proc$kill(), silent = TRUE) })
  for (b in list(gadget, widget)) {
    for (op in c("any_na", "complete")) {
      sv_js(b, sprintf("%s.applyHeaderFilter('dna', {op: '%s'}); true", sv_miss_engine, op))
      expect_identical(sv_miss_rows(b, "dna"), sv_miss_want(df, op = op), info = op)
    }
    expect_identical(sv_miss_rows(b, "dna"), "1,5")
    expect_identical(attr(b, "sv_errors")(), character())
  }
})

test_that("row-filter code after a rename names the new column, also once a card has gone", {
  skip_if_not_installed("duckdb")
  b <- sv_miss_gadget()
  sv_miss_rename(b, "big", "n", "num")
  # a card coming or going reads every card's columns again
  sv_js(b, paste0(sv_miss_engine, ".removeCard('mem'); true"))
  sv_miss_pick(b, "big", "any_na")
  code <- sv_miss_generated(b)
  expect_match(code, "isnan(.x)", fixed = TRUE)
  df <- sv_miss_df()
  big <- data.frame(num = rep(df$n, 20), s = rep(df$s, 20), stringsAsFactors = FALSE)
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "big", data.frame(n = big$num, s = big$s, stringsAsFactors = FALSE))
  env <- new.env()
  env$big <- dplyr::tbl(con, "big")
  eval(parse(text = sub("^big", "out <- big", code)), envir = env)
  expect_identical(nrow(env$out), length(sv_rows_order(big, filter = list(op = "any_na"))))
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("the widget's key check reads a labelled number key as a number", {
  skip_if_no_browser()
  skip_if_not_installed("haven")
  file <- file.path(withr::local_tempdir(), "w.html")
  x <- data.frame(k = haven::labelled(c(1, 2, 3), c(One = 1)))
  suppressMessages(save_sideview(sideview_widget(x = x, y = data.frame(k = c(1, 2, 3))), file,
                                 selfcontained = FALSE))
  b <- sv_open_page(paste0("file:///", normalizePath(file, winslash = "/")),
                    wait_for = "!!(document.querySelector('.sideview-card') || {})._virtualTable")
  withr::defer(try(b$close(), silent = TRUE))
  d <- sv_js(b, paste0(sv_miss_engine,
                       ".localJoinDiagnostics({left: 'x', right: 'y', by: [{left: 'k', right: 'k'}]})"))
  expect_length(d$type_issues, 0)
  expect_identical(d$status, "ok")
  expect_identical(attr(b, "sv_errors")(), character())
})


# ---- The missing-value badge ----

sv_badge_code <- '
bdg_df <- data.frame(n = c(1, NA, 3, NaN, 5, 6), s = c("a", "", "NA", NA, "  ", "b"), ok = 1:6)
bdg_df[["a \\"<b"]] <- c(NA, 2, 3, 4, 5, 6)
late_df <- data.frame(x = c(1:50, rep(NA, 10)))
'

sv_badge_env <- function() {
  env <- new.env()
  eval(parse(text = sv_badge_code), env)
  env
}

sv_badge <- function(card, col) sprintf("%s.querySelector('th[data-col-name=\"' + CSS.escape(%s) + '\"] .sideview-na-badge')",
                                        sv_miss_card(card), as.character(jsonlite::toJSON(col, auto_unbox = TRUE)))
sv_badge_sel <- function(card, col) sprintf(".sideview-card[data-card-name=\"%s\"] th[data-col-name=\"%s\"] .sideview-na-badge", card, col)
sv_badge_menu <- "document.querySelector('.sideview-row-filter-menu')"
sv_badge_items <- paste0("[...document.querySelectorAll('.sideview-row-filter-menu [role^=\"menuitem\"]')]",
                         ".map(e => e.textContent).join('|')")
# the menu of a badge where R can build the missing rows as a card; a widget has only the first entry
sv_badge_two <- "Clear this filter|Open missing rows as a card"
sv_badge_info <- function(b, card, col) {
  sv_js(b, sprintf("(() => { const e = %s; if (!e) return null;
    return { tag: e.tagName, type: e.type, label: e.getAttribute('aria-label'), title: e.getAttribute('title'),
             text: e.textContent.trim(), big: e.offsetWidth >= 24 && e.offsetHeight >= 24 }; })()", sv_badge(card, col)))
}
# nothing else happened to the click: no sort, no connector, no half-made connection, no drag
sv_badge_quiet <- function(b, card) {
  sv_js(b, sprintf("(() => { const e = %s, c = %s; return [e.connections.length, !!e.activePort,
    !!c.querySelector('.sideview-table')._virtualTable.sortState, c.style.left, c.style.top].join(); })()",
    sv_miss_engine, sv_miss_card(card)))
}

sv_badge_check <- function(b, card, df, items = sv_badge_two) {
  at <- sv_badge_quiet(b, card)
  want <- sv_miss_want(df, col = "n", op = "is_na")
  sv_stk_click(b, sv_badge_sel(card, "n"))
  testthat::expect_identical(sv_miss_rows(b, card), want)
  testthat::expect_identical(sv_js(b, sv_badge_items), items)
  testthat::expect_identical(sv_js(b, sprintf("%s.getAttribute('aria-expanded')", sv_badge(card, "n"))), "true")
  testthat::expect_identical(sv_badge_quiet(b, card), at)
  sv_key(b, "Escape")
  testthat::expect_true(sv_js(b, sprintf("!%s && document.activeElement === %s", sv_badge_menu, sv_badge(card, "n"))))
  sv_key(b, "Enter", text = "\r")
  testthat::expect_true(sv_wait_js(b, paste0("!!", sv_badge_menu)))
  testthat::expect_identical(sv_badge_quiet(b, card), at)
  sv_key(b, "Enter", text = "\r")
  testthat::expect_true(sv_js(b, paste0("!", sv_badge_menu)))
  testthat::expect_identical(sv_miss_rows(b, card), "1,2,3,4,5,6")
}

test_that("a gadget badge is a button that shows the missing rows and does nothing else", {
  skip_if_no_browser()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  app <- sv_start_app(paste0("local({", sv_badge_code, "
    con <- DBI::dbConnect(duckdb::duckdb())
    DBI::dbWriteTable(con, 'late', late_df)
    sideview(mem = bdg_df, late = dplyr::tbl(con, 'late'), run = FALSE)
  })"))
  withr::defer(try(app$proc$kill(), silent = TRUE))
  b <- sv_open_page(app$url)
  withr::defer(try(b$close(), silent = TRUE))
  df <- sv_badge_env()$bdg_df

  info <- sv_badge_info(b, "mem", "n")
  expect_identical(info, list(tag = "BUTTON", type = "button", label = "2 missing values in n. Show these rows",
                              title = "2 missing values (33.3%)", text = "33.3% NA", big = TRUE))
  expect_identical(sv_badge_info(b, "mem", "s")$title, "1 missing values (16.7%) + 2 blank")
  expect_null(sv_badge_info(b, "mem", "ok"))
  # the only missing values of the lazy card are after its 50 preview rows
  expect_identical(sv_badge_info(b, "late", "x")$title, "10 missing values (16.7%)")

  sv_badge_check(b, "mem", df)

  # a connection under way is not completed by the badge, and pressing and moving does not drag the card
  sv_stk_click(b, ".sideview-card[data-card-name=\"late\"] .sideview-col-port")
  expect_true(sv_js(b, paste0("!!", sv_miss_engine, ".activePort")))
  sv_stk_click(b, sv_badge_sel("mem", "n"))
  expect_identical(sv_js(b, paste0(sv_miss_engine, ".connections.length")), 0L)
  sv_key(b, "Escape")
  sv_js(b, paste0(sv_miss_engine, ".cleanupDraft(); true"))
  at <- sv_badge_quiet(b, "mem")
  pt <- sv_js(b, sprintf("(() => { const r = %s.getBoundingClientRect();
    return {x: r.x + r.width / 2, y: r.y + r.height / 2}; })()", sv_badge("mem", "n")))
  b$Input$dispatchMouseEvent(type = "mousePressed", x = pt$x, y = pt$y, button = "left", clickCount = 1)
  for (d in c(40, 120)) b$Input$dispatchMouseEvent(type = "mouseMoved", x = pt$x + d, y = pt$y + d, button = "left", buttons = 1)
  b$Input$dispatchMouseEvent(type = "mouseReleased", x = pt$x + 120, y = pt$y + 120, button = "left", clickCount = 1)
  expect_identical(sv_badge_quiet(b, "mem"), at)

  # a column whose name needs escaping, then the lazy card: R filters the whole table
  sv_stk_click(b, ".sideview-card[data-card-name=\"mem\"] th:nth-child(4) .sideview-na-badge")
  expect_identical(sv_miss_rows(b, "mem"), "1")
  expect_identical(sv_js(b, paste0(sv_badge_menu, ".getAttribute('aria-label')")), "Missing values in a \"<b")
  sv_stk_click(b, ".sideview-row-filter-menu [data-na-action=\"clear\"]")
  sv_stk_click(b, sv_badge_sel("late", "x"))
  expect_true(sv_wait_js(b, sprintf("%s.querySelector('.sideview-table')._virtualTable.getRowCount() === 10",
                                    sv_miss_card("late"))))
  sv_stk_click(b, ".sideview-row-filter-menu [data-na-action=\"clear\"]")

  # a renamed column keeps its badge, under the new name
  sv_miss_rename(b, "mem", "n", "num")
  expect_identical(sv_badge_info(b, "mem", "num")$label, "2 missing values in num. Show these rows")
  sv_stk_click(b, sv_badge_sel("mem", "num"))
  expect_identical(sv_miss_rows(b, "mem"), sv_miss_want(df, col = "n", op = "is_na"))
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("a widget badge has the whole table's counts and the list view has the same action", {
  skip_if_no_browser()
  env <- sv_badge_env()
  file <- file.path(withr::local_tempdir(), "w.html")
  suppressMessages(save_sideview(sideview_widget(mem = env$bdg_df, late = env$late_df, max_rows = 20), file,
                                 selfcontained = FALSE))
  b <- sv_open_page(paste0("file:///", normalizePath(file, winslash = "/")),
                    wait_for = "!!(document.querySelector('.sideview-card') || {})._virtualTable")
  withr::defer(try(b$close(), silent = TRUE))

  expect_identical(sv_badge_info(b, "mem", "s"),
                   list(tag = "BUTTON", type = "button", label = "1 missing values in s. Show these rows",
                        title = "1 missing values (16.7%) + 2 blank", text = "16.7% NA", big = TRUE))
  expect_null(sv_badge_info(b, "mem", "ok"))
  # the widget holds 20 of the 60 rows and has no R for the rest: the badge says so
  note <- sv_badge_info(b, "late", "x")
  expect_identical(note$title, "10 missing values (16.7%), filter covers the first 20 rows only")
  expect_identical(note$label, "10 missing values in x. Filter the first 20 rows shown")
  sv_badge_check(b, "mem", env$bdg_df, items = "Clear this filter")

  sv_js(b, paste0(sv_miss_engine, ".setView('list'); true"))
  lv <- "document.querySelector('.sideview-listview [data-sv-table=\"mem\"]')"
  sel <- ".sideview-listview [data-sv-table=\"mem\"] [data-sv-lv-action=\"missing\"]"
  expect_identical(sv_js(b, sprintf("[...%s.querySelectorAll('[data-sv-lv-action=\"missing\"]')]
    .map(e => e.getAttribute('data-col-index')).join()", lv)), "0,1,3")
  # the list view still reads the count from a title that also names blanks
  expect_match(sv_js(b, sprintf("%s.querySelectorAll('.sideview-lv-col-text')[1].textContent", lv)), "1 missing",
               fixed = TRUE)
  sv_stk_click(b, sel)
  expect_identical(sv_js(b, sv_badge_items), "Clear this filter")
  expect_identical(sv_js(b, sprintf("%s.querySelector('.sideview-table')._virtualTable.currentFilter.operator",
                                    sv_miss_card("mem"))), "is_na")
  sv_stk_click(b, ".sideview-row-filter-menu [data-na-action=\"clear\"]")
  expect_true(sv_js(b, sprintf("!%s.querySelector('.sideview-table')._virtualTable.currentFilter", sv_miss_card("mem"))))
  expect_identical(sv_js(b, "document.querySelector('.sideview-listview [data-sv-table=\\\"late\\\"] [data-sv-lv-action=\\\"missing\\\"]')
    .getAttribute('aria-label')"), "10 missing values in x. Filter the first 20 rows shown")
  # a renamed column keeps the note
  sv_js(b, paste0(sv_miss_engine, ".setView('canvas'); true"))
  sv_miss_rename(b, "late", "x", "y")
  expect_identical(sv_badge_info(b, "late", "y")$label, "10 missing values in y. Filter the first 20 rows shown")
  expect_identical(attr(b, "sv_errors")(), character())
})

sv_badge_widget <- function(widget, env = parent.frame()) {
  file <- file.path(withr::local_tempdir(.local_envir = env), "w.html")
  suppressMessages(save_sideview(widget, file, selfcontained = FALSE))
  b <- sv_open_page(paste0("file:///", normalizePath(file, winslash = "/")),
                    wait_for = "!!(document.querySelector('.sideview-card') || {})._virtualTable")
  withr::defer(try(b$close(), silent = TRUE), envir = env)
  b
}

test_that("a lazy widget card says what its filter covers, or that its counts are of the preview", {
  skip_if_no_browser()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  env <- sv_badge_env()
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "late", data.frame(x = c(NA, 2:50, rep(NA, 10))))
  late <- dplyr::tbl(con, "late")

  b <- sv_badge_widget(sideview_widget(late = late))
  info <- sv_badge_info(b, "late", "x")
  expect_identical(info$title, "11 missing values (18.3%), filter covers the first 50 rows only")
  expect_identical(info$label, "11 missing values in x. Filter the first 50 rows shown")

  preview <- withr::with_options(list(sideview.use_duckdb = FALSE), sideview_widget(late = late))
  b2 <- sv_badge_widget(preview)
  info <- sv_badge_info(b2, "late", "x")
  expect_identical(info$title, "1 missing values (2.0%), preview rows only")
  expect_identical(info$label, "1 missing values in x. Show these rows")
})

test_that("a badge percentage reads the same on a gadget card and a widget card", {
  skip_if_no_browser()
  df <- data.frame(a = c(rep(NA, 23), 24:80), b = c(rep(NA, 49), 50:80), tiny = c(1:80))
  many <- data.frame(t = c(NA, seq_len(2999)))
  want <- function(n) sprintf("%d missing values (%.1f%%)", n, round(n / 80 * 100, 1))
  app <- sv_start_app("local({
    df <- data.frame(a = c(rep(NA, 23), 24:80), b = c(rep(NA, 49), 50:80), tiny = c(1:80))
    sideview(pct = df, many = data.frame(t = c(NA, seq_len(2999))), run = FALSE)
  })")
  withr::defer(try(app$proc$kill(), silent = TRUE))
  g <- sv_open_page(app$url)
  withr::defer(try(g$close(), silent = TRUE))
  w <- sv_badge_widget(sideview_widget(pct = df, many = many))
  for (b in list(g, w)) {
    for (col in c("a", "b")) {
      n <- if (col == "a") 23L else 49L
      info <- sv_badge_info(b, "pct", col)
      expect_identical(info$title, want(n))
      expect_identical(info$text, paste0(round(n / 80 * 100, 1), "% NA"))
    }
    info <- sv_badge_info(b, "many", "t")
    expect_identical(info[c("title", "text")], list(title = "1 missing values (<0.1%)", text = "<0.1% NA"))
  }
})

test_that("a module card that loses its link says the filter covers the preview", {
  skip_if_no_browser()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  app <- sv_start_app("local({
    con <- DBI::dbConnect(duckdb::duckdb())
    DBI::dbWriteTable(con, 'late', data.frame(x = c(1:1000, rep(NA, 10))))
    shiny::shinyApp(shiny::fluidPage(sideview::sideviewUI('m', height = '700px')),
      function(input, output, session) sideview::sideviewServer('m', cards = list(late = dplyr::tbl(con, 'late'))))
  })")
  withr::defer(try(app$proc$kill(), silent = TRUE))
  b <- sv_open_page(app$url, wait_for = "!!document.querySelector('.sideview-card .sideview-na-badge')")
  withr::defer(try(b$close(), silent = TRUE))
  # R pages the rest: today's text
  expect_identical(sv_badge_info(b, "late", "x")$title, "10 missing values (1.0%)")
  sv_js(b, paste0(sv_miss_engine, ".markCardPreview(document.querySelector('.sideview-card').dataset.cardId); true"))
  info <- sv_badge_info(b, "late", "x")
  expect_identical(info$title, "10 missing values (1.0%), filter covers the first 50 rows only")
  expect_identical(info$label, "10 missing values in x. Filter the first 50 rows shown")
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("a module badge works, and replacing or removing its card closes the menu", {
  skip_if_no_browser()
  app <- sv_start_app(paste0("local({", sv_badge_code, "
    shiny::shinyApp(shiny::fluidPage(sideview::sideviewUI('m', height = '700px')),
      function(input, output, session) {
        p <- sideview::sideviewServer('m', cards = list(mem = bdg_df))
        shiny::observeEvent(input$swap, sideview::sv_replace_card(p, 'mem', bdg_df))
        shiny::observeEvent(input$drop, sideview::sv_remove_card(p, 'mem'))
      })
  })"))
  withr::defer(try(app$proc$kill(), silent = TRUE))
  b <- sv_open_page(app$url, wait_for = "!!document.querySelector('.sideview-card[data-card-name=\"mem\"] .sideview-na-badge')")
  withr::defer(try(b$close(), silent = TRUE))
  sv_badge_check(b, "mem", sv_badge_env()$bdg_df)

  sv_stk_click(b, sv_badge_sel("mem", "n"))
  sv_js(b, "window.svOld = document.querySelector('.sideview-card'); Shiny.setInputValue('swap', 1); true")
  expect_true(sv_wait_js(b, paste0("!", sv_badge_menu, " && !!", sv_badge("mem", "n"), " && !svOld.querySelector('tbody')?.isConnected")))
  sv_stk_click(b, sv_badge_sel("mem", "n"))
  expect_identical(sv_js(b, sv_badge_items), sv_badge_two)
  sv_js(b, "Shiny.setInputValue('drop', 1); true")
  expect_true(sv_wait_js(b, paste0("!document.querySelector('.sideview-card') && !", sv_badge_menu)))
  expect_identical(attr(b, "sv_errors")(), character())
})

sv_open_item <- ".sideview-row-filter-menu [data-na-action=\"open\"]"
sv_card_names <- "[...document.querySelectorAll('.sideview-card')].map(c => c.dataset.cardName).sort().join()"

# The badge's second entry, on a gadget and on a module: the card, asked again, a second column, a renamed one
sv_open_missing_check <- function(b) {
  df <- sv_badge_env()$bdg_df
  sv_stk_click(b, sv_badge_sel("mem", "n"))
  sv_stk_click(b, sv_open_item)
  testthat::expect_true(sv_wait_js(b, paste0("!!", sv_miss_card("mem_missing_n"), "?.querySelector('.sideview-table')?._virtualTable")))
  testthat::expect_identical(sv_js(b, sprintf("%s.querySelector('.sideview-table')._virtualTable.getRowCount()",
                                              sv_miss_card("mem_missing_n"))), 2L)
  testthat::expect_identical(sv_js(b, sv_card_names), "mem,mem_missing_n")
  testthat::expect_true(sv_wait_js(b, paste0(sv_miss_engine, ".generatedCode.includes('dplyr::filter(mem, is.na(n))')")))
  # the badge's filter on the source card stays
  testthat::expect_identical(sv_miss_rows(b, "mem"), sv_miss_want(df, col = "n", op = "is_na"))

  # the view went to the new card: bring both back
  fit <- function() sv_js(b, paste0(sv_miss_engine, ".fitAll(); true"))
  fit()
  # the same column again: the card that is there, not a second one
  sv_stk_click(b, sv_badge_sel("mem", "n"))
  sv_stk_click(b, sv_open_item)
  testthat::expect_true(sv_wait_js(b, "[...document.querySelectorAll('[aria-live]')].some(e => e.textContent.includes('mem_missing_n is already on the canvas'))"))
  testthat::expect_identical(sv_js(b, sv_card_names), "mem,mem_missing_n")

  # another column of the same table is another card, and the renamed column keeps its name in the recipe
  fit()
  sv_miss_rename(b, "mem", "s", "answer")
  sv_stk_click(b, sv_badge_sel("mem", "answer"))
  sv_stk_click(b, sv_open_item)
  testthat::expect_true(sv_wait_js(b, paste0("!!", sv_miss_card("mem_missing_s"), "?.querySelector('.sideview-table')?._virtualTable")))
  testthat::expect_identical(sv_js(b, sv_card_names), "mem,mem_missing_n,mem_missing_s")
  testthat::expect_true(sv_wait_js(b, paste0(sv_miss_engine, ".generatedCode.includes('dplyr::filter(mem, is.na(s))')")))
  env <- list2env(list(mem = df), parent = globalenv())
  eval(parse(text = sv_miss_generated(b)), env)
  testthat::expect_identical(env$mem_missing_s$ok, 4L)
  testthat::expect_identical(env$mem_missing_n$ok, c(2L, 4L))
}

test_that("a gadget badge opens the missing rows as a card", {
  skip_if_no_browser()
  app <- sv_start_app(paste0("local({", sv_badge_code, "
    sideview(mem = bdg_df, run = FALSE)
  })"))
  withr::defer(try(app$proc$kill(), silent = TRUE))
  b <- sv_open_page(app$url, wait_for = "!!document.querySelector('.sideview-card .sideview-na-badge')")
  withr::defer(try(b$close(), silent = TRUE))
  sv_open_missing_check(b)
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("a module badge opens the missing rows as a card", {
  skip_if_no_browser()
  app <- sv_start_app(paste0("local({", sv_badge_code, "
    shiny::shinyApp(shiny::fluidPage(sideview::sideviewUI('m', height = '700px')),
      function(input, output, session) sideview::sideviewServer('m', cards = list(mem = bdg_df)))
  })"))
  withr::defer(try(app$proc$kill(), silent = TRUE))
  b <- sv_open_page(app$url, wait_for = "!!document.querySelector('.sideview-card .sideview-na-badge')")
  withr::defer(try(b$close(), silent = TRUE))
  sv_open_missing_check(b)
  expect_identical(attr(b, "sv_errors")(), character())
})

# ---- grouped tables, and the opened missing rows of a duckdb card -----------------------------

# The preset's code leaves the rows the card shows, on a table grouped by a column with a gap in it.
sv_grouped_code <- "
  grp <- dplyr::group_by(data.frame(gg = c(1, NA, 2, 3), v = c(1, 2, NA, 4), id = 1:4), gg)
"
sv_grouped_check <- function(b) {
  env <- new.env(parent = globalenv())
  eval(parse(text = sv_grouped_code), env)
  for (op in c("any_na", "complete")) {
    sv_miss_pick(b, "grp", op)
    rows <- if (op == "any_na") 2:3 else c(1L, 4L)
    testthat::expect_identical(sv_miss_rows(b, "grp"), paste(rows, collapse = ","), info = op)
    code <- sv_miss_generated(b)
    testthat::expect_identical(eval(parse(text = code), env)$id, rows, info = code)
  }
  testthat::expect_identical(attr(b, "sv_errors")(), character())
}

test_that("a preset on a grouped card writes code for the rows the card shows: gadget and module", {
  skip_if_no_browser()
  apps <- list(
    gadget = "sideview(grp = grp, run = FALSE)",
    module = "shiny::shinyApp(shiny::fluidPage(sideview::sideviewUI('m', height = '700px')),
      function(input, output, session) sideview::sideviewServer('m', cards = list(grp = grp)))")
  for (kind in names(apps)) {
    app <- sv_start_app(paste0("local({", sv_grouped_code, apps[[kind]], "})"))
    withr::defer(try(app$proc$kill(), silent = TRUE))
    b <- sv_open_page(app$url, wait_for = "!!document.querySelector('.sideview-card .sideview-row-filter-btn')")
    withr::defer(try(b$close(), silent = TRUE))
    sv_grouped_check(b)
    # the missing rows opened as a card are grouped too, and so is its code
    sv_stk_click(b, sv_miss_row_btn("grp"))
    sv_stk_click(b, ".sideview-row-filter-menu [data-row-filter=\"clear\"]")
    sv_stk_click(b, sv_badge_sel("grp", "v"))
    sv_stk_click(b, sv_open_item)
    expect_true(sv_wait_js(b, paste0("!!", sv_miss_card("grp_missing_v"), "?.querySelector('.sideview-table')?._virtualTable")),
                info = kind)
    expect_identical(sv_js(b, paste0("JSON.stringify(", sv_miss_engine, ".pipeline.groupsOf('grp_missing_v'))")), "[\"gg\"]",
                     info = kind)
  }
})

test_that("a preset on a grouped widget card writes code for the rows the card shows", {
  skip_if_no_browser()
  env <- new.env()
  eval(parse(text = sv_grouped_code), env)
  sv_grouped_check(sv_badge_widget(sideview_widget(grp = env$grp)))
})

test_that("the opened missing rows of a duckdb card are the rows its code gives", {
  skip_if_no_browser()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  data <- "big_df <- data.frame(id = 1:90, x = rep(c(1, NA, NaN), 30), s = rep(c('NA', 'a', NA, '', 'b'), 18),
                                stringsAsFactors = FALSE)
    con <- DBI::dbConnect(duckdb::duckdb())
    DBI::dbWriteTable(con, 'big', big_df)
    big <- dplyr::tbl(con, 'big')"
  app <- sv_start_app(paste0("local({", data, "
    shiny::shinyApp(shiny::fluidPage(sideview::sideviewUI('m', height = '700px')),
      function(input, output, session) sideview::sideviewServer('m', cards = list(big = big)))
  })"))
  withr::defer(try(app$proc$kill(), silent = TRUE))
  b <- sv_open_page(app$url, wait_for = "!!document.querySelector('.sideview-card .sideview-na-badge')")
  withr::defer(try(b$close(), silent = TRUE))
  env <- new.env(parent = globalenv())
  eval(parse(text = data), env)
  withr::defer(DBI::dbDisconnect(env$con, shutdown = TRUE))
  # NULL and NaN are missing in the number column; the text "NA" and "" are not in the text one
  want <- list(x = env$big_df$id[is.na(env$big_df$x)], s = env$big_df$id[is.na(env$big_df$s)])
  expect_identical(lengths(want), c(x = 60L, s = 18L))
  for (col in names(want)) {
    card <- paste0("big_missing_", col)
    sv_js(b, paste0(sv_miss_engine, ".fitAll(); true"))
    sv_stk_click(b, sv_badge_sel("big", col))
    sv_stk_click(b, sv_open_item)
    vt <- paste0(sv_miss_card(card), "?.querySelector('.sideview-table')?._virtualTable")
    expect_true(sv_wait_js(b, sprintf("!!%s && %s.getRowCount() === %d", vt, vt, length(want[[col]]))), info = col)
    # the rows on screen, by the id they show
    seen <- function() sv_js(b, sprintf("[...%s.querySelectorAll('tbody tr:not(.sideview-virtual-spacer)')]
      .map(r => r.cells[%s.querySelector('th[data-col-name=\"id\"]').cellIndex].textContent.trim()).join(',')",
      sv_miss_card(card), sv_miss_card(card)))
    # the rows come from R in blocks: wait for the first one
    for (try in 1:50) if (grepl("^[0-9]", seen())) break else Sys.sleep(0.2)
    shown <- as.integer(strsplit(seen(), ",")[[1]])
    expect_identical(shown, utils::head(want[[col]], length(shown)), info = col)
    code <- sv_miss_generated(b)
    eval(parse(text = code), env)
    expect_identical(sort(dplyr::collect(env[[card]])$id), want[[col]], info = code)
  }
  expect_identical(attr(b, "sv_errors")(), character())
})

# ---- a replaced card whose filtered column has another type ----

sv_retype_app <- "local({
  num <- data.frame(id = 1:30, x = c(1, NA, Inf, -99, 5, 6), v = c(1, NA))
  int <- transform(num, x = rep(c(2L, NA, 3L, -99L, 5L, 6L), 5))
  txt <- transform(num, x = ifelse(is.na(x), NA, as.character(x)))
  con <- DBI::dbConnect(duckdb::duckdb())
  for (n in c('num', 'int', 'txt')) DBI::dbWriteTable(con, n, get(n))
  shiny::shinyApp(shiny::fluidPage(sideview::sideviewUI('m', height = '800px')), function(input, output, session) {
    p <- sideview::sideviewServer('m', cards = list(mem = num, duck = dplyr::tbl(con, 'num')))
    shiny::observeEvent(input$to, {
      sideview::sv_replace_card(p, 'mem', get(input$to))
      sideview::sv_replace_card(p, 'duck', dplyr::tbl(con, input$to))
    })
  })
})"

test_that("replacing a card drops the filter of a column with another type, and only that one", {
  skip_if_no_browser()
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  app <- sv_start_app(sv_retype_app)
  withr::defer(try(app$proc$kill(), silent = TRUE))
  b <- sv_open_page(app$url, wait_for = "document.querySelectorAll('.sideview-card .sideview-row-filter-btn').length === 2")
  withr::defer(try(b$close(), silent = TRUE))
  sv_js(b, sprintf("(() => { const e = %s; window.svToasts = []; const show = e.showToast.bind(e);
    e.showToast = function (text) { svToasts.push(text); return show.apply(null, arguments); }; return true; })()", sv_miss_engine))
  sv_rows_log_start(b)
  type <- function(card) sv_js(b, sprintf("%s.querySelector('th[data-col-name=\"x\"]').dataset.colType + '/' +
    %s.querySelector('.sideview-table')._virtualTable.filterType('x')", sv_miss_card(card), sv_miss_card(card)))
  filters <- function(card) sv_js(b, sprintf("%s.pipeline.steps.filter(s => s.kind === 'filter' && s.table === '%s').length",
                                             sv_miss_engine, card))
  active <- function(card) sv_js(b, sprintf("%s.querySelectorAll('.sideview-filter-btn.active').length", sv_miss_card(card)))
  swap <- function(to) {
    sv_js(b, sprintf("%s.querySelectorAll('.sideview-table').forEach(t => { t.svOld = true; }); true", "document"))
    sv_js(b, sprintf("Shiny.setInputValue('to', '%s'); true", to))
    expect_true(sv_wait_js(b, "[...document.querySelectorAll('.sideview-card .sideview-table')].every(t => !t.svOld && t._virtualTable)"), info = to)
  }
  said <- function() {
    out <- unlist(sv_js(b, "svToasts.splice(0)"))
    if (is.null(out)) character() else out
  }
  cards <- c("mem", "duck")
  for (card in cards) {
    sv_miss_open(b, card, "x")
    sv_miss_choose(b, "is_na")
    sv_stk_click(b, ".sideview-filter-inf")
    sv_miss_type(b, ".sideview-filter-sentinels", "-99")
    sv_stk_click(b, ".sideview-filter-apply")
    sv_wait_rows(b, card, 15L)
  }
  said()
  # whole numbers are still numbers: the filter stays, on the new rows
  swap("int")
  for (card in cards) {
    sv_wait_rows(b, card, 10L)
    expect_equal(c(filters(card), active(card)), c(1, 1), info = card)
  }
  expect_identical(said(), character())
  # text: the filter goes with its step, the card shows all its rows, and one message says so
  swap("txt")
  for (card in cards) {
    sv_wait_rows(b, card, 30L)
    expect_equal(c(filters(card), active(card)), c(0, 0), info = paste(card, type(card)))
  }
  expect_setequal(said(), paste0(cards, " refreshed: the filter on x is off, its type changed"))
  expect_false(sv_js(b, paste0(sv_miss_engine, ".pipeline.canUndo()")))
  sv_js(b, paste0(sv_miss_engine, ".setView('list'); true"))
  for (card in cards) expect_identical(sv_miss_sentence(b, card), "", info = card)
  sv_js(b, paste0(sv_miss_engine, ".setView('canvas'); true"))
  # a row preset is about every column: it stays whatever the types are
  for (card in cards) {
    sv_miss_pick(b, card, "any_na")
    sv_wait_rows(b, card, 15L)
  }
  said()
  swap("num")
  for (card in cards) {
    sv_wait_rows(b, card, 15L)
    expect_equal(filters(card), 1, info = card)
  }
  expect_identical(said(), character())
  expect_identical(attr(b, "sv_errors")(), character())
})

# ---- the drawer filter builder: what "is missing" can count as missing too ----

sv_fb <- function(row = 1L) {
  sprintf(".sideview-listview [data-builder=\"filter\"] .sideview-builder-row:nth-child(%d)", row)
}

# The row's fields that the user sees.
sv_fb_seen <- function(b, row = 1L) {
  sv_js(b, sprintf("(() => { const r = document.querySelector('%s');
    const seen = s => { const e = r.querySelector(s); return !!e && e.getClientRects().length > 0; };
    const box = r.querySelector('.sideview-filter-sentinels');
    return { value: seen('[data-field=\"val\"]'), blank: seen('.sideview-filter-blank'), inf: seen('.sideview-filter-inf'),
      box: seen('.sideview-filter-sentinels'), placeholder: seen('.sideview-filter-sentinels') ? box.placeholder : '',
      labels: [...r.querySelectorAll('label')].filter(l => l.getClientRects().length).map(l => l.textContent.trim()).join('|') };
  })()", sv_fb(row)))
}

# Choose an option of a select with the keyboard: its first letters are not unique, so by arrow keys.
sv_fb_choose <- function(b, sel, value) {
  sv_js(b, sprintf("document.querySelector('%s').focus(); true", sel))
  at <- sv_js(b, sprintf("[...document.querySelector('%s').options].findIndex(o => o.value === '%s')", sel, value))
  sv_key(b, "Home")
  for (i in seq_len(at)) sv_key(b, "ArrowDown")
  testthat::expect_identical(sv_js(b, sprintf("document.querySelector('%s').value", sel)), value)
}
sv_fb_field <- function(row, field) paste0(sv_fb(row), sprintf(" [data-field=\"%s\"]", field))
sv_fb_submit <- ".sideview-listview [data-builder=\"filter\"] [data-builder-action=\"submit\"]"

sv_fb_open <- function(b, col) {
  sv_js(b, paste0(sv_miss_engine, ".setView('list'); true"))
  # the Filter button of the column in the list view
  sv_js(b, "document.querySelectorAll('.sideview-listview details').forEach(d => { d.open = true; }); true")
  sv_stk_click(b, sprintf(".sideview-listview [data-sv-table=\"mem\"] [data-sv-lv-action=\"filter\"][aria-label=\"Filter %s\"]", col))
  testthat::expect_true(sv_wait_js(b, sprintf("(document.querySelector('%s') || {}).value === '%s'", sv_fb_field(1, "col"), col)))
}

test_that("the list view's filter builder offers what the header popover offers, for each condition", {
  b <- sv_miss_gadget()
  df <- sv_miss_df()
  kinds <- list(n = "number", s = "text", f = "text", d = "other", l = "other")
  for (col in names(kinds)) {
    sv_fb_open(b, col)
    for (op in c("is_na", "not_na")) {
      sv_fb_choose(b, sv_fb_field(1, "op"), op)
      expect_identical(sv_fb_seen(b), list(
        value = FALSE, blank = kinds[[col]] == "text", inf = kinds[[col]] == "number", box = kinds[[col]] != "other",
        placeholder = switch(kinds[[col]], number = "-99, 999", text = "NA, NULL, Unknown", ""),
        labels = switch(kinds[[col]], number = "Also Inf / -Inf|Also these values",
                        text = "Also blank|Also these values", "")), info = paste(col, op))
    }
    sv_fb_choose(b, sv_fb_field(1, "op"), "equals")
    got <- sv_fb_seen(b)
    expect_true(got$value, info = col)
    expect_false(got$blank || got$inf || got$box, info = col)
  }

  # values that cannot be read: said next to the box, focus there, nothing added
  sv_fb_open(b, "n")
  sv_fb_choose(b, sv_fb_field(1, "op"), "is_na")
  sv_stk_click(b, sv_fb_field(1, "inf"))
  sv_miss_type(b, sv_fb_field(1, "sentinels"), "-99, abc")
  sv_stk_click(b, sv_fb_submit)
  err <- sv_js(b, sprintf("(() => { const r = document.querySelector('%s'), i = r.querySelector('.sideview-filter-sentinels'),
    a = r.querySelector('[role=alert]');
    return { text: a.textContent, tied: !!a.id && i.getAttribute('aria-describedby') === a.id &&
      document.querySelectorAll('#' + a.id).length === 1, invalid: i.getAttribute('aria-invalid'),
      focused: document.activeElement === i, steps: %s.pipeline.steps.length }; })()", sv_fb(1), sv_miss_engine))
  expect_equal(err, list(text = "\"abc\" is not a number.", tied = TRUE, invalid = "true", focused = TRUE, steps = 0))
  sv_miss_type(b, sv_fb_field(1, "sentinels"), "-99")
  expect_identical(sv_js(b, sprintf("document.querySelector('%s [role=alert]').textContent", sv_fb(1))), "")

  # a second condition has its own options; AND, then OR; the code and rows are the header filter's
  sv_stk_click(b, ".sideview-listview [data-builder=\"filter\"] [data-builder-action=\"add-row\"]")
  sv_fb_choose(b, sv_fb_field(2, "col"), "s")
  sv_fb_choose(b, sv_fb_field(2, "op"), "not_na")
  sv_stk_click(b, sv_fb_field(2, "blank"))
  sv_miss_type(b, sv_fb_field(2, "sentinels"), "NA, Unknown")
  expect_identical(sv_fb_seen(b, 2)[c("blank", "inf", "box")], list(blank = TRUE, inf = FALSE, box = TRUE))
  one <- "is.na(n) | is.infinite(n) | n %in% c(-99)"
  two <- "!(is.na(s) | trimws(s) == \"\" | s %in% c(\"NA\", \"Unknown\"))"
  r1 <- sv_rows_order(df, filter = list(col = "n", op = "is_na", inf = TRUE, sentinels = "-99"))
  r2 <- sv_rows_order(df, filter = list(col = "s", op = "not_na", blank = TRUE, sentinels = "NA, Unknown"))
  run <- function() eval(parse(text = sv_miss_generated(b)), list2env(list(mem = df), parent = globalenv()))
  steps <- function() sv_js(b, paste0(sv_miss_engine, ".pipeline.steps.length"))
  sv_stk_click(b, sv_fb_submit)
  expect_true(sv_wait_js(b, paste0(sv_miss_engine, ".pipeline.steps.length === 1")))
  expect_match(sv_miss_generated(b), paste0("dplyr::filter(", one, ", ", two, ")"), fixed = TRUE)
  expect_identical(as.data.frame(run())$n, df$n[intersect(r1, r2)])

  # undo and redo, and the saved state, keep the options
  code <- sv_miss_generated(b)
  sv_js(b, paste0(sv_miss_engine, ".undoPipeline(); true"))
  expect_equal(steps(), 0)
  sv_js(b, paste0(sv_miss_engine, ".redoPipeline(); true"))
  expect_identical(sv_miss_generated(b), code)
  sv_js(b, sprintf("(() => { const e = %s, s = JSON.parse(JSON.stringify(e.getState())); e.pipeline.clear();
    e.applyState(s); return true; })()", sv_miss_engine))
  expect_identical(sv_miss_generated(b), code)
  expect_equal(steps(), 1)
  sv_js(b, paste0(sv_miss_engine, ".pipeline.clear(); true"))

  sv_fb_open(b, "n")
  if (sv_js(b, sprintf("document.querySelectorAll('%s').length", sub(":nth-child\\(1\\)", "", sv_fb(1)))) < 2) {
    sv_stk_click(b, ".sideview-listview [data-builder=\"filter\"] [data-builder-action=\"add-row\"]")
  }
  sv_fb_choose(b, ".sideview-listview [data-builder=\"filter\"] [data-field=\"combine\"]", "or")
  sv_fb_choose(b, sv_fb_field(1, "op"), "is_na")
  sv_fb_choose(b, sv_fb_field(2, "col"), "s")
  sv_fb_choose(b, sv_fb_field(2, "op"), "is_na")
  if (!sv_js(b, sprintf("document.querySelector('%s').checked", sv_fb_field(2, "blank")))) sv_stk_click(b, sv_fb_field(2, "blank"))
  for (at in 1:2) sv_js(b, sprintf("(() => { const i = document.querySelector('%s'); i.value = ''; return true; })()", sv_fb_field(at, "sentinels")))
  if (sv_js(b, sprintf("document.querySelector('%s').checked", sv_fb_field(1, "inf")))) sv_stk_click(b, sv_fb_field(1, "inf"))
  sv_stk_click(b, sv_fb_submit)
  expect_true(sv_wait_js(b, paste0(sv_miss_engine, ".pipeline.steps.length === 1")))
  expect_match(sv_miss_generated(b), "dplyr::filter(is.na(n) | (is.na(s) | trimws(s) == \"\"))", fixed = TRUE)
  either <- sort(union(which(is.na(df$n)), sv_rows_order(df, filter = list(col = "s", op = "is_na", blank = TRUE))))
  expect_identical(as.data.frame(run())$n, df$n[either])
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("a filter builder condition works by keyboard, keeps its options on a refresh, and fits 375 px", {
  for (size in list(c(1400, 900), c(375, 700))) {
    b <- sv_miss_widget(size[1], size[2])
    sv_fb_open(b, "s")
    sv_fb_choose(b, sv_fb_field(1, "op"), "is_na")
    focus <- function() sv_js(b, "(document.activeElement.dataset || {}).field || document.activeElement.className")
    # Tab: from the operator past the hidden value box to the remove button, the check box and the values
    order <- vapply(1:3, function(i) { sv_tab(b); focus() }, "")
    expect_identical(order[2:3], c("blank", "sentinels"), info = paste(size[1]))
    sv_tab(b, shift = TRUE)
    sv_key(b, " ", code = "Space", text = " ")
    sv_tab(b)
    b$Input$insertText(text = "Unknown")
    names <- sv_js(b, sprintf("[...document.querySelectorAll('%s input')].filter(i => i.getClientRects().length)
      .map(i => i.labels[0].textContent.trim()).join('|')", sv_fb(1)))
    expect_identical(names, "Also blank|Also these values")
    # a change of the card list draws the builder again
    sv_js(b, paste0(sv_miss_engine, ".renderBuilder('filter', undefined, true); true"))
    now <- sv_js(b, sprintf("(() => { const r = document.querySelector('%s');
      return { op: r.querySelector('[data-field=\"op\"]').value, blank: r.querySelector('.sideview-filter-blank').checked,
        box: r.querySelector('.sideview-filter-sentinels').value, field: (document.activeElement.dataset || {}).field }; })()", sv_fb(1)))
    expect_identical(now, list(op = "is_na", blank = TRUE, box = "Unknown", field = "sentinels"), info = paste(size[1]))
    expect_identical(sv_fb_seen(b)[c("value", "blank", "inf", "box")],
                     list(value = FALSE, blank = TRUE, inf = FALSE, box = TRUE), info = paste(size[1]))
    fit <- sv_js(b, sprintf("(() => { const r = document.querySelector('%s');
      const box = [...r.querySelectorAll('select, input, button, label')].filter(e => e.getClientRects().length);
      return { inside: box.every(e => { const q = e.getBoundingClientRect(); return q.left >= 0 && q.right <= innerWidth; }),
        panel: (l => l.scrollWidth <= l.clientWidth)(document.querySelector('.sideview-listview')),
        narrowest: Math.min(...[...r.querySelectorAll('select, input[type=text]')].filter(e => e.getClientRects().length)
          .map(e => e.getBoundingClientRect().width)) >= 60 }; })()", sv_fb(1)))
    expect_identical(fit, list(inside = TRUE, panel = TRUE, narrowest = TRUE), info = paste(size[1]))
    # Ctrl+Enter in the box adds the step
    sv_js(b, sprintf("document.querySelector('%s').focus(); true", sv_fb_field(1, "sentinels")))
    sv_key(b, "Enter", text = "\r", modifiers = 2L)
    expect_true(sv_wait_js(b, paste0(sv_miss_engine, ".pipeline.steps.length === 1")), info = paste(size[1]))
    expect_match(sv_miss_generated(b), 'dplyr::filter(is.na(s) | trimws(s) == "" | s %in% c("Unknown"))', fixed = TRUE)
    expect_identical(attr(b, "sv_errors")(), character())
  }
})
