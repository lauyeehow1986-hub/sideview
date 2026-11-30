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
