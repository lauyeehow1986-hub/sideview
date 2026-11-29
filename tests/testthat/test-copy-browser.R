# The drawer's Copy button in a real browser. A frame that is not allowed to write
# the clipboard (as a gadget in a viewer frame can be) rejects writeText() with
# Chrome's own permissions-policy error: nothing is faked in the blocked cases.

# Put the gadget in a frame with clipboard-write switched off, build one join, and
# record what each copy command would put on the clipboard. `d`/`w` are the frame's.
sv_copy_frame <- function(b, url, autoclear, allow = "clipboard-write 'none'") {
  sv_navigate(b, url)
  sv_js(b, sprintf("(() => {
    document.body.innerHTML = '';
    document.body.style.margin = '0';
    const f = document.createElement('iframe');
    f.id = 'sv-frame'; f.allow = \"%s\";
    f.style.cssText = 'position:fixed;left:0;top:0;width:1400px;height:900px;border:0';
    f.src = '%s';
    document.body.appendChild(f);
  })()", allow, url))
  expect_true(sv_wait_js(b, "(() => { const w = document.getElementById('sv-frame').contentWindow;
    return w.sideviewInitialized === true; })()", timeout = 60))
  sv_js(b, sprintf("(() => {
    const w = document.getElementById('sv-frame').contentWindow, d = w.document, e = w._sideviewInstance;
    e.addConnection({ fromTable: 'patients', fromCol: 'patient_id', toTable: 'visits', toCol: 'patient_id' });
    d.querySelector('.sideview-drawer').classList.remove('collapsed');
    d.querySelector('.sideview-autoclear-toggle').checked = %s;
    w.copied = [];
    d.addEventListener('copy', () => {
      const a = d.activeElement;
      w.copied.push(a && a.value !== undefined ? a.value.slice(a.selectionStart, a.selectionEnd) : String(w.getSelection()));
    });
  })()", tolower(as.character(autoclear))))
  Sys.sleep(0.6)  # drawer transition
}

sv_frame_js <- function(b, body) {
  sv_js(b, sprintf("(() => { const w = document.getElementById('sv-frame').contentWindow, d = w.document,
    e = w._sideviewInstance, btn = d.querySelector('[data-action=\"copy-code\"]'); %s })()", body))
}

sv_click_copy <- function(b) {
  p <- sv_frame_js(b, "const r = btn.getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2 };")
  for (type in c("mousePressed", "mouseReleased")) {
    b$Input$dispatchMouseEvent(type = type, x = p$x, y = p$y, button = "left", clickCount = 1)
  }
  Sys.sleep(0.5)
}

sv_copy_state <- function(b) {
  sv_frame_js(b, "return { copied: w.copied, label: btn.textContent, joins: e.connections.length,
    focus: d.activeElement === btn, buffers: d.querySelectorAll('.sideview-copy-buffer').length,
    toasts: [...d.querySelectorAll('.sideview-toast')].map(t => t.textContent),
    alerts: [...d.querySelectorAll('.sideview-toast[role=\"alert\"]')].map(t => t.textContent),
    spoken: e.announceLog.slice() };")
}

test_that("Copy still copies when the frame blocks the clipboard API", {
  skip_if_no_browser()
  app <- sv_start_app()
  withr::defer(app$proc$kill())
  b <- sv_open_page(app$url)
  withr::defer(try(b$close(), silent = TRUE))
  sv_copy_frame(b, app$url, autoclear = FALSE)

  # The premise: this frame really is refused.
  expect_identical(sv_js(b, "document.getElementById('sv-frame').contentWindow.navigator.clipboard
    .writeText('x').then(() => 'allowed', x => x.name)"), "NotAllowedError")

  code <- sv_frame_js(b, "return e.generatedCode;")
  expect_match(code, "left_join")
  sv_click_copy(b)
  s <- sv_copy_state(b)
  expect_identical(unlist(s$copied), code)
  expect_identical(s$label, "Copied!")
  expect_true("Code copied." %in% unlist(s$spoken))
  expect_equal(s$joins, 1)
  expect_true(s$focus)
  expect_equal(s$buffers, 0)
})

test_that("a failed copy says so and keeps the pipeline", {
  skip_if_no_browser()
  app <- sv_start_app()
  withr::defer(app$proc$kill())
  b <- sv_open_page(app$url)
  withr::defer(try(b$close(), silent = TRUE))
  sv_copy_frame(b, app$url, autoclear = TRUE)
  sv_frame_js(b, "d.execCommand = () => false; return true;")  # the fallback fails too

  sv_click_copy(b)
  s <- sv_copy_state(b)
  expect_identical(s$label, "Copy")
  expect_equal(s$joins, 1)  # auto-clear must not run
  expect_match(unlist(s$alerts), "Copy failed", all = FALSE)
  expect_false(any(grepl("copied", c(unlist(s$toasts), unlist(s$spoken)), ignore.case = TRUE)))
  expect_equal(s$buffers, 0)
})

test_that("auto-clear still runs after a copy that worked", {
  skip_if_no_browser()
  app <- sv_start_app()
  withr::defer(app$proc$kill())
  b <- sv_open_page(app$url)
  withr::defer(try(b$close(), silent = TRUE))
  sv_copy_frame(b, app$url, autoclear = TRUE)
  code <- sv_frame_js(b, "return e.generatedCode;")

  sv_click_copy(b)
  s <- sv_copy_state(b)
  expect_identical(unlist(s$copied), code)
  expect_equal(s$joins, 0)
  expect_match(unlist(s$toasts), "operations cleared", all = FALSE)
})

test_that("Copy works where the clipboard API is allowed", {
  skip_if_no_browser()
  app <- sv_start_app()
  withr::defer(app$proc$kill())
  b <- sv_open_page(app$url)
  withr::defer(try(b$close(), silent = TRUE))
  sv_copy_frame(b, app$url, autoclear = FALSE, allow = "clipboard-write")

  sv_click_copy(b)
  s <- sv_copy_state(b)
  expect_identical(s$label, "Copied!")
  expect_equal(s$joins, 1)
  expect_equal(length(s$alerts), 0)
})

test_that("a disabled button in the list view looks disabled", {
  skip_if_no_browser()
  app <- sv_start_app()
  withr::defer(app$proc$kill())
  b <- sv_open_page(app$url)
  withr::defer(try(b$close(), silent = TRUE))
  sv_js(b, "window._sideviewInstance.setView('list')")
  expect_true(sv_wait_js(b, "!!document.querySelector('.sideview-lv-actions .sideview-btn:disabled')"))
  look <- sv_js(b, "(() => {
    const off = [...document.querySelectorAll('.sideview-lv-actions .sideview-btn')]
      .find(x => x.textContent === 'Add join step');
    const css = getComputedStyle(off);
    return { disabled: off.disabled, opacity: Number(css.opacity), cursor: css.cursor };
  })()")
  expect_true(look$disabled)
  expect_lt(look$opacity, 1)
  expect_identical(look$cursor, "not-allowed")
})
