# Real-browser tests of a dm's keys on the canvas (headless Chrome, real mouse and keyboard input).

# The child R process does not load the test helpers, so the app sources the fixtures itself.
sv_dm_app_expr <- function() {
  files <- vapply(c("helper-cdisc.R", "helper-dm.R"), function(f) {
    normalizePath(testthat::test_path(f), winslash = "/", mustWork = TRUE)
  }, "")
  sprintf("local({ source('%s', local = TRUE); source('%s', local = TRUE); d <- sv_dm_fixture(); sideview(d, run = FALSE) })",
          files[[1]], files[[2]])
}

sv_dm_eng <- "document.querySelector('.sideview-container')._sideviewInstance"

# The groups that have a dashed dm path on the canvas, sorted.
sv_dm_groups <- function(b) {
  sort(unlist(sv_js(b, "[...new Set([...document.querySelectorAll('.sideview-spline-suggested-cdisc[data-kind=\"dm\"]')].map(p => p.dataset.group))]")))
}

sv_dm_toasts <- function(b) {
  paste(unlist(sv_js(b, "[...document.querySelectorAll('.sideview-toast')].map(t => t.textContent)")), collapse = " | ")
}

sv_dm_state <- function(b) {
  sv_js(b, paste0("(() => { const e = ", sv_dm_eng, "; return {
    steps: JSON.stringify(e.pipeline.steps), n: e.pipeline.steps.length,
    undo: e.pipeline.undoStack.length, conns: e.connections.length,
    suggested: document.querySelectorAll('.sideview-spline-suggested').length }; })()"))
}

sv_dm_click_at <- function(b, p) {
  for (type in c("mouseMoved", "mousePressed", "mouseReleased")) {
    b$Input$dispatchMouseEvent(type = type, x = p$x, y = p$y, button = "left",
                               clickCount = if (type == "mouseMoved") 0 else 1)
  }
}

# Real click on a point of a group's spline where nothing covers its hit path.
sv_dm_click_group <- function(b, group) {
  g <- as.character(jsonlite::toJSON(group, auto_unbox = TRUE))
  js <- sprintf("(() => {
    for (const h of document.querySelectorAll('.sideview-connector-hit')) {
      if (!h._svVisible || h._svVisible.dataset.group !== %s) continue;
      const len = h.getTotalLength(), m = h.getScreenCTM();
      for (let i = 0; i <= 80; i++) {
        const p = h.getPointAtLength(len * (0.5 + (i %% 2 ? 1 : -1) * Math.ceil(i / 2) / 84)).matrixTransform(m);
        const el = document.elementFromPoint(p.x, p.y);
        if (el && el._svVisible && el._svVisible.dataset.group === %s) return { x: p.x, y: p.y };
      }
    }
    return null; })()", g, g)
  testthat::expect_true(sv_wait_js(b, paste0("!!", js), timeout = 15), info = paste("clickable point of", group))
  sv_dm_click_at(b, sv_js(b, js))
}

sv_dm_key <- function(b, key, code, vk, modifiers = 0, text = NULL) {
  args <- list(type = "rawKeyDown", key = key, code = code, windowsVirtualKeyCode = vk, modifiers = modifiers)
  if (!is.null(text)) args <- utils::modifyList(args, list(type = "keyDown", text = text))
  do.call(b$Input$dispatchKeyEvent, args)
  b$Input$dispatchKeyEvent(type = "keyUp", key = key, code = code, windowsVirtualKeyCode = vk, modifiers = modifiers)
  Sys.sleep(0.2)
}

sv_dm_button <- "[data-action=\"toggle-suggestions\"]"
sv_dm_button_text <- function(b) {
  sv_js(b, sprintf("(() => { const x = document.querySelector('%s'); return !x || x.hidden || !x.offsetWidth ? '' : x.textContent; })()",
                   sv_dm_button))
}

sv_dm_has_toast <- function(b, text) {
  sv_wait_js(b, sprintf("[...document.querySelectorAll('.sideview-toast')].some(t => t.textContent === '%s')", text),
             timeout = 10)
}

sv_dm_refusal <- "These tables already have a join. The other key stays in the dm export."
sv_dm_toast_tail <- "4 keys from the dm are drawn as dashed lines. Click one to add it as a join."
sv_dm_all <- c("dm:ae~dm#1", "dm:lab results~dm#1", "dm:queries~staff#1", "dm:queries~staff#2")

test_that("a dm's keys are drawn on open, one key per pair, with Hide suggestions and Show keys", {
  skip_if_no_browser()
  testthat::skip_if_not_installed("dm")
  app <- sv_start_app(sv_dm_app_expr())
  withr::defer(try(app$proc$kill(), silent = TRUE))
  b <- sv_open_page(app$url, width = 1600, height = 950)
  withr::defer(try(b$close(), silent = TRUE))
  expect_true(attr(b, "sv_ready"))

  # 1. drawn on open, with a toast and its button
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-spline-suggested-cdisc[data-kind=\"dm\"]').length === 6", timeout = 30))
  expect_identical(sv_dm_groups(b), sv_dm_all)
  expect_true(sv_wait_js(b, "!!document.querySelector('.sideview-toast.visible button.sideview-btn')", timeout = 10))
  text <- sv_js(b, "document.querySelector('.sideview-toast.visible button.sideview-btn').parentElement.firstChild.textContent")
  expect_identical(text, paste0("d: ", sv_dm_toast_tail))
  expect_identical(sv_js(b, "document.querySelector('.sideview-toast button').textContent"), "Hide suggestions")
  expect_identical(sv_js(b, "document.querySelector('.sideview-toast button').type"), "button")
  expect_identical(sv_dm_button_text(b), "Hide suggestions")
  title <- sv_js(b, "document.querySelector('.sideview-connector-hit title').textContent")
  expect_match(title, "^Suggested join from the dm: ")
  expect_false(grepl("\\bDM\\b", paste(title, sv_dm_toasts(b))))
  Sys.sleep(0.4)  # the toast slides in
  sv_stk_click(b, ".sideview-toast.visible button.sideview-btn")
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-spline-suggested').length === 0", timeout = 10))
  expect_identical(sv_dm_button_text(b), "Show keys")
  expect_true(sv_wait_js(b, "!document.querySelector('.sideview-toast button')", timeout = 10))
  sv_stk_click(b, sv_dm_button)
  expect_identical(sv_dm_groups(b), sv_dm_all)

  # 2. one click, one join step with two pairs, one undo
  sv_dm_click_group(b, "dm:ae~dm#1")
  expect_true(sv_wait_js(b, paste0(sv_dm_eng, ".pipeline.steps.length === 1"), timeout = 10))
  s <- sv_js(b, paste0(sv_dm_eng, ".pipeline.steps[0]"))
  expect_identical(c(s$kind, s$table, s$right), c("join", "ae", "dm"))
  expect_length(s$by, 2L)
  expect_identical(sv_dm_groups(b), setdiff(sv_dm_all, "dm:ae~dm#1"))
  sv_dm_key(b, "z", "KeyZ", 90, modifiers = 2)
  expect_true(sv_wait_js(b, paste0(sv_dm_eng, ".pipeline.steps.length === 0 && ", sv_dm_eng, ".connections.length === 0"), timeout = 10))
  # the undone key is a suggestion again: all four dashed groups are back, with Hide suggestions
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-spline-suggested-cdisc[data-kind=\"dm\"]').length === 6", timeout = 10))
  expect_identical(sv_dm_groups(b), sv_dm_all)
  expect_identical(sv_dm_button_text(b), "Hide suggestions")
  # but not when the user hid them: accept, hide, undo leaves the canvas without dashed lines
  sv_dm_click_group(b, "dm:ae~dm#1")
  expect_true(sv_wait_js(b, paste0(sv_dm_eng, ".pipeline.steps.length === 1"), timeout = 10))
  sv_stk_click(b, sv_dm_button)
  expect_identical(sv_dm_state(b)$suggested, 0L)
  sv_dm_key(b, "z", "KeyZ", 90, modifiers = 2)
  expect_true(sv_wait_js(b, paste0(sv_dm_eng, ".pipeline.steps.length === 0"), timeout = 10))
  expect_identical(sv_dm_state(b)$suggested, 0L)
  expect_identical(sv_dm_button_text(b), "Show keys")
  sv_stk_click(b, sv_dm_button)
  expect_identical(sv_dm_groups(b), sv_dm_all)

  # 3. the second key of one pair of tables is refused and adds nothing
  sv_dm_click_group(b, "dm:queries~staff#1")
  expect_true(sv_wait_js(b, paste0(sv_dm_eng, ".pipeline.steps.length === 1"), timeout = 10))
  before <- sv_dm_state(b)
  sv_dm_click_group(b, "dm:queries~staff#2")
  expect_true(sv_dm_has_toast(b, sv_dm_refusal))
  expect_identical(sv_dm_state(b), before)
  expect_true("dm:queries~staff#2" %in% sv_dm_groups(b))

  # 4. Hide suggestions, then Show keys redraws the keys not yet accepted
  expect_identical(sv_dm_button_text(b), "Hide suggestions")
  sv_stk_click(b, sv_dm_button)
  expect_identical(sv_dm_state(b)$suggested, 0L)
  expect_identical(sv_dm_button_text(b), "Show keys")
  sv_stk_click(b, sv_dm_button)
  left <- setdiff(sv_dm_all, "dm:queries~staff#1")
  expect_identical(sv_dm_groups(b), left)
  expect_identical(sv_dm_button_text(b), "Hide suggestions")

  # 5. Escape hides them; an open card search takes Escape first
  expect_true(sv_js(b, paste0(sv_dm_eng, ".ownsKeyboard()")))
  sv_dm_key(b, "k", "KeyK", 75, modifiers = 2)
  expect_true(sv_wait_js(b, "!!document.querySelector('.sideview-search-scrim')", timeout = 10))
  sv_dm_key(b, "Escape", "Escape", 27)
  expect_true(sv_wait_js(b, "!document.querySelector('.sideview-search-scrim')", timeout = 10))
  expect_identical(sv_dm_groups(b), left)
  sv_dm_key(b, "Escape", "Escape", 27)
  expect_identical(sv_dm_state(b)$suggested, 0L)
  expect_identical(sv_dm_button_text(b), "Show keys")

  # 6. the shortcut list says so, and its own Escape leaves the keys alone
  sv_stk_click(b, sv_dm_button)
  sv_dm_key(b, "?", "Slash", 191, modifiers = 8, text = "?")
  expect_true(sv_wait_js(b, "!!document.querySelector('.sideview-shortcuts-scrim')", timeout = 10))
  expect_match(sv_js(b, "document.querySelector('.sideview-shortcuts-scrim').textContent"),
               "or hide suggested joins", fixed = TRUE)
  sv_dm_key(b, "Escape", "Escape", 27)
  expect_true(sv_wait_js(b, "!document.querySelector('.sideview-shortcuts-scrim')", timeout = 10))
  expect_identical(sv_dm_groups(b), left)

  # an update with open = false redraws only what is drawn, with no toast; true draws and tells
  clear_toasts <- "document.querySelectorAll('.sideview-toast').forEach(t => t.remove()); true"
  send <- function(rows, open) {
    # delivered as a message from the server is
    sv_js(b, sprintf("(() => { Shiny.shinyapp.dispatchMessage(JSON.stringify({custom: {sideview_suggested_mappings: {candidates: %s, count: 1, open: %s}}})); return true; })()",
                     rows, open))
    Sys.sleep(0.3)
  }
  sv_js(b, paste0("window._svAllDm = ", sv_dm_eng, ".dmRows; true"))
  ae_rows <- "window._svAllDm.filter(r => r.from_table === 'ae')"
  sv_js(b, clear_toasts)
  send(ae_rows, "false")
  expect_identical(sv_dm_groups(b), "dm:ae~dm#1")
  expect_identical(sv_dm_toasts(b), "")
  sv_stk_click(b, sv_dm_button)
  send("window._svAllDm", "false")
  expect_identical(sv_dm_state(b)$suggested, 0L)
  expect_identical(sv_dm_toasts(b), "")
  send(ae_rows, "true")
  expect_identical(sv_dm_groups(b), "dm:ae~dm#1")
  expect_match(sv_dm_toasts(b), "d: 1 key from the dm is drawn as a dashed line. Click it to add it as a join.",
               fixed = TRUE)
  send("window._svAllDm", "false")
  expect_identical(sv_dm_groups(b), left)

  # 7. the list view refuses the same key with the same text
  sv_js(b, clear_toasts)
  sv_stk_click(b, "[data-sv-view-toggle]")
  expect_true(sv_wait_js(b, paste0(sv_dm_eng, ".view === 'list' && !!document.querySelector('[data-sv-suggestions] li')"), timeout = 15))
  item <- "[...document.querySelectorAll('[data-sv-suggestions] li')].findIndex(li => li.textContent.includes('closed_by'))"
  i <- sv_js(b, item)
  expect_gte(i, 0)
  sv_js(b, sprintf("document.querySelectorAll('[data-sv-suggestions] li')[%d].querySelector('button').setAttribute('data-test-add', '1'); true", i))
  before <- sv_dm_state(b)
  sv_stk_click(b, "[data-test-add]")
  expect_true(sv_dm_has_toast(b, sv_dm_refusal))
  expect_identical(sv_dm_state(b), before)
  expect_identical(sv_js(b, item), i)

  # 8. open = false replaces the list view's dm items even when no dm path is drawn
  labels <- function() as.character(unlist(sv_js(b, "[...document.querySelectorAll('[data-sv-suggestions] .sideview-lv-suggestion-text')].map(s => s.textContent)")))
  expect_length(labels(), 3L)
  old <- sort(labels())
  sv_dm_key(b, "Escape", "Escape", 27)
  expect_identical(sv_dm_state(b)$suggested, 0L)
  expect_length(labels(), 3L)
  send(ae_rows, "false")
  expect_length(labels(), 1L)
  expect_match(paste(labels(), collapse = " | "), "^ae to dm by STUDYID, USUBJID, from the dm")
  expect_identical(sv_js(b, "document.querySelector('.sideview-lv-suggest-status').textContent"), "1 suggested join.")
  # a key the new dm declares is listed
  send("window._svAllDm", "false")
  expect_identical(sort(labels()), old)
  expect_identical(sv_dm_state(b)$suggested, 0L)

  # 9. with another suggestion drawn too (an Auto Map reply), only the dm items are replaced
  heur <- "{from_table: 'queries', from_col: 'query_id', to_table: 'staff', to_col: 'staff_id', confidence: 0.7}"
  reply <- function(rows) {
    sv_js(b, sprintf("(() => { Shiny.shinyapp.dispatchMessage(JSON.stringify({custom: {sideview_suggested_mappings: {candidates: %s, count: 1}}})); return true; })()", rows))
    Sys.sleep(0.3)
  }
  other_paths <- function() sv_js(b, paste0(sv_dm_eng, ".suggestedConnections.filter(s => !s.dm).length"))
  reply(sprintf("window._svAllDm.concat([%s])", heur))
  expect_length(labels(), 4L)
  expect_identical(other_paths(), 1L)
  sv_js(b, "window._svHeur = [...document.querySelectorAll('[data-sv-suggestions] li')].find(li => li.textContent.startsWith('queries.query_id')); true")
  send(ae_rows, "false")
  expect_length(labels(), 2L)
  expect_match(paste(labels(), collapse = " | "),
               "^queries[.]query_id to staff[.]staff_id, confidence 70% [|] ae to dm by ")
  expect_true(sv_js(b, "window._svHeur.isConnected"))
  expect_identical(other_paths(), 1L)

  # a list that holds no dm item gets none: an empty list stays empty
  reply("[]")
  expect_length(labels(), 0L)
  send("window._svAllDm", "false")
  expect_length(labels(), 0L)
  expect_identical(sv_js(b, "document.querySelector('.sideview-lv-suggest-status').textContent"),
                   "No suggested joins found.")

  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("the widget draws a dm's keys on open and lists them in the list view", {
  skip_if_no_browser()
  testthat::skip_if_not_installed("dm")
  testthat::skip_if_not(rmarkdown::pandoc_available(), "pandoc not available")
  d <- sv_dm_fixture()
  for (view in c("canvas", "list")) {
    file <- file.path(withr::local_tempdir(), "dm.html")
    suppressMessages(save_sideview(sideview_widget(d, view = view), file, selfcontained = TRUE))
    b <- sv_open_page(paste0("file:///", normalizePath(file, winslash = "/")), width = 1600, height = 950,
                      wait_for = "!!document.querySelector('.sideview-card .sideview-col-port')")
    expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-spline-suggested-cdisc[data-kind=\"dm\"]').length === 6", timeout = 30), info = view)
    expect_match(sv_dm_toasts(b), paste0("d: ", sv_dm_toast_tail), fixed = TRUE)
    if (view == "list") {
      expect_true(sv_wait_js(b, "document.querySelectorAll('[data-sv-suggestions] li').length === 4", timeout = 10))
    } else {
      expect_identical(sv_dm_button_text(b), "Hide suggestions")
    }
    expect_identical(attr(b, "sv_errors")(), character())
    b$close()
  }
})

# ---- the Data model view -------------------------------------------------------------------------

sv_dm_panel <- ".sideview-dm-panel"
sv_dm_section <- "[data-sv-lv-body=\"datamodel\"]"

# What one view (the drawer's panel, or the list view's section) shows.
sv_dm_view <- function(b, host = sv_dm_panel) {
  sv_js(b, sprintf("(() => { const h = document.querySelector('%s');
    const q = s => h && h.querySelector(s);
    const shown = x => !!x && !x.hidden && x.getClientRects().length > 0;
    const code = q('code.sideview-dm-code'), status = q('.sideview-dm-status'), notes = q('.sideview-dm-notes');
    const copy = q('[data-action=\"copy-dm\"]'), ins = q('[data-action=\"insert-dm\"]');
    return { shown: shown(h),
      code: shown(code) ? code.textContent : '',
      status: shown(status) ? status.textContent : '',
      notes: shown(notes) ? [...notes.querySelectorAll('li')].map(li => li.textContent).join(' | ') : '',
      copy: !!copy, copyOff: !!copy && copy.disabled, insert: !!ins, insertOff: !!ins && ins.disabled }; })()", host))
}

sv_dm_wait_code <- function(b, text, host = sv_dm_panel) {
  testthat::expect_true(sv_wait_js(b, sprintf(
    "(() => { const c = document.querySelector('%s code.sideview-dm-code'); return !!c && c.textContent.includes(%s); })()",
    host, as.character(jsonlite::toJSON(text, auto_unbox = TRUE))), timeout = 60), info = text)
}

# Open the drawer and then the Data model view, both with real clicks.
sv_dm_open_view <- function(b) {
  sv_stk_click(b, "[data-action=\"toggle-drawer\"]")
  testthat::expect_true(sv_wait_js(b, "(() => { const d = document.querySelector('.sideview-drawer');
    return !d.classList.contains('collapsed') && getComputedStyle(d).opacity === '1' && d.getAnimations().length === 0; })()", timeout = 30))
  sv_stk_click(b, ".sideview-drawer [data-action=\"show-data-model\"]")
}

# writeText() is refused, so copyText() selects the text and copies it: record what a copy would take.
sv_dm_stub_clipboard <- function(b) {
  sv_js(b, "(() => { window._svCopied = [];
    navigator.clipboard.writeText = () => Promise.reject(new Error('blocked'));
    document.addEventListener('copy', () => { const a = document.activeElement;
      window._svCopied.push(a && a.value !== undefined ? a.value.slice(a.selectionStart, a.selectionEnd) : String(window.getSelection())); });
    return true; })()")
}

sv_dm_record_sends <- function(b) {
  sv_js(b, paste0("(() => { const e = ", sv_dm_eng, "; window._svSent = []; const o = e.send;
    e.send = function (n, v) { window._svSent.push([n, v]); return n === 'inject_script' ? true : o.apply(this, arguments); }; return true; })()"))
}

# Draw a join by hand: a real click on each of the two column ports.
sv_dm_draw <- function(b, from, from_col, to, to_col) {
  port <- function(t, c) sprintf(".sideview-card[data-card-name=\"%s\"] .sideview-col-port[data-col-name=\"%s\"]", t, c)
  sv_stk_click(b, port(from, from_col))
  Sys.sleep(0.2)
  sv_stk_click(b, port(to, to_col))
  testthat::expect_true(sv_wait_js(b, paste0(sv_dm_eng, ".pipeline.steps.length === 1"), timeout = 10))
}

sv_dm_open_app <- function(expr, width = 1600, height = 950, module = FALSE, env = parent.frame()) {
  app <- sv_start_app(expr)
  withr::defer(try(app$proc$kill(), silent = TRUE), envir = env)
  b <- if (module) {
    sv_open_page(app$url, width, height,
                 wait_for = "document.querySelectorAll('.sideview-card .sideview-col-port').length > 0")
  } else sv_open_page(app$url, width, height)
  withr::defer(try(b$close(), silent = TRUE), envir = env)
  testthat::expect_true(attr(b, "sv_ready"))
  Sys.sleep(1)  # the first layout and fit
  b
}

sv_dm_two_frames <- paste0(
  "local({ a <- data.frame(id = 1:4, b_id = c(1L, 1L, 2L, 2L)); ",
  "b <- data.frame(b_id = 1:2, label = c('x', 'y')); sideview(a, b, run = FALSE) })")

test_that("the Data model view writes the dm of the untouched fixture, and Copy and Insert use that text", {
  skip_if_no_browser()
  testthat::skip_if_not_installed("dm")
  b <- sv_dm_open_app(sv_dm_app_expr())
  expect_false(sv_dm_view(b)$shown)
  expect_identical(sv_js(b, "document.querySelector('.sideview-drawer [data-action=\"show-data-model\"]').textContent"),
                   "Data model (dm package)")
  # beside the Code select, in the pipeline bar
  expect_true(sv_js(b, "document.querySelector('.sideview-code-choice').nextElementSibling.dataset.action === 'show-data-model'"))
  code_before <- sv_js(b, paste0(sv_dm_eng, ".generatedCode"))

  sv_dm_open_view(b)
  sv_dm_wait_code(b, "dm::dm_add_fk(ae, c(STUDYID, USUBJID), dm)")
  v <- sv_dm_view(b)
  expect_true(v$shown)
  expect_match(v$code, "dm::dm_add_fk(queries, raised_by, staff)", fixed = TRUE)
  expect_match(v$code, "dm::dm_add_fk(queries, closed_by, staff)", fixed = TRUE)
  expect_identical(v$status, "")
  expect_false(grepl("Checking joins...", sv_js(b, "document.querySelector('.sideview-dm-panel').textContent"), fixed = TRUE))
  expect_identical(v$code, sv_js(b, paste0(sv_dm_eng, ".dataModel().code")))
  expect_identical(c(v$copy, v$copyOff, v$insert, v$insertOff), c(TRUE, FALSE, TRUE, FALSE))
  # the drawer has its own Copy and Insert Script below: these two are named for what they take
  expect_identical(unlist(sv_js(b, "[...document.querySelectorAll('.sideview-dm-panel .sideview-dm-actions button')].map(x => x.getAttribute('aria-label'))")),
                   c("Copy data model code", "Insert Script: data model code"))
  expect_identical(sv_js(b, "document.querySelector('[data-action=\"show-data-model\"]').getAttribute('aria-expanded')"), "true")
  # the pipeline's own code is untouched
  expect_identical(sv_js(b, paste0(sv_dm_eng, ".generatedCode")), code_before)
  expect_false(grepl("dm::", sv_js(b, "document.querySelector('.sideview-code-text').textContent"), fixed = TRUE))

  # Copy puts exactly that text on the clipboard, and clears nothing
  sv_dm_stub_clipboard(b)
  sv_js(b, "document.querySelector('.sideview-autoclear-toggle').checked = true; true")
  sv_stk_click(b, ".sideview-dm-panel [data-action=\"copy-dm\"]")
  expect_true(sv_wait_js(b, "window._svCopied.length === 1", timeout = 10))
  expect_identical(sv_js(b, "window._svCopied[0]"), v$code)
  expect_true(sv_wait_js(b, "document.querySelector('.sideview-dm-panel [data-action=\"copy-dm\"]').textContent === 'Copied!'", timeout = 5))
  expect_true("Code copied." %in% unlist(sv_js(b, paste0(sv_dm_eng, ".announceLog.slice()"))))

  # Insert sends the same text through the existing insert path
  sv_dm_record_sends(b)
  sv_stk_click(b, ".sideview-dm-panel [data-action=\"insert-dm\"]")
  sent <- sv_js(b, "window._svSent.filter(s => s[0] === 'inject_script').map(s => s[1].code)")
  expect_identical(unlist(sent), v$code)
  expect_identical(sv_js(b, paste0(sv_dm_eng, ".generatedCode")), code_before)

  # a second press closes the view
  sv_stk_click(b, ".sideview-drawer [data-action=\"show-data-model\"]")
  expect_false(sv_dm_view(b)$shown)
  expect_identical(sv_js(b, "document.querySelector('[data-action=\"show-data-model\"]').getAttribute('aria-expanded')"), "false")

  # the list view's section shows the same code, and its Copy works
  sv_stk_click(b, "[data-sv-view-toggle]")
  expect_true(sv_wait_js(b, paste0(sv_dm_eng, ".view === 'list'"), timeout = 15))
  h2 <- unlist(sv_js(b, "[...document.querySelectorAll('.sideview-listview h2')].map(h => h.textContent)"))
  expect_identical(h2[which(h2 == "Code") + 1L], "Data model")
  sv_dm_wait_code(b, "dm::dm_add_fk(", sv_dm_section)
  lv <- sv_dm_view(b, sv_dm_section)
  expect_identical(lv$code, v$code)
  expect_identical(c(lv$copyOff, lv$insert, lv$insertOff), c(FALSE, TRUE, FALSE))
  # the list has the section, so the bar's button is not shown a second time
  expect_false(sv_js(b, "document.querySelector('[data-action=\"show-data-model\"]').getClientRects().length > 0"))
  # the pipeline's code block moved to the Code section, not the dm's
  expect_true(sv_js(b, "!!document.querySelector('[data-sv-lv-body=\"code\"] .sideview-code-text')"))
  expect_false(sv_js(b, "!!document.querySelector('[data-sv-lv-body=\"code\"] .sideview-dm-code')"))
  sv_js(b, "window._svCopied = []; true")
  sv_stk_click(b, paste0(sv_dm_section, " [data-action=\"copy-dm\"]"))
  expect_true(sv_wait_js(b, "window._svCopied.length === 1", timeout = 10))
  expect_identical(sv_js(b, "window._svCopied[0]"), v$code)
  # and back: the code block returns to the drawer
  sv_stk_click(b, "[data-sv-view-toggle]")
  expect_true(sv_js(b, "!!document.querySelector('[data-pane=\"pipeline\"] > .sideview-code-block > .sideview-code-text')"))
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("the Data model view waits for the check of a hand-drawn join, then writes its foreign key", {
  skip_if_no_browser()
  b <- sv_dm_open_app(sv_dm_two_frames)
  # hold the join check back, so the waiting state stays on the page
  sv_js(b, paste0("(() => { const e = ", sv_dm_eng, "; e._origSend = e.send; e._held = [];
    e.send = function (n, v) { if (n === 'join_diagnostics_request') { this._held.push([n, v]); return true; }
      return this._origSend.apply(this, arguments); }; return true; })()"))
  sv_dm_draw(b, "a", "b_id", "b", "b_id")
  sv_dm_open_view(b)
  v <- sv_dm_view(b)
  expect_identical(v$status, "Checking joins...")
  expect_identical(c(v$code, v$notes), c("", ""))
  expect_identical(c(v$copyOff, v$insertOff), c(TRUE, TRUE))
  expect_true(sv_js(b, paste0(sv_dm_eng, ".dataModel().pending")))
  sv_js(b, paste0("(() => { const e = ", sv_dm_eng, "; e.send = e._origSend; e._held.forEach(h => e.send(h[0], h[1])); return true; })()"))
  sv_dm_wait_code(b, "dm::dm_add_fk(a, b_id, b)")
  v <- sv_dm_view(b)
  expect_identical(v$status, "")
  expect_identical(c(v$copyOff, v$insertOff), c(FALSE, FALSE))
  expect_false(sv_js(b, paste0(sv_dm_eng, ".dataModel().pending")))
  # the pipeline's code is not the dm's
  expect_false(grepl("dm::", sv_js(b, paste0(sv_dm_eng, ".generatedCode")), fixed = TRUE))
  expect_match(sv_js(b, paste0(sv_dm_eng, ".generatedCode")), "left_join")

  # the canvas's pipe setting follows into the open view
  sv_js(b, paste0(sv_dm_eng, ".pipeline.setPipe('|>'); true"))
  sv_dm_wait_code(b, "|>")
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("with no joins the view writes dm::dm(a, b), and with only derived cards it has no tables to write", {
  skip_if_no_browser()
  b <- sv_dm_open_app(sv_dm_two_frames)
  sv_dm_open_view(b)
  sv_dm_wait_code(b, "dm::dm(a, b)")
  expect_identical(sv_dm_view(b)$code, "dm::dm(a, b)")
  sv_js(b, paste0("(() => { const p = ", sv_dm_eng, ".pipeline; const m = JSON.parse(JSON.stringify(p.tables));
    Object.keys(m).forEach(k => { m[k].derived = true; m[k].lazy = null; }); p.setTables(m); return true; })()"))
  v <- sv_dm_view(b)
  expect_identical(v$status, "No tables to write.")
  expect_identical(c(v$code, v$notes), c("", ""))
  expect_identical(c(v$copyOff, v$insertOff), c(TRUE, TRUE))
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("a table name that looks like HTML stays text in the drawer and the list view", {
  skip_if_no_browser()
  evil <- "<img src=x onerror=window.__x=1>"
  b <- sv_dm_open_app(sprintf(
    "sideview(`%s` = data.frame(k = c(1L, 1L)), b = data.frame(k = c(2L, 2L)), run = FALSE)", evil))
  sv_js(b, sprintf("%s.addConnections([{fromTable: '%s', fromCol: 'k', toTable: 'b', toCol: 'k', type: 'left_join'}]); true",
                   sv_dm_eng, evil))
  sv_dm_open_view(b)
  sv_dm_wait_code(b, "neither side has one row per key")
  expect_match(sv_dm_view(b)$code, paste0("`", evil, "`"), fixed = TRUE)
  check <- function(host) {
    expect_equal(sv_js(b, sprintf("document.querySelector('%s').querySelectorAll('img').length", host)), 0)
    expect_true(sv_js(b, "window.__x === undefined"))
  }
  check(sv_dm_panel)
  sv_stk_click(b, "[data-sv-view-toggle]")
  sv_dm_wait_code(b, evil, sv_dm_section)
  check(sv_dm_section)
  # a source problem is a note with no code: the name is text there too
  sv_js(b, sprintf("(() => { const p = %s.pipeline; const m = JSON.parse(JSON.stringify(p.tables));
    m['%s'].source = {id: 'db:1', label: '%s'}; p.setTables(m); return true; })()", sv_dm_eng, evil, evil))
  v <- sv_dm_view(b, sv_dm_section)
  expect_identical(v$code, "")
  expect_match(v$notes, "A dm needs all tables on one source: ", fixed = TRUE)
  expect_match(v$notes, evil, fixed = TRUE)
  expect_identical(c(v$copyOff, v$insertOff), c(TRUE, TRUE))
  check(sv_dm_section)
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("module: a replaced table is checked again, and a key that no longer holds leaves the view", {
  skip_if_no_browser()
  b <- sv_dm_open_app(paste0(
    "{ dm <<- data.frame(USUBJID = paste0('S', 1:4), AGE = c(34, 51, 62, 45), stringsAsFactors = FALSE);",
    "ae <<- data.frame(USUBJID = paste0('S', c(1, 1, 2, 3)), AESEQ = 1:4, stringsAsFactors = FALSE);",
    "shiny::shinyApp(shiny::fluidPage(shiny::actionButton('rep', 'Replace dm'), sideview::sideviewUI('m', height = '780px')),",
    "function(input, output, session) { px <- sideview::sideviewServer('m', cards = list(ae = ae, dm = dm));",
    "shiny::observeEvent(input$rep, sideview::sv_replace_card(px, 'dm', dm[c(1, 1:4), ])) }) }"),
    width = 1400, height = 950, module = TRUE)
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-card').length === 2", timeout = 60))
  sv_dm_draw(b, "ae", "USUBJID", "dm", "USUBJID")
  sv_dm_open_view(b)
  sv_dm_wait_code(b, "dm::dm_add_fk(ae, USUBJID, dm)")
  # a module canvas has no way to run or insert code
  v <- sv_dm_view(b)
  expect_identical(c(v$copy, v$insert), c(TRUE, FALSE))
  sv_stk_click(b, "#rep")
  sv_dm_wait_code(b, "neither side has one row per key")
  v <- sv_dm_view(b)
  expect_false(grepl("dm_add_fk(ae", v$code, fixed = TRUE))
  expect_match(v$code, "# ae ~ dm: neither side has one row per key, so no foreign key", fixed = TRUE)
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("a saved widget shows the Data model view with Copy and no Insert", {
  skip_if_no_browser()
  testthat::skip_if_not_installed("dm")
  testthat::skip_if_not(rmarkdown::pandoc_available(), "pandoc not available")
  d <- sv_dm_fixture()
  file <- file.path(withr::local_tempdir(), "dm-view.html")
  suppressMessages(save_sideview(sideview_widget(d), file, selfcontained = TRUE))
  b <- sv_open_page(paste0("file:///", normalizePath(file, winslash = "/")), width = 1600, height = 950,
                    wait_for = "!!document.querySelector('.sideview-card .sideview-col-port')")
  withr::defer(try(b$close(), silent = TRUE))
  Sys.sleep(1)
  sv_dm_open_view(b)
  sv_dm_wait_code(b, "dm::dm_add_fk(ae, c(STUDYID, USUBJID), dm)")
  v <- sv_dm_view(b)
  expect_identical(c(v$copy, v$insert), c(TRUE, FALSE))
  expect_identical(attr(b, "sv_errors")(), character())
})

# ---- the Data model view and preview-only cards ---------------------------------------------------

# Three duckdb tables of one dm, with a declared key on `site`. `subj_ids` is subj's key column: its first
# 50 rows (the preview) can be unique when the whole column is not.
sv_dm_lazy_expr <- function(subj_ids, extra = "") {
  paste0(
    "{ ", extra, "con <<- DBI::dbConnect(duckdb::duckdb()); ",
    "DBI::dbWriteTable(con, 'ae', data.frame(USUBJID = rep(1:10, each = 2), AESEQ = 1:20)); ",
    "DBI::dbWriteTable(con, 'subj', data.frame(USUBJID = ", subj_ids, ", AGE = 30L)); ",
    "DBI::dbWriteTable(con, 'site', data.frame(SITEID = 1:3)); ",
    "d <- dm::dm(ae = dplyr::tbl(con, 'ae'), subj = dplyr::tbl(con, 'subj'), site = dplyr::tbl(con, 'site'));",
    "d <- dm::dm_add_pk(d, site, SITEID); ",
    "app <- sideview::sideview(d, run = FALSE); server <- app$serverFuncSource(); ",
    # the test can close the connection from the browser
    "app$serverFuncSource <- function() function(input, output, session) { server(input, output, session); ",
    "shiny::observeEvent(input$kill_con, DBI::dbDisconnect(con, shutdown = TRUE)) }; app }")
}

sv_dm_basis <- function(b, card) {
  sv_js(b, sprintf("document.querySelector('.sideview-card[data-card-name=\"%s\"]').dataset.rowsBasis", card))
}

sv_dm_kill_con <- function(b) {
  sv_js(b, "Shiny.setInputValue('kill_con', 1, { priority: 'event' }); true")
  Sys.sleep(1)
}

sv_dm_skip_lazy <- function() {
  skip_if_no_browser()
  for (pkg in c("dm", "duckdb", "dbplyr")) testthat::skip_if_not_installed(pkg)
}

test_that("a link lost after the join check takes its foreign key out of the Data model view", {
  sv_dm_skip_lazy()
  b <- sv_dm_open_app(sv_dm_lazy_expr("1:60"))
  expect_identical(sv_dm_basis(b, "subj"), "full")
  sv_dm_draw(b, "ae", "USUBJID", "subj", "USUBJID")
  sv_dm_open_view(b)
  sv_dm_wait_code(b, "dm::dm_add_fk(ae, USUBJID, subj)")
  sv_dm_kill_con(b)
  # All three tables use the closed connection. Marking a card also renders the (hidden) Inspect tab,
  # which asks R about ae's first column, and R then finds ae's link lost too. That request is held
  # back, so that first only subj, the parent, is known to be lost.
  sv_js(b, paste0("(() => { const e = ", sv_dm_eng, "; window._svHeld = []; const o = e.send; e.send = function (n, v) {",
    " if (n === 'column_profile_request') { window._svHeld.push({ table: v.table, go: () => o.call(e, n, v) }); return true; }",
    " return o.apply(this, arguments); }; return true; })()"))
  # the next request for subj finds the lost link (the drawer is closed so that the card can be clicked)
  sv_stk_click(b, "[data-action=\"toggle-drawer\"]")
  expect_true(sv_wait_js(b, "(() => { const d = document.querySelector('.sideview-drawer');
    return d.classList.contains('collapsed') && d.getAnimations().length === 0; })()", timeout = 30))
  Sys.sleep(0.4)
  sv_stk_click(b, ".sideview-card[data-card-name=\"subj\"] [data-action=\"sort-col\"][data-col-name=\"AGE\"]")
  expect_true(sv_wait_js(b, "document.querySelector('.sideview-card[data-card-name=\"subj\"]').dataset.rowsBasis === 'preview'", timeout = 20))
  sv_stk_click(b, "[data-action=\"toggle-drawer\"]")
  note <- "subj is a preview here, so the parent side is unknown"
  sv_dm_wait_code(b, paste0("# ", note))
  v <- sv_dm_view(b)
  expect_false(grepl("dm_add_fk(ae", v$code, fixed = TRUE))
  expect_false(grepl("dm_add_pk(subj", v$code, fixed = TRUE))
  expect_match(v$code, "dm::dm_add_pk(site, SITEID)", fixed = TRUE)
  expect_true(sv_js(b, paste0(sv_dm_eng, ".pipeline.tables.subj.partial")))
  expect_identical(sv_dm_basis(b, "ae"), "full")

  # now ae's link is found lost as well: the note names the first of the two, and still no key
  expect_identical(unlist(sv_js(b, "window._svHeld.map(h => h.table)")), "ae")
  sv_js(b, "window._svHeld.forEach(h => h.go()); true")
  sv_dm_wait_code(b, "# ae is a preview here, so the parent side is unknown")
  expect_identical(sv_dm_basis(b, "ae"), "preview")
  v <- sv_dm_view(b)
  expect_false(grepl("dm_add_fk(ae", v$code, fixed = TRUE))
  expect_false(grepl("dm_add_pk(subj", v$code, fixed = TRUE))
  expect_match(v$code, "dm::dm_add_pk(site, SITEID)", fixed = TRUE)
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("a join check that finds the lost link writes no foreign key from the preview", {
  sv_dm_skip_lazy()
  # subj repeats a key only after the 50 preview rows, so the preview looks like a parent
  b <- sv_dm_open_app(sv_dm_lazy_expr("c(1:55, 1:5)"))
  expect_identical(c(sv_dm_basis(b, "ae"), sv_dm_basis(b, "subj")), c("full", "full"))
  sv_dm_kill_con(b)
  sv_dm_draw(b, "ae", "USUBJID", "subj", "USUBJID")
  sv_dm_open_view(b)
  sv_dm_wait_code(b, "is a preview here, so the parent side is unknown")
  expect_identical(c(sv_dm_basis(b, "ae"), sv_dm_basis(b, "subj")), c("preview", "preview"))
  v <- sv_dm_view(b)
  expect_false(grepl("dm_add_fk(ae", v$code, fixed = TRUE))
  expect_false(grepl("dm_add_pk(subj", v$code, fixed = TRUE))
  expect_match(v$code, "dm::dm_add_pk(site, SITEID)", fixed = TRUE)
  expect_match(v$code, "# ae is a preview here, so the parent side is unknown", fixed = TRUE)
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("a lazy card that starts on its preview gives no foreign key in the gadget", {
  sv_dm_skip_lazy()
  b <- sv_dm_open_app(sv_dm_lazy_expr("c(1:55, 1:5)", extra = "options(sideview.use_duckdb = FALSE); "))
  expect_identical(sv_dm_basis(b, "subj"), "preview")
  sv_dm_draw(b, "ae", "USUBJID", "subj", "USUBJID")
  sv_dm_open_view(b)
  sv_dm_wait_code(b, "is a preview here, so the parent side is unknown")
  v <- sv_dm_view(b)
  expect_false(grepl("dm_add_fk(ae", v$code, fixed = TRUE))
  expect_false(grepl("dm_add_pk(subj", v$code, fixed = TRUE))
  expect_match(v$code, "dm::dm_add_pk(site, SITEID)", fixed = TRUE)
  expect_identical(attr(b, "sv_errors")(), character())
})

# A module card is sent with every row R holds, so only the check's reply can say it was made on a preview.
test_that("module: a check answered from preview rows writes no foreign key", {
  sv_dm_skip_lazy()
  b <- sv_dm_open_app(paste0(
    "{ options(sideview.use_duckdb = FALSE); con <<- DBI::dbConnect(duckdb::duckdb()); ",
    "DBI::dbWriteTable(con, 'ae', data.frame(USUBJID = rep(1:10, each = 2), AESEQ = 1:20)); ",
    "DBI::dbWriteTable(con, 'subj', data.frame(USUBJID = c(1:55, 1:5), AGE = 30L)); ",
    "shiny::shinyApp(shiny::fluidPage(sideview::sideviewUI('m', height = '780px')), function(input, output, session) ",
    "sideview::sideviewServer('m', cards = list(ae = dplyr::tbl(con, 'ae'), subj = dplyr::tbl(con, 'subj')))) }"),
    width = 1400, height = 950, module = TRUE)
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-card').length === 2", timeout = 60))
  sv_dm_draw(b, "ae", "USUBJID", "subj", "USUBJID")
  sv_dm_open_view(b)
  sv_dm_wait_code(b, "is a preview here, so the parent side is unknown")
  v <- sv_dm_view(b)
  expect_false(grepl("dm_add_fk(ae", v$code, fixed = TRUE))
  expect_false(grepl("dm_add_pk(subj", v$code, fixed = TRUE))
  expect_match(v$code, "# ae is a preview here, so the parent side is unknown", fixed = TRUE)
  expect_identical(attr(b, "sv_errors")(), character())
})

# ---- module mode ------------------------------------------------------------------------------------

# A module app that prints proxy$dm_code(). `cards` is the R text of the `cards` argument, which can
# read `d` (the dm fixture), what `before` defines, and `input`.
sv_dm_module_expr <- function(cards = "d", before = "", ui = "") {
  files <- vapply(c("helper-cdisc.R", "helper-dm.R"), function(f) {
    normalizePath(testthat::test_path(f), winslash = "/", mustWork = TRUE)
  }, "")
  paste0(
    "{ source('", files[[1]], "', local = TRUE); source('", files[[2]], "', local = TRUE); ",
    "d <- sv_dm_fixture(); ", before,
    "shiny::shinyApp(shiny::fluidPage(", ui, "sideview::sideviewUI('m', height = '780px'), ",
    "shiny::verbatimTextOutput('dmcode')), function(input, output, session) { ",
    "px <- sideview::sideviewServer('m', cards = ", cards, "); ",
    "output$dmcode <- shiny::renderText(px$dm_code()) }) }")
}

sv_dm_r_code_has <- function(b, text, timeout = 60) {
  sv_wait_js(b, sprintf("(document.getElementById('dmcode').textContent || '').includes(%s)",
                        as.character(jsonlite::toJSON(text, auto_unbox = TRUE))), timeout = timeout)
}

# Every drawn suggestion and join ends on ports that are on the page.
sv_dm_ports_live <- function(b) {
  sv_js(b, paste0("(() => { const e = ", sv_dm_eng, "; return [...e.suggestedConnections, ...e.connections]",
                  ".every(s => s.fromElement.isConnected && s.toElement.isConnected); })()"))
}

# Keep hold of a port element, to see the card it is on go.
sv_dm_tag_port <- function(b, card, col) {
  sv_js(b, sprintf(paste0("(() => { window._svPort = document.querySelector(",
    "'.sideview-card[data-card-name=\"%s\"] .sideview-col-port[data-col-name=\"%s\"]'); return !!window._svPort; })()"),
    card, col))
}

sv_dm_drawn_toast <- "[...document.querySelectorAll('.sideview-toast')].some(t => t.textContent.includes('from the dm are drawn'))"

test_that("module: the dm's keys are drawn with no expression prefix, and proxy$dm_code() has the model", {
  skip_if_no_browser()
  testthat::skip_if_not_installed("dm")
  b <- sv_dm_open_app(sv_dm_module_expr(), height = 1000, module = TRUE)
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-spline-suggested-cdisc[data-kind=\"dm\"]').length === 6", timeout = 30))
  expect_identical(sv_dm_groups(b), sv_dm_all)
  expect_true(sv_wait_js(b, "!!document.querySelector('.sideview-toast.visible button.sideview-btn')", timeout = 10))
  text <- sv_js(b, "document.querySelector('.sideview-toast.visible button.sideview-btn').parentElement.firstChild.textContent")
  expect_identical(text, sv_dm_toast_tail)
  expect_true(sv_dm_r_code_has(b, "dm::dm_add_fk(ae"))
  # what R holds is what the Data model view would show
  expect_true(sv_wait_js(b, paste0("document.getElementById('dmcode').textContent === ", sv_dm_eng, ".dataModel().code"), timeout = 20))
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("module: a replaced table keeps its drawn keys on its new columns, and changed keys are redrawn", {
  skip_if_no_browser()
  testthat::skip_if_not_installed("dm")
  b <- sv_dm_open_app(sv_dm_module_expr(
    cards = paste0("shiny::reactive({ x <- d; ",
      # the same keys over fewer ae rows: the card is replaced and no key message follows
      "if (isTRUE(input$rep > 0)) x <- dm::dm_update_zoomed(dplyr::filter(dm::dm_zoom_to(x, ae), AESEQ == 1)); ",
      "if (isTRUE(input$rmfk > 0)) x <- dm::dm_rm_fk(x, queries, closed_by, staff); x })"),
    ui = "shiny::actionButton('rep', 'Replace ae'), shiny::actionButton('rmfk', 'Remove a key'), "),
    height = 1000, module = TRUE)
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-spline-suggested-cdisc[data-kind=\"dm\"]').length === 6", timeout = 30))
  expect_true(sv_dm_tag_port(b, "ae", "USUBJID"))
  sv_stk_click(b, "#rep")
  expect_true(sv_wait_js(b, "!window._svPort.isConnected", timeout = 20))
  Sys.sleep(1)
  expect_identical(sv_dm_groups(b), sv_dm_all)
  expect_true(sv_dm_ports_live(b))
  # no line was taken away, so nothing is left to redraw when the next keys come
  expect_false(sv_js(b, paste0(sv_dm_eng, "._dmDropped")))
  # in one row the lab results lines lie over the ae lines: that card is moved out of the row
  sv_js(b, paste0("(() => { const e = ", sv_dm_eng, "; document.querySelector('.sideview-card[data-card-name=\"lab results\"]')",
                  ".style.top = '420px'; e.updateConnectors(); return true; })()"))
  Sys.sleep(0.5)
  sv_dm_click_group(b, "dm:ae~dm#1")
  expect_true(sv_wait_js(b, paste0(sv_dm_eng, ".pipeline.steps.length === 1"), timeout = 10))
  s <- sv_js(b, paste0(sv_dm_eng, ".pipeline.steps[0]"))
  expect_identical(c(s$kind, s$table, s$right), c("join", "ae", "dm"))
  expect_length(s$by, 2L)
  expect_true(sv_dm_ports_live(b))

  # a key leaves the dm: the drawn keys follow, and no toast announces them
  sv_js(b, paste0(sv_dm_eng, ".dismissToast('dm-keys'); true"))
  expect_true(sv_wait_js(b, paste0("!", sv_dm_drawn_toast), timeout = 30))
  sv_stk_click(b, "#rmfk")
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-spline-suggested-cdisc[data-group=\"dm:queries~staff#2\"]').length === 0", timeout = 20))
  expect_identical(sv_dm_groups(b), c("dm:lab results~dm#1", "dm:queries~staff#1"))
  Sys.sleep(0.5)
  expect_false(sv_js(b, sv_dm_drawn_toast))
  expect_true(sv_dm_ports_live(b))
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("module: after a replace, Auto Map's lines follow the new columns and a line on a lost one goes", {
  skip_if_no_browser()
  b <- sv_dm_open_app(paste0(
    "{ ae <- data.frame(USUBJID = paste0('S', c(1, 1, 2, 3)), SITEID = c(1L, 1L, 2L, 2L), AESEQ = 1:4); ",
    "subj <- data.frame(USUBJID = paste0('S', 1:4), SITEID = c(1L, 2L, 2L, 1L), AGE = 31:34); ",
    "shiny::shinyApp(shiny::fluidPage(shiny::actionButton('rep', 'Replace'), sideview::sideviewUI('m', height = '780px')), ",
    "function(input, output, session) { px <- sideview::sideviewServer('m', cards = list(ae = ae, subj = subj)); ",
    "shiny::observeEvent(input$rep, sideview::sv_replace_card(px, 'subj', subj[c('USUBJID', 'AGE')])) }) }"),
    height = 1000, module = TRUE)
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-card').length === 2", timeout = 60))
  sv_stk_click(b, "[data-action=\"suggest-mappings\"]")
  drawn <- paste0(sv_dm_eng, ".suggestedConnections.map(s => [s.fromCol, s.toCol].join('~')).sort()")
  expect_true(sv_wait_js(b, paste0(drawn, ".join() === 'SITEID~SITEID,USUBJID~USUBJID'"), timeout = 20))
  expect_true(sv_dm_tag_port(b, "subj", "USUBJID"))
  sv_stk_click(b, "#rep")
  expect_true(sv_wait_js(b, "!window._svPort.isConnected", timeout = 20))
  expect_true(sv_wait_js(b, paste0(drawn, ".join() === 'USUBJID~USUBJID'"), timeout = 10))
  expect_identical(sv_js(b, "document.querySelectorAll('.sideview-spline-suggested').length"), 1L)
  expect_identical(sv_js(b, "document.querySelectorAll('.sideview-connector-hit').length"), 1L)
  expect_true(sv_dm_ports_live(b))
  Sys.sleep(1)
  point <- "(() => { for (const h of document.querySelectorAll('.sideview-connector-hit')) {
    const len = h.getTotalLength(), m = h.getScreenCTM();
    for (let i = 1; i < 40; i++) { const p = h.getPointAtLength(len * i / 40).matrixTransform(m);
      if (document.elementFromPoint(p.x, p.y) === h) return { x: p.x, y: p.y }; } } return null; })()"
  expect_true(sv_wait_js(b, paste0("!!", point), timeout = 15))
  sv_dm_click_at(b, sv_js(b, point))
  expect_true(sv_wait_js(b, paste0(sv_dm_eng, ".pipeline.steps.length === 1"), timeout = 10))
  s <- sv_js(b, paste0(sv_dm_eng, ".pipeline.steps[0]"))
  expect_identical(c(s$kind, s$by[[1]]$left, s$by[[1]]$right), c("join", "USUBJID", "USUBJID"))
  expect_true(sv_dm_ports_live(b))
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("module: a finished join check and a lost link each reach proxy$dm_code()", {
  skip_if_no_browser()
  testthat::skip_if_not_installed("dm")
  b <- sv_dm_open_app(sv_dm_module_expr(
    cards = "list(ae = ae, subj = subj)",
    before = paste0("ae <- data.frame(USUBJID = paste0('S', c(1, 1, 2, 3)), AESEQ = 1:4); ",
                    "subj <- data.frame(USUBJID = paste0('S', 1:4), AGE = 31:34); ")),
    height = 1000, module = TRUE)
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-card').length === 2", timeout = 60))
  # the check is asked for late, so the snapshot of the new join is sent before the reply
  sv_js(b, paste0("(() => { const e = ", sv_dm_eng, "; window._svSent = []; const o = e.send; e.send = function (n, v) {",
    " window._svSent.push([n, v]); if (n === 'join_diagnostics_request') { setTimeout(() => o.call(this, n, v), 2000); return true; }",
    " return o.apply(this, arguments); }; return true; })()"))
  sv_dm_draw(b, "ae", "USUBJID", "subj", "USUBJID")
  expect_true(sv_dm_r_code_has(b, "dm::dm(ae"))
  expect_true(sv_dm_r_code_has(b, "dm::dm_add_fk(ae, USUBJID, subj)", timeout = 30))
  expect_identical(sv_js(b, "window._svSent.filter(x => x[0] === 'join_diagnostics_request').length"), 1L)
  # the server can no longer read subj in full: R hears that its key is unknown now
  sv_js(b, paste0("(() => { const e = ", sv_dm_eng, "; const m = [...e.cards.values()].find(c => c.name === 'subj');",
                  " e.markCardPreview(m.id); return true; })()"))
  expect_true(sv_dm_r_code_has(b, "subj is a preview here, so the parent side is unknown", timeout = 20))
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("module: a card change that takes away every drawn key redraws them, and hidden keys stay hidden", {
  skip_if_no_browser()
  testthat::skip_if_not_installed("dm")
  # every drawn key uses the parent's USUBJID; "Rename" gives that column another name and back
  b <- sv_dm_open_app(sv_dm_module_expr(
    before = paste0("f <- sv_cdisc_fixtures(); ",
      "d <- dm::dm(subj = f$dm, ae = f$ae, lb = f$lb); d <- dm::dm_add_pk(d, subj, USUBJID); ",
      "d <- dm::dm_add_fk(d, ae, USUBJID, subj); d <- dm::dm_add_fk(d, lb, USUBJID, subj); "),
    cards = paste0("shiny::reactive({ x <- d; ",
      "if (isTRUE(input$ren %% 2 == 1)) x <- dm::dm_rename(x, subj, SUBJ_ID = USUBJID); ",
      # the same keys under other table names
      "if (isTRUE(input$other > 0)) x <- dm::dm_rename_tbl(x, people = subj, events = ae, labs = lb); x })"),
    ui = "shiny::actionButton('ren', 'Rename'), shiny::actionButton('other', 'Other names'), "),
    height = 1000, module = TRUE)
  groups <- c("dm:ae~subj#1", "dm:lb~subj#1")
  paths <- "document.querySelectorAll('.sideview-spline-suggested-cdisc[data-kind=\"dm\"]').length"
  expect_true(sv_wait_js(b, paste0(paths, " === 2"), timeout = 30))
  expect_identical(sv_dm_groups(b), groups)
  # the canvas has the keys R sent after the n-th click: the parent column they point at
  renamed <- function(to) {
    expect_true(sv_wait_js(b, sprintf(paste0(sv_dm_eng, ".dmRows.length === 2 && ", sv_dm_eng,
                                             ".dmRows.every(r => r.to_col === '%s')"), to), timeout = 30))
    Sys.sleep(1)
  }
  ends <- function() sort(unlist(sv_js(b, paste0(sv_dm_eng, ".suggestedConnections.map(s => s.fromCol + '>' + s.toCol)"))))

  # shown keys: both lines lose their parent port, and both are drawn again on the new one
  sv_stk_click(b, "#ren")
  renamed("SUBJ_ID")
  expect_identical(sv_dm_groups(b), groups)
  expect_identical(ends(), rep("USUBJID>SUBJ_ID", 2))
  expect_true(sv_dm_ports_live(b))
  expect_identical(sv_dm_button_text(b), "Hide suggestions")

  # hidden with the button
  sv_stk_click(b, sv_dm_button)
  expect_identical(sv_dm_button_text(b), "Show keys")
  sv_stk_click(b, "#ren")
  renamed("USUBJID")
  expect_identical(sv_js(b, paste0(sv_dm_eng, ".suggestedConnections.length")), 0L)
  expect_identical(sv_js(b, paste0(paths)), 0L)
  expect_identical(sv_dm_button_text(b), "Show keys")

  # shown again, then hidden with Escape
  sv_stk_click(b, sv_dm_button)
  expect_true(sv_wait_js(b, paste0(paths, " === 2"), timeout = 10))
  sv_dm_key(b, "Escape", "Escape", 27)
  expect_identical(sv_js(b, paste0(paths)), 0L)
  sv_stk_click(b, "#ren")
  renamed("SUBJ_ID")
  expect_identical(sv_js(b, paste0(paths)), 0L)

  # hidden in the list view: nothing comes back on the canvas
  sv_stk_click(b, sv_dm_button)
  expect_true(sv_wait_js(b, paste0(paths, " === 2"), timeout = 10))
  sv_stk_click(b, "[data-sv-view-toggle]")
  expect_true(sv_wait_js(b, paste0(sv_dm_eng, ".view === 'list'"), timeout = 10))
  sv_dm_key(b, "Escape", "Escape", 27)
  expect_identical(sv_js(b, paste0(sv_dm_eng, ".suggestedConnections.length")), 0L)
  sv_stk_click(b, "#ren")
  renamed("USUBJID")
  sv_stk_click(b, "[data-sv-view-toggle]")
  expect_true(sv_wait_js(b, paste0(sv_dm_eng, ".view === 'canvas'"), timeout = 10))
  Sys.sleep(0.5)
  expect_identical(sv_js(b, paste0(sv_dm_eng, ".suggestedConnections.length")), 0L)
  expect_identical(sv_js(b, paste0(paths)), 0L)

  # a dm with other table names: the new cards come, the old ones go, and the keys follow
  sv_stk_click(b, sv_dm_button)
  expect_true(sv_wait_js(b, paste0(paths, " === 2"), timeout = 10))
  sv_stk_click(b, "#other")
  expect_true(sv_wait_js(b, paste0(sv_dm_eng, ".dmRows.length === 2 && ", sv_dm_eng,
                                   ".dmRows.every(r => r.to_table === 'people')"), timeout = 30))
  Sys.sleep(1)
  expect_identical(sv_dm_groups(b), c("dm:events~people#1", "dm:labs~people#1"))
  expect_true(sv_dm_ports_live(b))
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("the Data model view and the list view show the notes for a left-out join and for orphan keys", {
  skip_if_no_browser()
  testthat::skip_if_not_installed("dm")
  expr <- paste0(
    "local({ p <- data.frame(pid = 1:3, site = 1:3); k <- data.frame(kid = 1:4, pid = c(1L, 1L, 2L, 3L), site = c(1L, 1L, 2L, 3L)); ",
    "d <- dm::dm(k = k, p = p); d <- dm::dm_add_pk(d, p, pid); d <- dm::dm_add_fk(d, k, pid, p); ",
    "a <- data.frame(aid = 1:4, b_id = c(1L, 1L, 2L, 9L)); b <- data.frame(b_id = 1:2, label = c('x', 'y')); ",
    "sideview(d, a, b, run = FALSE) })")
  b <- sv_dm_open_app(expr)
  sv_dm_draw(b, "a", "b_id", "b", "b_id")
  # a second join, on other columns than the declared key between k and p
  sv_stk_click(b, ".sideview-card[data-card-name=\"k\"] .sideview-col-port[data-col-name=\"site\"]")
  Sys.sleep(0.2)
  sv_stk_click(b, ".sideview-card[data-card-name=\"p\"] .sideview-col-port[data-col-name=\"site\"]")
  expect_true(sv_wait_js(b, paste0(sv_dm_eng, ".pipeline.steps.length === 2"), timeout = 10))
  orphans <- "# a: some keys have no row in b; dm::dm_examine_constraints() will report it"
  left_out <- "# k ~ p: the declared key is used; the drawn join on (site) is left out"
  sv_dm_open_view(b)
  sv_dm_wait_code(b, orphans)
  code <- sv_dm_view(b)$code
  expect_true(all(c(orphans, left_out) %in% strsplit(code, "\n", fixed = TRUE)[[1]]))
  expect_true(grepl("dm::dm_add_fk(a, b_id, b)", code, fixed = TRUE))
  expect_false(grepl("dm::dm_add_fk(k, site", code, fixed = TRUE))
  # on screen, not only in the DOM
  expect_true(sv_js(b, paste0("(() => { const p = document.querySelector('.sideview-dm-panel .sideview-dm-pre'); ",
                              "const r = p.getBoundingClientRect(); return r.height > 0 && r.width > 0 && ",
                              "p.contains(document.elementFromPoint(r.left + 20, r.top + 10)); })()")))
  shot <- Sys.getenv("SV_DM_SHOT")
  if (nzchar(shot)) b$screenshot(paste0(shot, "-drawer.png"))
  sv_stk_click(b, "[data-sv-view-toggle]")
  expect_true(sv_wait_js(b, paste0(sv_dm_eng, ".view === 'list'"), timeout = 15))
  sv_dm_wait_code(b, left_out, sv_dm_section)
  expect_identical(sv_dm_view(b, sv_dm_section)$code, code)
  if (nzchar(shot)) {
    sv_js(b, sprintf("document.querySelector('%s').scrollIntoView({block: 'center'}); true", sv_dm_section))
    Sys.sleep(0.5)
    b$screenshot(paste0(shot, "-list.png"))
  }
  expect_identical(attr(b, "sv_errors")(), character())
})
