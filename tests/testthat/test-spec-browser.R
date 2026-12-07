# The spec check in the browser (E5): the card badge, the inspector's Spec block and the list view.
# Real mouse input (Input$dispatchMouseEvent) and real keys (Input$dispatchKeyEvent).

sv_spec_eng <- "document.querySelector('.sideview-container')._sideviewInstance"

skip_if_no_spec_pkgs <- function() {
  for (pkg in c("metacore", "metatools")) {
    if (!requireNamespace(pkg, quietly = TRUE)) testthat::skip(paste(pkg, "not installed"))
  }
}

# A synthetic AE table that satisfies the p21 mock spec (an external dictionary gets free text).
sv_spec_ae <- function(mc, n = 4L) {
  vs <- mc$value_spec[mc$value_spec$dataset == "AE", ]
  dv <- mc$ds_vars[mc$ds_vars$dataset == "AE", ]
  cols <- lapply(dv$variable, function(v) {
    cid <- vs$code_id[vs$variable == v][1]
    ty <- vs$type[vs$variable == v][1]
    codes <- if (!is.na(cid)) mc$codelist$codes[mc$codelist$code_id == cid][[1]] else NULL
    if (is.data.frame(codes) && "code" %in% names(codes)) return(rep(codes[["code"]][1], n))
    if (v == "USUBJID") return(paste0("S-", 1:n))
    if (ty %in% c("integer", "float", "double")) return(as.numeric(1:n))
    rep("x", n)
  })
  stats::setNames(as.data.frame(cols, stringsAsFactors = FALSE, check.names = FALSE), dv$variable)
}

sv_spec_page <- function(expr_fn, width = 1500, height = 950) {
  file <- file.path(withr::local_tempdir(.local_envir = parent.frame()), "spec.html")
  suppressMessages(suppressWarnings(save_sideview(expr_fn(), file, selfcontained = TRUE)))
  sv_open_page(paste0("file:///", normalizePath(file, winslash = "/")), width = width, height = height,
               wait_for = "!!document.querySelector('.sideview-card .sideview-col-port')")
}

sv_spec_fixture <- function() {
  s <- suppressWarnings(sv_spec(metacore::metacore_example("p21_mock.xlsx")))
  dm <- sv_spec_table(s$metacore, "DM", 4L)
  dm$SEX[4] <- "Mlae"
  dm$EXTRA <- c("a", "b", "c", "d")
  list(s = s, dm = dm, ae = sv_spec_ae(s$metacore))
}

sv_spec_badges <- function(b) {
  sv_js(b, "(() => { const o = {}; document.querySelectorAll('.sideview-card').forEach(c => {
    const x = c.querySelector('.sideview-badge-spec');
    o[c.getAttribute('data-card-name')] = x ? x.textContent : null; }); return o; })()")
}

sv_spec_inspect <- function(b, column) {
  sv_js(b, sprintf("(() => { const s = document.querySelector('[data-pane=inspect] select[data-inspect=column]');
    s.value = %s; s.dispatchEvent(new Event('change', { bubbles: true })); return true; })()",
    jsonlite::toJSON(column, auto_unbox = TRUE)))
  sv_wait_js(b, sprintf("(() => { const n = document.querySelector('[data-pane=inspect] .sideview-inspect-name');
    return !!n && n.textContent === %s; })()", jsonlite::toJSON(column, auto_unbox = TRUE)))
}

sv_spec_block <- function(b, scope = "[data-pane=inspect]") {
  sv_js(b, sprintf("(() => { const x = document.querySelector('%s .sv-spec-block');
    return x ? [...x.children].map(c => c.textContent).join(' | ') : null; })()", scope))
}

test_that("the spec badge, the inspector block and the issue texts show in the widget", {
  skip_if_no_browser()
  skip_if_no_spec_pkgs()
  fx <- sv_spec_fixture()
  b <- sv_spec_page(function() sideview_widget(dm = fx$dm, ae = fx$ae, xx = mtcars, spec = fx$s))
  withr::defer(try(b$close(), silent = TRUE))
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-badge-spec').length === 3"))

  # 1. one badge per card, after the title, a real button with a full name
  expect_identical(sv_spec_badges(b), list(dm = "Spec: 2 issues", ae = "Spec: ok", xx = "Spec: no match"))
  cls <- sv_js(b, "(() => { const o = {}; document.querySelectorAll('.sideview-card').forEach(c => {
    o[c.getAttribute('data-card-name')] = c.querySelector('.sideview-badge-spec').className; }); return o; })()")
  expect_identical(cls$dm, "sideview-badge sideview-badge-spec sv-spec-issues")
  expect_identical(cls$ae, "sideview-badge sideview-badge-spec sv-spec-ok")
  expect_identical(cls$xx, "sideview-badge sideview-badge-spec sv-spec-none")
  dm_badge <- ".sideview-card[data-card-name=\"dm\"] .sideview-badge-spec"
  expect_identical(sv_js(b, sprintf("document.querySelector('%s').tagName + '/' + document.querySelector('%s').type",
                                    dm_badge, dm_badge)), "BUTTON/button")
  expect_identical(sv_js(b, sprintf("document.querySelector('%s').getAttribute('aria-label')", dm_badge)),
                   "Spec: 2 issues, open spec issues")
  # the issue text uses the danger text colour, not the muted one
  col <- sv_js(b, sprintf("(() => { const x = document.querySelector('%s'); const s = getComputedStyle(x);
    const d = getComputedStyle(x.closest('.sideview-container')).getPropertyValue('--sv-danger-text').trim();
    const p = document.createElement('span'); p.style.color = d; x.appendChild(p);
    const want = getComputedStyle(p).color; p.remove(); return [s.color, want]; })()", dm_badge))
  expect_identical(col[[1]], col[[2]])

  # 2. a real click (and Enter) on the badge opens the card's issues, and does not start a drag
  sv_js(b, paste0("(() => { const e = ", sv_spec_eng, "; window.__open = [];
    e.openSpecCheck = function (id) { window.__open.push(id); }; return true; })()"))
  dm_id <- sv_js(b, "document.querySelector('.sideview-card[data-card-name=\"dm\"]').getAttribute('data-card-id')")
  pos0 <- sv_js(b, "document.querySelector('.sideview-card[data-card-name=\"dm\"]').style.left")
  sv_stk_click(b, dm_badge)
  expect_true(sv_wait_js(b, "window.__open.length === 1"))
  expect_identical(sv_js(b, "window.__open[0]"), dm_id)
  expect_identical(sv_js(b, "document.querySelector('.sideview-card[data-card-name=\"dm\"]').style.left"), pos0)
  sv_js(b, sprintf("document.querySelector('%s').focus(); true", dm_badge))
  b$Input$dispatchKeyEvent(type = "rawKeyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13)
  b$Input$dispatchKeyEvent(type = "char", key = "Enter", code = "Enter", text = "\r", windowsVirtualKeyCode = 13)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13)
  expect_true(sv_wait_js(b, "window.__open.length === 2"))

  # 3. the inspector: the Spec block under the Rules block
  sv_stk_click(b, ".sideview-card[data-card-name=\"dm\"] [data-action=\"inspect-col\"][data-col-name=\"STUDYID\"]")
  expect_true(sv_wait_js(b, "getComputedStyle(document.querySelector('.sideview-drawer')).opacity === '1' && document.querySelector('.sideview-drawer').getAnimations().length === 0"))
  expect_true(sv_wait_js(b, "!!document.querySelector('[data-pane=inspect] .sv-spec-block')"))
  expect_identical(sv_spec_block(b), "Spec | In the spec")
  order <- sv_js(b, "(() => { const r = document.querySelector('[data-pane=inspect] .sideview-rules');
    const s = document.querySelector('[data-pane=inspect] .sv-spec-block');
    return !!(r.compareDocumentPosition(s) & Node.DOCUMENT_POSITION_FOLLOWING); })()")
  expect_true(order)
  expect_identical(sv_js(b, "document.querySelector('[data-pane=inspect] .sv-spec-head').getAttribute('aria-level')"), "3")
  expect_true(sv_spec_inspect(b, "SEX"))
  expect_identical(sv_spec_block(b), "Spec | Codelist SEX: 1 value not allowed: \"Mlae\" (1 row)")
  expect_true(sv_spec_inspect(b, "EXTRA"))
  expect_identical(sv_spec_block(b), "Spec | Extra (not in the spec)")
  expect_true(sv_spec_inspect(b, "RACE"))
  expect_identical(sv_spec_block(b), "Spec | In the spec, codelist RACE")

  # 4. a card with no match has no block
  sv_js(b, "(() => { const s = document.querySelector('[data-pane=inspect] select[data-inspect=table]');
    s.value = 'xx'; s.dispatchEvent(new Event('change', { bubbles: true })); return true; })()")
  expect_true(sv_wait_js(b, "document.querySelector('[data-pane=inspect] select[data-inspect=table]').value === 'xx' && !!document.querySelector('[data-pane=inspect] .sideview-rules')"))
  expect_null(sv_spec_block(b))

  # 5. setSpec: values are text, the other states, an unknown card id, and a notice toast
  sv_js(b, "(() => { const s = document.querySelector('[data-pane=inspect] select[data-inspect=table]');
    s.value = 'dm'; s.dispatchEvent(new Event('change', { bubbles: true })); return true; })()")
  expect_true(sv_spec_inspect(b, "SEX"))
  sv_js(b, paste0("(() => { const e = ", sv_spec_eng, "; const p = JSON.parse(JSON.stringify({ spec: e.spec, cards: e.specCards }));
    const dm = p.cards[", jsonlite::toJSON(dm_id, auto_unbox = TRUE), "];
    dm.ct = [{ variable: 'SEX', codelist: 'SEX', bad_values: ['<b>x</b>', '<img src=x onerror=window.__x=1>'], n_bad_rows: 3 }];
    p.cards.nope = { state: 'error', message: 'gone' };
    document.querySelectorAll('.sideview-toast').forEach(t => t.remove());
    p.notice = 'match names no card: nope';
    e.setSpec(p); return true; })()"))
  expect_identical(sv_spec_block(b),
    "Spec | Codelist SEX: 2 values not allowed: \"<b>x</b>\", \"<img src=x onerror=window.__x=1>\" (3 rows)")
  expect_identical(sv_js(b, "document.querySelectorAll('[data-pane=inspect] .sv-spec-block b, [data-pane=inspect] .sv-spec-block img').length"), 0L)
  expect_true(sv_js(b, "window.__x === undefined"))
  toasts <- sv_js(b, "[...document.querySelectorAll('.sideview-toast')].map(t => t.getAttribute('data-toast-type') + ': ' + t.textContent)")
  expect_length(toasts, 1)
  expect_match(toasts[[1]], "^warning: .*match names no card: nope")

  states <- sv_js(b, paste0("(() => { const e = ", sv_spec_eng, "; const id = ",
    jsonlite::toJSON(dm_id, auto_unbox = TRUE), "; const x = () => document.querySelector('",
    gsub("\"", "\\\\\"", dm_badge), "');
    const out = [];
    const base = { spec: e.spec, cards: {} };
    base.cards[id] = { state: 'error', message: 'Lost the link' };
    e.setSpec(base); out.push([x().textContent, x().title, x().className]);
    e.setSpec({ spec: { label: 'my.xlsx', layout: null, unavailable: true }, cards: {}, notice: 'Spec check needs the metacore and metatools packages.' });
    out.push([x().textContent, x().title, x().className]);
    e.setSpec({ spec: null, cards: {} });
    out.push(x() ? 'badge' : 'none');
    return out; })()"))
  expect_identical(unlist(states[[1]]), c("Spec: not checked", "Lost the link", "sideview-badge sideview-badge-spec sv-spec-none"))
  expect_identical(unlist(states[[2]]), c("Spec: not available", "Spec check needs the metacore and metatools packages.",
                                          "sideview-badge sideview-badge-spec sv-spec-none"))
  expect_identical(states[[3]], "none")
  expect_null(sv_spec_block(b))
  expect_length(attr(b, "sv_errors")(), 0)
})

test_that("one issue says issue, and no spec means no badge", {
  skip_if_no_browser()
  skip_if_no_spec_pkgs()
  fx <- sv_spec_fixture()
  dm1 <- fx$dm
  dm1$EXTRA <- NULL
  b <- sv_spec_page(function() sideview_widget(dm = dm1, spec = fx$s))
  withr::defer(try(b$close(), silent = TRUE))
  expect_true(sv_wait_js(b, "!!document.querySelector('.sideview-badge-spec')"))
  expect_identical(sv_spec_badges(b), list(dm = "Spec: 1 issue"))

  g <- sv_spec_page(function() sideview_widget(dm = fx$dm, ae = fx$ae))
  withr::defer(try(g$close(), silent = TRUE))
  expect_identical(sv_js(g, "document.querySelectorAll('.sideview-badge-spec').length"), 0L)
  expect_identical(sv_js(g, "document.querySelectorAll('.sideview-toast').length"), 0L)
  expect_length(attr(b, "sv_errors")(), 0)
  expect_length(attr(g, "sv_errors")(), 0)
})

test_that("a spec that can't be read shows one warning toast and no badge", {
  skip_if_no_browser()
  b <- sv_spec_page(function() sideview_widget(dm = data.frame(USUBJID = "S-1"), spec = "no-such.xlsx"))
  withr::defer(try(b$close(), silent = TRUE))
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-toast').length > 0"))
  toasts <- sv_js(b, "[...document.querySelectorAll('.sideview-toast')].map(t => t.getAttribute('data-toast-type') + ': ' + t.textContent)")
  expect_length(toasts, 1)
  expect_match(toasts[[1]], "^warning: .*Can't read this spec")
  expect_identical(sv_js(b, "document.querySelectorAll('.sideview-badge-spec').length"), 0L)
  expect_length(attr(b, "sv_errors")(), 0)
})

test_that("the list view shows the same badge and Spec block", {
  skip_if_no_browser()
  skip_if_no_spec_pkgs()
  fx <- sv_spec_fixture()
  b <- sv_spec_page(function() sideview_widget(dm = fx$dm, ae = fx$ae, xx = mtcars, spec = fx$s, view = "list"))
  withr::defer(try(b$close(), silent = TRUE))
  lv <- ".sideview-listview"
  expect_true(sv_wait_js(b, paste0(sv_spec_eng, ".view === 'list'")))
  badges <- sv_js(b, sprintf("(() => { const o = {}; document.querySelectorAll('%s .sideview-lv-table').forEach(t => {
    const x = t.querySelector('.sideview-badge-spec'); o[t.getAttribute('data-sv-table')] = x ? x.textContent : null; });
    return o; })()", lv))
  expect_identical(badges, list(dm = "Spec: 2 issues", ae = "Spec: ok", xx = "Spec: no match"))
  sel <- sprintf("%s .sideview-lv-table[data-sv-table=\"dm\"] .sideview-badge-spec", lv)
  expect_identical(sv_js(b, sprintf("document.querySelector('%s').getAttribute('aria-label')", sel)),
                   "Spec: 2 issues, open spec issues")
  sv_js(b, paste0("(() => { const e = ", sv_spec_eng, "; window.__open = [];
    e.openSpecCheck = function (id) { window.__open.push(id); }; return true; })()"))
  sv_stk_click(b, sel)
  expect_true(sv_wait_js(b, "window.__open.length === 1"))

  dm <- sprintf("%s .sideview-lv-table[data-sv-table=\"dm\"]", lv)
  sv_stk_click(b, sprintf("%s button[aria-label=\"Inspect SEX\"]", dm))
  expect_true(sv_wait_js(b, sprintf("!!document.querySelector('%s .sv-spec-block')", dm)))
  expect_identical(sv_spec_block(b, dm), "Spec | Codelist SEX: 1 value not allowed: \"Mlae\" (1 row)")
  expect_identical(sv_js(b, sprintf("document.querySelector('%s .sv-spec-head').getAttribute('aria-level')", dm)), "4")
  sv_stk_click(b, sprintf("%s button[aria-label=\"Inspect EXTRA\"]", dm))
  expect_true(sv_wait_js(b, sprintf("document.querySelectorAll('%s .sv-spec-block').length === 2", dm)))
  txt <- sv_js(b, sprintf("[...document.querySelectorAll('%s .sv-spec-block')].map(x => [...x.children].map(c => c.textContent).join(' | '))", dm))
  expect_identical(unlist(txt), c("Spec | Codelist SEX: 1 value not allowed: \"Mlae\" (1 row)", "Spec | Extra (not in the spec)"))

  # a new payload redraws the list view's badges and blocks
  sv_js(b, paste0("(() => { const e = ", sv_spec_eng, "; e.setSpec({ spec: e.spec, cards: {} }); return true; })()"))
  expect_true(sv_wait_js(b, sprintf("document.querySelectorAll('%s .sideview-badge-spec').length === 0 && document.querySelectorAll('%s .sv-spec-block').length === 0", lv, lv)))
  expect_length(attr(b, "sv_errors")(), 0)
})

test_that("the gadget reads the embedded spec and shows the badges", {
  skip_if_no_browser()
  skip_if_no_spec_pkgs()
  app <- sv_start_app(paste0(
    "local({ s <- suppressWarnings(sv_spec(metacore::metacore_example('p21_mock.xlsx'))); ",
    "dm <- data.frame(STUDYID = 'A', USUBJID = c('S-1', 'S-2'), SEX = c('M', 'Mlae')); ",
    "sideview(dm, xx = mtcars, spec = s, run = FALSE) })"))
  withr::defer(try(app$proc$kill(), silent = TRUE))
  b <- sv_open_page(app$url, width = 1500, height = 950)
  withr::defer(try(b$close(), silent = TRUE))
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-badge-spec').length === 2"))
  badges <- sv_spec_badges(b)
  expect_match(badges$dm, "^Spec: [0-9]+ issues$")
  expect_identical(badges$xx, "Spec: no match")
  sv_stk_click(b, ".sideview-card[data-card-name=\"dm\"] [data-action=\"inspect-col\"][data-col-name=\"SEX\"]")
  expect_true(sv_wait_js(b, "!!document.querySelector('[data-pane=inspect] .sv-spec-block')"))
  expect_identical(sv_spec_block(b), "Spec | Codelist SEX: 1 value not allowed: \"Mlae\" (1 row)")
  expect_length(attr(b, "sv_errors")(), 0)
})
