# The Rules block (E4): add, edit and remove validation rules from the Inspect tab and the list view.
# Real mouse input (Input$dispatchMouseEvent) and real keys (Input$dispatchKeyEvent) throughout.

sv_rules_fixture <- "adsl <- data.frame(
  USUBJID = sprintf('S-%02d', 1:6),
  SEX = c('F', 'M', 'F', 'Mlae', 'M', 'F'),
  AGE = c(34, 51, 999, 45, 29, 70),
  NOTE = c('a', 'b', '<img src=x onerror=window.__x=1>', 'c', 'd', 'e'),
  stringsAsFactors = FALSE)"

sv_rules_eng <- "document.querySelector('.sideview-container')._sideviewInstance"

sv_rules_key <- function(b, key, code, vk) {
  b$Input$dispatchKeyEvent(type = "rawKeyDown", key = key, code = code, windowsVirtualKeyCode = vk)
  b$Input$dispatchKeyEvent(type = "keyUp", key = key, code = code, windowsVirtualKeyCode = vk)
  Sys.sleep(0.2)
}

# Texts of the rule rows ("<rule text> | <count>") under `scope`.
sv_rules_rows <- function(b, scope) {
  as.character(unlist(sv_js(b, sprintf(
    "[...document.querySelectorAll('%s .sideview-rules-row')].map(r => r.querySelector('.sideview-rules-text').textContent + ' | ' + r.querySelector('.sideview-rules-count').textContent)",
    scope))))
}

sv_rules_adds <- function(b, scope) {
  as.character(unlist(sv_js(b, sprintf(
    "[...document.querySelectorAll('%s .sideview-rules-add button')].map(x => x.textContent)", scope))))
}

sv_rules_focus <- function(b) {
  sv_js(b, "(document.activeElement && document.activeElement.getAttribute('data-rules-focus')) || ''")
}

sv_rules_wait_rows <- function(b, scope, pattern, timeout = 30) {
  q <- as.character(jsonlite::toJSON(pattern, auto_unbox = TRUE))
  sv_wait_js(b, sprintf(
    "[...document.querySelectorAll('%s .sideview-rules-row')].some(r => new RegExp(%s).test(r.querySelector('.sideview-rules-text').textContent + ' | ' + r.querySelector('.sideview-rules-count').textContent))",
    scope, q), timeout = timeout)
}

sv_rules_save <- function(b) {
  sv_js(b, "(async () => {
    document.querySelectorAll('.sideview-toast').forEach(t => t.remove());
    document.querySelector('[data-action=\"save-workspace\"]').click();
    for (let i = 0; i < 60; i++) {
      await new Promise(r => setTimeout(r, 100));
      const t = [...document.querySelectorAll('.sideview-toast')].map(t => t.textContent).join(' | ');
      if (/Workspace saved to/.test(t)) return t;
    }
    return 'timeout';
  })()")
}

sv_rules_set <- function(st) {
  vapply(st$rules, function(r) paste(r$table, r$column, r$kind, sep = "/"), "")
}

test_that("rules are added, edited and removed in the inspector and the list view, and saved", {
  skip_if_no_browser()
  dir <- gsub("\\\\", "/", withr::local_tempdir())
  app <- sv_start_app(sprintf('{ setwd("%s"); %s; sideview(adsl, run = FALSE) }', dir, sv_rules_fixture))
  withr::defer(try(app$proc$kill(), silent = TRUE))
  b <- sv_open_page(app$url, width = 1500, height = 950)
  withr::defer(try(b$close(), silent = TRUE))
  insp <- "[data-pane=inspect]"

  # 1. inspect AGE: the Rules block offers all four kinds
  sv_stk_click(b, ".sideview-card [data-action=\"inspect-col\"][data-col-name=\"AGE\"]")
  expect_true(sv_wait_js(b, "getComputedStyle(document.querySelector('.sideview-drawer')).opacity === '1' && document.querySelector('.sideview-drawer').getAnimations().length === 0"))
  expect_true(sv_wait_js(b, sprintf("!!document.querySelector('%s .sideview-rules-add')", insp)))
  expect_identical(sv_rules_adds(b, insp), c("+ Range", "+ Allowed values", "+ No missing values", "+ Unique"))
  expect_identical(sv_js(b, sprintf("document.querySelector('%s .sideview-rules-empty').textContent", insp)),
                   "No rules yet.")

  # 2. + Range opens a labelled form prefilled with the observed min and max; focus moves into it
  sv_stk_click(b, sprintf("%s [data-rules-focus=\"add:range\"]", insp))
  expect_true(sv_wait_js(b, sprintf("!!document.querySelector('%s .sideview-rules-form')", insp)))
  expect_identical(sv_rules_focus(b), "form:left")
  form <- sv_js(b, sprintf("(() => { const f = document.querySelector('%s .sideview-rules-form');
    const l = f.querySelector('[data-rules-focus=\"form:left\"]'), r = f.querySelector('[data-rules-focus=\"form:right\"]');
    return { left: l.value, right: r.value, ll: l.closest('label').textContent, rl: r.closest('label').textContent,
             submit: f.querySelector('[data-rules-focus=\"form:submit\"]').textContent,
             cancel: f.querySelector('[data-rules-focus=\"form:cancel\"]').textContent }; })()", insp))
  expect_identical(c(form$left, form$right), c("29", "999"))
  expect_match(form$ll, "From")
  expect_match(form$rl, "To")
  expect_identical(c(form$submit, form$cancel), c("Add", "Cancel"))

  # type 150 into To and press Enter: the rule is added and its count arrives
  sv_stk_click(b, sprintf("%s [data-rules-focus=\"form:right\"]", insp))
  sv_js(b, "document.activeElement.select(); true")
  b$Input$insertText(text = "150")
  sv_rules_key(b, "Enter", "Enter", 13)
  expect_true(sv_rules_wait_rows(b, insp, "fails now: 1 row$"))
  expect_identical(sv_rules_rows(b, insp), "between 29 and 150 | fails now: 1 row")
  expect_false(sv_js(b, sprintf("!!document.querySelector('%s .sideview-rules-form')", insp)))
  expect_identical(sv_rules_focus(b), "edit:range")
  expect_true(sv_wait_js(b, paste0(sv_rules_eng, ".announceLog.indexOf('AGE between 29 and 150: fails now: 1 row') >= 0")))
  expect_false("+ Range" %in% sv_rules_adds(b, insp))
  labels <- unlist(sv_js(b, sprintf("[...document.querySelectorAll('%s .sideview-rules-row button')].map(x => x.getAttribute('aria-label'))", insp)))
  expect_identical(labels, c("Edit rule AGE between 29 and 150", "Remove rule AGE between 29 and 150"))

  # Remove it: + Range is offered again and has the focus
  sv_stk_click(b, sprintf("%s [data-rules-focus=\"remove:range\"]", insp))
  expect_true(sv_wait_js(b, sprintf("!document.querySelector('%s .sideview-rules-row')", insp)))
  expect_identical(sv_rules_focus(b), "add:range")
  expect_length(sv_js(b, paste0(sv_rules_eng, ".rules")), 0)

  # 3. + Unique adds at once (kept for the dropped-column check below)
  sv_stk_click(b, sprintf("%s [data-rules-focus=\"add:distinct\"]", insp))
  expect_true(sv_rules_wait_rows(b, insp, "^unique \\| fails now: 0 rows$"))

  # 4. SEX: no Range (a character column); Allowed values lists the values seen, Mlae is removed
  sv_js(b, sprintf("(() => { const s = document.querySelector('%s select[data-inspect=column]'); s.value = 'SEX';
    s.dispatchEvent(new Event('change', { bubbles: true })); return true; })()", insp))
  expect_true(sv_wait_js(b, sprintf("!!document.querySelector('%s .sideview-rules-add') && document.querySelector('%s .sideview-inspect-name').textContent === 'SEX'", insp, insp)))
  expect_identical(sv_rules_adds(b, insp), c("+ Allowed values", "+ No missing values", "+ Unique"))
  sv_stk_click(b, sprintf("%s [data-rules-focus=\"add:in_set\"]", insp))
  expect_true(sv_wait_js(b, sprintf("document.querySelectorAll('%s .sideview-rules-values li').length === 3", insp)))
  vals <- unlist(sv_js(b, sprintf("[...document.querySelectorAll('%s .sideview-rules-values li .sideview-rules-value')].map(x => x.textContent)", insp)))
  expect_identical(vals, c("F", "M", "Mlae"))
  expect_match(sv_js(b, sprintf("document.querySelector('%s .sideview-rules-form').textContent", insp)),
               "missing values fail this rule too", fixed = TRUE)
  expect_identical(sv_rules_focus(b), "form:typed")
  sv_stk_click(b, sprintf("%s button[aria-label=\"Remove Mlae from the allowed values\"]", insp))
  expect_true(sv_wait_js(b, sprintf("document.querySelectorAll('%s .sideview-rules-values li').length === 2", insp)))
  sv_stk_click(b, sprintf("%s [data-rules-focus=\"form:submit\"]", insp))
  expect_true(sv_rules_wait_rows(b, insp, "^one of: F, M \\| fails now: 1 row$"))
  expect_true(sv_wait_js(b, paste0(sv_rules_eng, ".announceLog.indexOf('SEX one of: F, M: fails now: 1 row') >= 0")))

  # Edit opens the form with Save; Escape cancels and gives the focus back to Edit
  sv_stk_click(b, sprintf("%s [data-rules-focus=\"edit:in_set\"]", insp))
  expect_true(sv_wait_js(b, sprintf("!!document.querySelector('%s .sideview-rules-form')", insp)))
  expect_identical(sv_js(b, sprintf("document.querySelector('%s [data-rules-focus=\"form:submit\"]').textContent", insp)), "Save")
  expect_identical(sv_js(b, sprintf("document.querySelectorAll('%s .sideview-rules-values li').length", insp)), 2L)
  sv_rules_key(b, "Escape", "Escape", 27)
  expect_false(sv_js(b, sprintf("!!document.querySelector('%s .sideview-rules-form')", insp)))
  expect_identical(sv_rules_focus(b), "edit:in_set")
  expect_false(sv_js(b, "document.querySelector('.sideview-drawer').classList.contains('collapsed')"))

  # 5. table text is never markup: NOTE's values are listed as text; Cancel returns the focus
  sv_js(b, sprintf("(() => { const s = document.querySelector('%s select[data-inspect=column]'); s.value = 'NOTE';
    s.dispatchEvent(new Event('change', { bubbles: true })); return true; })()", insp))
  expect_true(sv_wait_js(b, sprintf("!!document.querySelector('%s [data-rules-focus=\"add:in_set\"]') && document.querySelector('%s .sideview-inspect-name').textContent === 'NOTE'", insp, insp)))
  sv_stk_click(b, sprintf("%s [data-rules-focus=\"add:in_set\"]", insp))
  expect_true(sv_wait_js(b, sprintf("document.querySelectorAll('%s .sideview-rules-values li').length === 6", insp)))
  expect_identical(sv_js(b, sprintf("document.querySelectorAll('%s .sideview-rules img').length", insp)), 0L)
  expect_true(sv_js(b, "window.__x === undefined"))
  sv_stk_click(b, sprintf("%s [data-rules-focus=\"form:cancel\"]", insp))
  expect_false(sv_js(b, sprintf("!!document.querySelector('%s .sideview-rules-form')", insp)))
  expect_identical(sv_rules_focus(b), "add:in_set")

  # 6. a derived card's column has no rules
  derived <- sv_js(b, sprintf("(() => { const e = %s; const c = e.cardElByName('adsl'); c.dataset.derived = 'true';
    e.renderInspector(); const t = document.querySelector('%s .sideview-rules').textContent;
    delete c.dataset.derived; e.renderInspector(); return t; })()", sv_rules_eng, insp))
  expect_identical(derived, "Rules are for the original tables.")

  # 7. the list view shows the same block, with the same words and buttons
  sv_stk_click(b, "[data-sv-view-toggle]")
  expect_true(sv_wait_js(b, paste0(sv_rules_eng, ".view === 'list'")))
  lv <- ".sideview-listview"
  sv_stk_click(b, sprintf("%s button[aria-label=\"Inspect SEX\"]", lv))
  expect_true(sv_rules_wait_rows(b, lv, "^one of: F, M \\| fails now: 1 row$"))
  expect_identical(sv_rules_rows(b, lv), "one of: F, M | fails now: 1 row")
  expect_identical(sv_js(b, sprintf("document.querySelector('%s .sideview-rules-head').getAttribute('aria-level')", lv)), "4")
  expect_identical(sv_rules_adds(b, lv), c("+ No missing values", "+ Unique"))
  sv_stk_click(b, sprintf("%s [data-rules-focus=\"add:not_null\"]", lv))
  expect_true(sv_rules_wait_rows(b, lv, "^no missing values \\| fails now: 0 rows$"))
  # nothing to edit in "no missing values": the row has Remove only, and it has the focus
  expect_identical(sv_rules_focus(b), "remove:not_null")
  expect_false(sv_js(b, sprintf("!!document.querySelector('%s [data-rules-focus=\"edit:not_null\"]')", lv)))
  # the list view's Edit form works the same way
  sv_stk_click(b, sprintf("%s [data-rules-focus=\"edit:in_set\"]", lv))
  expect_true(sv_wait_js(b, sprintf("!!document.querySelector('%s .sideview-rules-form')", lv)))
  expect_identical(sv_rules_focus(b), "form:typed")
  sv_rules_key(b, "Escape", "Escape", 27)
  expect_identical(sv_rules_focus(b), "edit:in_set")
  expect_identical(sv_js(b, paste0(sv_rules_eng, ".view")), "list")

  # 8. back to the canvas (the view is saved too), then save the workspace: the three rules are in it
  sv_stk_click(b, "[data-sv-view-toggle]")
  expect_true(sv_wait_js(b, paste0(sv_rules_eng, ".view !== 'list'")))
  expect_match(sv_rules_save(b), "Workspace saved to .*sideview-workspace\\.json")
  path <- file.path(dir, "sideview-workspace.json")
  saved <- sv_load_state(path)
  expect_setequal(sv_rules_set(saved), c("adsl/AGE/distinct", "adsl/SEX/in_set", "adsl/SEX/not_null"))
  expect_length(attr(b, "sv_errors")(), 0)

  # 9. reopen with the same tables: the SEX rule is back, with its count
  app2 <- sv_start_app(sprintf('{ setwd("%s"); %s; sideview(adsl, state = "%s", run = FALSE) }', dir, sv_rules_fixture, path))
  withr::defer(try(app2$proc$kill(), silent = TRUE))
  g <- sv_open_page(app2$url, width = 1500, height = 950)
  withr::defer(try(g$close(), silent = TRUE))
  sv_stk_click(g, ".sideview-card [data-action=\"inspect-col\"][data-col-name=\"SEX\"]")
  expect_true(sv_rules_wait_rows(g, insp, "^one of: F, M \\| fails now: 1 row$"))
  # every rule row has its count (none still "checking...") before both rows are read
  expect_true(sv_wait_js(g, sprintf(
    "(() => { const r = [...document.querySelectorAll('%s .sideview-rules-row')]; return r.length === 2 && r.every(x => /fails now/.test(x.querySelector('.sideview-rules-count').textContent)); })()", insp), timeout = 30))
  expect_setequal(sv_rules_rows(g, insp), c("one of: F, M | fails now: 1 row", "no missing values | fails now: 0 rows"))
  expect_length(attr(g, "sv_errors")(), 0)

  # 10. reopen with AGE dropped and save again: the rule for the dropped column is still saved
  dir3 <- gsub("\\\\", "/", withr::local_tempdir())
  app3 <- sv_start_app(sprintf('{ setwd("%s"); %s; adsl <- adsl[, c("USUBJID", "SEX", "NOTE")]; sideview(adsl, state = "%s", run = FALSE) }',
                               dir3, sv_rules_fixture, path))
  withr::defer(try(app3$proc$kill(), silent = TRUE))
  h <- sv_open_page(app3$url, width = 1500, height = 950)
  withr::defer(try(h$close(), silent = TRUE))
  sv_stk_click(h, ".sideview-card [data-action=\"inspect-col\"][data-col-name=\"SEX\"]")
  expect_true(sv_rules_wait_rows(h, insp, "^one of: F, M"))
  expect_match(sv_rules_save(h), "Workspace saved to")
  resaved <- sv_load_state(file.path(dir3, "sideview-workspace.json"))
  expect_setequal(sv_rules_set(resaved), c("adsl/AGE/distinct", "adsl/SEX/in_set", "adsl/SEX/not_null"))
  expect_length(attr(h, "sv_errors")(), 0)
})

test_that("the widget counts rules in the browser", {
  skip_if_no_browser()
  testthat::skip_if_not(rmarkdown::pandoc_available(), "pandoc not available")
  env <- new.env()
  eval(parse(text = sv_rules_fixture), envir = env)
  file <- file.path(withr::local_tempdir(), "rules.html")
  suppressMessages(save_sideview(sideview_widget(env$adsl), file, selfcontained = TRUE))
  b <- sv_open_page(paste0("file:///", normalizePath(file, winslash = "/")), width = 1500, height = 950,
                    wait_for = "!!document.querySelector('.sideview-card .sideview-col-port')")
  withr::defer(try(b$close(), silent = TRUE))
  insp <- "[data-pane=inspect]"
  sv_stk_click(b, ".sideview-card [data-action=\"inspect-col\"][data-col-name=\"SEX\"]")
  expect_true(sv_wait_js(b, "getComputedStyle(document.querySelector('.sideview-drawer')).opacity === '1' && document.querySelector('.sideview-drawer').getAnimations().length === 0"))
  sv_stk_click(b, sprintf("%s [data-rules-focus=\"add:in_set\"]", insp))
  expect_true(sv_wait_js(b, sprintf("document.querySelectorAll('%s .sideview-rules-values li').length === 3", insp)))
  sv_stk_click(b, sprintf("%s button[aria-label=\"Remove Mlae from the allowed values\"]", insp))
  # type a value that is not in the data; Enter in the box adds it to the list
  sv_stk_click(b, sprintf("%s [data-rules-focus=\"form:typed\"]", insp))
  b$Input$insertText(text = "U")
  sv_rules_key(b, "Enter", "Enter", 13)
  expect_true(sv_wait_js(b, sprintf("document.querySelectorAll('%s .sideview-rules-values li').length === 3", insp)))
  expect_identical(sv_rules_focus(b), "form:typed")
  sv_rules_key(b, "Enter", "Enter", 13)
  expect_true(sv_rules_wait_rows(b, insp, "^one of: F, M, U \\| fails now: 1 row$"))
  expect_length(attr(b, "sv_errors")(), 0)
})
