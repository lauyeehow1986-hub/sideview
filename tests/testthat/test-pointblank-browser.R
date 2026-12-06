# Real-browser tests of the Validation rules view (E4): the pointblank script in the drawer and the list view.
# Real mouse input (Input$dispatchMouseEvent) and real keys (Input$dispatchKeyEvent) throughout.

# The dm fixture with dm's last row removed (so one ae row and one lab results row have no row in dm),
# plus an adsl with an AGE of 999. The child R process does not load the test helpers, so the app
# sources the fixtures itself.
sv_pb_app_expr <- function() {
  files <- vapply(c("helper-cdisc.R", "helper-dm.R"), function(f) {
    normalizePath(testthat::test_path(f), winslash = "/", mustWork = TRUE)
  }, "")
  sprintf(paste0(
    "local({ source('%s', local = TRUE); full <- sv_cdisc_fixtures; ",
    "sv_cdisc_fixtures <- function() { f <- full(); f$dm <- f$dm[-nrow(f$dm), ]; f }; ",
    "source('%s', local = TRUE); d <- sv_dm_fixture(); ",
    "adsl <- data.frame(USUBJID = sprintf('S-%%02d', 1:6), AGE = c(34, 51, 999, 45, 29, 70), ",
    "NOTE = c('a', 'b', '<img src=x onerror=window.__x=1>', 'c', 'd', 'e'), stringsAsFactors = FALSE); ",
    "sideview(d, adsl, run = FALSE) })"), files[[1]], files[[2]])
}

sv_pb_eng <- "document.querySelector('.sideview-container')._sideviewInstance"
sv_pb_panel <- ".sideview-pb-panel"
sv_pb_section <- "[data-sv-lv-body=\"pointblank\"]"

# What one view (the drawer's panel, or the list view's section) shows.
sv_pb_view <- function(b, host = sv_pb_panel) {
  sv_js(b, sprintf("(() => { const h = document.querySelector('%s');
    const q = s => h && h.querySelector(s);
    const shown = x => !!x && !x.hidden && x.getClientRects().length > 0;
    const code = q('code.sideview-pb-code'), status = q('.sideview-pb-status'), notes = q('.sideview-pb-notes');
    const copy = q('[data-action=\"copy-pb\"]'), ins = q('[data-action=\"insert-pb\"]');
    return { shown: shown(h),
      code: shown(code) ? code.textContent : '',
      status: shown(status) ? status.textContent : '',
      notes: shown(notes) ? [...notes.querySelectorAll('li')].map(li => li.textContent).join(' | ') : '',
      copy: !!copy, copyOff: !!copy && copy.disabled, insert: !!ins, insertOff: !!ins && ins.disabled }; })()", host))
}

sv_pb_key <- function(b, key, code, vk) {
  b$Input$dispatchKeyEvent(type = "rawKeyDown", key = key, code = code, windowsVirtualKeyCode = vk)
  b$Input$dispatchKeyEvent(type = "keyUp", key = key, code = code, windowsVirtualKeyCode = vk)
  Sys.sleep(0.2)
}

sv_pb_stub_clipboard <- function(b) {
  sv_js(b, "(() => { window._svCopied = [];
    navigator.clipboard.writeText = () => Promise.reject(new Error('blocked'));
    document.addEventListener('copy', () => { const a = document.activeElement;
      window._svCopied.push(a && a.value !== undefined ? a.value.slice(a.selectionStart, a.selectionEnd) : String(window.getSelection())); });
    return true; })()")
}

sv_pb_toasts <- function(b) {
  as.character(unlist(sv_js(b, "[...document.querySelectorAll('.sideview-toast')].map(t => t.textContent)")))
}

test_that("the Validation rules view writes the pointblank script with its marks, and Copy takes that text", {
  skip_if_no_browser()
  testthat::skip_if_not_installed("dm")
  app <- sv_start_app(sv_pb_app_expr())
  withr::defer(try(app$proc$kill(), silent = TRUE))
  b <- sv_open_page(app$url, width = 1600, height = 950)
  withr::defer(try(b$close(), silent = TRUE))
  Sys.sleep(1)  # the first layout and fit
  insp <- "[data-pane=inspect]"

  # 1. a range rule on adsl.AGE through the inspector: 29 to 150, so the 999 fails
  sv_stk_click(b, ".sideview-card[data-card-name=\"adsl\"] [data-action=\"inspect-col\"][data-col-name=\"AGE\"]")
  expect_true(sv_wait_js(b, "getComputedStyle(document.querySelector('.sideview-drawer')).opacity === '1' && document.querySelector('.sideview-drawer').getAnimations().length === 0"))
  sv_stk_click(b, sprintf("%s [data-rules-focus=\"add:range\"]", insp))
  expect_true(sv_wait_js(b, sprintf("!!document.querySelector('%s .sideview-rules-form')", insp)))
  sv_stk_click(b, sprintf("%s [data-rules-focus=\"form:right\"]", insp))
  sv_js(b, "document.activeElement.select(); true")
  b$Input$insertText(text = "150")
  sv_pb_key(b, "Enter", "Enter", 13)
  expect_true(sv_wait_js(b, sprintf("[...document.querySelectorAll('%s .sideview-rules-count')].some(c => c.textContent === 'fails now: 1 row')", insp)))

  # 2. the drawer item sits beside the Data model one; the view is closed
  sv_stk_click(b, ".sideview-drawer-tab[data-tab=pipeline]")
  expect_true(sv_wait_js(b, "document.querySelector('[data-pane=pipeline]').style.display !== 'none'"))
  expect_identical(sv_js(b, "document.querySelector('.sideview-drawer [data-action=\"show-pointblank\"]').textContent"),
                   "Validation rules (pointblank)")
  expect_true(sv_js(b, "document.querySelector('[data-action=\"show-data-model\"]').nextElementSibling.dataset.action === 'show-pointblank'"))
  expect_identical(sv_js(b, "document.querySelector('[data-action=\"show-pointblank\"]').getAttribute('aria-expanded')"), "false")
  expect_false(sv_pb_view(b)$shown)

  # 3. open it with a real click, record what is announced and sent meanwhile
  sv_js(b, paste0("(() => { const e = ", sv_pb_eng, "; window._svAnn0 = e.announceLog.length; window._svSent = [];
    const o = e.send; e.send = function (n, v) { window._svSent.push([n, v]); return o.apply(this, arguments); };
    window._svChecks0 = JSON.stringify(e.pipeline.checks); window._svFacts0 = JSON.stringify(e.pipeline.joinFacts);
    return true; })()"))
  toasts0 <- sv_pb_toasts(b)
  code_before <- sv_js(b, paste0(sv_pb_eng, ".generatedCode"))
  sv_stk_click(b, ".sideview-drawer [data-action=\"show-pointblank\"]")
  expect_identical(sv_js(b, "document.querySelector('[data-action=\"show-pointblank\"]').getAttribute('aria-expanded')"), "true")
  expect_true(sv_wait_js(b, sprintf(
    "(() => { const c = document.querySelector('%s code.sideview-pb-code'); return !!c && !c.closest('pre').hidden && c.textContent.includes('row of ae has no row in dm'); })()",
    sv_pb_panel), timeout = 60))
  v <- sv_pb_view(b)
  expect_true(v$shown)
  expect_identical(v$status, "")
  expect_match(v$code, "pointblank::create_agent", fixed = TRUE)
  expect_match(v$code, "# fails on this cut: 1 row\n", fixed = TRUE)
  expect_match(v$code, "# fails on this cut: 1 row of ae has no row in dm", fixed = TRUE)
  expect_match(v$code, "row_count_match", fixed = TRUE)
  expect_match(v$code, "pointblank::col_vals_between(columns = AGE, left = 29, right = 150", fixed = TRUE)
  expect_identical(v$code, sv_js(b, paste0(sv_pb_eng, ".pointblankModel().code")))
  expect_true(is.expression(parse(text = v$code)))
  expect_identical(c(v$copy, v$copyOff, v$insert, v$insertOff), c(TRUE, FALSE, TRUE, FALSE))
  expect_identical(unlist(sv_js(b, "[...document.querySelectorAll('.sideview-pb-panel .sideview-pb-actions button')].map(x => x.getAttribute('aria-label'))")),
                   c("Copy validation rules code", "Insert Script: validation rules code"))

  # the declared keys were checked quietly: asked for, but nothing announced, toasted or kept for Strict
  sent <- sv_js(b, "window._svSent.filter(s => s[0] === 'join_diagnostics_request').map(s => s[1].left + '>' + s[1].right)")
  expect_true("ae>dm" %in% unlist(sent))
  ann <- unlist(sv_js(b, paste0(sv_pb_eng, ".announceLog.slice(window._svAnn0)")))
  expect_false(any(grepl("^Join (of|check)", ann)))
  expect_identical(sv_pb_toasts(b), toasts0)
  expect_identical(sv_js(b, paste0("JSON.stringify(", sv_pb_eng, ".pipeline.checks)")), sv_js(b, "window._svChecks0"))
  expect_identical(sv_js(b, paste0("JSON.stringify(", sv_pb_eng, ".pipeline.joinFacts)")), sv_js(b, "window._svFacts0"))
  # the pipeline's own code is untouched, and table text is never markup
  expect_identical(sv_js(b, paste0(sv_pb_eng, ".generatedCode")), code_before)
  expect_true(sv_js(b, "window.__x === undefined"))

  # 4. Copy puts exactly that text on the clipboard
  sv_pb_stub_clipboard(b)
  sv_stk_click(b, ".sideview-pb-panel [data-action=\"copy-pb\"]")
  expect_true(sv_wait_js(b, "window._svCopied.length === 1", timeout = 10))
  expect_identical(sv_js(b, "window._svCopied[0]"), v$code)
  expect_true(sv_wait_js(b, "document.querySelector('.sideview-pb-panel [data-action=\"copy-pb\"]').textContent === 'Copied!'", timeout = 5))
  expect_true("Code copied." %in% unlist(sv_js(b, paste0(sv_pb_eng, ".announceLog.slice()"))))

  # 5. Insert sends the same text through the existing insert path
  sv_js(b, paste0("(() => { const e = ", sv_pb_eng, "; window._svSent = []; const o = e.send;
    e.send = function (n, v) { window._svSent.push([n, v]); return n === 'inject_script' ? true : o.apply(this, arguments); }; return true; })()"))
  sv_stk_click(b, ".sideview-pb-panel [data-action=\"insert-pb\"]")
  expect_identical(unlist(sv_js(b, "window._svSent.filter(s => s[0] === 'inject_script').map(s => s[1].code)")), v$code)

  # 6. a second press closes the view; the Data model view still opens on its own
  sv_stk_click(b, ".sideview-drawer [data-action=\"show-pointblank\"]")
  expect_false(sv_pb_view(b)$shown)
  expect_identical(sv_js(b, "document.querySelector('[data-action=\"show-pointblank\"]').getAttribute('aria-expanded')"), "false")

  # 7. the list view's section, after Data model, shows the same code, and its Copy works
  sv_stk_click(b, "[data-sv-view-toggle]")
  expect_true(sv_wait_js(b, paste0(sv_pb_eng, ".view === 'list'"), timeout = 15))
  h2 <- unlist(sv_js(b, "[...document.querySelectorAll('.sideview-listview h2')].map(h => h.textContent)"))
  expect_identical(h2[which(h2 == "Data model") + 1L], "Validation rules")
  expect_true(sv_wait_js(b, sprintf(
    "(() => { const c = document.querySelector('%s code.sideview-pb-code'); return !!c && c.textContent.length > 0; })()",
    sv_pb_section), timeout = 30))
  lv <- sv_pb_view(b, sv_pb_section)
  expect_identical(lv$code, v$code)
  expect_identical(c(lv$copyOff, lv$insert, lv$insertOff), c(FALSE, TRUE, FALSE))
  # the list has the section, so the bar's button is not shown a second time
  expect_false(sv_js(b, "document.querySelector('[data-action=\"show-pointblank\"]').getClientRects().length > 0"))
  sv_js(b, "window._svCopied = []; true")
  sv_stk_click(b, paste0(sv_pb_section, " [data-action=\"copy-pb\"]"))
  expect_true(sv_wait_js(b, "window._svCopied.length === 1", timeout = 10))
  expect_identical(sv_js(b, "window._svCopied[0]"), v$code)
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("the Validation rules view says Checking rules... while a count is out, and lists the notes without code", {
  skip_if_no_browser()
  app <- sv_start_app("local({ a <- data.frame(id = 1:3, v = c(1, 5, 9)); sideview(a, run = FALSE) })")
  withr::defer(try(app$proc$kill(), silent = TRUE))
  b <- sv_open_page(app$url, width = 1400, height = 900)
  withr::defer(try(b$close(), silent = TRUE))
  Sys.sleep(1)
  sv_stk_click(b, "[data-action=\"toggle-drawer\"]")
  expect_true(sv_wait_js(b, "(() => { const d = document.querySelector('.sideview-drawer');
    return !d.classList.contains('collapsed') && getComputedStyle(d).opacity === '1' && d.getAnimations().length === 0; })()", timeout = 30))
  sv_stk_click(b, ".sideview-drawer-tab[data-tab=pipeline]")

  # no rules: no code, and the view says so
  sv_stk_click(b, ".sideview-drawer [data-action=\"show-pointblank\"]")
  v <- sv_pb_view(b)
  expect_identical(c(v$code, v$status), c("", "No rules to write."))
  expect_identical(c(v$copyOff, v$insertOff), c(TRUE, TRUE))

  # hold the rule check back: the view waits
  sv_js(b, paste0("(() => { const e = ", sv_pb_eng, "; const o = e.send; window._svHeld = [];
    e.send = function (n, v) { if (n === 'rule_check_request') { window._svHeld.push(v); return true; } return o.apply(this, arguments); };
    e._origSend = o; return true; })()"))
  sv_js(b, paste0(sv_pb_eng, ".addRule({ table: 'a', column: 'v', kind: 'range', left: 0, right: 6 }); true"))
  expect_true(sv_wait_js(b, "window._svHeld.length > 0"))
  v <- sv_pb_view(b)
  expect_identical(v$status, "Checking rules...")
  expect_identical(v$code, "")
  expect_identical(c(v$copyOff, v$insertOff), c(TRUE, TRUE))
  # let it through: the code arrives with its mark
  sv_js(b, paste0("(() => { const e = ", sv_pb_eng, "; e.send = e._origSend;
    e.rulePending = {}; e.renderRules(); return true; })()"))
  expect_true(sv_wait_js(b, sprintf(
    "(() => { const c = document.querySelector('%s code.sideview-pb-code'); return !!c && c.textContent.includes('# fails on this cut: 1 row'); })()",
    sv_pb_panel), timeout = 30))

  # a rule whose only bound does not fit: the code is empty, the note says why
  sv_js(b, paste0("(() => { const e = ", sv_pb_eng, "; e.removeRule('a', 'v', 'range');
    e.addRule({ table: 'a', column: 'v', kind: 'range', left: 'abc', right: null }); return true; })()"))
  expect_true(sv_wait_js(b, sprintf("(() => { const n = document.querySelector('%s .sideview-pb-notes'); return !!n && !n.hidden; })()", sv_pb_panel)))
  v <- sv_pb_view(b)
  expect_identical(v$code, "")
  expect_identical(v$status, "")
  expect_match(v$notes, "a.v: the bound abc does not fit the column, so the rule is left out", fixed = TRUE)
  expect_identical(attr(b, "sv_errors")(), character())
})
