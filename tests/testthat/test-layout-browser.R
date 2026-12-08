# Real-browser layout & interaction regression tests (headless Chrome).
# These cover what the mock-DOM suite cannot: geometry, overlap, sticky
# headers, connector alignment and real event handling.

.sv_browser <- new.env()

sv_shared_page <- function() {
  skip_if_no_browser()
  if (is.null(.sv_browser$page)) {
    .sv_browser$app <- sv_start_app()
    .sv_browser$page <- sv_open_page(.sv_browser$app$url)
    withr::defer({
      try(.sv_browser$page$close(), silent = TRUE)
      try(.sv_browser$app$proc$kill(), silent = TRUE)
      .sv_browser$page <- NULL
    }, envir = testthat::teardown_env())
  }
  b <- .sv_browser$page
  sv_set_viewport(b, 1400, 900)
  b
}

rect_overlap <- function(a, b) {
  if (is.null(a) || is.null(b)) return(FALSE)
  a$left < b$right && b$left < a$right && a$top < b$bottom && b$top < a$bottom
}

test_that("engine initialises without JavaScript errors", {
  b <- sv_shared_page()
  expect_true(attr(b, "sv_ready"))
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("cards have a sensible width and show several columns", {
  b <- sv_shared_page()
  info <- sv_js(b, sprintf("(() => {
    const c = %s; const r = c.getBoundingClientRect();
    const ths = [...c.querySelectorAll('thead th')];
    const visible = ths.filter(t => t.getBoundingClientRect().right <= r.right + 1).length;
    return { width: r.width, visible: visible, total: ths.length };
  })()", sv_card_js("patients")))
  expect_gt(info$width, 300)
  expect_lt(info$width, 1000)
  expect_gte(info$visible, 3)
})

sv_launch_layout <- function(b) {
  sv_js(b, "(() => {
    const c = document.querySelector('.sideview-container').getBoundingClientRect();
    const box = s => [...document.querySelectorAll(s)].map(e => e.getBoundingClientRect())
      .filter(r => r.width && r.height && r.top - c.top < c.height / 3).map(r => r.bottom);
    const chrome = Math.max(0, ...box('.sideview-toolbar'), ...box('.sideview-palette'));
    const cards = [...document.querySelectorAll('.sideview-card')].map(e => e.getBoundingClientRect().toJSON());
    const code = document.querySelector('.sideview-code-text').closest('pre').textContent;
    return { chrome: chrome, cards: cards, code: code, vw: innerWidth,
             scale: window._sideviewInstance.panzoom.getScale(),
             auto: document.querySelectorAll('[data-auto-place]').length };
  })()")
}

sv_expect_tidy_launch <- function(r, label) {
  n <- length(r$cards)
  expect_gte(n, 3)
  for (i in seq_len(n - 1)) for (j in (i + 1):n) {
    expect_false(rect_overlap(r$cards[[i]], r$cards[[j]]), info = paste(label, "cards", i, j))
  }
  for (cd in r$cards) {
    expect_gte(cd$top, r$chrome, label = paste(label, "card top below chrome"))
    # Overflow is vertical only: no sideways panning needed to see a card.
    expect_lte(cd$right, r$vw + 1, label = paste(label, "card right edge inside window"))
  }
  expect_gte(r$scale, 0.5 - 1e-6)
  expect_lte(r$scale, 1 + 1e-6)
  expect_equal(r$auto, 0)
  # htmltools must not indent the server-rendered placeholder inside <pre>.
  expect_identical(r$code, "# Connect two columns to generate pipeline code")
}

test_that("cards are laid out without overlap below the chrome on launch", {
  b <- sv_shared_page()
  sv_expect_tidy_launch(sv_launch_layout(b), "1400x900")

  # A narrow window, as in the RStudio Viewer pane: the toolbar wraps.
  nb <- sv_open_page(.sv_browser$app$url, 420, 700)
  on.exit(try(nb$close(), silent = TRUE), add = TRUE)
  expect_true(attr(nb, "sv_ready"))
  sv_expect_tidy_launch(sv_launch_layout(nb), "420x700")
})

test_that("Fit and Arrange keep every card visible and apart", {
  b <- sv_shared_page()
  r <- sv_js(b, "(async () => {
    const sleep = ms => new Promise(r => setTimeout(r, ms));
    const cards = [...document.querySelectorAll('.sideview-card')];
    const saved = cards.map(c => [c.style.left, c.style.top]);
    const pz = window._sideviewInstance.panzoom;
    const savedPz = [pz.getScale(), pz.getPan()];
    cards[1].style.left = '3000px'; cards[1].style.top = '2000px';
    document.querySelector('[data-action=\"fit-all\"]').click(); await sleep(200);
    const inView = () => cards.every(c => { const r = c.getBoundingClientRect(); return r.left >= 0 && r.top >= 0 && r.right <= innerWidth + 1 && r.bottom <= innerHeight + 1; });
    const fit = inView();
    document.querySelector('[data-action=\"arrange-cards\"]').click(); await sleep(200);
    const rects = cards.map(c => c.getBoundingClientRect().toJSON());
    cards.forEach((c, i) => { c.style.left = saved[i][0]; c.style.top = saved[i][1]; });
    pz.zoom(savedPz[0]); pz.pan(savedPz[1].x, savedPz[1].y);
    return { fit: fit, rects: rects };
  })()")
  expect_true(r$fit)
  n <- length(r$rects)
  for (i in seq_len(n - 1)) for (j in (i + 1):n) {
    expect_false(rect_overlap(r$rects[[i]], r$rects[[j]]), info = paste("arranged", i, j))
  }
})

test_that("icons render as inline SVG with no emoji or glyph text", {
  b <- sv_shared_page()
  r <- sv_js(b, "(() => {
    const root = document.querySelector('.sideview-container');
    const slots = [...root.querySelectorAll('[data-sv-icon]')];
    const empty = slots.filter(el => !el.querySelector('svg.sv-icon')).map(el => el.dataset.svIcon);
    const btns = [...root.querySelectorAll('button, .sideview-ai-icon')];
    const glyphs = btns.map(el => el.textContent).filter(t => /[^\\x00-\\x7F]/.test(t));
    const unlabeled = [...root.querySelectorAll('.sideview-icon-btn, .sideview-th-btn')]
      .filter(el => !el.getAttribute('aria-label')).length;
    const svg = root.querySelector('.sideview-th-btn svg.sv-icon').getBoundingClientRect();
    return { slots: slots.length, empty: empty, glyphs: glyphs, unlabeled: unlabeled, w: svg.width };
  })()")
  expect_gt(r$slots, 10)
  expect_length(r$empty, 0)
  expect_length(r$glyphs, 0)
  expect_equal(r$unlabeled, 0)
  expect_gt(r$w, 6)
})

test_that("sort and card toggles swap their SVG icon", {
  b <- sv_shared_page()
  r <- sv_js(b, sprintf("(async () => {
    const c = %s;
    const sb = c.querySelector('[data-action=\"sort-col\"][data-col-name=\"value\"]');
    sb.click(); await new Promise(r => setTimeout(r, 400)); const a = sb.dataset.svIcon;
    sb.click(); await new Promise(r => setTimeout(r, 400)); const d = sb.dataset.svIcon;
    sb.click(); await new Promise(r => setTimeout(r, 400)); const n = sb.dataset.svIcon;
    const mb = c.querySelector('[data-action=\"minimize-card\"]');
    mb.click(); const m1 = mb.dataset.svIcon; mb.click(); const m2 = mb.dataset.svIcon;
    return [a, d, n, m1, m2, !!sb.querySelector('svg'), !!mb.querySelector('svg')];
  })()", sv_card_js("labs")))
  expect_equal(unlist(r[1:5]), c("sortAsc", "sortDesc", "sort", "plus", "minus"))
  expect_true(isTRUE(r[[6]]) && isTRUE(r[[7]]))
})

test_that("chrome elements do not overlap at common window sizes", {
  b <- sv_shared_page()
  for (sz in list(c(1400, 900), c(1024, 700), c(560, 520))) {
    sv_set_viewport(b, sz[1], sz[2])
    rects <- sv_js(b, "(() => {
      const r = s => { const e = document.querySelector(s); if (!e || getComputedStyle(e).display === 'none' || getComputedStyle(e).visibility === 'hidden') return null; const x = e.getBoundingClientRect(); return x.width && x.height ? x.toJSON() : null; };
      return { toolbar: r('.sideview-toolbar'), palette: r('.sideview-palette'), ai: r('.sideview-ai-bar'), vw: innerWidth, vh: innerHeight };
    })()")
    label <- paste(sz, collapse = "x")
    expect_false(rect_overlap(rects$toolbar, rects$palette), info = paste("toolbar/palette", label))
    expect_false(rect_overlap(rects$toolbar, rects$ai), info = paste("toolbar/ai", label))
    for (nm in c("toolbar", "palette", "ai")) {
      r <- rects[[nm]]
      if (is.null(r)) next
      expect_true(r$left >= 0 && r$right <= rects$vw + 1 && r$bottom <= rects$vh + 1,
                  info = paste(nm, "inside window", label))
    }
  }
  sv_set_viewport(b, 1400, 900)
})

test_that("open drawer does not cover the toolbar and fits the window", {
  b <- sv_shared_page()
  for (sz in list(c(1400, 900), c(1024, 700), c(560, 520))) {
    sv_set_viewport(b, sz[1], sz[2])
    r <- sv_js(b, "(async () => {
      const d = document.querySelector('.sideview-drawer');
      if (d.classList.contains('collapsed')) document.querySelector('[data-action=\"toggle-drawer\"]').click();
      await new Promise(r => setTimeout(r, 400));
      const out = { drawer: d.getBoundingClientRect().toJSON(), toolbar: document.querySelector('.sideview-toolbar').getBoundingClientRect().toJSON(), vw: innerWidth, vh: innerHeight, scrollW: d.querySelector('.sideview-drawer-tabs').scrollWidth, clientW: d.querySelector('.sideview-drawer-tabs').clientWidth };
      document.querySelector('[data-action=\"toggle-drawer\"]').click();
      await new Promise(r => setTimeout(r, 300));
      return out;
    })()")
    label <- paste(sz, collapse = "x")
    expect_false(rect_overlap(r$drawer, r$toolbar), info = paste("drawer/toolbar", label))
    expect_true(r$drawer$bottom <= r$vh + 1 && r$drawer$right <= r$vw + 1, info = paste("drawer inside", label))
    expect_lte(r$scrollW, r$clientW + 1, label = paste("drawer tabs not clipped", label))
  }
  sv_set_viewport(b, 1400, 900)
})

test_that("column headers stay sticky while the card body scrolls", {
  b <- sv_shared_page()
  r <- sv_js(b, sprintf("(async () => {
    const c = %s; const body = c.querySelector('.sideview-card-body');
    body.scrollTop = 2000; body.dispatchEvent(new Event('scroll'));
    await new Promise(r => setTimeout(r, 200));
    const out = { th: c.querySelector('thead th').getBoundingClientRect().top, body: body.getBoundingClientRect().top, scrolled: body.scrollTop };
    body.scrollTop = 0; body.dispatchEvent(new Event('scroll'));
    return out;
  })()", sv_card_js("labs")))
  expect_gt(r$scrolled, 0)
  expect_lt(abs(r$th - r$body), 3)
})

test_that("zoom label tracks the canvas scale", {
  b <- sv_shared_page()
  r <- sv_js(b, "(async () => {
    const zin = document.querySelector('[data-action=\"zoom-in\"]');
    const before = document.querySelector('[data-action=\"zoom-reset\"]').textContent.trim();
    zin.click(); await new Promise(r => setTimeout(r, 300));
    const label = document.querySelector('[data-action=\"zoom-reset\"]').textContent.trim();
    document.querySelector('[data-action=\"zoom-reset\"]').click(); await new Promise(r => setTimeout(r, 300));
    return { before: before, label: label, after: document.querySelector('[data-action=\"zoom-reset\"]').textContent.trim() };
  })()")
  # the label follows the scale (the fit scale at start depends on the toolbar's size, so it is not fixed)
  expect_false(identical(r$label, r$before))
  expect_equal(r$after, "100%")
})

test_that("click-to-connect creates exactly one join per pair (no phantom draft)", {
  b <- sv_shared_page()
  r <- sv_js(b, sprintf("(async () => {
    const sleep = ms => new Promise(r => setTimeout(r, ms));
    const port = (card, col) => card.querySelector('.sideview-col-port[data-col-name=\"' + col + '\"]');
    const fire = el => { const x = el.getBoundingClientRect(); ['pointerdown','mousedown','pointerup','mouseup','click'].forEach(t => el.dispatchEvent(new MouseEvent(t, {bubbles: true, button: 0, clientX: x.x + 2, clientY: x.y + 2}))); };
    const pat = %s, labs = %s, vis = %s;
    fire(port(pat, 'patient_id')); await sleep(150); fire(port(labs, 'patient_id')); await sleep(400);
    fire(port(vis, 'pid')); await sleep(150); fire(port(pat, 'patient_id')); await sleep(400);
    const n = document.querySelectorAll('.sideview-connector-path:not(.sideview-connector-draft)').length;
    const drafting = !!document.querySelector('.sideview-connector-draft[d]:not([d=\"\"])');
    document.querySelector('[data-action=\"clear-operation\"]').click(); await sleep(300);
    return { n: n, drafting: drafting };
  })()", sv_card_js("patients"), sv_card_js("labs"), sv_card_js("visits")))
  expect_equal(r$n, 2)
  expect_false(r$drafting)
})

test_that("real mouse clicks connect ports through the draft and existing splines", {
  b <- sv_shared_page()
  centre <- function(card, col) sv_js(b, sprintf("(() => {
    const r = %s.querySelector('.sideview-col-port[data-col-name=\"%s\"]').getBoundingClientRect();
    return { x: r.x + r.width / 2, y: r.y + r.height / 2 };
  })()", sv_card_js(card), col))
  mouse <- function(type, p) {
    b$Input$dispatchMouseEvent(type = type, x = p$x, y = p$y, button = "left",
                               clickCount = if (type == "mouseMoved") 0 else 1)
  }
  click <- function(p) { mouse("mouseMoved", p); mouse("mousePressed", p); mouse("mouseReleased", p) }
  glide <- function(from, to) {
    for (t in seq(0.2, 1, by = 0.2)) {
      mouse("mouseMoved", list(x = from$x + (to$x - from$x) * t, y = from$y + (to$y - from$y) * t))
    }
  }
  n_links <- function() sv_js(b, "document.querySelectorAll('.sideview-connector-path:not(.sideview-connector-draft):not(.sideview-spline-suggested)').length")

  p1 <- centre("patients", "patient_id")
  p2 <- centre("labs", "patient_id")
  click(p1)
  glide(p1, p2) # the draft end now sits under the cursor, on top of p2
  click(p2)
  Sys.sleep(0.3)
  expect_equal(n_links(), 1)

  # Clicking a port where a spline ends starts a new link instead of deleting it
  click(p1)
  Sys.sleep(0.2)
  expect_equal(n_links(), 1)
  expect_equal(sv_js(b, "window._sideviewInstance.activePort && window._sideviewInstance.activePort.colName"), "patient_id")
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Escape", code = "Escape", windowsVirtualKeyCode = 27)

  # Where the spline crosses a card, the card gets the click; over empty canvas
  # the spline is clickable and disconnects. Move visits out of the way and
  # labs right so the spline spans empty canvas too.
  saved <- sv_js(b, "(() => {
    const eng = window._sideviewInstance, card = n => document.querySelector('.sideview-card[data-card-name=\"' + n + '\"]');
    const saved = ['visits', 'labs'].map(n => ({ n, left: card(n).style.left, top: card(n).style.top }));
    card('visits').style.top = '600px';
    card('labs').style.left = (parseFloat(card('labs').style.left) + 150) + 'px';
    eng.updateConnectors();
    return saved;
  })()")
  on.exit(sv_js(b, sprintf("(() => { const s = %s;
    s.forEach(x => { const c = document.querySelector('.sideview-card[data-card-name=\"' + x.n + '\"]');
      c.style.left = x.left; c.style.top = x.top; });
    window._sideviewInstance.updateConnectors(); return true; })()", jsonlite::toJSON(saved, auto_unbox = TRUE))), add = TRUE)
  pts <- sv_js(b, "(() => {
    const path = document.querySelector('.sideview-connector-path:not(.sideview-connector-draft)');
    const m = path.getScreenCTM(), len = path.getTotalLength(), out = { card: [], canvas: [] };
    for (let i = 1; i < 60; i++) {
      const sp = path.getPointAtLength(len * i / 60), p = new DOMPoint(sp.x, sp.y).matrixTransform(m);
      const below = document.elementsFromPoint(p.x, p.y).find(el => !el.closest('svg'));
      if (!below) continue;
      const top = document.elementFromPoint(p.x, p.y);
      const pt = { x: p.x, y: p.y, top_in_card: !!top.closest('.sideview-card') };
      if (below.closest('.sideview-card')) {
        if (!below.closest('button, [data-action], .sideview-col-port, .sideview-col-resizer')) out.card.push(pt);
      } else if (below.closest('.sideview-canvas')) out.canvas.push(pt);
    }
    return out;
  })()")
  expect_gt(length(pts$card), 0)
  expect_true(all(vapply(pts$card, function(p) isTRUE(p$top_in_card), TRUE)))
  click(pts$card[[ceiling(length(pts$card) / 2)]])
  Sys.sleep(0.2)
  expect_equal(n_links(), 1)
  expect_gt(length(pts$canvas), 0)
  click(pts$canvas[[ceiling(length(pts$canvas) / 2)]])
  Sys.sleep(0.2)
  expect_equal(n_links(), 0)
  expect_equal(sv_js(b, "document.querySelectorAll('.sideview-connector-hit').length"), 0)
  # With nothing connected there is no code: the placeholder is display text only
  Sys.sleep(0.3)
  expect_identical(sv_js(b, "window._sideviewInstance.generatedCode"), "")
  sv_js(b, "(async () => { document.querySelector('[data-action=\"clear-operation\"]').click(); await new Promise(r => setTimeout(r, 300)); return true; })()")
})

test_that("connector endpoints sit on their ports after zoom and scroll", {
  b <- sv_shared_page()
  r <- sv_js(b, sprintf("(async () => {
    const sleep = ms => new Promise(r => setTimeout(r, ms));
    const pat = %s, labs = %s;
    const p1 = pat.querySelector('.sideview-col-port[data-col-name=\"patient_id\"]');
    const p2 = labs.querySelector('.sideview-col-port[data-col-name=\"patient_id\"]');
    const fire = el => { const x = el.getBoundingClientRect(); ['pointerdown','mousedown','pointerup','mouseup','click'].forEach(t => el.dispatchEvent(new MouseEvent(t, {bubbles: true, button: 0, clientX: x.x + 2, clientY: x.y + 2}))); };
    fire(p1); await sleep(150); fire(p2); await sleep(300);
    document.querySelector('[data-action=\"zoom-in\"]').click(); await sleep(300);
    labs.querySelector('.sideview-card-body').scrollTop = 600; labs.querySelector('.sideview-card-body').dispatchEvent(new Event('scroll'));
    await sleep(300);
    const path = document.querySelector('.sideview-connector-path:not(.sideview-connector-draft)');
    const len = path.getTotalLength();
    const svg = path.ownerSVGElement; const m = path.getScreenCTM();
    const pt = p => { const q = svg.createSVGPoint(); q.x = p.x; q.y = p.y; return q.matrixTransform(m); };
    const a = pt(path.getPointAtLength(0)), z = pt(path.getPointAtLength(len));
    const c = el => { const x = el.getBoundingClientRect(); return { x: x.x + x.width / 2, y: x.y + x.height / 2 }; };
    const c1 = c(p1), c2 = c(p2);
    const d = (u, v) => Math.hypot(u.x - v.x, u.y - v.y);
    const out = { start: Math.min(d(a, c1), d(a, c2)), end: Math.min(d(z, c1), d(z, c2)) };
    document.querySelector('[data-action=\"zoom-reset\"]').click();
    document.querySelector('[data-action=\"clear-operation\"]').click(); await sleep(300);
    return out;
  })()", sv_card_js("patients"), sv_card_js("labs")))
  expect_lt(r$start, 6)
  expect_lt(r$end, 6)
})

test_that("maximized card fits inside the window", {
  b <- sv_shared_page()
  r <- sv_js(b, sprintf("(async () => {
    const c = %s; const btn = c.querySelector('[data-action=\"maximize-card\"]');
    btn.click(); await new Promise(r => setTimeout(r, 400));
    const x = c.getBoundingClientRect().toJSON();
    btn.click(); await new Promise(r => setTimeout(r, 300));
    return { r: x, vw: innerWidth, vh: innerHeight, after: c.getBoundingClientRect().width };
  })()", sv_card_js("patients")))
  expect_gte(r$r$left, 0)
  expect_gte(r$r$top, 0)
  expect_lte(r$r$right, r$vw + 1)
  expect_lte(r$r$bottom, r$vh + 1)
  expect_gt(r$r$width, r$vw * 0.6)
  expect_lt(r$after, 1000)
})

test_that("sort uses the full data, not just the HTML preview", {
  b <- sv_shared_page()
  r <- sv_js(b, sprintf("(async () => {
    const c = %s; c.querySelector('[data-action=\"sort-col\"][data-col-name=\"value\"]').click();
    await new Promise(r => setTimeout(r, 1500));
    const cells = [...c.querySelectorAll('tbody tr[data-row-index]')].slice(0, 3).map(r => r.cells[2].textContent.trim());
    c.querySelector('[data-action=\"sort-col\"][data-col-name=\"value\"]').click();
    c.querySelector('[data-action=\"sort-col\"][data-col-name=\"value\"]').click();
    await new Promise(r => setTimeout(r, 800));
    return cells;
  })()", sv_card_js("labs")))
  env <- new.env()
  eval(parse(text = sv_fixture_code), envir = env)
  expect_equal(as.numeric(unlist(r)), head(sort(env$labs$value), 3))
})

test_that("discrepancy summary reports numeric fuzzy counts", {
  b <- sv_shared_page()
  r <- sv_js(b, sprintf("(async () => {
    const sleep = ms => new Promise(r => setTimeout(r, ms));
    const fire = el => { const x = el.getBoundingClientRect(); ['pointerdown','mousedown','pointerup','mouseup','click'].forEach(t => el.dispatchEvent(new MouseEvent(t, {bubbles: true, button: 0, clientX: x.x + 2, clientY: x.y + 2}))); };
    const vis = %s, pat = %s;
    fire(vis.querySelector('.sideview-col-port[data-col-name=\"pid\"]')); await sleep(150);
    fire(pat.querySelector('.sideview-col-port[data-col-name=\"patient_id\"]')); await sleep(400);
    document.querySelector('[data-tab=\"discrepancy\"]').click(); await sleep(2000);
    const t = document.querySelector('.sideview-discrepancy-pane').innerText;
    document.querySelector('[data-action=\"clear-operation\"]').click(); await sleep(300);
    return t;
  })()", sv_card_js("visits"), sv_card_js("patients")))
  expect_false(grepl("undefined", r))
  expect_match(r, "[1-9][0-9]* fuzzy")
})

# --- Pipeline drawer (#15/#16) -------------------------------------------------

sv_pipeline_helpers_js <- "
  const sleep = ms => new Promise(r => setTimeout(r, ms));
  const sv = window._sideviewInstance;
  const q = s => document.querySelector(s);
  const fire = el => { const x = el.getBoundingClientRect(); ['pointerdown','mousedown','pointerup','mouseup','click'].forEach(t => el.dispatchEvent(new MouseEvent(t, {bubbles: true, button: 0, clientX: x.x + 2, clientY: x.y + 2}))); };
  const setVal = (el, v) => { el.value = v; el.dispatchEvent(new Event('input', {bubbles: true})); el.dispatchEvent(new Event('change', {bubbles: true})); };
  const steps = () => document.querySelectorAll('.sideview-step-list li.sideview-step').length;
  const badge = () => (q('[data-action=\"toggle-drawer\"] .sideview-step-badge') || {}).textContent || '';
  const tab = name => { q('.sideview-drawer-tabs [data-tab=\"' + name + '\"]').click(); };
"

test_that("each drawer tab shows only its own pane and builders render forms", {
  b <- sv_shared_page()
  r <- sv_js(b, paste0("(async () => {", sv_pipeline_helpers_js, "
    const tabs = [...document.querySelectorAll('.sideview-drawer-tabs [data-tab]')].map(t => t.dataset.tab);
    const out = {};
    for (const t of tabs) {
      tab(t); await sleep(30);
      const shown = [...document.querySelectorAll('.sideview-drawer-content > .sideview-tab-pane')]
        .filter(p => getComputedStyle(p).display !== 'none').map(p => p.dataset.pane || p.className);
      const sel = q('.sideview-drawer-tabs [data-tab=\"' + t + '\"]').getAttribute('aria-selected');
      const form = !!q('.sideview-drawer-content > [data-pane=\"' + t + '\"] [data-builder-action=\"submit\"]');
      out[t] = { shown: shown, selected: sel, form: form };
    }
    tab('pipeline');
    return { tabs: tabs, panes: out };
  })()"))
  expect_setequal(unlist(r$tabs), c("pipeline", "filter", "arrange", "mutate", "recode",
                                    "summarise", "stack", "compare", "inspect", "discrepancy", "chat"))
  for (t in unlist(r$tabs)) {
    p <- r$panes[[t]]
    expect_length(p$shown, 1)
    expect_match(p$shown[[1]], t, info = t)
    expect_identical(p$selected, "true", info = t)
    expect_identical(p$form, t %in% c("filter", "arrange", "mutate", "recode", "summarise"), info = t)
  }
})

test_that("header sort, header filter and a join compose into one runnable script", {
  b <- sv_shared_page()
  r <- sv_js(b, sprintf(paste0("(async () => {", sv_pipeline_helpers_js, "
    const pat = %s, labs = %s;
    const drawer = q('.sideview-drawer');
    const wasCollapsed = drawer.classList.contains('collapsed');
    labs.querySelector('[data-action=\"sort-col\"][data-col-name=\"value\"]').click(); await sleep(600);
    pat.querySelector('[data-action=\"filter-col\"][data-col-name=\"age\"]').click(); await sleep(200);
    const pop = q('.sideview-filter-popover');
    setVal(pop.querySelector('.sideview-filter-select'), 'gt');
    setVal(pop.querySelector('.sideview-filter-input'), '50');
    pop.querySelector('.sideview-filter-apply').click(); await sleep(600);
    fire(pat.querySelector('.sideview-col-port[data-col-name=\"patient_id\"]')); await sleep(150);
    fire(labs.querySelector('.sideview-col-port[data-col-name=\"patient_id\"]')); await sleep(500);
    const out = { code: sv.generatedCode, shown: q('.sideview-code-text').textContent, steps: steps(), badge: badge(),
                  collapsed: wasCollapsed && drawer.classList.contains('collapsed') };
    q('[data-action=\"pipeline-undo\"]').click(); await sleep(50);
    out.afterUndo = steps(); out.undoCode = sv.generatedCode;
    q('[data-action=\"pipeline-redo\"]').click(); await sleep(50);
    out.afterRedo = steps();
    const items = () => [...document.querySelectorAll('.sideview-step-list li.sideview-step')];
    const joinLi = items().find(li => li.querySelector('.sideview-step-jointype'));
    setVal(joinLi.querySelector('.sideview-step-jointype'), 'inner_join'); await sleep(50);
    out.inner = sv.generatedCode;
    const filterLi = items().find(li => /filter/i.test(li.textContent));
    const tog = filterLi.querySelector('.sideview-step-toggle');
    tog.checked = false; tog.dispatchEvent(new Event('change', {bubbles: true})); await sleep(50);
    out.toggled = sv.generatedCode;
    const off = q('.sideview-step-list li.is-disabled');
    out.disabledClass = !!off;
    off.querySelector('[data-step-action=\"delete\"]').click(); await sleep(50);
    out.afterDelete = steps();
    q('[data-action=\"clear-operation\"]').click(); await sleep(300);
    out.cleared = steps(); out.clearedBadge = badge();
    return out;
  })()"), sv_card_js("patients"), sv_card_js("labs")))

  expect_true(r$collapsed)            # the drawer no longer pops open on every step
  expect_equal(r$steps, 3)
  expect_identical(r$badge, "3")
  expect_identical(r$shown, r$code)
  expect_match(r$code, "labs_prep <- labs %>%\n  dplyr::arrange(value)", fixed = TRUE)
  expect_match(r$code, "dplyr::filter(age > 50)", fixed = TRUE)
  expect_match(r$code, 'dplyr::left_join(labs_prep, by = "patient_id")', fixed = TRUE)

  env <- new.env()
  eval(parse(text = sv_fixture_code), envir = env)
  env$`%>%` <- dplyr::`%>%`
  got <- eval(parse(text = r$code), envir = env)
  want <- dplyr::left_join(dplyr::filter(env$patients, age > 50),
                           dplyr::arrange(env$labs, value), by = "patient_id")
  expect_equal(as.data.frame(got), as.data.frame(want))

  expect_equal(r$afterUndo, 2)
  expect_false(grepl("join", r$undoCode))
  expect_equal(r$afterRedo, 3)
  expect_match(r$inner, "dplyr::inner_join(", fixed = TRUE)
  expect_false(grepl("filter", r$toggled))
  expect_true(r$disabledClass)
  expect_equal(r$afterDelete, 2)
  expect_equal(r$cleared, 0)
  expect_identical(r$clearedBadge, "")
})

test_that("builder tabs add steps, reject empty input, and Ctrl+Z undoes", {
  b <- sv_shared_page()
  r <- sv_js(b, paste0("(async () => {", sv_pipeline_helpers_js, "
    const root = q('.sideview-container');
    const pick = async kind => {
      tab(kind); await sleep(50);
      setVal(q('[data-pane=\"' + kind + '\"] [data-field=\"table\"]'), 'patients'); await sleep(30);
      return q('[data-pane=\"' + kind + '\"]');
    };
    let pane = await pick('mutate');
    pane.querySelector('[data-builder-action=\"submit\"]').click(); await sleep(50);
    const emptyRejected = steps() === 0;
    setVal(pane.querySelector('[data-field=\"name\"]'), 'decade');
    setVal(pane.querySelector('[data-field=\"expr\"]'), 'age %/% 10');
    pane.querySelector('[data-builder-action=\"submit\"]').click(); await sleep(50);
    const afterMutate = { steps: steps(), code: sv.generatedCode,
      active: q('.sideview-drawer-tabs [data-tab=\"pipeline\"]').getAttribute('aria-selected') };

    pane = await pick('recode');
    setVal(pane.querySelector('[data-field=\"col\"]'), 'sex');
    setVal(pane.querySelector('[data-field=\"map\"]'), 'male = Male\\nF = Female\\nNA = Unknown');
    pane.querySelector('[data-builder-action=\"submit\"]').click(); await sleep(50);

    pane = await pick('summarise');
    const g = pane.querySelector('[data-field=\"groups\"]');
    [...g.options].forEach(o => { o.selected = o.value === 'sex'; });
    setVal(pane.querySelector('.sideview-builder-row [data-field=\"fn\"]'), 'mean');
    setVal(pane.querySelector('.sideview-builder-row [data-field=\"col\"]'), 'age');
    pane.querySelector('[data-builder-action=\"submit\"]').click(); await sleep(50);
    const full = sv.generatedCode;

    root.dispatchEvent(new MouseEvent('mousedown', {bubbles: true}));
    document.dispatchEvent(new KeyboardEvent('keydown', {key: 'z', ctrlKey: true, bubbles: true})); await sleep(50);
    const undone = steps();
    document.dispatchEvent(new KeyboardEvent('keydown', {key: 'y', ctrlKey: true, bubbles: true})); await sleep(50);
    const redone = steps();
    q('[data-action=\"clear-operation\"]').click(); await sleep(300);
    return { emptyRejected: emptyRejected, afterMutate: afterMutate, full: full, undone: undone, redone: redone };
  })()"))
  expect_true(r$emptyRejected)
  expect_equal(r$afterMutate$steps, 1)
  expect_identical(r$afterMutate$active, "true")
  expect_match(r$afterMutate$code, "dplyr::mutate(decade = age %/% 10)", fixed = TRUE)
  expect_match(r$full, "dplyr::case_when(", fixed = TRUE)
  expect_match(r$full, "dplyr::group_by(sex)", fixed = TRUE)
  expect_equal(r$undone, 2)
  expect_equal(r$redone, 3)

  env <- new.env()
  eval(parse(text = sv_fixture_code), envir = env)
  env$`%>%` <- dplyr::`%>%`
  got <- NULL
  expect_silent(got <- eval(parse(text = r$full), envir = env))
  expect_setequal(got$sex, c("Male", "Female", "Unknown"))
  expect_named(got, c("sex", "mean_age"))
})

test_that("narrow bottom-sheet drawer keeps undo/redo still as steps change", {
  b <- sv_shared_page()
  sv_set_viewport(b, 560, 700)
  r <- sv_js(b, paste0("(async () => {", sv_pipeline_helpers_js, "
    const d = q('.sideview-drawer');
    if (d.classList.contains('collapsed')) q('[data-action=\"toggle-drawer\"]').click();
    await sleep(400); tab('pipeline'); await sleep(50);
    const top = () => q('[data-action=\"pipeline-undo\"]').getBoundingClientRect().top;
    const before = top();
    sv.pipeline.add({kind: 'mutate', table: 'patients', name: 'a', expr: '1'});
    sv.pipeline.add({kind: 'mutate', table: 'patients', name: 'b', expr: '2'});
    sv.pipeline.add({kind: 'mutate', table: 'patients', name: 'c', expr: '3'});
    await sleep(50);
    const after = top();
    const narrow = q('.sideview-container').classList.contains('sv-narrow');
    q('[data-action=\"clear-operation\"]').click(); await sleep(300);
    q('[data-action=\"toggle-drawer\"]').click(); await sleep(300);
    return { before: before, after: after, narrow: narrow };
  })()"))
  sv_set_viewport(b, 1400, 900)
  expect_true(r$narrow)
  expect_lt(abs(r$after - r$before), 1)
})

test_that("a join step keeps its label and buttons on one line, its options on the next, and the key check below", {
  b <- sv_shared_page()
  on.exit(sv_set_viewport(b, 1400, 900), add = TRUE)
  for (w in c(1400, 1000)) {
    sv_set_viewport(b, w, 800)
    r <- sv_js(b, sprintf(paste0("(async () => {", sv_pipeline_helpers_js, "
      const pat = %s, vis = %s;
      const until = async (f, ms) => { for (let t = 0; t < ms; t += 50) { if (f()) return true; await sleep(50); } return false; };
      q('[data-action=\"clear-operation\"]').click(); await sleep(300);
      fire(pat.querySelector('.sideview-col-port[data-col-name=\"patient_id\"]')); await sleep(150);
      fire(vis.querySelector('.sideview-col-port[data-col-name=\"pid\"]')); await sleep(100);
      await until(() => q('.sideview-step-diag:not(.is-pending)'), 8000);
      tab('pipeline'); await sleep(100);
      const li = q('.sideview-step.has-diag');
      const top = el => el.getBoundingClientRect().top;
      const out = {
        drawer: q('.sideview-drawer').getBoundingClientRect().width,
        toggle: top(li.querySelector('.sideview-step-toggle')),
        del: top(li.querySelector('[data-step-action=\"delete\"]')),
        select: top(li.querySelector('.sideview-step-jointype')),
        rule: top(li.querySelector('.sideview-step-rule')),
        strict: top(li.querySelector('.sideview-step-strict-label')),
        diag: top(li.querySelector('.sideview-step-diag')),
        textW: li.querySelector('.sideview-step-text').getBoundingClientRect().width,
        overflow: li.scrollWidth - li.clientWidth
      };
      q('[data-action=\"clear-operation\"]').click(); await sleep(300);
      return out;
    })()"), sv_card_js("patients"), sv_card_js("visits")))
    info <- sprintf("window %d, drawer %.0fpx", w, r$drawer)
    expect_lt(abs(r$del - r$toggle), 8, label = info)      # delete sits on the first line
    expect_gt(r$select, r$toggle + 8, label = info)        # the options sit on their own line
    expect_lt(abs(r$rule - r$select), 8, label = info)    # the rule button and Strict share it
    expect_lt(abs(r$strict - r$select), 8, label = info)
    expect_gt(r$diag, r$toggle + 8, label = info)          # the key check wraps below
    expect_gt(r$textW, 20, label = info)                   # the label still shows something
    expect_lte(r$overflow, 1, label = info)
  }
})

test_that("a copilot reply keeps prose after the code below the code", {
  b <- sv_shared_page()
  r <- sv_js(b, paste0("(async () => {", sv_pipeline_helpers_js, "
    const box = q('.sideview-chat-messages');
    const n0 = box.children.length;
    const send = (text, code) => Shiny.shinyapp.dispatchMessage(JSON.stringify(
      { custom: { sideview_copilot_reply: { text: text, code: code } } }));
    const parts = () => [...box.lastElementChild.children].map(e =>
      e.classList.contains('sideview-chat-code') ? 'CODE' :
      e.classList.contains('sideview-chat-code-actions') ? 'BUTTONS' : e.textContent);
    send('Join them first.\\n\\n```r\\nx |> f()\\n```\\n\\nThen check the counts.', 'x |> f()');
    await sleep(100);
    const out = { both: parts() };
    send('```r\\ny\\n```', 'y'); await sleep(100); out.codeOnly = parts();
    send('No code needed here.', ''); await sleep(100); out.prose = parts();
    out.added = box.children.length - n0;
    while (box.children.length > n0) box.lastElementChild.remove();
    return out;
  })()"))
  expect_identical(unlist(r$both), c("Join them first.", "CODE", "BUTTONS", "Then check the counts."))
  expect_identical(unlist(r$codeOnly), c("Here is the requested tidyverse transformation:", "CODE", "BUTTONS"))
  expect_identical(unlist(r$prose), "No code needed here.")
  expect_equal(r$added, 3)
})

sv_key_js <- "
  const key = (k, opts, el) => (el || document).dispatchEvent(new KeyboardEvent('keydown',
    Object.assign({key: k, bubbles: true, cancelable: true}, opts || {})));
"

test_that("theme toggle swaps to dark tokens and T flips it back", {
  b <- sv_shared_page()
  r <- sv_js(b, paste0("(async () => {", sv_pipeline_helpers_js, sv_key_js, "
    const root = q('.sideview-container');
    const tok = n => getComputedStyle(root).getPropertyValue(n).trim();
    const cardBg = () => getComputedStyle(q('.sideview-card')).backgroundColor;
    const btn = q('[data-action=\"toggle-theme\"]');
    const start = { cls: root.className, attr: root.getAttribute('data-sv-theme'),
                    canvas: tok('--sv-canvas-bg'), card: cardBg(), label: btn.getAttribute('aria-label') };
    btn.click(); await sleep(50);
    const dark = { dark: root.classList.contains('sv-theme-dark'), canvas: tok('--sv-canvas-bg'),
                   card: cardBg(), label: btn.getAttribute('aria-label'),
                   scheme: getComputedStyle(root).colorScheme };
    document.activeElement && document.activeElement.blur();
    key('t'); await sleep(50);
    const back = { light: root.classList.contains('sv-theme-light'), canvas: tok('--sv-canvas-bg') };
    sv.applyTheme('auto');
    return { start: start, dark: dark, back: back, auto: root.classList.contains('sv-theme-auto') };
  })()"))
  expect_match(r$start$cls, "sv-theme-auto", fixed = TRUE)
  expect_identical(r$start$attr, "auto")
  expect_identical(r$start$canvas, "#f8fafc")
  expect_identical(r$start$card, "rgb(255, 255, 255)")
  expect_true(r$dark$dark)
  expect_identical(r$dark$canvas, "#0b1220")
  expect_identical(r$dark$card, "rgb(23, 32, 51)")
  expect_identical(r$dark$scheme, "dark")
  expect_false(identical(r$start$label, r$dark$label))
  expect_true(r$back$light)
  expect_identical(r$back$canvas, "#f8fafc")
  expect_true(r$auto)
})

test_that("single-key shortcuts drive zoom, fit and drawer but not while typing", {
  b <- sv_shared_page()
  r <- sv_js(b, paste0("(async () => {", sv_pipeline_helpers_js, sv_key_js, "
    const pz = sv.panzoom; const s = () => Math.round(pz.getScale() * 1000) / 1000;
    const drawer = q('.sideview-drawer'); const collapsed = () => drawer.classList.contains('collapsed');
    document.activeElement && document.activeElement.blur();
    key('0'); await sleep(30); const reset = s();
    key('+'); await sleep(30); const zin = s();
    key('-'); await sleep(30); const zout = s();
    key('0', {ctrlKey: true}); key('+', {ctrlKey: true}); await sleep(30); const ctrlIgnored = s();
    const d0 = collapsed(); key('d'); await sleep(30); const d1 = collapsed(); key('d'); await sleep(30);
    key('f'); await sleep(60);
    const c = q('.sideview-container').getBoundingClientRect();
    const inView = [...document.querySelectorAll('.sideview-card')].every(e => {
      const r = e.getBoundingClientRect();
      return r.left >= c.left - 1 && r.right <= c.right + 1 && r.top >= c.top - 1 && r.bottom <= c.bottom + 1; });
    key('0'); await sleep(30);
    const ai = q('.sideview-ai-input');
    key('/'); await sleep(30); const slashFocus = document.activeElement === ai;
    key('+', {}, ai); key('d', {}, ai); await sleep(30);
    const typing = { scale: s(), drawer: collapsed() };
    ai.blur();
    sv.options.mode = 'embedded'; key('+'); await sleep(30); const embedded = s(); sv.options.mode = 'standalone';
    return { reset: reset, zin: zin, zout: zout, ctrlIgnored: ctrlIgnored, d0: d0, d1: d1, inView: inView,
             slashFocus: slashFocus, typing: typing, embedded: embedded, d2: collapsed() };
  })()"))
  expect_equal(r$reset, 1)
  expect_equal(r$zin, 1.25)
  expect_equal(r$zout, 1)
  expect_equal(r$ctrlIgnored, 1)
  expect_false(identical(r$d0, r$d1))
  expect_identical(r$d2, r$d0)
  expect_true(r$inView)
  expect_true(r$slashFocus)
  expect_equal(r$typing$scale, 1)
  expect_identical(r$typing$drawer, r$d0)
  expect_equal(r$embedded, 1)
})

test_that("? opens an accessible shortcut list that Esc and the scrim close", {
  b <- sv_shared_page()
  r <- sv_js(b, paste0("(async () => {", sv_pipeline_helpers_js, sv_key_js, "
    document.activeElement && document.activeElement.blur();
    key('?'); await sleep(30);
    const dlg = q('.sideview-shortcuts');
    const open = { role: dlg && dlg.getAttribute('role'), modal: dlg && dlg.getAttribute('aria-modal'),
      title: dlg && document.getElementById(dlg.getAttribute('aria-labelledby')).textContent,
      focused: document.activeElement === dlg, rows: dlg ? dlg.querySelectorAll('dt').length : 0 };
    const scale = sv.panzoom.getScale(); key('+'); await sleep(30);
    const blocked = sv.panzoom.getScale() === scale;
    key('Escape'); await sleep(30); const escClosed = !q('.sideview-shortcuts-scrim');
    q('[data-action=\"show-shortcuts\"]').click(); await sleep(30);
    const viaButton = !!q('.sideview-shortcuts-scrim');
    q('.sideview-shortcuts-scrim').click(); await sleep(30);
    return { open: open, blocked: blocked, escClosed: escClosed, viaButton: viaButton,
             scrimClosed: !q('.sideview-shortcuts-scrim') };
  })()"))
  expect_identical(r$open$role, "dialog")
  expect_identical(r$open$modal, "true")
  expect_identical(r$open$title, "Keyboard shortcuts")
  expect_true(r$open$focused)
  expect_gte(r$open$rows, 8)
  expect_true(r$blocked)
  expect_true(r$escClosed)
  expect_true(r$viaButton)
  expect_true(r$scrimClosed)
})

test_that("swatches are buttons with pressed state and controls show a focus ring", {
  b <- sv_shared_page()
  r <- sv_js(b, paste0("(async () => {", sv_pipeline_helpers_js, "
    const sw = [...document.querySelectorAll('.sideview-palette .sideview-swatch')];
    const tags = [...new Set(sw.map(e => e.tagName))];
    const named = sw.every(e => (e.getAttribute('aria-label') || '').length > 0);
    q('.sideview-swatch-green').click(); await sleep(30);
    const pressed = sw.filter(e => e.getAttribute('aria-pressed') === 'true').map(e => e.dataset.color);
    q('.sideview-swatch-clear').click(); await sleep(30);
    const unnamed = [...document.querySelectorAll('.sideview-container button')]
      .filter(e => e.offsetParent && !(e.getAttribute('aria-label') || e.textContent.trim() || e.title))
      .map(e => e.className);
    return { tags: tags, named: named, pressed: pressed, unnamed: unnamed,
             palette: q('.sideview-palette').getAttribute('role') };
  })()"))
  expect_identical(unlist(r$tags), "BUTTON")
  expect_true(r$named)
  expect_identical(unlist(r$pressed), "green")
  expect_length(r$unnamed, 0)
  expect_identical(r$palette, "group")

  # :focus-visible applies to keyboard focus, so Tab onto a toolbar button.
  sv_js(b, "(() => { document.activeElement && document.activeElement.blur();
    document.querySelector('[data-action=\"zoom-in\"]').focus(); return true; })()")
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Tab", code = "Tab", windowsVirtualKeyCode = 9)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Tab", code = "Tab", windowsVirtualKeyCode = 9)
  Sys.sleep(0.4) # .sideview-btn transitions all properties, the outline included
  ring <- sv_js(b, "(() => { const e = document.activeElement; const s = getComputedStyle(e);
    return { tag: e.tagName, style: s.outlineStyle, width: s.outlineWidth }; })()")
  expect_identical(ring$tag, "BUTTON")
  expect_identical(ring$style, "solid")
  expect_identical(ring$width, "2px")
  sv_js(b, "(() => { document.activeElement && document.activeElement.blur(); return true; })()")
})

test_that("Ctrl+Enter in a builder adds the step", {
  b <- sv_shared_page()
  r <- sv_js(b, paste0("(async () => {", sv_pipeline_helpers_js, sv_key_js, "
    tab('mutate'); await sleep(50);
    const pane = q('[data-pane=\"mutate\"]');
    setVal(pane.querySelector('[data-field=\"table\"]'), 'patients'); await sleep(30);
    setVal(pane.querySelector('[data-field=\"name\"]'), 'k');
    const expr = pane.querySelector('[data-field=\"expr\"]');
    setVal(expr, 'age * 2'); expr.focus();
    const before = steps();
    key('Enter', {ctrlKey: true}, expr); await sleep(60);
    const after = steps();
    q('[data-action=\"clear-operation\"]').click(); await sleep(300);
    tab('pipeline'); expr.blur();
    return { before: before, after: after };
  })()"))
  expect_equal(r$after, r$before + 1)
})

test_that("a new join shows R's key check, and the Discrepancy tab explains it", {
  b <- sv_shared_page()
  env <- new.env()
  eval(parse(text = sv_fixture_code), envir = env)
  want <- sv_join_diagnostics(env$patients, env$visits, c(patient_id = "pid"))
  mm <- sv_join_diagnostics(env$visits, env$labs, c(pid = "patient_id"), x_name = "visits", y_name = "labs")

  r <- sv_js(b, sprintf(paste0("(async () => {", sv_pipeline_helpers_js, "
    const pat = %s, vis = %s, labs = %s;
    const until = async (f, ms) => { for (let t = 0; t < ms; t += 50) { if (f()) return true; await sleep(50); } return false; };
    q('[data-action=\"clear-operation\"]').click(); await sleep(300);
    document.querySelectorAll('.sideview-toast').forEach(t => t.remove());
    fire(pat.querySelector('.sideview-col-port[data-col-name=\"patient_id\"]')); await sleep(150);
    fire(vis.querySelector('.sideview-col-port[data-col-name=\"pid\"]')); await sleep(100);
    const out = {};
    out.resolved = await until(() => q('.sideview-step-diag.is-ok, .sideview-step-diag.is-warn, .sideview-step-diag.is-error'), 8000);
    const diag = q('.sideview-step-diag');
    out.diagClass = diag.className; out.diagText = diag.textContent;
    out.toastsAfterOk = document.querySelectorAll('.sideview-toast-warning, .sideview-toast-danger').length;
    diag.click(); await sleep(200);
    out.tab = (q('.sideview-drawer-tabs [aria-selected=\"true\"]') || {}).dataset.tab;
    const box = q('.sideview-joincheck');
    out.boxVisible = box.offsetParent !== null && box.getBoundingClientRect().height > 40;
    out.title = box.querySelector('.sideview-joincheck-title').textContent;
    out.rows = Object.fromEntries([...box.querySelectorAll('.sideview-joincheck-rows tbody tr')]
      .map(tr => [tr.cells[0].textContent, tr.cells[1].textContent]));
    out.current = (box.querySelector('tr.is-current td') || {}).textContent;
    out.text = box.textContent;
    fire(vis.querySelector('.sideview-col-port[data-col-name=\"pid\"]')); await sleep(150);
    fire(labs.querySelector('.sideview-col-port[data-col-name=\"patient_id\"]')); await sleep(100);
    out.mmResolved = await until(() => document.querySelectorAll('.sideview-step-diag.is-warn').length > 0, 8000);
    out.toasts = [...document.querySelectorAll('.sideview-toast')].map(t => ({ text: t.textContent, cls: t.className }));
    out.mmBox = q('.sideview-joincheck').className;
    out.mmWarn = (q('.sideview-joincheck-warnings li') || {}).textContent;
    const bw = q('.sideview-drawer').getBoundingClientRect(), jb = q('.sideview-joincheck').getBoundingClientRect();
    out.fits = jb.left >= bw.left - 1 && jb.right <= bw.right + 1;
    q('[data-action=\"clear-operation\"]').click(); await sleep(300);
    tab('pipeline');
    return out;
  })()"), sv_card_js("patients"), sv_card_js("visits"), sv_card_js("labs")))

  expect_true(r$resolved)
  expect_match(r$diagClass, paste0("is-", want$status))
  expect_match(r$diagText, "1:m", fixed = TRUE)
  expect_match(r$diagText, sprintf("%.0f%% of patients matched", 100 * want$match_rate_x), fixed = TRUE)
  expect_equal(r$toastsAfterOk, if (want$status == "ok") 0 else 1)
  expect_identical(r$tab, "discrepancy")
  expect_true(r$boxVisible)
  expect_match(r$title, "Join check: patients → visits by patient_id = pid", fixed = TRUE)
  fmt <- function(n) formatC(n, big.mark = ",", format = "d")
  expect_identical(unlist(r$rows), vapply(want$rows, function(n) fmt(n), character(1)))
  expect_identical(r$current, "left_join")
  # The fixture's " P00001" and "p00002" are the kind of near-miss keys the hints catch.
  expect_match(r$text, "Not in patients:", fixed = TRUE)
  expect_match(r$text, "trimming whitespace would match 6 more visits rows.", fixed = TRUE)
  expect_false(grepl("would match 0 ", r$text, fixed = TRUE))
  expect_match(r$text, "ignoring case would match", fixed = TRUE)

  expect_identical(mm$relationship, "many-to-many")
  expect_true(r$mmResolved)
  toast <- Filter(function(t) grepl("visits → labs", t$text, fixed = TRUE), r$toasts)
  expect_length(toast, 1)
  expect_match(toast[[1]]$cls, "sideview-toast-warning")
  expect_match(toast[[1]]$text, "Many-to-many", fixed = TRUE)
  expect_match(r$mmBox, "is-warn")
  expect_identical(r$mmWarn, mm$warnings[1])
  expect_true(r$fits)
})

test_that("the saved widget checks join keys in the browser without R", {
  skip_if_no_browser()
  env <- new.env()
  eval(parse(text = sv_fixture_code), envir = env)
  dir <- withr::local_tempdir()
  file <- file.path(dir, "joins.html")
  w <- local(sideview_widget(patients, visits), envir = env)
  suppressMessages(save_sideview(w, file, selfcontained = FALSE))
  url <- paste0("file:///", gsub("\\\\", "/", normalizePath(file)))
  b <- sv_open_page(url, wait_for = "!!document.querySelector('.sideview-card .sideview-col-port')")
  withr::defer(try(b$close(), silent = TRUE))
  expect_true(attr(b, "sv_ready"))
  want <- sv_join_diagnostics(env$patients, env$visits, c(patient_id = "pid"))

  r <- sv_js(b, sprintf(paste0("(async () => {", sv_pipeline_helpers_js, "
    const eng = document.querySelector('.sideview-container')._sideviewInstance;
    const pat = %s, vis = %s;
    fire(pat.querySelector('.sideview-col-port[data-col-name=\"patient_id\"]')); await sleep(150);
    fire(vis.querySelector('.sideview-col-port[data-col-name=\"pid\"]')); await sleep(300);
    const s = eng.pipeline.steps.filter(x => x.kind === 'join')[0];
    const d = s && eng.joinDiag[eng.joinDiagSig(s)];
    const diag = q('.sideview-step-diag');
    return { mode: eng.options.mode, steps: eng.pipeline.steps.length, d: d || null,
             diag: diag ? diag.textContent : null };
  })()"), sv_card_js("patients"), sv_card_js("visits")))

  expect_identical(r$mode, "embedded")
  expect_equal(r$steps, 1)
  for (f in c("n_x", "n_y", "matched_x", "matched_y", "distinct_matched", "dup_keys_y")) {
    expect_equal(r$d[[f]], want[[f]], info = f)
  }
  expect_identical(r$d$relationship, want$relationship)
  expect_equal(unlist(r$d$rows), unlist(want$rows))
  expect_match(r$diag, "1:m", fixed = TRUE)
  # a column that is not in a table reads as it does in the gadget: Not in <table>: <col>
  miss <- sv_js(b, "(() => {
    const eng = document.querySelector('.sideview-container')._sideviewInstance;
    return {
      key: eng.localJoinDiagnostics({ left: 'patients', right: 'visits', by: [{ left: 'patient_id', right: 'nope' }] }).error,
      rule: eng.localJoinDiagnostics({ left: 'patients', right: 'visits', by: [{ left: 'patient_id', right: 'pid' }],
        rule: { shape: 'before', xCol: 'patient_id', yCol: 'nope', inclusive: true } }).error
    };
  })()")
  expect_identical(miss$key, "Not in visits: nope")
  expect_identical(miss$rule, "Not in visits: nope")
  expect_length(attr(b, "sv_errors")(), 0)
})

test_that("the header inspect button profiles the full column in R", {
  b <- sv_shared_page()
  env <- new.env()
  eval(parse(text = sv_fixture_code), envir = env)
  want <- sv_column_profile(env$labs$value)
  want_test <- sv_column_profile(env$labs$test)
  want_sex <- sv_column_profile(env$patients$sex)

  # A real click on the button, so overlays and the header's own handlers are exercised.
  p <- sv_js(b, sprintf("(() => {
    const card = %s;
    const btn = card.querySelector('th[data-col-name=\"value\"] [data-action=\"inspect-col\"]');
    btn.scrollIntoView({ block: 'nearest', inline: 'nearest' });
    const r = btn.getBoundingClientRect();
    return { x: r.x + r.width / 2, y: r.y + r.height / 2, w: r.width,
             hit: document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2) === btn ||
                  btn.contains(document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2)) };
  })()", sv_card_js("labs")))
  expect_gt(p$w, 8)
  expect_true(p$hit)
  steps_before <- sv_js(b, "window._sideviewInstance.pipeline.steps.length")
  for (type in c("mouseMoved", "mousePressed", "mouseReleased")) {
    b$Input$dispatchMouseEvent(type = type, x = p$x, y = p$y, button = "left",
                               clickCount = if (type == "mouseMoved") 0 else 1)
  }

  r <- sv_js(b, paste0("(async () => {", sv_pipeline_helpers_js, "
    const until = async (f, ms) => { for (let t = 0; t < ms; t += 50) { if (f()) return true; await sleep(50); } return false; };
    const out = {};
    out.open = !q('.sideview-drawer').classList.contains('collapsed');
    out.tab = (q('.sideview-drawer-tabs [aria-selected=\"true\"]') || {}).dataset.tab;
    out.resolved = await until(() => q('.sideview-inspect-stats'), 8000);
    const pane = q('[data-pane=\"inspect\"]');
    out.stats = Object.fromEntries([...pane.querySelectorAll('.sideview-inspect-stats > div')]
      .map(d => [d.querySelector('dt').textContent, d.querySelector('dd').textContent]));
    out.prof = sv.colProfiles[JSON.stringify(['labs', 'value'])];
    out.bars = pane.querySelectorAll('.sideview-inspect-bar').length;
    out.drafting = !!document.querySelector('.sideview-connector-draft[d]:not([d=\"\"])');
    out.steps = sv.pipeline.steps.length;
    out.overflow = pane.scrollWidth - pane.clientWidth;
    const bw = q('.sideview-drawer').getBoundingClientRect(), ib = q('.sideview-inspect-body').getBoundingClientRect();
    out.fits = ib.left >= bw.left - 1 && ib.right <= bw.right + 1;
    setVal(pane.querySelector('[data-inspect=\"column\"]'), 'test');
    out.testResolved = await until(() => q('[data-pane=\"inspect\"] .sideview-inspect-top'), 8000);
    out.top = [...q('[data-pane=\"inspect\"]').querySelectorAll('.sideview-inspect-top li')].map(li => ({
      value: li.querySelector('.sideview-inspect-value').textContent,
      n: li.querySelector('.sideview-inspect-n').textContent }));
    setVal(q('[data-pane=\"inspect\"] [data-inspect=\"table\"]'), 'patients');
    await sleep(50);
    setVal(q('[data-pane=\"inspect\"] [data-inspect=\"column\"]'), 'sex');
    out.sexResolved = await until(() => q('[data-pane=\"inspect\"] .sideview-inspect-issues'), 8000);
    out.issues = [...q('[data-pane=\"inspect\"]').querySelectorAll('.sideview-inspect-issues li')].map(li => li.textContent);
    out.exportBtn = !!q('[data-pane=\"inspect\"] [data-action=\"export-codebook\"]');
    tab('pipeline');
    return out;
  })()"))

  expect_true(r$open)
  expect_identical(r$tab, "inspect")
  expect_true(r$resolved)
  expect_identical(r$stats$Rows, "5,000")                 # the full table, not the 500-row preview
  expect_equal(r$prof$n, 5000)
  expect_equal(r$prof$stats$median, want$stats$median)
  expect_equal(r$prof$stats$q3, want$stats$q3)
  # Display rounds to about 4 significant digits; the profile keeps full precision.
  expect_match(r$stats$Mean, "^[0-9,]+\\.[0-9]{1,3}$")
  expect_equal(as.numeric(gsub(",", "", r$stats$Mean)), want$stats$mean, tolerance = 1e-3)
  expect_equal(unlist(r$prof$histogram$counts), want$histogram$counts)
  expect_equal(r$bars, 20)
  expect_false(r$drafting)                              # the click did not start a connection
  expect_equal(r$steps, steps_before)
  expect_lte(r$overflow, 1)
  expect_true(r$fits)
  expect_true(r$testResolved)
  expect_identical(vapply(r$top, `[[`, "", "value"), want_test$top$value)
  expect_identical(sub(" .*", "", vapply(r$top, `[[`, "", "n")), formatC(want_test$top$n, big.mark = ",", format = "d"))
  expect_true(r$sexResolved)
  expect_identical(unlist(r$issues), want_sex$issues)
  expect_true(r$exportBtn)
})

test_that("the saved widget inspects columns and exports the codebook without R", {
  skip_if_no_browser()
  env <- new.env()
  eval(parse(text = sv_fixture_code), envir = env)
  attr(env$patients$age, "label") <- "Age at enrolment (years)"
  dir <- withr::local_tempdir()
  file <- file.path(dir, "inspect.html")
  w <- local(sideview_widget(patients, visits), envir = env)
  suppressMessages(save_sideview(w, file, selfcontained = FALSE))
  url <- paste0("file:///", gsub("\\\\", "/", normalizePath(file)))
  b <- sv_open_page(url, wait_for = "!!document.querySelector('.sideview-card .sideview-col-port')")
  withr::defer(try(b$close(), silent = TRUE))
  expect_true(attr(b, "sv_ready"))
  want <- sv_column_profile(env$patients$age)
  cb <- sv_codebook(list(patients = env$patients, visits = env$visits))
  f <- tempfile(fileext = ".csv")
  utils::write.csv(cb, f, row.names = FALSE, na = "")
  want_csv <- paste0(paste(readLines(f), collapse = "\n"), "\n")

  r <- sv_js(b, sprintf(paste0("(async () => {", sv_pipeline_helpers_js, "
    const eng = document.querySelector('.sideview-container')._sideviewInstance;
    const pat = %s;
    pat.querySelector('th[data-col-name=\"age\"] [data-action=\"inspect-col\"]').click();
    await sleep(100);
    const pane = q('[data-pane=\"inspect\"]');
    const out = { prof: eng.colProfiles[JSON.stringify(['patients', 'age'])] || null,
                  label: (pane.querySelector('.sideview-inspect-label') || {}).textContent || null,
                  bars: pane.querySelectorAll('.sideview-inspect-bar').length };
    pane.querySelector('[data-action=\"export-codebook\"]').click();
    await sleep(100);
    out.csv = eng.lastCodebookCsv || null;
    out.toast = [...document.querySelectorAll('.sideview-toast')].map(t => t.textContent).join(' | ');
    return out;
  })()"), sv_card_js("patients")))

  expect_equal(r$prof$n, 200)
  expect_equal(r$prof$stats$median, want$stats$median)
  expect_equal(r$prof$stats$sd, want$stats$sd)
  expect_identical(unlist(r$prof$issues) %||% character(0), want$issues)
  expect_identical(r$label, "Age at enrolment (years)")
  expect_equal(r$bars, 20)
  expect_identical(r$csv, want_csv)
  expect_match(r$toast, "Codebook downloaded (7 columns)", fixed = TRUE)
  expect_length(attr(b, "sv_errors")(), 0)
})

test_that("the saved widget hides the buttons that need R and never claims they ran", {
  skip_if_no_browser()
  env <- new.env()
  eval(parse(text = sv_fixture_code), envir = env)
  dir <- withr::local_tempdir()
  file <- file.path(dir, "ronly.html")
  w <- local(sideview_widget(patients, visits), envir = env)
  suppressMessages(save_sideview(w, file, selfcontained = FALSE))
  url <- paste0("file:///", gsub("\\\\", "/", normalizePath(file)))
  b <- sv_open_page(url, wait_for = "!!document.querySelector('.sideview-card .sideview-col-port')")
  withr::defer(try(b$close(), silent = TRUE))
  r <- sv_js(b, paste0("(async () => {", sv_pipeline_helpers_js, "
    const eng = document.querySelector('.sideview-container')._sideviewInstance;
    eng.activateDrawerTab('pipeline');
    q('.sideview-drawer').classList.remove('collapsed');
    await sleep(50);
    const shown = a => { const el = q('.sideview-drawer-actions [data-action=\"' + a + '\"]');
                         return !!el && getComputedStyle(el).display !== 'none' && el.offsetWidth > 0; };
    const acts = ['inject-script', 'send-console-exit', 'eval-env', 'send-console', 'copy-code', 'clear-operation'];
    const out = {}; acts.forEach(a => out[a] = shown(a));
    eng.generatedCode = 'patients';
    q('.sideview-drawer-actions [data-action=\"inject-script\"]').click();
    await sleep(50);
    out.toast = [...document.querySelectorAll('.sideview-toast')].map(t => t.textContent).join(' | ');
    return out;
  })()"))
  expect_false(r[["inject-script"]])
  expect_false(r[["send-console-exit"]])
  expect_false(r[["eval-env"]])
  expect_false(r[["send-console"]])
  expect_true(r[["copy-code"]])
  expect_true(r[["clear-operation"]])
  expect_no_match(r$toast, "inserted", fixed = TRUE)
  expect_match(r$toast, "needs the R session", fixed = TRUE)
  expect_length(attr(b, "sv_errors")(), 0)

  g <- sv_shared_page()
  vis <- sv_js(g, "(() => [...document.querySelectorAll('.sideview-drawer-actions [data-r-only]')].map(e => e.dataset.action))()")
  expect_setequal(unlist(vis), c("inject-script", "send-console-exit", "eval-env", "send-console"))
  expect_false(sv_js(g, "document.querySelector('.sideview-container').classList.contains('sv-embedded')"))
})

# --- Workspace save / open (#18) -----------------------------------------------

# JS: build a workspace on the open canvas with the real controls.
sv_build_workspace_js <- function() sprintf(paste0("(async () => {", sv_pipeline_helpers_js, "
  sv.clearOperations(true); await sleep(300);
  const pat = %s, labs = %s;
  pat.style.left = '40px'; pat.style.top = '140px';
  labs.style.left = '760px'; labs.style.top = '180px';
  const sortBtn = labs.querySelector('[data-action=\"sort-col\"][data-col-name=\"value\"]');
  sortBtn.click(); await sleep(300); sortBtn.click(); await sleep(600);
  pat.querySelector('[data-action=\"filter-col\"][data-col-name=\"age\"]').click(); await sleep(200);
  const pop = q('.sideview-filter-popover');
  setVal(pop.querySelector('.sideview-filter-select'), 'gt');
  setVal(pop.querySelector('.sideview-filter-input'), '50');
  pop.querySelector('.sideview-filter-apply').click(); await sleep(600);
  fire(pat.querySelector('.sideview-col-port[data-col-name=\"patient_id\"]')); await sleep(150);
  fire(labs.querySelector('.sideview-col-port[data-col-name=\"patient_id\"]')); await sleep(500);
  sv.panzoom.zoom(0.8); sv.panzoom.pan(30, 40); await sleep(200);
  return JSON.stringify(sv.getState());
})()"), sv_card_js("patients"), sv_card_js("labs"))

# JS: what the canvas shows now.
sv_canvas_now_js <- function() sprintf("(async () => {
  await new Promise(r => setTimeout(r, 1500));
  const sv = window._sideviewInstance, labs = %s, pat = %s;
  const firstVals = c => [...c.querySelectorAll('tbody tr[data-row-index]')].slice(0, 3).map(r => r.cells[2].textContent.trim());
  const conn = sv.connections[0];
  return {
    state: sv.getState(), code: sv.generatedCode, conns: sv.connections.length,
    d: conn ? conn.path.getAttribute('d') : '',
    sortState: labs.querySelector('th[data-col-name=\"value\"]').dataset.sortState,
    sortActive: labs.querySelector('[data-action=\"sort-col\"][data-col-name=\"value\"]').classList.contains('active'),
    filterActive: pat.querySelector('[data-action=\"filter-col\"][data-col-name=\"age\"]').classList.contains('active'),
    labsTop: firstVals(labs), patAges: [...pat.querySelectorAll('tbody tr[data-row-index]')].slice(0, 20).map(r => +r.cells[2].textContent.trim()),
    toasts: [...document.querySelectorAll('.sideview-toast')].map(t => t.textContent).join(' | ')
  };
})()", sv_card_js("labs"), sv_card_js("patients"))

sv_card_state <- function(st, name) Filter(function(c) identical(c$name, name), st$cards)[[1]]

test_that("a saved workspace reopens with cards, view, sorts, filters, joins and pipeline", {
  b <- sv_shared_page()
  json <- sv_js(b, sv_build_workspace_js())
  saved <- sv_state_from_json(json)
  expect_equal(saved$canvas$zoom, 0.8)
  expect_equal(sv_card_state(saved, "labs")$sorts[[1]], list(col = "value", dir = "desc"))
  expect_equal(sv_card_state(saved, "patients")$filters[[1]], list(col = "age", op = "gt", val = "50"))
  expect_length(saved$connections, 1)
  expect_gte(length(saved$pipeline$steps), 3)
  sv_js(b, "(async () => { window._sideviewInstance.clearOperations(true); await new Promise(r => setTimeout(r, 300)); return 1; })()")

  dir <- withr::local_tempdir()
  path <- file.path(dir, "ws.json")
  sv_save_state(saved, path)
  app <- sv_start_app(sprintf('{ setwd("%s"); sideview(patients, visits, labs, state = "%s", run = FALSE) }',
                              gsub("\\\\", "/", dir), gsub("\\\\", "/", path)))
  withr::defer(try(app$proc$kill(), silent = TRUE))
  g <- sv_open_page(app$url)
  withr::defer(try(g$close(), silent = TRUE))
  now <- sv_js(g, sv_canvas_now_js())

  env <- new.env()
  eval(parse(text = sv_fixture_code), envir = env)
  st <- now$state
  expect_equal(st$canvas$zoom, 0.8)
  expect_equal(c(st$canvas$pan_x, st$canvas$pan_y), c(30, 40))
  for (nm in c("patients", "labs")) {
    a <- sv_card_state(st, nm)
    e <- sv_card_state(saved, nm)
    expect_equal(c(a$x, a$y, a$width, a$height), c(e$x, e$y, e$width, e$height), info = nm)
  }
  expect_identical(now$sortState, "desc")
  expect_true(now$sortActive)
  expect_equal(as.numeric(unlist(now$labsTop)), head(sort(env$labs$value, decreasing = TRUE), 3))
  expect_true(now$filterActive)
  expect_true(all(unlist(now$patAges) > 50))
  expect_equal(now$conns, 1)
  expect_match(now$d, "^M")
  expect_identical(now$code, saved$pipeline$code)
  expect_true(!is.null(parse(text = now$code)))
  expect_length(attr(g, "sv_errors")(), 0)

  # Save from the gadget: no RStudio here, so R writes a new file in getwd().
  msg <- sv_js(g, "(async () => {
    document.querySelector('[data-action=\"save-workspace\"]').click();
    for (let i = 0; i < 40; i++) {
      await new Promise(r => setTimeout(r, 100));
      const t = [...document.querySelectorAll('.sideview-toast')].map(t => t.textContent).join(' | ');
      if (/Workspace saved to/.test(t)) return t;
    }
    return 'timeout';
  })()")
  expect_match(msg, "Workspace saved to .*sideview-workspace\\.json")
  out <- file.path(dir, "sideview-workspace.json")
  expect_true(file.exists(out))
  resaved <- sv_load_state(out)
  expect_equal(resaved$canvas$zoom, 0.8)
  expect_identical(resaved$pipeline$code, saved$pipeline$code)
  expect_equal(sv_card_state(resaved, "labs")$sorts[[1]]$dir, "desc")
})

test_that("Open replaces the running workspace and names cards it cannot place", {
  b <- sv_shared_page()
  json <- sv_js(b, sv_build_workspace_js())
  st <- jsonlite::fromJSON(json, simplifyVector = FALSE)
  st$cards[[length(st$cards) + 1]] <- list(name = "not_here", x = 1, y = 1)
  r <- sv_js(b, sprintf("(async () => {
    const sv = window._sideviewInstance;
    sv.clearOperations(true); sv.panzoom.zoom(1); sv.panzoom.pan(0, 0); await new Promise(r => setTimeout(r, 300));
    const before = sv.pipeline.steps.length;
    const out = sv.openState(JSON.parse(%s));
    await new Promise(r => setTimeout(r, 800));
    const res = { before: before, after: sv.pipeline.steps.length, missing: out.missing, zoom: sv.panzoom.getScale(),
      conns: sv.connections.length, canUndo: sv.pipeline.canUndo(),
      toasts: [...document.querySelectorAll('.sideview-toast')].map(t => t.textContent).join(' | ') };
    sv.openState(JSON.parse(%s)); await new Promise(r => setTimeout(r, 300));
    res.connsAgain = sv.connections.length;
    sv.clearOperations(true); sv.fitAll(); await new Promise(r => setTimeout(r, 300));
    return res;
  })()", jsonlite::toJSON(sv_state_json(st), auto_unbox = TRUE), jsonlite::toJSON(json, auto_unbox = TRUE)))
  expect_equal(r$before, 0)
  expect_equal(r$after, length(st$pipeline$steps))
  expect_identical(unlist(r$missing), "not_here")
  expect_equal(r$zoom, 0.8)
  expect_equal(r$conns, 1)
  expect_false(r$canUndo)
  expect_match(r$toasts, "not on this canvas: not_here", fixed = TRUE)
  # Opening twice does not stack joins.
  expect_equal(r$connsAgain, 1)
})

test_that("the saved widget restores a state and downloads its own", {
  skip_if_no_browser()
  env <- new.env()
  eval(parse(text = sv_fixture_code), envir = env)
  st <- new_sideview_state(
    canvas = list(zoom = 0.7, pan_x = 15, pan_y = 25),
    cards = list(list(name = "patients", x = 500, y = 300, width = 420, height = 330, minimized = FALSE,
                      sorts = list(list(col = "age", dir = "asc")), filters = list()),
                 list(name = "visits", x = 20, y = 300, minimized = TRUE)),
    connections = list(list(from_table = "visits", from_col = "pid", to_table = "patients",
                            to_col = "patient_id", join_type = "left_join")),
    pipeline = list(code = "", active_tab = "pipeline", pipe = "|>",
                    steps = list(list(kind = "join", key = '["join","visits","patients"]', table = "visits",
                                      right = "patients", type = "left_join", id = "s1", enabled = TRUE,
                                      by = list(list(left = "pid", right = "patient_id")))))
  )
  dir <- withr::local_tempdir()
  file <- file.path(dir, "restored.html")
  w <- local(sideview_widget(patients, visits, state = st), envir = env)
  suppressMessages(save_sideview(w, file, selfcontained = FALSE))
  url <- paste0("file:///", gsub("\\\\", "/", normalizePath(file)))
  b <- sv_open_page(url, wait_for = "!!document.querySelector('.sideview-card .sideview-col-port')")
  withr::defer(try(b$close(), silent = TRUE))
  r <- sv_js(b, sprintf("(async () => {
    await new Promise(r => setTimeout(r, 600));
    const sv = document.querySelector('.sideview-container')._sideviewInstance;
    const pat = %s, vis = %s;
    const ages = [...pat.querySelectorAll('tbody tr[data-row-index]')].slice(0, 5).map(r => +r.cells[2].textContent.trim());
    const out = { zoom: sv.panzoom.getScale(), pan: sv.panzoom.getPan(), left: pat.style.left, top: pat.style.top,
      width: pat.offsetWidth, visMin: vis.classList.contains('is-minimized'), conns: sv.connections.length,
      code: sv.generatedCode, pipe: sv.pipeline.pipe, ages: ages };
    document.querySelector('[data-action=\"save-workspace\"]').click();
    await new Promise(r => setTimeout(r, 100));
    out.saved = sv.lastStateJson;
    out.toasts = [...document.querySelectorAll('.sideview-toast')].map(t => t.textContent).join(' | ');
    out.openBtn = !!document.querySelector('[data-action=\"open-workspace\"] svg');
    return out;
  })()", sv_card_js("patients"), sv_card_js("visits")))
  expect_equal(r$zoom, 0.7)
  expect_equal(c(r$pan$x, r$pan$y), c(15, 25))
  expect_identical(c(r$left, r$top), c("500px", "300px"))
  expect_equal(r$width, 420)
  expect_true(r$visMin)
  expect_equal(r$conns, 1)
  expect_identical(r$pipe, "|>")
  expect_match(r$code, "dplyr::left_join(patients, by = c(\"pid\" = \"patient_id\"))", fixed = TRUE)
  ages <- unlist(r$ages)
  expect_equal(ages, head(sort(env$patients$age), 5))
  expect_match(r$toasts, "Workspace downloaded", fixed = TRUE)
  expect_true(r$openBtn)
  back <- sv_state_from_json(r$saved)
  expect_equal(back$canvas$zoom, 0.7)
  expect_true(sv_card_state(back, "visits")$minimized)
  expect_equal(sv_card_state(back, "patients")$sorts[[1]]$col, "age")
  expect_length(attr(b, "sv_errors")(), 0)
})

# ---- canvas navigation: zoom-to-card, Ctrl+K search, minimap -----------------

sv_mouse <- function(b) {
  ev <- function(type, p, count = 1) {
    b$Input$dispatchMouseEvent(type = type, x = p$x, y = p$y, button = "left",
                               clickCount = if (type == "mouseMoved") 0 else count)
  }
  list(
    click = function(p) { ev("mouseMoved", p); ev("mousePressed", p); ev("mouseReleased", p) },
    dblclick = function(p) {
      ev("mouseMoved", p); ev("mousePressed", p, 1); ev("mouseReleased", p, 1)
      ev("mousePressed", p, 2); ev("mouseReleased", p, 2)
    },
    drag = function(from, to) {
      ev("mouseMoved", from); ev("mousePressed", from)
      for (t in seq(0.25, 1, by = 0.25)) {
        ev("mouseMoved", list(x = from$x + (to$x - from$x) * t, y = from$y + (to$y - from$y) * t))
      }
      ev("mouseReleased", to)
    }
  )
}

sv_key <- function(b, key, code, vk, modifiers = 0) {
  b$Input$dispatchKeyEvent(type = "rawKeyDown", key = key, code = code, windowsVirtualKeyCode = vk, modifiers = modifiers)
  b$Input$dispatchKeyEvent(type = "keyUp", key = key, code = code, windowsVirtualKeyCode = vk, modifiers = modifiers)
}

# JS: a card's screen rect and the free canvas area it should sit in.
sv_card_view_js <- function(name) sprintf("(() => {
  const sv = window._sideviewInstance || document.querySelector('.sideview-container')._sideviewInstance;
  const el = %s, r = el.getBoundingClientRect(), c = sv.container.getBoundingClientRect();
  return { card: r.toJSON(), scale: sv.panzoom.getScale(), focus: el.classList.contains('sv-card-focus'),
    free: { left: c.left + 24, right: c.right - 24, top: c.top + sv.chromeTop() + 16, bottom: c.bottom - sv.chromeBottom() } };
})()", sv_card_js(name))

sv_expect_card_in_view <- function(v, label) {
  expect_gte(v$card$left, v$free$left - 1, label = paste(label, "left"))
  expect_lte(v$card$right, v$free$right + 1, label = paste(label, "right"))
  expect_gte(v$card$top, v$free$top - 1, label = paste(label, "top"))
  expect_lte(v$card$bottom, v$free$bottom + 1, label = paste(label, "bottom"))
  expect_lt(abs((v$card$left + v$card$right) / 2 - (v$free$left + v$free$right) / 2), 2, label = paste(label, "centred"))
  expect_true(v$focus, label = paste(label, "flashed"))
}

test_that("double-clicking a card title zooms to that card", {
  b <- sv_shared_page()
  m <- sv_mouse(b)
  sv_js(b, "(async () => { const sv = window._sideviewInstance; sv.panzoom.zoom(0.6); sv.panzoom.pan(-300, 40);
    await new Promise(r => setTimeout(r, 200)); return 1; })()")
  title <- sv_js(b, sprintf("(() => { const r = %s.querySelector('.sideview-card-title').getBoundingClientRect();
    return { x: r.x + r.width / 2, y: r.y + r.height / 2 }; })()", sv_card_js("visits")))
  m$dblclick(title)
  Sys.sleep(0.3)
  v <- sv_js(b, sv_card_view_js("visits"))
  sv_expect_card_in_view(v, "visits")
  expect_gte(v$scale, 0.5)
  expect_lte(v$scale, 1.5)

  # A double-click on a header button keeps its own meaning (no zoom).
  btn <- sv_js(b, sprintf("(() => { const r = %s.querySelector('[data-action=\"sync-scroll\"]').getBoundingClientRect();
    return { x: r.x + r.width / 2, y: r.y + r.height / 2 }; })()", sv_card_js("visits")))
  sv_js(b, "(() => { window._sideviewInstance.panzoom.zoom(0.7); return 1; })()")
  m$dblclick(btn)
  Sys.sleep(0.2)
  expect_equal(sv_js(b, "window._sideviewInstance.panzoom.getScale()"), 0.7)
  sv_js(b, "(async () => { window._sideviewInstance.fitAll(); return 1; })()")
  expect_length(attr(b, "sv_errors")(), 0)
})

test_that("Ctrl+K finds cards and columns and Enter zooms to the match", {
  b <- sv_shared_page()
  sv_js(b, "(() => { document.activeElement && document.activeElement.blur(); return 1; })()")
  sv_key(b, "k", "KeyK", 75, modifiers = 2)
  Sys.sleep(0.2)
  open <- sv_js(b, "(() => {
    const dlg = document.querySelector('.sideview-search'), inp = document.querySelector('.sideview-search-input');
    return { open: !!dlg, role: dlg && dlg.getAttribute('role'), focused: document.activeElement === inp,
      options: [...document.querySelectorAll('.sideview-search-list [role=option]')].map(o => o.textContent),
      selected: document.querySelectorAll('.sideview-search-list [aria-selected=true]').length,
      active: inp && inp.getAttribute('aria-activedescendant') };
  })()")
  expect_true(open$open)
  expect_identical(open$role, "dialog")
  expect_true(open$focused)
  expect_length(open$options, 3)
  expect_equal(open$selected, 1)
  expect_match(open$active, "^sv-search-opt-")

  b$Input$insertText(text = "pa")
  Sys.sleep(0.2)
  pa <- sv_js(b, "[...document.querySelectorAll('.sideview-search-list [role=option]')].map(o => o.textContent)")
  # Card name first, then the two patient_id columns.
  expect_length(pa, 3)
  expect_match(pa[[1]], "^patients")
  expect_true(all(grepl("patient_id", unlist(pa[2:3]))))

  # Arrow keys move the selection and wrap.
  sv_key(b, "ArrowDown", "ArrowDown", 40)
  sv_key(b, "ArrowUp", "ArrowUp", 38)
  sv_key(b, "ArrowUp", "ArrowUp", 38)
  sel <- sv_js(b, "[...document.querySelectorAll('.sideview-search-list [role=option]')].findIndex(o => o.getAttribute('aria-selected') === 'true')")
  expect_equal(sel, 2)

  sv_js(b, "(() => { document.querySelector('.sideview-search-input').value = ''; return 1; })()")
  b$Input$insertText(text = "SBP")
  Sys.sleep(0.2)
  sbp <- sv_js(b, "[...document.querySelectorAll('.sideview-search-list [role=option]')].map(o => o.textContent)")
  expect_length(sbp, 1)
  expect_match(sbp[[1]], "visits.*sbp")
  sv_js(b, "(() => { window._sideviewInstance.panzoom.zoom(0.55); window._sideviewInstance.panzoom.pan(900, 600); return 1; })()")
  sv_key(b, "Enter", "Enter", 13)
  Sys.sleep(0.3)
  after <- sv_js(b, sprintf("(() => ({ closed: !document.querySelector('.sideview-search-scrim'),
    colFocus: %s.querySelector('th[data-col-name=\"sbp\"]').classList.contains('sv-col-focus') }))()", sv_card_js("visits")))
  expect_true(after$closed)
  expect_true(after$colFocus)
  sv_expect_card_in_view(sv_js(b, sv_card_view_js("visits")), "search visits")

  # Toolbar button opens it; Esc closes it without touching anything else.
  sv_js(b, "(() => { document.querySelector('[data-action=\"open-search\"]').click(); return 1; })()")
  b$Input$insertText(text = "zzz")
  Sys.sleep(0.2)
  empty <- sv_js(b, "(document.querySelector('.sideview-search-empty') || {}).textContent")
  expect_identical(empty, "No card or column matches")
  sv_key(b, "Escape", "Escape", 27)
  Sys.sleep(0.2)
  expect_false(sv_js(b, "!!document.querySelector('.sideview-search-scrim')"))
  sv_js(b, "(async () => { window._sideviewInstance.fitAll(); return 1; })()")
  expect_length(attr(b, "sv_errors")(), 0)
})

# JS: minimap geometry, and a point on it that is not over a card.
sv_minimap_js <- "(() => {
  const mm = document.querySelector('.sideview-minimap');
  const svg = mm.querySelector('.sideview-minimap-svg'), vis = getComputedStyle(mm).display !== 'none';
  const r = vis ? mm.getBoundingClientRect().toJSON() : null;
  const cards = [...svg.querySelectorAll('.sideview-minimap-card')].map(e => e.getBoundingClientRect());
  let empty = null;
  if (vis) {
    const s = svg.getBoundingClientRect();
    for (let y = s.top + 6; y < s.bottom - 6 && !empty; y += 4) for (let x = s.left + 6; x < s.right - 30 && !empty; x += 4) {
      if (!cards.some(c => x >= c.left - 3 && x <= c.right + 3 && y >= c.top - 3 && y <= c.bottom + 3)) empty = { x: x, y: y };
    }
  }
  const toCanvas = p => { const pt = svg.createSVGPoint(); pt.x = p.x; pt.y = p.y; const c = pt.matrixTransform(svg.getScreenCTM().inverse()); return { x: c.x, y: c.y }; };
  const first = svg.querySelector('.sideview-minimap-card');
  const fr = first && first.getBoundingClientRect();
  return { visible: vis, rect: r, n: cards.length, view: !!svg.querySelector('.sideview-minimap-view'),
    empty: empty, emptyCanvas: empty ? toCanvas(empty) : null,
    firstCard: fr ? { x: fr.x + fr.width / 2, y: fr.y + fr.height / 2, id: first.getAttribute('data-card-id') } : null,
    collapsed: mm.classList.contains('is-collapsed') };
})()"

# JS: the canvas point at the centre of the free area.
sv_view_centre_js <- "(() => {
  const sv = window._sideviewInstance, s = sv.panzoom.getScale(), p = sv.panzoom.getPan();
  const cy = (sv.chromeTop() + sv.container.clientHeight - sv.chromeBottom()) / 2;
  return { x: (sv.container.clientWidth / 2 - p.x) / s, y: (cy - p.y) / s };
})()"

test_that("the minimap shows the cards, moves the view and stays clear of the chrome", {
  b <- sv_shared_page()
  m <- sv_mouse(b)
  mm <- sv_js(b, sv_minimap_js)
  expect_true(mm$visible)
  expect_equal(mm$n, 3)
  expect_true(mm$view)

  # Click empty map: the view centres there at the same zoom.
  scale <- sv_js(b, "window._sideviewInstance.panzoom.getScale()")
  m$click(mm$empty)
  Sys.sleep(0.3)
  ctr <- sv_js(b, sv_view_centre_js)
  expect_lt(abs(ctr$x - mm$emptyCanvas$x), 2)
  expect_lt(abs(ctr$y - mm$emptyCanvas$y), 2)
  expect_equal(sv_js(b, "window._sideviewInstance.panzoom.getScale()"), scale)

  # Drag: the view follows the pointer.
  mm <- sv_js(b, sv_minimap_js)
  to <- list(x = mm$rect$left + 40, y = mm$rect$top + 30)
  to_canvas <- sv_js(b, sprintf("(() => { const svg = document.querySelector('.sideview-minimap-svg');
    const pt = svg.createSVGPoint(); pt.x = %f; pt.y = %f; const c = pt.matrixTransform(svg.getScreenCTM().inverse());
    return { x: c.x, y: c.y }; })()", to$x, to$y))
  m$drag(mm$empty, to)
  Sys.sleep(0.3)
  ctr <- sv_js(b, sv_view_centre_js)
  expect_lt(abs(ctr$x - to_canvas$x), 2)
  expect_lt(abs(ctr$y - to_canvas$y), 2)

  # Click a card on the map: zoom to that card.
  mm <- sv_js(b, sv_minimap_js)
  m$click(mm$firstCard)
  Sys.sleep(0.3)
  name <- sv_js(b, sprintf("document.querySelector('.sideview-card[data-card-id=\"%s\"]').dataset.cardName", mm$firstCard$id))
  sv_expect_card_in_view(sv_js(b, sv_card_view_js(name)), "minimap card")

  # M collapses it, its button brings it back.
  sv_js(b, "(() => { document.activeElement && document.activeElement.blur(); return 1; })()")
  sv_key(b, "m", "KeyM", 77)
  Sys.sleep(0.2)
  expect_true(sv_js(b, sv_minimap_js)$collapsed)
  sv_js(b, "(() => { document.querySelector('.sideview-minimap-toggle').click(); return 1; })()")
  Sys.sleep(0.2)
  expect_false(sv_js(b, sv_minimap_js)$collapsed)

  for (sz in list(c(1400, 900), c(1024, 700), c(560, 520))) {
    sv_set_viewport(b, sz[1], sz[2])
    r <- sv_js(b, "(async () => {
      const d = document.querySelector('.sideview-drawer');
      const was = d.classList.contains('collapsed');
      if (was) document.querySelector('[data-action=\"toggle-drawer\"]').click();
      await new Promise(r => setTimeout(r, 400));
      const box = s => { const e = document.querySelector(s); if (!e || getComputedStyle(e).display === 'none') return null;
        const x = e.getBoundingClientRect(); return x.width && x.height ? x.toJSON() : null; };
      const out = { mm: box('.sideview-minimap'), ai: box('.sideview-ai-bar'), toolbar: box('.sideview-toolbar'),
        palette: box('.sideview-palette'), drawer: box('.sideview-drawer'), vw: innerWidth, vh: innerHeight };
      if (was) document.querySelector('[data-action=\"toggle-drawer\"]').click();
      await new Promise(r => setTimeout(r, 300));
      return out;
    })()")
    label <- paste(sz, collapse = "x")
    if (sz[1] < 720) {
      expect_null(r$mm, label = paste("minimap hidden", label))
      next
    }
    expect_false(is.null(r$mm), info = label)
    for (nm in c("ai", "toolbar", "palette", "drawer")) {
      expect_false(rect_overlap(r$mm, r[[nm]]), info = paste("minimap", nm, label))
    }
    expect_true(r$mm$left >= 0 && r$mm$bottom <= r$vh + 1, info = paste("minimap inside", label))
  }
  sv_set_viewport(b, 1400, 900)
  sv_js(b, "(async () => { window._sideviewInstance.fitAll(); return 1; })()")
  expect_length(attr(b, "sv_errors")(), 0)
})

test_that("the saved widget has the minimap, search and zoom-to-card", {
  skip_if_no_browser()
  env <- new.env()
  eval(parse(text = sv_fixture_code), envir = env)
  dir <- withr::local_tempdir()
  file <- file.path(dir, "nav.html")
  w <- local(sideview_widget(patients, visits, labs), envir = env)
  suppressMessages(save_sideview(w, file, selfcontained = FALSE))
  url <- paste0("file:///", gsub("\\\\", "/", normalizePath(file)))
  b <- sv_open_page(url, wait_for = "!!document.querySelector('.sideview-card .sideview-col-port')")
  withr::defer(try(b$close(), silent = TRUE))
  r <- sv_js(b, "(async () => {
    await new Promise(r => setTimeout(r, 600));
    const sv = document.querySelector('.sideview-container')._sideviewInstance;
    const mm = document.querySelector('.sideview-minimap');
    const out = { mmCards: mm.querySelectorAll('.sideview-minimap-card').length,
      searchBtn: !!document.querySelector('[data-action=\"open-search\"] svg') };
    document.querySelector('[data-action=\"open-search\"]').click(); await new Promise(r => setTimeout(r, 50));
    const inp = document.querySelector('.sideview-search-input');
    inp.value = 'value'; inp.dispatchEvent(new Event('input', { bubbles: true }));
    out.options = [...document.querySelectorAll('.sideview-search-list [role=option]')].map(o => o.textContent);
    inp.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }));
    await new Promise(r => setTimeout(r, 100));
    const labs = [...document.querySelectorAll('.sideview-card')].find(c => c.dataset.cardName === 'labs');
    out.closed = !document.querySelector('.sideview-search-scrim');
    out.labsFocus = labs.classList.contains('sv-card-focus');
    const cr = sv.container.getBoundingClientRect(), lr = labs.getBoundingClientRect();
    out.inside = lr.left >= cr.left && lr.right <= cr.right && lr.top >= cr.top && lr.bottom <= cr.bottom;
    return out;
  })()")
  expect_equal(r$mmCards, 3)
  expect_true(r$searchBtn)
  expect_length(r$options, 1)
  expect_match(r$options[[1]], "labs.*value")
  expect_true(r$closed)
  expect_true(r$labsFocus)
  expect_true(r$inside)
  expect_length(attr(b, "sv_errors")(), 0)
})

# ---- date rules of joins: edit from the join step, code and panel ------------

test_that("a window rule edits from the join step and shows in code and panel", {
  skip_if_no_browser()
  setup <- paste0(
    "{ set.seed(7); ",
    "visits <- data.frame(id = rep(1:6, each = 2), visit_date = as.Date('2024-03-01') + rep(c(0, 20), 6) + rep(0:5, each = 2)); ",
    "labs <- data.frame(id = rep(1:6, each = 3), lab_date = as.Date('2024-03-01') + rep(c(-5, 1, 21), 6) + rep(0:5, each = 3), ",
    "value = round(rnorm(18), 2)); ",
    "sideview(visits, labs, run = FALSE) }")
  app <- sv_start_app(setup)
  b <- sv_open_page(app$url)
  withr::defer({
    try(b$close(), silent = TRUE)
    try(app$proc$kill(), silent = TRUE)
  })
  expect_true(attr(b, "sv_ready"))

  visits <- data.frame(id = rep(1:6, each = 2),
                       visit_date = as.Date("2024-03-01") + rep(c(0, 20), 6) + rep(0:5, each = 2))
  set.seed(7)
  labs <- data.frame(id = rep(1:6, each = 3),
                     lab_date = as.Date("2024-03-01") + rep(c(-5, 1, 21), 6) + rep(0:5, each = 3))
  labs$value <- round(rnorm(18), 2)
  rule <- list(shape = "window", xCol = "visit_date", yCol = "lab_date", from = -3, to = 3)
  want <- sv_join_diagnostics(visits, labs, c(id = "id"), x_name = "visits", y_name = "labs", rule = rule)
  expect_gt(want$rule_dropped_x + want$rule_dropped_y, 0)

  m <- sv_mouse(b)
  centre <- function(sel) {
    r <- sv_js(b, sprintf("(() => { const e = document.querySelector(%s); e.scrollIntoView({block: 'nearest'});
      const r = e.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; })()",
      jsonlite::toJSON(sel, auto_unbox = TRUE)))
    list(x = r$x, y = r$y)
  }
  wait_for <- function(js, tries = 60) {
    for (i in seq_len(tries)) { if (isTRUE(sv_js(b, js))) return(TRUE); Sys.sleep(0.25) }
    FALSE
  }
  type_into <- function(sel, text) {
    m$click(centre(sel))
    sv_key(b, "a", "KeyA", 65, modifiers = 2)
    b$Input$insertText(text = text)
  }

  # connect id to id, and wait for the join step with its key check
  sv_js(b, paste0("(async () => {", sv_pipeline_helpers_js, "
    const vis = ", sv_card_js("visits"), ", labs = ", sv_card_js("labs"), ";
    fire(vis.querySelector('.sideview-col-port[data-col-name=\"id\"]')); await sleep(150);
    fire(labs.querySelector('.sideview-col-port[data-col-name=\"id\"]')); await sleep(150);
    return true; })()"))
  expect_true(wait_for("!!document.querySelector('.sideview-step.is-join')"))
  sv_js(b, paste0("(() => {", sv_pipeline_helpers_js, "
    if (q('.sideview-drawer').classList.contains('collapsed')) q('[data-action=\"toggle-drawer\"]').click();
    tab('pipeline'); return true; })()"))
  expect_true(wait_for("(() => { const r = document.querySelector('button.sideview-step-rule').getBoundingClientRect(); return r.left >= 0 && r.right <= innerWidth; })()"))

  # real click on the rule button, then pick the window shape and its two columns
  m$click(centre("button.sideview-step-rule[data-step-action='rule']"))
  expect_true(wait_for("!!document.querySelector('.sideview-rule-row')"))
  sv_js(b, paste0("(async () => {", sv_pipeline_helpers_js, "
    setVal(q('.sideview-rule-shape'), 'window'); await sleep(150);
    setVal(q('.sideview-rule-col[data-slot=\"xCol\"]'), 'visit_date'); await sleep(150);
    setVal(q('.sideview-rule-col[data-slot=\"yCol\"]'), 'lab_date'); await sleep(150);
    return true; })()"))
  type_into(".sideview-rule-from", "-3")
  type_into(".sideview-rule-to", "3")

  geometry <- paste0("(() => {
    const row = document.querySelector('.sideview-rule-row'), li = row.closest('.sideview-step');
    const dr = document.querySelector('.sideview-drawer').getBoundingClientRect(), rr = row.getBoundingClientRect();
    const others = ['.sideview-step-toggle', '.sideview-step-joinopts', '[data-step-action=\"delete\"]']
      .map(s => li.querySelector(s)).filter(Boolean).map(e => e.getBoundingClientRect().toJSON());
    return { row: rr.toJSON(), drawer: dr.toJSON(), others: others,
             overflow: li.scrollWidth - li.clientWidth,
             from: document.querySelector('.sideview-rule-from').value,
             to: document.querySelector('.sideview-rule-to').value };
  })()")
  check_geometry <- function(label) {
    g <- sv_js(b, geometry)
    expect_equal(g$from, "-3", label = label)
    expect_equal(g$to, "3", label = label)
    expect_gte(g$row$left, g$drawer$left - 1)
    expect_lte(g$row$right, g$drawer$right + 1)
    expect_gte(g$row$top, g$drawer$top - 1)
    expect_lte(g$row$bottom, g$drawer$bottom + 1)
    expect_gt(length(g$others), 0)
    for (o in g$others) expect_false(rect_overlap(g$row, o), info = label)
    expect_lte(g$overflow, 1, label = label)
  }
  check_geometry("1400x900")
  sv_set_viewport(b, 560, 700)
  expect_true(wait_for("!!document.querySelector('.sideview-rule-row')"))
  check_geometry("560x700")
  sv_set_viewport(b, 1400, 900)

  # Ctrl+Enter in the To field applies the rule
  m$click(centre(".sideview-rule-to"))
  sv_key(b, "Enter", "Enter", 13, modifiers = 2)
  expect_true(wait_for("!document.querySelector('.sideview-rule-row')"))

  code <- sv_js(b, "document.querySelector('.sideview-code-text').closest('pre').textContent")
  expect_match(code, ".sv_lo = visit_date - 3", fixed = TRUE)
  expect_match(code, ".sv_hi = visit_date + 3", fixed = TRUE)
  expect_no_error(parse(text = code))

  # the join check panel reports the rows the rule dropped, as R computes them
  sv_js(b, "document.querySelector('.sideview-step-diag').click()")
  expect_true(wait_for("!!document.querySelector('.sideview-joincheck-dropped')", 80))
  txt <- sv_js(b, "document.querySelector('.sideview-joincheck-dropped').nextElementSibling.textContent")
  expect_identical(txt, sprintf("%s visits rows / %s labs rows",
                                formatC(want$rule_dropped_x, big.mark = ",", format = "d"),
                                formatC(want$rule_dropped_y, big.mark = ",", format = "d")))

  # Strict: a filter before the join greys the box with the reason (in the step and in the panel),
  # a real click on it changes nothing; without the filter a real click turns Strict on
  expect_false(is.null(want$strict_args$left_join))
  join_strict <- "!!window._sideviewInstance.pipeline.steps.find(s => s.kind === 'join').strict"
  sv_js(b, "(() => { const e = window._sideviewInstance;
    const f = e.pipeline.add({ kind: 'filter', table: 'visits', conds: ['id > 1'], combine: 'and' }, 'filter');
    e.pipeline.move(f.id, -1); window._svFilterId = f.id; return true; })()")
  expect_true(wait_for("document.querySelector('.sideview-step-strict').disabled"))
  reason <- "Strict applies only to a join on the original tables: an earlier step changes the rows"
  # a new step brings the Pipeline tab forward; the panel is drawn when its tab opens
  m$click(centre('.sideview-drawer-tab[data-tab="discrepancy"]'))
  expect_true(wait_for("!!document.querySelector('.sideview-joincheck-strict')"))
  g <- sv_js(b, "({ title: document.querySelector('.sideview-step-strict').title,
                    line: document.querySelector('.sideview-joincheck-strict').textContent })")
  expect_identical(g$title, reason)
  expect_identical(g$line, reason)
  m$click(centre('.sideview-drawer-tab[data-tab="pipeline"]'))
  expect_true(wait_for("document.querySelector('.sideview-step-strict').offsetParent !== null"))
  m$click(centre(".sideview-step-strict"))
  Sys.sleep(0.4)
  expect_false(isTRUE(sv_js(b, join_strict)))
  sv_js(b, "window._sideviewInstance.pipeline.remove(window._svFilterId)")
  expect_true(wait_for("!document.querySelector('.sideview-step-strict').disabled"))
  m$click(centre(".sideview-step-strict"))
  expect_true(wait_for(join_strict))
  code <- sv_js(b, "document.querySelector('.sideview-code-text').closest('pre').textContent")
  expect_match(code, 'relationship = "', fixed = TRUE)
  expect_no_error(parse(text = code))
  expect_length(attr(b, "sv_errors")(), 0)
})

# ---- Shiny module: the two-canvas example app (inst/examples/proxy/app.R) ---------------------
# One app and one headless page for the group; each test reloads the page, which starts a new
# Shiny session, so the tests do not leak state into each other. The canvases are "a-" and "b-".

.sv_module <- new.env()

sv_module_page <- function() {
  skip_if_no_browser()
  if (is.null(.sv_module$app)) {
    .sv_module$app <- sv_start_app(app_file = sv_example_app("proxy"))
    withr::defer({
      try(.sv_module$page$close(), silent = TRUE)
      try(.sv_module$app$proc$kill(), silent = TRUE)
      .sv_module$app <- NULL
      .sv_module$page <- NULL
    }, envir = testthat::teardown_env())
  }
  ready_js <- "['a-', 'b-'].every(ns => { const c = document.querySelector('[data-sv-ns=\"' + ns + '\"]');
    return !!c && c.querySelectorAll('.sideview-card').length >= 2 && !!c._sideviewInstance; })"
  if (is.null(.sv_module$page)) {
    .sv_module$page <- sv_open_page(.sv_module$app$url, wait_for = ready_js)
  } else {
    b <- .sv_module$page
    sv_navigate(b, .sv_module$app$url)
    ok <- sv_wait_js(b, ready_js, timeout = 60)
    attr(b, "sv_ready") <- ok
  }
  b <- .sv_module$page
  sv_set_viewport(b, 1400, 900)
  b
}

# JS helpers for the module tests, scoped to one canvas by its namespace.
sv_module_js <- "
  const sleep = ms => new Promise(r => setTimeout(r, ms));
  const C = ns => document.querySelector('[data-sv-ns=\"' + ns + '\"]');
  const card = (ns, n) => C(ns).querySelector('.sideview-card[data-card-name=\"' + n + '\"]');
  const port = (ns, n, col) => card(ns, n).querySelector('.sideview-col-port[data-col-name=\"' + col + '\"]');
"

# Real-input helpers for a module page: centre of an element (scrolled into view), clicks and polling.
sv_module_ui <- function(b) {
  m <- sv_mouse(b)
  centre <- function(sel) {
    r <- sv_js(b, sprintf("(() => { const e = document.querySelector(%s); e.scrollIntoView({block: 'center', behavior: 'instant'});
      const r = e.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; })()",
      jsonlite::toJSON(sel, auto_unbox = TRUE)))
    list(x = r$x, y = r$y)
  }
  port_centre <- function(ns, n, col) {
    r <- sv_js(b, paste0("(() => {", sv_module_js, sprintf("
      const p = port('%s', '%s', '%s'); p.scrollIntoView({block: 'center', behavior: 'instant'});
      const r = p.getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2 }; })()", ns, n, col)))
    list(x = r$x, y = r$y)
  }
  wait_for <- function(js, tries = 60) {
    for (i in seq_len(tries)) { if (isTRUE(sv_js(b, js))) return(TRUE); Sys.sleep(0.25) }
    FALSE
  }
  # click a port, glide to the other and click it, as a person would
  connect <- function(ns, from, to) {
    p1 <- port_centre(ns, from[1], from[2])
    m$click(p1)
    p2 <- port_centre(ns, to[1], to[2])
    p1 <- port_centre(ns, from[1], from[2])
    for (t in seq(0.25, 1, by = 0.25)) {
      b$Input$dispatchMouseEvent(type = "mouseMoved", x = p1$x + (p2$x - p1$x) * t,
                                 y = p1$y + (p2$y - p1$y) * t, button = "left", clickCount = 0)
    }
    m$click(p2)
    Sys.sleep(0.4)
  }
  n_links <- function(ns) sv_js(b, paste0("(() => {", sv_module_js, sprintf(
    "return C('%s').querySelectorAll('.sideview-connector-path:not(.sideview-connector-draft):not(.sideview-spline-suggested)').length; })()", ns)))
  list(m = m, centre = centre, port_centre = port_centre, wait_for = wait_for,
       connect = connect, n_links = n_links)
}

test_that("module: two canvases start with their cards and no JS errors", {
  b <- sv_module_page()
  expect_true(attr(b, "sv_ready"))
  r <- sv_js(b, paste0("(() => {", sv_module_js, "
    const names = ns => [...C(ns).querySelectorAll('.sideview-card')].map(c => c.getAttribute('data-card-name')).sort();
    return { a: names('a-'), b: names('b-'),
             runBtns: document.querySelectorAll('[data-action=\"inject-script\"], [data-action=\"eval-env\"]').length };
  })()"))
  expect_equal(unlist(r$a), c("labs", "visits"))
  expect_equal(unlist(r$b), c("sites", "visits"))
  expect_equal(r$runBtns, 0)  # code execution is off in a module
  # no llm_fn was given: no AI bar and no Copilot tab
  hidden <- sv_js(b, paste0("(() => {", sv_module_js, "
    const shown = el => !!el && getComputedStyle(el).display !== 'none';
    return { bar: shown(C('a-').querySelector('.sideview-ai-bar')), tab: shown(C('a-').querySelector('.sideview-drawer-tab[data-tab=\"chat\"]')) };
  })()"))
  expect_false(hidden$bar)
  expect_false(hidden$tab)
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("module: replace keeps the card's position and splines stay on their ports", {
  b <- sv_module_page()
  ui <- sv_module_ui(b)
  ui$connect("a-", c("visits", "id"), c("labs", "id"))
  expect_equal(ui$n_links("a-"), 1)

  # position relative to the canvas, so scrolling the page for the click cannot matter
  rel <- function() sv_js(b, paste0("(() => {", sv_module_js, "
    const r = card('a-', 'labs').getBoundingClientRect(), c = C('a-').getBoundingClientRect();
    return { x: r.x - c.x, y: r.y - c.y, w: r.width, h: r.height };
  })()"))
  before <- rel()
  ui$m$click(ui$centre("#replace"))
  Sys.sleep(1.5)
  after <- rel()
  for (k in c("x", "y", "w", "h")) expect_lt(abs(after[[k]] - before[[k]]), 1.01, label = k)

  ends <- sv_js(b, paste0("(() => {", sv_module_js, "
    const path = C('a-').querySelector('.sideview-connector-path:not(.sideview-connector-draft)');
    const len = path.getTotalLength(), m = path.getScreenCTM();
    const pt = p => new DOMPoint(p.x, p.y).matrixTransform(m);
    const a = pt(path.getPointAtLength(0)), z = pt(path.getPointAtLength(len));
    const c = el => { const x = el.getBoundingClientRect(); return { x: x.x + x.width / 2, y: x.y + x.height / 2 }; };
    const c1 = c(port('a-', 'visits', 'id')), c2 = c(port('a-', 'labs', 'id'));
    const d = (u, v) => Math.hypot(u.x - v.x, u.y - v.y);
    return { start: Math.min(d(a, c1), d(a, c2)), end: Math.min(d(z, c1), d(z, c2)) };
  })()"))
  expect_lt(ends$start, 2)
  expect_lt(ends$end, 2)
  expect_equal(ui$n_links("a-"), 1)
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("module: replace that drops a column shows the disabled-step toast", {
  b <- sv_module_page()
  ui <- sv_module_ui(b)
  sv_js(b, paste0("(() => {", sv_module_js, "
    const e = C('a-')._sideviewInstance;
    e.pipeline.add({ kind: 'arrange', table: 'labs', cols: [{ col: 'lab_date', desc: false }] }, 'arrange');
    return true; })()"))
  ui$m$click(ui$centre("input[name=refresh][value=drop]"))
  ui$m$click(ui$centre("#replace"))
  expect_true(ui$wait_for(paste0("(() => {", sv_module_js, "
    return [...C('a-').querySelectorAll('.sideview-toast')].some(t => /labs refreshed: 1 step disabled \\(lab_date not found\\)/.test(t.textContent)); })()")))
  expect_false(sv_js(b, paste0("(() => {", sv_module_js, "
    return C('a-')._sideviewInstance.pipeline.steps.find(s => s.kind === 'arrange').enabled !== false; })()")))
  # the toast belongs to canvas A
  expect_equal(sv_js(b, "document.querySelector('[data-sv-ns=\"b-\"]').querySelectorAll('.sideview-toast').length"), 0)
})

test_that("module: replace keeps the header sort of a card (the canvas agrees with the code)", {
  b <- sv_module_page()
  ui <- sv_module_ui(b)
  sort_btn <- '.sideview-card[data-card-name="labs"] .sideview-sort-btn[data-col-name="value"]'
  ui$m$click(ui$centre(paste0('[data-sv-ns="a-"] ', sort_btn)))
  th_state <- paste0("(() => {", sv_module_js, "
    const th = card('a-', 'labs').querySelector('th[data-col-name=\"value\"]'); return th && th.dataset.sortState; })()")
  expect_true(ui$wait_for(paste0("(", th_state, ") === 'asc'")))
  # the first rendered values of the value column (rows of the virtual table that carry a cell there), as numbers
  value_js <- paste0("(() => {", sv_module_js, "
    const el = card('a-', 'labs'), i = el.querySelector('th[data-col-name=\"value\"]').cellIndex;
    return [...el.querySelectorAll('tbody tr')].filter(r => r.children.length > i)
      .map(r => parseFloat(r.children[i].textContent)).filter(v => !isNaN(v)).slice(0, 6); })()")
  first_values <- function() unlist(sv_js(b, value_js))
  expect_true(ui$wait_for(paste0("(", value_js, ").length >= 4")))
  sv_js(b, paste0("(() => {", sv_module_js, "card('a-', 'labs').dataset.beforeReplace = '1'; return true; })()"))

  ui$m$click(ui$centre("#replace"))
  expect_true(ui$wait_for(paste0("(() => {", sv_module_js, "return !card('a-', 'labs').dataset.beforeReplace; })()")))
  expect_true(ui$wait_for(paste0("(", th_state, ") === 'asc'")))
  expect_true(sv_js(b, paste0("(() => {", sv_module_js, "
    return card('a-', 'labs').querySelector('.sideview-sort-btn[data-col-name=\"value\"]').classList.contains('active'); })()")))
  # rows follow the sort: the first values come back ascending (waits for the row window)
  ok <- FALSE
  for (i in 1:40) {
    v <- first_values()
    ok <- length(v) >= 4 && !is.unsorted(v)
    if (ok) break
    Sys.sleep(0.25)
  }
  expect_true(ok, info = paste(first_values(), collapse = " "))
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("module: canvases are independent", {
  b <- sv_module_page()
  ui <- sv_module_ui(b)
  ui$connect("a-", c("visits", "id"), c("labs", "id"))
  expect_equal(ui$n_links("a-"), 1)
  expect_equal(ui$n_links("b-"), 0)

  scale_of <- function(ns) sv_js(b, paste0("(() => {", sv_module_js, sprintf(
    "const e = C('%s')._sideviewInstance; return { s: e.panzoom.getScale(), p: e.panzoom.getPan() }; })()", ns)))
  # a real click on A's zoom-in button puts the focus inside A and moves only A's view
  ui$m$click(ui$centre('[data-sv-ns="a-"] [data-action="zoom-in"]'))
  Sys.sleep(0.4)
  a1 <- scale_of("a-"); b1 <- scale_of("b-")
  expect_gt(a1$s, 1)
  expect_equal(b1$s, 1)
  sv_key(b, "f", "KeyF", 70)
  Sys.sleep(0.6)
  a2 <- scale_of("a-"); b2 <- scale_of("b-")
  expect_false(isTRUE(all.equal(a1, a2)))
  expect_equal(b2, b1)
  # ...and the other way round
  ui$m$click(ui$centre('[data-sv-ns="b-"] [data-action="zoom-in"]'))
  Sys.sleep(0.4)
  expect_equal(scale_of("a-"), a2)
  expect_gt(scale_of("b-")$s, 1)
  expect_equal(ui$n_links("b-"), 0)
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("module: the page scrolls past the canvases", {
  b <- sv_module_page()
  expect_gt(sv_js(b, "document.documentElement.scrollHeight - innerHeight"), 100)
  expect_equal(sv_js(b, "window.scrollY"), 0)
  # a wheel turn over the page heading, outside both canvases
  p <- sv_js(b, "(() => { const r = document.querySelector('h2, h4').getBoundingClientRect();
    return { x: r.left + 10, y: r.top + r.height / 2 }; })()")
  for (i in 1:3) {
    b$Input$dispatchMouseEvent(type = "mouseWheel", x = p$x, y = p$y, deltaX = 0, deltaY = 300)
    Sys.sleep(0.2)
  }
  Sys.sleep(0.4)
  expect_gt(sv_js(b, "window.scrollY"), 0)
})

test_that("module: the code output parses", {
  b <- sv_module_page()
  ui <- sv_module_ui(b)
  ui$connect("a-", c("visits", "id"), c("labs", "id"))
  expect_true(ui$wait_for("document.querySelector('#code').textContent.indexOf('join') >= 0", 40))
  code <- sv_js(b, "document.querySelector('#code').textContent")
  expect_match(code, "join")
  expect_no_error(parse(text = code))
  expect_equal(ui$n_links("b-"), 0)
})

test_that("module: zero-row replace shows an empty card", {
  b <- sv_module_page()
  ui <- sv_module_ui(b)
  ui$m$click(ui$centre("input[name=refresh][value=empty]"))
  ui$m$click(ui$centre("#replace"))
  expect_true(ui$wait_for(paste0("(() => {", sv_module_js, "
    const t = card('a-', 'labs').querySelector('.sideview-badge-dims'); return !!t && /^0\\s/.test(t.textContent.trim()); })()")))
  # the card is still there with its columns, and the page raised no error
  r <- sv_js(b, paste0("(() => {", sv_module_js, "
    return { cols: card('a-', 'labs').querySelectorAll('thead th').length }; })()"))
  expect_gte(r$cols, 4)
  expect_equal(attr(b, "sv_errors")(), character())
  # and it refills when the feed comes back
  ui$m$click(ui$centre("input[name=refresh][value=same]"))
  ui$m$click(ui$centre("#replace"))
  expect_true(ui$wait_for(paste0("(() => {", sv_module_js, "
    const t = card('a-', 'labs').querySelector('.sideview-badge-dims'); return !!t && /^90\\s/.test(t.textContent.trim()); })()")))
})

test_that("module: a stale join-check reply is ignored and a destroyed engine stays quiet", {
  b <- sv_module_page()
  r <- sv_js(b, paste0("(() => {", sv_module_js, "
    const e = C('a-')._sideviewInstance;
    e.joinDiagPending = {}; e.joinDiag = {};
    e.onJoinDiagnostics({ id: 'stale', status: 'ok', by: [] });
    const stale = !!e.joinDiag['stale'];
    e.joinDiagPending['live'] = true;
    e.onJoinDiagnostics({ id: 'live', status: 'ok', by: [] });
    const live = !!e.joinDiag['live'];
    e.destroy(); e.scheduleSnapshot();
    return { stale: stale, live: live, timer: !!e._snapshotTimer };
  })()"))
  expect_false(r$stale)
  expect_true(r$live)
  expect_false(r$timer)
})


# ---- CDISC awareness: badge, label titles, label row (gadget on dm, ae, suppae, adsl, adlb) ----
.sv_cdisc <- new.env()

sv_cdisc_page <- function() {
  skip_if_no_browser()
  root <- sv_pkg_root()
  if (!nzchar(root)) skip("CDISC browser tests need the source tree (helper-cdisc.R)")
  if (is.null(.sv_cdisc$page)) {
    helper <- normalizePath(file.path(root, "tests", "testthat", "helper-cdisc.R"), winslash = "/")
    .sv_cdisc$app <- sv_start_app(app_expr = sprintf(
      "{ source('%s'); f <- sv_cdisc_fixtures(); sideview(dm = f$dm, ae = f$ae, suppae = f$suppae, adsl = f$adsl, adlb = f$adlb, run = FALSE) }",
      helper))
    .sv_cdisc$page <- sv_open_page(.sv_cdisc$app$url)
    withr::defer({
      try(.sv_cdisc$page$close(), silent = TRUE)
      try(.sv_cdisc$app$proc$kill(), silent = TRUE)
      .sv_cdisc$page <- NULL
    }, envir = testthat::teardown_env())
  }
  b <- .sv_cdisc$page
  sv_set_viewport(b, 1400, 900)
  b
}

test_that("cdisc badge sits in the title bar without overlap", {
  b <- sv_cdisc_page()
  expect_true(attr(b, "sv_ready"))
  for (sz in list(c(1400, 900), c(1024, 700), c(560, 520))) {
    sv_set_viewport(b, sz[1], sz[2])
    r <- sv_js(b, "(() => {
      const out = { badges: 0, bad: [] };
      document.querySelectorAll('.sideview-badge-cdisc').forEach(badge => {
        out.badges++;
        const card = badge.closest('.sideview-card');
        const head = card.querySelector('.sideview-card-header');
        const bb = badge.getBoundingClientRect(), hb = head.getBoundingClientRect();
        const name = card.getAttribute('data-card-name');
        if (!(bb.width && bb.height)) { out.bad.push(name + ': badge has no size'); return; }
        if (bb.left < hb.left - 0.5 || bb.right > hb.right + 0.5 || bb.top < hb.top - 0.5 || bb.bottom > hb.bottom + 0.5)
          out.bad.push(name + ': badge outside header');
        head.querySelectorAll('button').forEach(btn => {
          const x = btn.getBoundingClientRect();
          if (!(x.width && x.height)) return;
          if (bb.left < x.right && x.left < bb.right && bb.top < x.bottom && x.top < bb.bottom)
            out.bad.push(name + ': badge overlaps ' + (btn.getAttribute('data-action') || btn.className));
        });
      });
      return out;
    })()")
    label <- paste(sz, collapse = "x")
    expect_gte(r$badges, 4, label = paste("badge count", label))
    expect_equal(length(r$bad), 0, info = paste(label, paste(unlist(r$bad), collapse = "; ")))
    rects <- sv_js(b, "(() => {
      const r = s => { const e = document.querySelector(s); if (!e || getComputedStyle(e).display === 'none' || getComputedStyle(e).visibility === 'hidden') return null; const x = e.getBoundingClientRect(); return x.width && x.height ? x.toJSON() : null; };
      return { toolbar: r('.sideview-toolbar'), palette: r('.sideview-palette'), ai: r('.sideview-ai-bar') };
    })()")
    expect_false(rect_overlap(rects$toolbar, rects$palette), info = paste("toolbar/palette", label))
    expect_false(rect_overlap(rects$toolbar, rects$ai), info = paste("toolbar/ai", label))
  }
  sv_set_viewport(b, 1400, 900)
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("labelled headers carry titles", {
  b <- sv_cdisc_page()
  title <- sv_js(b, sprintf("%s.querySelector('th[data-col-name=\"USUBJID\"]').getAttribute('title')", sv_card_js("dm")))
  expect_identical(title, "Unique Subject Identifier")
})

test_that("L toggles labels and splines stay on their ports", {
  b <- sv_cdisc_page()
  m <- sv_mouse(b)
  centre <- function(card, col) sv_js(b, sprintf("(() => {
    const r = %s.querySelector('.sideview-col-port[data-col-name=\"%s\"]').getBoundingClientRect();
    return { x: r.x + r.width / 2, y: r.y + r.height / 2 };
  })()", sv_card_js(card), col))
  # Put dm and ae side by side so both ports are clear of other cards.
  sv_js(b, "(() => { const e = window._sideviewInstance;
    const c = n => document.querySelector('.sideview-card[data-card-name=\"' + n + '\"]');
    c('dm').style.left = '40px'; c('dm').style.top = '120px';
    c('ae').style.left = '620px'; c('ae').style.top = '120px';
    e.updateConnectors(); return true; })()")
  Sys.sleep(0.3)
  on.exit(sv_js(b, "(() => { const e = window._sideviewInstance; if (e.labelsRow) e.toggleLabelsRow(false);
    const x = document.querySelector('[data-action=\"clear-operation\"]'); if (x) x.click(); return true; })()"), add = TRUE)
  p1 <- centre("dm", "USUBJID"); p2 <- centre("ae", "USUBJID")
  m$click(p1)
  for (t in seq(0.2, 1, by = 0.2)) b$Input$dispatchMouseEvent(type = "mouseMoved", x = p1$x + (p2$x - p1$x) * t, y = p1$y + (p2$y - p1$y) * t)
  m$click(p2)
  Sys.sleep(0.4)
  ends <- function() sv_js(b, sprintf("(() => {
    const path = document.querySelector('.sideview-connector-path:not(.sideview-connector-draft):not(.sideview-spline-suggested)');
    if (!path) return null;
    const len = path.getTotalLength(), m = path.getScreenCTM();
    const pt = p => new DOMPoint(p.x, p.y).matrixTransform(m);
    const a = pt(path.getPointAtLength(0)), z = pt(path.getPointAtLength(len));
    const c = el => { const x = el.getBoundingClientRect(); return { x: x.x + x.width / 2, y: x.y + x.height / 2 }; };
    const c1 = c(%s.querySelector('.sideview-col-port[data-col-name=\"USUBJID\"]'));
    const c2 = c(%s.querySelector('.sideview-col-port[data-col-name=\"USUBJID\"]'));
    const d = (u, v) => Math.hypot(u.x - v.x, u.y - v.y);
    return { start: Math.min(d(a, c1), d(a, c2)), end: Math.min(d(z, c1), d(z, c2)),
             rows: document.querySelectorAll('.sv-label-row').length };
  })()", sv_card_js("dm"), sv_card_js("ae")))
  e0 <- ends()
  expect_false(is.null(e0))
  expect_equal(e0$rows, 0)
  expect_lte(e0$start, 2); expect_lte(e0$end, 2)
  b$Input$dispatchKeyEvent(type = "rawKeyDown", key = "l", code = "KeyL", windowsVirtualKeyCode = 76, text = "l")
  b$Input$dispatchKeyEvent(type = "keyUp", key = "l", code = "KeyL", windowsVirtualKeyCode = 76)
  Sys.sleep(0.5)
  e1 <- ends()
  expect_gt(e1$rows, 0)
  expect_lte(e1$start, 2); expect_lte(e1$end, 2)
  b$Input$dispatchKeyEvent(type = "rawKeyDown", key = "l", code = "KeyL", windowsVirtualKeyCode = 76, text = "l")
  b$Input$dispatchKeyEvent(type = "keyUp", key = "l", code = "KeyL", windowsVirtualKeyCode = 76)
  Sys.sleep(0.5)
  e2 <- ends()
  expect_equal(e2$rows, 0)
  expect_lte(e2$start, 2); expect_lte(e2$end, 2)
})

test_that("a module snapshot carries view.labels_row and follows the L toggle", {
  b <- sv_module_page()
  r <- sv_js(b, sprintf("(async () => { %s
    const e = C('a-')._sideviewInstance;
    const snap = () => { const v = Shiny.shinyapp.$inputValues['a-sideview_snapshot']; return v ? JSON.parse(v.state).view : null; };
    e.toggleLabelsRow(false); e.scheduleSnapshot(); await sleep(900);
    const off = snap();
    e.toggleLabelsRow(true); e.scheduleSnapshot(); await sleep(900);
    const on = snap();
    e.toggleLabelsRow(false);
    return { off: off && off.labels_row, on: on && on.labels_row };
  })()", sv_module_js))
  expect_identical(r$off, FALSE)
  expect_identical(r$on, TRUE)
})


# ---- CDISC join suggestions and key-check notes (gadget on dm, ae, adae, lb) ----
# The canvas cards are named dm, ae, adae and lb: CDISC detection is name-driven, so the ADaM
# card must be called `adae` (not `adae_pfx`) to get the adae~ae trace group. ae and lb repeat
# their USUBJID (two records for each of two subjects), so a join on USUBJID alone is many-to-many.
.sv_cdisc_keys <- new.env()

sv_cdisc_keys_page <- function(cdisc = "auto") {
  skip_if_no_browser()
  root <- sv_pkg_root()
  if (!nzchar(root)) skip("CDISC browser tests need the source tree (helper-cdisc.R)")
  slot <- if (identical(cdisc, FALSE)) "off" else "on"
  if (is.null(.sv_cdisc_keys[[slot]])) {
    helper <- normalizePath(file.path(root, "tests", "testthat", "helper-cdisc.R"), winslash = "/")
    app <- sv_start_app(app_expr = sprintf(
      paste0("{ source('%s'); f <- sv_cdisc_fixtures(); ae <- f$ae; lb <- f$lb; ",
             "ae$USUBJID <- rep(f$dm$USUBJID[1:2], 2); lb$USUBJID <- rep(f$dm$USUBJID[1:2], 2); ",
             "sideview(dm = f$dm, ae = ae, adae = f$adae_pfx, lb = lb, cdisc = %s, run = FALSE) }"),
      helper, if (identical(cdisc, FALSE)) "FALSE" else "'auto'"))
    page <- sv_open_page(app$url)
    .sv_cdisc_keys[[slot]] <- list(app = app, page = page)
    withr::defer({
      try(page$close(), silent = TRUE)
      try(app$proc$kill(), silent = TRUE)
      .sv_cdisc_keys[[slot]] <- NULL
    }, envir = testthat::teardown_env())
  }
  b <- .sv_cdisc_keys[[slot]]$page
  # cards are 640px wide: a wide viewport leaves gaps where the paths are clickable (the hit layer is under the cards)
  sv_set_viewport(b, 2300, 900)
  # known layout: adae | ae on one row, dm under ae, lb right of dm; nothing selected or suggested
  sv_js(b, "(() => {
    const e = window._sideviewInstance;
    e.clearSuggestedSplines(); e.clearOperations();
    document.querySelectorAll('.sideview-toast').forEach(t => t.remove());
    const c = n => document.querySelector('.sideview-card[data-card-name=\"' + n + '\"]');
    [['adae', 20, 90], ['ae', 820, 90], ['dm', 820, 400], ['lb', 1620, 400]].forEach(p => {
      c(p[0]).style.left = p[1] + 'px'; c(p[0]).style.top = p[2] + 'px'; });
    window._svWarns = [];
    if (!window._svWarnHooked) {
      window._svWarnHooked = true;
      const w = console.warn.bind(console);
      console.warn = function () { window._svWarns.push([].slice.call(arguments).join(' ')); w.apply(console, arguments); };
    }
    e.updateConnectors(); return true; })()")
  Sys.sleep(0.3)
  b
}

sv_cdisc_centre <- function(b, expr) {
  sv_js(b, sprintf("(() => { const r = (%s).getBoundingClientRect();
    return { x: r.x + r.width / 2, y: r.y + r.height / 2 }; })()", expr))
}

# A screen point that really lands on a hit path of the group (skips spots under a card).
sv_cdisc_path_point <- function(b, group, from_col) {
  sv_js(b, sprintf("(() => {
    const p = [...document.querySelectorAll('.sideview-spline-suggested-cdisc')]
      .find(x => x.dataset.group === '%s' && x.dataset.fromCol === '%s');
    if (!p || !p._svHit) return null;
    const h = p._svHit, len = h.getTotalLength(), m = h.getScreenCTM();
    const ts = []; for (let i = 3; i <= 97; i++) ts.push(i / 100);
    ts.sort((a, b) => Math.abs(a - 0.5) - Math.abs(b - 0.5));
    for (const t of ts) {
      const q = h.getPointAtLength(len * t), s = new DOMPoint(q.x, q.y).matrixTransform(m);
      const el = document.elementFromPoint(s.x, s.y);
      // paths of one pair share their span in the gap: any hit path of this group will do
      if (el && el._svVisible && el._svVisible.dataset.group === '%s') return { x: s.x, y: s.y };
    }
    return null; })()", group, from_col, group))
}

sv_cdisc_auto_map <- function(b) {
  m <- sv_mouse(b)
  m$click(sv_cdisc_centre(b, "document.querySelector('[data-action=\"suggest-mappings\"]')"))
}

test_that("Auto Map draws each CDISC key set as grouped paths", {
  b <- sv_cdisc_keys_page()
  expect_true(attr(b, "sv_ready"))
  sv_cdisc_auto_map(b)
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-spline-suggested-cdisc').length >= 5"))
  r <- sv_js(b, "(() => {
    const by = {};
    document.querySelectorAll('.sideview-spline-suggested-cdisc').forEach(p => {
      (by[p.dataset.group] = by[p.dataset.group] || []).push({ from: p.dataset.fromTable, to: p.dataset.toTable,
        col: p.dataset.fromCol, kind: p.dataset.kind, cls: p.getAttribute('class'),
        title: (p._svHit.querySelector('title') || p.querySelector('title') || {}).textContent });
    });
    return by; })()")
  # every tagged pair with a rule is offered (adae~dm and lb~dm too); the two asked for are checked in full
  expect_true(all(c("cdisc:adae~ae", "cdisc:ae~dm") %in% names(r)))
  trace <- r[["cdisc:adae~ae"]]
  expect_length(trace, 3)
  expect_setequal(vapply(trace, `[[`, "", "col"), c("STUDYID", "USUBJID", "AESEQ"))
  expect_true(all(vapply(trace, function(p) p$kind, "") == "trace"))
  expect_match(trace[[1]]$title, "Suggested CDISC join: adae to ae by STUDYID, USUBJID, AESEQ (ADaM to SDTM trace). Click to accept", fixed = TRUE)
  subj <- r[["cdisc:ae~dm"]]
  expect_length(subj, 2)
  expect_setequal(vapply(subj, `[[`, "", "col"), c("STUDYID", "USUBJID"))
  expect_true(all(vapply(subj, function(p) p$kind, "") == "subject"))
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("hovering one CDISC path highlights its whole group", {
  b <- sv_cdisc_keys_page()
  sv_cdisc_auto_map(b)
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-spline-suggested-cdisc').length >= 5"))
  hovered <- function(g) sv_js(b, sprintf("[...document.querySelectorAll('.sideview-spline-suggested-cdisc')]
    .filter(p => p.dataset.group === '%s' && p.classList.contains('is-hover')).length", g))
  expect_equal(hovered("cdisc:adae~ae"), 0)
  pt <- sv_cdisc_path_point(b, "cdisc:adae~ae", "USUBJID")
  expect_false(is.null(pt))
  b$Input$dispatchMouseEvent(type = "mouseMoved", x = pt$x - 20, y = pt$y - 20)
  b$Input$dispatchMouseEvent(type = "mouseMoved", x = pt$x, y = pt$y)
  expect_true(sv_wait_js(b, "[...document.querySelectorAll('.sideview-spline-suggested-cdisc')].some(p => p.classList.contains('is-hover'))"))
  expect_equal(hovered("cdisc:adae~ae"), 3)
  expect_equal(hovered("cdisc:ae~dm"), 0)
  b$Input$dispatchMouseEvent(type = "mouseMoved", x = 1100, y = 880)
  expect_true(sv_wait_js(b, "!document.querySelector('.sideview-spline-suggested-cdisc.is-hover')"))
})

test_that("one click accepts a CDISC key set as one join and one undo removes it", {
  b <- sv_cdisc_keys_page()
  m <- sv_mouse(b)
  sv_js(b, "(() => { window._svMapped = [];
    const e = window._sideviewInstance, send = e.send;
    e._origSend = send;
    e.send = function (t, d) { if (/column_mapped$/.test(t)) window._svMapped.push(d); return send.apply(e, arguments); };
    return true; })()")
  on.exit(sv_js(b, "(() => { const e = window._sideviewInstance; if (e._origSend) e.send = e._origSend; return true; })()"), add = TRUE)
  sv_cdisc_auto_map(b)
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-spline-suggested-cdisc').length >= 5"))
  pt <- sv_cdisc_path_point(b, "cdisc:adae~ae", "STUDYID")
  expect_false(is.null(pt))
  m$click(pt)
  expect_true(sv_wait_js(b, "window._sideviewInstance.pipeline.steps.some(s => s.kind === 'join')"))
  r <- sv_js(b, "(() => {
    const e = window._sideviewInstance;
    const joins = e.pipeline.steps.filter(s => s.kind === 'join');
    return { n: joins.length, table: joins[0].table, right: joins[0].right, type: joins[0].type,
      by: joins[0].by.map(p => p.left + '=' + p.right),
      group: document.querySelectorAll('.sideview-spline-suggested-cdisc[data-group=\"cdisc:adae~ae\"]').length,
      hits: [...document.querySelectorAll('.sideview-connector-hit')].filter(h => h._svVisible && h._svVisible.dataset.group === 'cdisc:adae~ae').length,
      other: document.querySelectorAll('.sideview-spline-suggested-cdisc[data-group=\"cdisc:ae~dm\"]').length,
      conns: e.connections.length,
      toasts: [...document.querySelectorAll('.sideview-toast')].map(t => t.textContent).filter(t => /Accepted CDISC join/.test(t)),
      mapped: window._svMapped.length,
      steps: e.pipeline.steps.length }; })()")
  expect_equal(r$n, 1)
  expect_identical(r$table, "adae"); expect_identical(r$right, "ae")
  expect_identical(r$type, "left_join")
  expect_equal(unlist(r$by), c("STUDYID=STUDYID", "USUBJID=USUBJID", "AESEQ=AESEQ"))
  expect_equal(r$group, 0); expect_equal(r$hits, 0)
  expect_equal(r$other, 2)
  expect_equal(r$conns, 3)
  expect_equal(r$mapped, 3)
  expect_equal(r$steps, 1)
  expect_equal(length(r$toasts), 1)
  expect_identical(unlist(r$toasts), "Accepted CDISC join: adae to ae by STUDYID, USUBJID, AESEQ")
  # a single Ctrl+Z removes the whole key set
  sv_key(b, "z", "KeyZ", 90, modifiers = 2)
  expect_true(sv_wait_js(b, "window._sideviewInstance.pipeline.steps.length === 0"))
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("a CDISC group with a missing port is not drawn", {
  b <- sv_cdisc_keys_page()
  # Narrowest honest setup: one of the group's column ports (ae.AESEQ) is no longer found.
  # A removed card cannot be used: the other group (ae~dm) must still be offered.
  sv_js(b, "(() => {
    const p = document.querySelector('.sideview-card[data-card-name=\"ae\"] .sideview-col-port[data-col-name=\"AESEQ\"]');
    p.setAttribute('data-col-name', 'AESEQ_GONE'); return true; })()")
  on.exit(sv_js(b, "(() => {
    const p = document.querySelector('.sideview-card[data-card-name=\"ae\"] .sideview-col-port[data-col-name=\"AESEQ_GONE\"]');
    if (p) p.setAttribute('data-col-name', 'AESEQ'); return true; })()"), add = TRUE)
  sv_cdisc_auto_map(b)
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-spline-suggested-cdisc[data-group=\"cdisc:ae~dm\"]').length === 2"))
  expect_equal(sv_js(b, "document.querySelectorAll('.sideview-spline-suggested-cdisc[data-group=\"cdisc:adae~ae\"]').length"), 0)
  warns <- unlist(sv_js(b, "window._svWarns"))
  expect_true(any(grepl("suggested group \"cdisc:adae~ae\" dropped: no port for ae.AESEQ", warns, fixed = TRUE)),
              info = paste(warns, collapse = " | "))
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("the join check shows CDISC key notes for a many-to-many on a pair without a rule", {
  b <- sv_cdisc_keys_page()
  m <- sv_mouse(b)
  centre <- function(card, col) sv_cdisc_centre(b, sprintf(
    "%s.querySelector('.sideview-col-port[data-col-name=\"%s\"]')", sv_card_js(card), col))
  p1 <- centre("ae", "USUBJID"); p2 <- centre("lb", "USUBJID")
  m$click(p1)
  for (t in seq(0.2, 1, by = 0.2)) b$Input$dispatchMouseEvent(type = "mouseMoved", x = p1$x + (p2$x - p1$x) * t, y = p1$y + (p2$y - p1$y) * t)
  m$click(p2)
  expect_true(sv_wait_js(b, "window._sideviewInstance.pipeline.steps.some(s => s.kind === 'join')"))
  r <- sv_js(b, "(() => { const s = window._sideviewInstance.pipeline.steps.find(s => s.kind === 'join');
    return { table: s.table, right: s.right, by: s.by.map(p => p.left + '=' + p.right) }; })()")
  expect_identical(r$table, "ae"); expect_identical(r$right, "lb")
  expect_equal(unlist(r$by), "USUBJID=USUBJID")
  m$click(sv_cdisc_centre(b, "document.querySelector('.sideview-drawer-tab[data-tab=\"discrepancy\"]')"))
  expect_true(sv_wait_js(b, "!!document.querySelector('.sideview-joincheck-cdisc-title')", 30))
  g <- sv_js(b, "(() => {
    const t = document.querySelector('.sideview-joincheck-cdisc-title');
    const l = document.querySelector('.sideview-joincheck-cdisc');
    const box = document.querySelector('.sideview-joincheck').getBoundingClientRect();
    const lr = l.getBoundingClientRect(), tr = t.getBoundingClientRect();
    return { heading: t.textContent, notes: [...l.querySelectorAll('li')].map(x => x.textContent),
      before: !!(t.compareDocumentPosition(document.querySelector('.sideview-joincheck-stats')) & Node.DOCUMENT_POSITION_FOLLOWING),
      relationship: document.querySelector('.sideview-joincheck-stats dd').textContent,
      inside: lr.left >= box.left - 0.5 && lr.right <= box.right + 0.5 && tr.left >= box.left - 0.5,
      overflow: l.scrollWidth - l.clientWidth, titleFont: getComputedStyle(t).fontWeight + ' ' + getComputedStyle(t).fontSize,
      noteFont: getComputedStyle(l.querySelector('li')).fontSize }; })()")
  expect_identical(g$heading, "CDISC")
  expect_identical(g$relationship, "many-to-many")
  # spec section 6: ae (Events) and lb (Findings) have no rule and share no VISITNUM or --SEQ column
  expect_identical(unlist(g$notes), "Summarise one side first.")
  expect_true(g$before)
  expect_true(g$inside)
  expect_lte(g$overflow, 1)
  sv_js(b, "window._sideviewInstance.clearOperations()")
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("cdisc = FALSE draws no CDISC-class suggestion paths and no notes", {
  b <- sv_cdisc_keys_page(cdisc = FALSE)
  expect_true(attr(b, "sv_ready"))
  expect_equal(sv_js(b, "document.querySelectorAll('.sideview-badge-cdisc').length"), 0)
  sv_cdisc_auto_map(b)
  # heuristic suggestions (no group) still appear
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-spline-suggested').length > 0"))
  expect_equal(sv_js(b, "document.querySelectorAll('.sideview-spline-suggested-cdisc, [data-group]').length"), 0)
  m <- sv_mouse(b)
  centre <- function(card, col) sv_cdisc_centre(b, sprintf(
    "%s.querySelector('.sideview-col-port[data-col-name=\"%s\"]')", sv_card_js(card), col))
  sv_js(b, "window._sideviewInstance.clearSuggestedSplines()")
  p1 <- centre("ae", "USUBJID"); p2 <- centre("lb", "USUBJID")
  m$click(p1)
  for (t in seq(0.2, 1, by = 0.2)) b$Input$dispatchMouseEvent(type = "mouseMoved", x = p1$x + (p2$x - p1$x) * t, y = p1$y + (p2$y - p1$y) * t)
  m$click(p2)
  expect_true(sv_wait_js(b, "window._sideviewInstance.pipeline.steps.some(s => s.kind === 'join')"))
  m$click(sv_cdisc_centre(b, "document.querySelector('.sideview-drawer-tab[data-tab=\"discrepancy\"]')"))
  expect_true(sv_wait_js(b, "!!document.querySelector('.sideview-joincheck-stats')", 30))
  expect_equal(sv_js(b, "document.querySelectorAll('.sideview-joincheck-cdisc-title, .sideview-joincheck-cdisc').length"), 0)
  sv_js(b, "window._sideviewInstance.clearOperations()")
  expect_equal(attr(b, "sv_errors")(), character())
})


# ---- CDISC SUPP-- merge: Merge into button, step line, merge report, Auto Map ----
# The SUPP card is helper-cdisc.R's suppae2 named `suppae` (the tag is name-driven): AETRTEM on AESEQ
# for two AE records and AESOC2 at subject level for two subjects. Every click under test is real input.

# The merge written by hand, independently of the code generator.
sv_supp_want <- function(f) {
  skip_if_not_installed("tidyr")
  s <- f$suppae2
  aeseq <- s[s$IDVAR == "AESEQ", ] |>
    dplyr::transmute(STUDYID, USUBJID, AESEQ = as.integer(IDVARVAL), QNAM, QVAL) |>
    tidyr::pivot_wider(names_from = QNAM, values_from = QVAL)
  subj <- tidyr::pivot_wider(s[s$IDVAR == "", c("STUDYID", "USUBJID", "QNAM", "QVAL")],
                             names_from = QNAM, values_from = QVAL)
  out <- f$ae |>
    dplyr::left_join(aeseq, by = c("STUDYID", "USUBJID", "AESEQ")) |>
    dplyr::left_join(subj, by = c("STUDYID", "USUBJID"))
  attr(out$AETRTEM, "label") <- "Label AETRTEM"
  attr(out$AESOC2, "label") <- "Label AESOC2"
  as.data.frame(out)
}

# Run composed code with the tables bound by name; a lazy result is collected.
sv_supp_run <- function(code, ...) {
  env <- list2env(list(...), parent = globalenv())
  env$`%>%` <- dplyr::`%>%`
  out <- eval(parse(text = code), envir = env)
  if (inherits(out, "tbl_lazy")) out <- dplyr::collect(out)
  out <- as.data.frame(out)
  o <- order(out$AESEQ)  # a database returns rows in any order; keep the column labels
  out[] <- lapply(out, function(x) { a <- attributes(x); x <- x[o]; attributes(x) <- a; x })
  out
}

sv_supp_line <- "merge SUPPAE (2 QNAMs on AESEQ and subject) · 4 of 4 SUPP rows matched"
sv_json <- function(x) jsonlite::toJSON(x, auto_unbox = TRUE)

# Centre of an element, and whether a click there really lands on it.
sv_supp_point <- function(b, sel) sv_js(b, sprintf("(() => {
  const e = document.querySelector(%s); if (!e) return null;
  const r = e.getBoundingClientRect(), x = r.left + r.width / 2, y = r.top + r.height / 2;
  const h = document.elementFromPoint(x, y);
  return { x: x, y: y, hit: !!h && (h === e || e.contains(h)) }; })()", sv_json(sel)))

sv_supp_click <- function(b, sel) {
  p <- sv_supp_point(b, sel)
  expect_true(isTRUE(p$hit), label = paste("click lands on", sel))
  sv_mouse(b)$click(p)
}

sv_supp_drawer <- function(b, root, open) {
  sel <- sv_json(paste(root, ".sideview-drawer"))
  is_open <- function() !isTRUE(sv_js(b, sprintf("document.querySelector(%s).classList.contains('collapsed')", sel)))
  if (is_open() != open) sv_supp_click(b, paste(root, '[data-action="toggle-drawer"]'))
  Sys.sleep(0.4)
  expect_identical(is_open(), open)
}

# A known layout and an empty pipeline: ae | (gap) | suppae on one row, dm below the gap.
sv_supp_reset <- function(b, eng) {
  sv_js(b, sprintf("(() => { const e = %s, root = e.container;
    e.clearOperations(true); e.suppChecks = {}; e.suppReq = {}; e.suppPending = {}; e.reportFocus = null;
    root.querySelectorAll('.sideview-toast').forEach(t => t.remove());
    const c = n => root.querySelector('.sideview-card[data-card-name=\"' + n + '\"]');
    [['ae', 20, 90], ['dm', 820, 480], ['suppae', 1620, 90]].forEach(p => {
      c(p[0]).style.left = p[1] + 'px'; c(p[0]).style.top = p[2] + 'px'; });
    e.updateConnectors(); return true; })()", eng))
  Sys.sleep(0.3)
}

# Click Merge into AE, then read the step line and open the merge report from it.
sv_supp_merge_flow <- function(b, root, eng, chk) {
  sv_supp_drawer(b, root, open = FALSE)
  btn <- paste(root, '.sideview-card[data-card-name="suppae"] [data-action="supp-merge"]')
  expect_identical(sv_js(b, sprintf("document.querySelector(%s).getAttribute('aria-label')", sv_json(btn))), "Merge into AE")
  sv_supp_click(b, btn)
  expect_true(sv_wait_js(b, sprintf("%s.pipeline.steps.some(s => s.kind === 'supp')", eng), 30))
  sv_supp_drawer(b, root, open = TRUE)
  sv_supp_click(b, paste(root, '.sideview-drawer-tab[data-tab="pipeline"]'))
  diag <- sv_json(paste(root, '.sideview-step-list [data-step-action="supp-diag"]'))
  expect_true(sv_wait_js(b, sprintf("(() => { const d = document.querySelector(%s); return !!d && !d.classList.contains('is-pending'); })()", diag), 30))
  line <- sv_js(b, sprintf("(() => { const e = %s, s = e.pipeline.steps.filter(x => x.kind === 'supp');
    const d = document.querySelector(%s), li = d.closest('li');
    return { n: e.pipeline.steps.length, supp: s.length, table: s[0].table, of: s[0].supp,
      full: e.suppLineText(s[0]), li: li.textContent, diag: d.textContent, cls: d.className }; })()", eng, diag))
  expect_equal(line$n, 1)
  expect_equal(line$supp, 1)
  expect_identical(c(line$table, line$of), c("ae", "suppae"))
  expect_identical(line$full, sv_supp_line)
  expect_match(line$li, "merge SUPPAE (2 QNAMs on AESEQ and subject)", fixed = TRUE)
  expect_identical(trimws(line$diag), "4 of 4 SUPP rows matched")
  expect_match(line$cls, "is-ok")

  sv_supp_click(b, paste(root, '.sideview-step-list [data-step-action="supp-diag"]'))
  report <- sv_json(paste(root, '.sideview-joincheck[data-report="supp"]'))
  expect_true(sv_wait_js(b, sprintf("!!document.querySelector(%s + ' .sideview-suppcheck-columns')", report), 30))
  r <- sv_js(b, sprintf("(() => { const box = document.querySelector(%s), q = s => [...box.querySelectorAll(s)];
    const bb = box.getBoundingClientRect(), dr = box.closest('.sideview-drawer').getBoundingClientRect();
    return { tab: (document.querySelector(%s + ' .sideview-drawer-tab[aria-selected=\"true\"]') || {}).dataset.tab,
      title: box.querySelector('.sideview-suppcheck-title').textContent, cls: box.className,
      basis: !!box.querySelector('.sideview-suppcheck-basis'),
      dt: q('.sideview-suppcheck-stats dt').map(x => x.textContent), dd: q('.sideview-suppcheck-stats dd').map(x => x.textContent),
      cols: q('.sideview-suppcheck-columns li code').map(x => x.textContent),
      labels: q('.sideview-suppcheck-columns li span').map(x => x.textContent),
      head: q('table.sideview-suppcheck-preview th').map(x => x.textContent),
      rows: q('table.sideview-suppcheck-preview tbody tr').length, na: q('table.sideview-suppcheck-preview td.is-na').length,
      visible: bb.height > 40 && box.offsetParent !== null,
      fits: bb.left >= dr.left - 1 && bb.right <= dr.right + 1, overflow: box.scrollWidth - box.clientWidth }; })()",
    report, sv_json(root)))
  expect_identical(r$tab, "discrepancy")
  expect_identical(r$title, "Merge check: SUPPAE into ae")
  expect_match(r$cls, "is-ok")
  expect_false(r$basis)  # full data: no "Preview rows" note
  expect_identical(unlist(r$dt), c("ae rows", "SUPP rows", "Matched", "Orphaned", "Other RDOMAIN rows"))
  expect_identical(unlist(r$dd), as.character(c(chk$n_parent, chk$n_supp, chk$n_matched, chk$n_orphan, chk$n_other_rdomain)))
  expect_identical(unlist(r$cols), c("AETRTEM", "AESOC2"))
  expect_identical(unlist(r$labels), c("Label AETRTEM", "Label AESOC2"))
  expect_identical(unlist(r$head), c("STUDYID", "USUBJID", "AESEQ", "AETRTEM", "AESOC2"))
  prev <- as.data.frame(chk$preview)
  expect_equal(r$rows, nrow(prev))
  expect_equal(r$na, sum(is.na(prev[c("AETRTEM", "AESOC2")])))
  expect_true(r$visible)
  expect_true(r$fits)
  expect_lte(r$overflow, 1)
}

.sv_supp <- new.env()

sv_supp_page <- function() {
  skip_if_no_browser()
  root <- sv_pkg_root()
  if (!nzchar(root)) skip("SUPP browser tests need the source tree (helper-cdisc.R)")
  if (is.null(.sv_supp$page)) {
    helper <- normalizePath(file.path(root, "tests", "testthat", "helper-cdisc.R"), winslash = "/")
    .sv_supp$app <- sv_start_app(app_expr = sprintf(
      "{ source('%s'); f <- sv_cdisc_fixtures(); sideview(dm = f$dm, ae = f$ae, suppae = f$suppae2, run = FALSE) }",
      helper))
    .sv_supp$page <- sv_open_page(.sv_supp$app$url)
    withr::defer({
      try(.sv_supp$page$close(), silent = TRUE)
      try(.sv_supp$app$proc$kill(), silent = TRUE)
      .sv_supp$page <- NULL
    }, envir = testthat::teardown_env())
  }
  b <- .sv_supp$page
  # cards are 640px wide: a wide viewport leaves a gap where the ae~suppae path is clickable
  sv_set_viewport(b, 2300, 900)
  sv_supp_reset(b, "window._sideviewInstance")
  b
}

test_that("gadget: Merge into AE adds the step, its code runs, and the report shows the columns", {
  b <- sv_supp_page()
  expect_true(attr(b, "sv_ready"))
  f <- sv_cdisc_fixtures()
  chk <- sv_supp_check(f$ae, f$suppae2, "ae", "suppae")
  sv_supp_merge_flow(b, ".sideview-container", "window._sideviewInstance", chk)
  # the gadget sends no sideview_snapshot (module only): its code is the composed pipeline
  code <- sv_js(b, "window._sideviewInstance.pipeline.compose()")
  expect_no_error(parse(text = code))
  got <- sv_supp_run(code, ae = f$ae, suppae = f$suppae2)
  expect_equal(got, sv_supp_want(f), info = code)
  expect_identical(attr(got$AETRTEM, "label"), "Label AETRTEM")
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("Auto Map: clicking the SUPP suggestion adds the merge step and no join", {
  b <- sv_supp_page()
  sv_supp_drawer(b, ".sideview-container", open = FALSE)
  sv_js(b, "(() => { window._svMapped = [];
    const e = window._sideviewInstance, send = e.send; e._origSend = send;
    e.send = function (t, d) { if (/column_mapped$/.test(t)) window._svMapped.push(d); return send.apply(e, arguments); };
    return true; })()")
  on.exit(sv_js(b, "(() => { const e = window._sideviewInstance; if (e._origSend) e.send = e._origSend; return true; })()"), add = TRUE)
  sv_supp_click(b, '[data-action="suggest-mappings"]')
  grp <- "cdisc:suppae~ae"
  expect_true(sv_wait_js(b, sprintf("!!document.querySelector('path.sideview-spline-suggested-cdisc[data-kind=\"supp\"][data-group=\"%s\"]')", grp)))
  title <- sv_js(b, sprintf("(() => { const p = document.querySelector('path.sideview-spline-suggested-cdisc[data-group=\"%s\"]');
    return (p._svHit.querySelector('title') || p.querySelector('title') || {}).textContent; })()", grp))
  expect_identical(title, "Suggested CDISC merge: suppae into ae (one column per QNAM). Click to merge")
  pt <- sv_cdisc_path_point(b, grp, "USUBJID")
  expect_false(is.null(pt))
  sv_mouse(b)$click(pt)
  expect_true(sv_wait_js(b, "window._sideviewInstance.pipeline.steps.some(s => s.kind === 'supp')", 30))
  r <- sv_js(b, sprintf("(() => { const e = window._sideviewInstance, s = e.pipeline.steps;
    return { kinds: s.map(x => x.kind), table: s[0].table, supp: s[0].supp, conns: e.connections.length,
      mapped: window._svMapped.length, paths: document.querySelectorAll('path.sideview-spline-suggested-cdisc[data-group=\"%s\"]').length,
      line: e.suppLineText(s[0]) }; })()", grp))
  expect_identical(unlist(r$kinds), "supp")
  expect_identical(c(r$table, r$supp), c("ae", "suppae"))
  expect_equal(r$conns, 0)
  expect_equal(r$mapped, 0)
  expect_equal(r$paths, 0)
  expect_identical(r$line, sv_supp_line)
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("card header buttons clear the title, the badges and each other at 1400, 1024 and 560 px", {
  b <- sv_supp_page()
  for (sz in list(c(1400, 900), c(1024, 700), c(560, 520))) {
    sv_set_viewport(b, sz[1], sz[2])
    r <- sv_js(b, "(() => {
      const out = { bad: [], cards: 0 };
      const hit = (a, b) => a.left < b.right - 0.5 && b.left < a.right - 0.5 && a.top < b.bottom - 0.5 && b.top < a.bottom - 0.5;
      const sized = els => els.map(e => ({ id: e.getAttribute('data-action') || e.className, r: e.getBoundingClientRect() }))
        .filter(x => x.r.width && x.r.height);
      document.querySelectorAll('.sideview-card').forEach(card => {
        out.cards++;
        const name = card.getAttribute('data-card-name'), head = card.querySelector('.sideview-card-header');
        const hb = head.getBoundingClientRect();
        const fixed = sized([...head.querySelectorAll('.sideview-card-title, .sideview-badge')]);
        const btns = sized([...head.querySelectorAll('button')]);
        btns.forEach((x, i) => {
          fixed.forEach(t => { if (hit(x.r, t.r)) out.bad.push(name + ': ' + x.id + ' overlaps ' + t.id); });
          btns.slice(i + 1).forEach(y => { if (hit(x.r, y.r)) out.bad.push(name + ': ' + x.id + ' overlaps ' + y.id); });
          if (x.r.left < hb.left - 0.5 || x.r.right > hb.right + 0.5 || x.r.top < hb.top - 0.5 || x.r.bottom > hb.bottom + 0.5)
            out.bad.push(name + ': ' + x.id + ' outside the header');
        });
      });
      const sb = document.querySelector('.sideview-card[data-card-name=\"suppae\"] [data-action=\"supp-merge\"]');
      const lab = sb && sb.querySelector('.sideview-supp-label');
      out.btn = !!sb && sb.getBoundingClientRect().width > 0;
      out.label = !!lab && getComputedStyle(lab).display !== 'none' && lab.getBoundingClientRect().width > 0;
      out.narrow = document.querySelector('.sideview-container').classList.contains('sv-narrow');
      return out; })()")
    label <- paste(sz, collapse = "x")
    expect_equal(r$cards, 3, label = label)
    expect_equal(length(r$bad), 0, info = paste(label, paste(unlist(r$bad), collapse = "; ")))
    expect_true(r$btn, label = paste("merge button", label))
    expect_identical(r$narrow, sz[1] < 720, label = paste("sv-narrow", label))
    expect_identical(r$label, !r$narrow, label = paste("merge label", label))
  }
  sv_set_viewport(b, 1400, 900)
  expect_equal(attr(b, "sv_errors")(), character())
})

# ---- the same flow in a Shiny module, with ae as a duckdb table ----
.sv_supp_mod <- new.env()

sv_supp_module_page <- function() {
  skip_if_no_browser()
  for (pkg in c("duckdb", "DBI", "dbplyr")) skip_if_not_installed(pkg)
  root <- sv_pkg_root()
  if (!nzchar(root)) skip("SUPP browser tests need the source tree (helper-cdisc.R)")
  ready <- "(() => { const c = document.querySelector('[data-sv-ns=\"m-\"]');
    return !!c && c.querySelectorAll('.sideview-card').length === 3 && !!c._sideviewInstance; })()"
  if (is.null(.sv_supp_mod$page)) {
    dir <- tempfile("sv-supp-module-")
    dir.create(dir)
    helper <- normalizePath(file.path(root, "tests", "testthat", "helper-cdisc.R"), winslash = "/")
    writeLines(sprintf('library(shiny)
source("%s")
f <- sv_cdisc_fixtures()
con <- DBI::dbConnect(duckdb::duckdb())
DBI::dbWriteTable(con, "ae", f$ae)
onStop(function() DBI::dbDisconnect(con, shutdown = TRUE))
ui <- fluidPage(sideviewUI("m", height = "820px"))
server <- function(input, output, session) {
  sideviewServer("m", cards = list(dm = f$dm, ae = dplyr::tbl(con, "ae"), suppae = f$suppae2))
}
shinyApp(ui, server)', helper), file.path(dir, "app.R"))
    .sv_supp_mod$app <- sv_start_app(app_file = file.path(dir, "app.R"))
    .sv_supp_mod$page <- sv_open_page(.sv_supp_mod$app$url, width = 2300, height = 1000, wait_for = ready)
    withr::defer({
      try(.sv_supp_mod$page$close(), silent = TRUE)
      try(.sv_supp_mod$app$proc$kill(), silent = TRUE)
      .sv_supp_mod$page <- NULL
    }, envir = testthat::teardown_env())
  }
  b <- .sv_supp_mod$page
  sv_set_viewport(b, 2300, 1000)
  sv_js(b, "(() => { const c = document.querySelector('[data-sv-ns=\"m-\"]');
    window.scrollTo(0, c.getBoundingClientRect().top + window.scrollY); return true; })()")
  sv_supp_reset(b, "document.querySelector('[data-sv-ns=\"m-\"]')._sideviewInstance")
  b
}

test_that("module with a duckdb parent: Merge into AE, step line, snapshot code and report", {
  b <- sv_supp_module_page()
  expect_true(attr(b, "sv_ready"))
  f <- sv_cdisc_fixtures()
  chk <- sv_supp_check(f$ae, f$suppae2, "ae", "suppae")
  root <- '[data-sv-ns="m-"]'
  eng <- "document.querySelector('[data-sv-ns=\"m-\"]')._sideviewInstance"
  basis <- sv_js(b, "document.querySelector('[data-sv-ns=\"m-\"] .sideview-card[data-card-name=\"ae\"]').dataset.rowsBasis")
  expect_identical(basis, "full")  # R serves the whole lazy table
  sv_supp_merge_flow(b, root, eng, chk)
  snap <- "Shiny.shinyapp.$inputValues['m-sideview_snapshot']"
  expect_true(sv_wait_js(b, sprintf("!!%s && %s.code.indexOf('suppae_q') >= 0", snap, snap), 30))
  code <- sv_js(b, sprintf("%s.code", snap))
  expect_no_error(parse(text = code))
  expect_match(code, "copy = TRUE", fixed = TRUE)
  con <- DBI::dbConnect(duckdb::duckdb())
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  DBI::dbWriteTable(con, "ae", f$ae)
  got <- sv_supp_run(code, con = con, ae = dplyr::tbl(con, "ae"), suppae = f$suppae2)
  expect_equal(got, sv_supp_want(f), info = code)
  expect_equal(attr(b, "sv_errors")(), character())
})

# ---- the saved widget: the merge check runs in the browser ----
test_that("the saved widget merges a SUPP card in the browser without R", {
  skip_if_no_browser()
  f <- sv_cdisc_fixtures()
  env <- list2env(list(dm = f$dm, ae = f$ae, suppae = f$suppae2))
  dir <- withr::local_tempdir()
  file <- file.path(dir, "supp.html")
  w <- local(sideview_widget(dm, ae, suppae), envir = env)
  suppressMessages(save_sideview(w, file, selfcontained = FALSE))
  url <- paste0("file:///", gsub("\\\\", "/", normalizePath(file)))
  b <- sv_open_page(url, width = 2300, height = 900,
                    wait_for = "!!document.querySelector('.sideview-card[data-card-name=\"suppae\"] [data-action=\"supp-merge\"]')")
  withr::defer(try(b$close(), silent = TRUE))
  expect_true(attr(b, "sv_ready"))
  eng <- "document.querySelector('.sideview-container')._sideviewInstance"
  expect_false(sv_js(b, sprintf("%s.hasR()", eng)))
  sv_supp_reset(b, eng)
  chk <- sv_supp_check(f$ae, f$suppae2, "ae", "suppae")
  sv_supp_merge_flow(b, ".sideview-container", eng, chk)
  d <- sv_js(b, sprintf("(() => { const e = %s; return e.suppChecks[Object.keys(e.suppChecks)[0]]; })()", eng))
  for (k in c("status", "n_parent", "n_supp", "n_matched", "n_orphan", "n_other_rdomain")) {
    expect_equal(d[[k]], chk[[k]], info = k)
  }
  code <- sv_js(b, sprintf("%s.pipeline.compose()", eng))
  expect_no_error(parse(text = code))
  expect_equal(sv_supp_run(code, ae = f$ae, suppae = f$suppae2), sv_supp_want(f), info = code)
  expect_length(attr(b, "sv_errors")(), 0)
})

test_that("a widget that starts in the list view inside a hidden container lays out the canvas once it is shown", {
  skip_if_no_browser()
  env <- new.env()
  eval(parse(text = sv_fixture_code), envir = env)
  dir <- withr::local_tempdir()
  file <- file.path(dir, "hidden-list.html")
  w <- local(sideview_widget(patients, visits, view = "list"), envir = env)
  suppressMessages(save_sideview(w, file, selfcontained = FALSE))
  # a closed tab or <details>: the page starts with the widget at display:none
  html <- paste(readLines(file, warn = FALSE), collapse = "\n")
  html <- sub("</head>", "<style id=\"sv-test-hide\">.html-widget { display: none !important; }</style></head>",
              html, fixed = TRUE)
  writeLines(html, file)
  url <- paste0("file:///", gsub("\\\\", "/", normalizePath(file)))
  b <- sv_open_page(url, wait_for = "!!document.querySelector('.sideview-container')._sideviewInstance")
  withr::defer(try(b$close(), silent = TRUE))
  expect_true(attr(b, "sv_ready"))

  r <- sv_js(b, "(async () => {
    const sleep = ms => new Promise(r => setTimeout(r, ms));
    const c = document.querySelector('.sideview-container');
    const eng = c._sideviewInstance;
    const out = { startView: eng.view, hiddenWidth: c.clientWidth };
    document.getElementById('sv-test-hide').remove();   // the tab is shown
    await sleep(400);
    out.shownView = eng.view;
    c.querySelector('[data-sv-view-toggle]').click();    // List view -> Canvas
    await sleep(400);
    out.view = eng.view;
    out.rects = [...c.querySelectorAll('.sideview-card')].map(el => {
      const r = el.getBoundingClientRect();
      return { left: r.left, top: r.top, right: r.right, bottom: r.bottom, w: r.width, h: r.height };
    });
    return out;
  })()")

  expect_identical(r$startView, "list")
  expect_equal(r$hiddenWidth, 0)
  expect_identical(r$view, "canvas")
  expect_gte(length(r$rects), 2)
  for (k in seq_along(r$rects)) {
    expect_gt(r$rects[[k]]$w, 0)
    expect_gt(r$rects[[k]]$h, 0)
  }
  for (i in seq_along(r$rects)) for (j in seq_along(r$rects)) {
    if (i < j) expect_false(rect_overlap(r$rects[[i]], r$rects[[j]]), info = paste("cards", i, j))
  }
  expect_length(attr(b, "sv_errors")(), 0)
})

# --- Accessible canvas: low-vision styling (spec section 6) --------------------

.sv_access <- new.env()

sv_access_ready_js <- "!!document.querySelector('.sideview-container')._sideviewInstance && document.querySelectorAll('.sideview-card').length >= 3"
sv_access_eng <- "document.querySelector('.sideview-container')._sideviewInstance"

# One gadget page with access = TRUE, shared by the access tests (switched on again on each use).
sv_access_page <- function(width = 1360, height = 820) {
  skip_if_no_browser()
  if (is.null(.sv_access$page)) {
    .sv_access$app <- sv_start_app("sideview(patients, visits, labs, access = TRUE, run = FALSE)")
    .sv_access$page <- sv_open_page(.sv_access$app$url, width, height, wait_for = sv_access_ready_js)
    withr::defer({
      try(.sv_access$page$close(), silent = TRUE)
      try(.sv_access$app$proc$kill(), silent = TRUE)
      .sv_access$page <- NULL
    }, envir = testthat::teardown_env())
  }
  b <- .sv_access$page
  sv_set_viewport(b, width, height)
  sv_js(b, sprintf("(() => { const e = %s; if (!e.accessOn()) e.setAccess(true); return true; })()", sv_access_eng))
  b
}

sv_access_sizes <- list(c(1360, 820), c(1024, 700), c(375, 812))

# Every visible element with its own text below 16 px, and every visible control below 24 x 24 px.
sv_access_audit_js <- "(() => {
  const root = document.querySelector('.sideview-container');
  const shown = el => {
    for (let e = el; e && e !== document.documentElement; e = e.parentElement) {
      const s = getComputedStyle(e);
      if (s.display === 'none' || s.visibility === 'hidden') return false;
    }
    const r = el.getBoundingClientRect();
    return r.width > 1 && r.height > 1;
  };
  const sr = el => !!el.closest('.sv-sr-only');
  const label = el => el.tagName.toLowerCase() +
    (typeof el.className === 'string' && el.className.trim() ? '.' + el.className.trim().split(/\\s+/).join('.') : '') +
    (el.getAttribute('data-action') ? '[' + el.getAttribute('data-action') + ']' : '');
  const text = [], small = [];
  root.querySelectorAll('*').forEach(el => {
    const own = [...el.childNodes].some(n => n.nodeType === 3 && n.textContent.trim());
    if (!own || sr(el) || !shown(el)) return;
    const fs = parseFloat(getComputedStyle(el).fontSize);
    if (fs < 16 - 0.01) text.push(label(el) + ' ' + fs + 'px: ' + el.textContent.trim().slice(0, 30));
  });
  root.querySelectorAll('button, [role=switch], input, select, a[href], .sideview-col-port').forEach(el => {
    if (sr(el) || !shown(el)) return;
    const r = el.getBoundingClientRect();
    if (r.width < 24 - 0.5 || r.height < 24 - 0.5) small.push(label(el) + ' ' + Math.round(r.width * 10) / 10 + 'x' + Math.round(r.height * 10) / 10);
  });
  return { text: [...new Set(text)], small: [...new Set(small)] };
})()"

# Puts the page in each state the low-vision rules cover and audits each.
sv_access_states <- function(b) {
  out <- list()
  audit <- function(name) out[[name]] <<- sv_js(b, sv_access_audit_js)
  sv_js(b, sprintf("(async () => { %s.showToast('Saved the workspace.', 'info');
    await new Promise(r => setTimeout(r, 300)); return true; })()", sv_access_eng))
  audit("canvas + toast")
  tabs <- unlist(sv_js(b, "[...document.querySelectorAll('.sideview-drawer-tabs [data-tab]')].map(t => t.dataset.tab)"))
  for (t in tabs) {
    sv_js(b, sprintf("(async () => {
      const d = document.querySelector('.sideview-drawer');
      if (d.classList.contains('collapsed')) document.querySelector('[data-action=\"toggle-drawer\"]').click();
      document.querySelector('.sideview-drawer-tabs [data-tab=\"%s\"]').click();
      await new Promise(r => setTimeout(r, 300)); return true; })()", t))
    audit(paste("drawer", t))
  }
  sv_js(b, "(async () => { const d = document.querySelector('.sideview-drawer');
    if (!d.classList.contains('collapsed')) document.querySelector('[data-action=\"toggle-drawer\"]').click();
    await new Promise(r => setTimeout(r, 300));
    document.querySelector('.sideview-ai-input').focus(); await new Promise(r => setTimeout(r, 100)); return true; })()")
  audit("AI bar focused")
  sv_js(b, sprintf("(async () => { const c = %s;
    c.querySelector('[data-action=\"filter-col\"]').click(); await new Promise(r => setTimeout(r, 300)); return true; })()",
    sv_card_js("patients")))
  audit("filter popover")
  sv_js(b, sprintf("(async () => { const e = %s;
    if (e._activePopover && e._activePopover._closePopover) e._activePopover._closePopover();
    const p = document.querySelector('.sideview-filter-popover'); if (p) p.remove();
    e.toggleShortcuts(true); await new Promise(r => setTimeout(r, 200)); return true; })()", sv_access_eng))
  audit("? dialog")
  sv_js(b, sprintf("(async () => { const e = %s; e.toggleShortcuts(false); e.toggleSearch(true);
    const i = document.querySelector('.sideview-search-scrim input');
    if (i) { i.value = 'pat'; i.dispatchEvent(new Event('input', {bubbles: true})); }
    await new Promise(r => setTimeout(r, 300)); return true; })()", sv_access_eng))
  audit("search dialog")
  sv_js(b, sprintf("(() => { %s.toggleSearch(false); return true; })()", sv_access_eng))
  out
}

# One join, patients.patient_id -> labs.patient_id (kept if it is already there).
sv_access_join <- function(b) {
  sv_js(b, sprintf("(async () => {
    const sleep = ms => new Promise(r => setTimeout(r, ms));
    const fire = el => { const x = el.getBoundingClientRect(); ['pointerdown','mousedown','pointerup','mouseup','click'].forEach(t => el.dispatchEvent(new MouseEvent(t, {bubbles: true, button: 0, clientX: x.x + 2, clientY: x.y + 2}))); };
    const pat = %s, labs = %s;
    if (!document.querySelector('.sideview-connector-path:not(.sideview-connector-draft):not(.sideview-spline-suggested)')) {
      fire(pat.querySelector('.sideview-col-port[data-col-name=\"patient_id\"]')); await sleep(150);
      fire(labs.querySelector('.sideview-col-port[data-col-name=\"patient_id\"]')); await sleep(600);
    }
    return true;
  })()", sv_card_js("patients"), sv_card_js("labs")))
}

sv_access_clear <- function(b) {
  sv_js(b, "(async () => { document.querySelector('[data-action=\"clear-operation\"]').click();
    await new Promise(r => setTimeout(r, 300)); return true; })()")
}

test_that("access: every text is >= 16px and every control >= 24px", {
  b <- sv_access_page()
  sv_access_join(b)
  for (sz in sv_access_sizes) {
    sv_set_viewport(b, sz[1], sz[2])
    states <- sv_access_states(b)
    for (nm in names(states)) {
      label <- paste(paste(sz, collapse = "x"), nm)
      expect_identical(unlist(states[[nm]]$text), NULL, label = paste(label, "text below 16px"))
      expect_identical(unlist(states[[nm]]$small), NULL, label = paste(label, "controls below 24px"))
    }
  }
  sv_set_viewport(b, 1360, 820)
  sv_access_clear(b)
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("access: chrome does not overlap", {
  b <- sv_access_page()
  for (sz in sv_access_sizes) {
    sv_set_viewport(b, sz[1], sz[2])
    rects <- sv_js(b, "(() => {
      const r = s => { const e = document.querySelector(s); if (!e || getComputedStyle(e).display === 'none' || getComputedStyle(e).visibility === 'hidden') return null; const x = e.getBoundingClientRect(); return x.width && x.height ? x.toJSON() : null; };
      return { toolbar: r('.sideview-toolbar'), palette: r('.sideview-palette'), ai: r('.sideview-ai-bar'), vw: innerWidth, vh: innerHeight };
    })()")
    label <- paste(sz, collapse = "x")
    expect_false(rect_overlap(rects$toolbar, rects$palette), info = paste("toolbar/palette", label))
    expect_false(rect_overlap(rects$toolbar, rects$ai), info = paste("toolbar/ai", label))
    for (nm in c("toolbar", "palette", "ai")) {
      r <- rects[[nm]]
      if (is.null(r)) next
      expect_true(r$left >= 0 && r$right <= rects$vw + 1 && r$bottom <= rects$vh + 1,
                  info = paste(nm, "inside window", label))
    }
    # The open drawer stays clear of the top bar and the AI bar, inside the window, and scrolls.
    r <- sv_js(b, "(async () => {
      const d = document.querySelector('.sideview-drawer');
      if (d.classList.contains('collapsed')) document.querySelector('[data-action=\"toggle-drawer\"]').click();
      await new Promise(r => setTimeout(r, 400));
      const box = s => { const e = document.querySelector(s); return e ? e.getBoundingClientRect().toJSON() : null; };
      const out = { drawer: box('.sideview-drawer'), toolbar: box('.sideview-toolbar'), ai: box('.sideview-ai-bar'),
                    scrolls: getComputedStyle(d.querySelector('.sideview-drawer-content')).overflowY,
                    vw: innerWidth, vh: innerHeight };
      document.querySelector('[data-action=\"toggle-drawer\"]').click();
      await new Promise(r => setTimeout(r, 300));
      return out;
    })()")
    expect_false(rect_overlap(r$drawer, r$toolbar), info = paste("drawer/toolbar", label))
    expect_false(rect_overlap(r$drawer, r$ai), info = paste("drawer/ai", label))
    expect_true(r$drawer$bottom <= r$vh + 1 && r$drawer$right <= r$vw + 1, info = paste("drawer inside", label))
    expect_true(r$scrolls %in% c("auto", "scroll"), info = paste("drawer scrolls", label))
  }
  sv_set_viewport(b, 1360, 820)
})

sv_access_port_check_js <- function() sprintf("(async () => {
  await new Promise(r => setTimeout(r, 300));
  const pat = %s, labs = %s;
  const p1 = pat.querySelector('.sideview-col-port[data-col-name=\"patient_id\"]');
  const p2 = labs.querySelector('.sideview-col-port[data-col-name=\"patient_id\"]');
  const path = document.querySelector('.sideview-connector-path:not(.sideview-connector-draft):not(.sideview-spline-suggested)');
  if (!path) return { start: 999, end: 999 };
  const len = path.getTotalLength(), m = path.getScreenCTM();
  const pt = p => new DOMPoint(p.x, p.y).matrixTransform(m);
  const a = pt(path.getPointAtLength(0)), z = pt(path.getPointAtLength(len));
  const c = el => { const x = el.getBoundingClientRect(); return { x: x.x + x.width / 2, y: x.y + x.height / 2 }; };
  const c1 = c(p1), c2 = c(p2), d = (u, v) => Math.hypot(u.x - v.x, u.y - v.y);
  return { start: Math.min(d(a, c1), d(a, c2)), end: Math.min(d(z, c1), d(z, c2)) };
})()", sv_card_js("patients"), sv_card_js("labs"))

test_that("access: splines stay on their ports after the switch flips", {
  b <- sv_access_page()
  sv_access_join(b)
  for (on in c(TRUE, FALSE, TRUE)) {
    sv_js(b, sprintf("%s.setAccess(%s)", sv_access_eng, tolower(on)))
    r <- sv_js(b, sv_access_port_check_js())
    expect_lt(r$start, 6, label = paste("start, access", on))
    expect_lt(r$end, 6, label = paste("end, access", on))
  }
  sv_access_clear(b)
})

test_that("access: a user-sized card keeps its size; switching off restores the layout", {
  b <- sv_access_page()
  sv_js(b, sprintf("(() => { const e = %s; e.setAccess(false); e.panzoom.zoom(1); e.panzoom.pan(0, 0); return true; })()", sv_access_eng))
  Sys.sleep(0.3)
  geo <- function() sv_js(b, "(() => { const o = {}; document.querySelectorAll('.sideview-card').forEach(c => {
    o[c.getAttribute('data-card-name')] = { left: c.style.left, top: c.style.top, w: c.offsetWidth, h: c.offsetHeight }; });
    return o; })()")
  # Resize patients by a real drag on its bottom-right corner.
  corner <- sv_js(b, sprintf("(() => { const r = %s.getBoundingClientRect(); return { x: r.right - 3, y: r.bottom - 3 }; })()",
                             sv_card_js("patients")))
  mouse <- function(type, x, y) b$Input$dispatchMouseEvent(type = type, x = x, y = y, button = "left",
                                                          clickCount = if (type == "mouseMoved") 0 else 1)
  mouse("mouseMoved", corner$x, corner$y)
  mouse("mousePressed", corner$x, corner$y)
  for (t in seq(0.25, 1, by = 0.25)) mouse("mouseMoved", corner$x + 60 * t, corner$y - 60 * t)
  mouse("mouseReleased", corner$x + 60, corner$y - 60)
  Sys.sleep(0.3)
  expect_identical(sv_js(b, sprintf("%s.getAttribute('data-sv-user-sized')", sv_card_js("patients"))), "true")
  expect_null(sv_js(b, sprintf("%s.getAttribute('data-sv-user-sized')", sv_card_js("visits"))))
  before <- geo()
  sv_js(b, sprintf("%s.setAccess(true)", sv_access_eng))
  Sys.sleep(0.3)
  on <- geo()
  expect_equal(on$patients$w, before$patients$w)
  expect_equal(on$patients$h, before$patients$h)
  grew <- vapply(c("visits", "labs"), function(n) on[[n]]$w > before[[n]]$w || on[[n]]$h > before[[n]]$h, TRUE)
  expect_true(any(grew))
  sv_js(b, sprintf("%s.setAccess(false)", sv_access_eng))
  Sys.sleep(0.3)
  expect_equal(geo(), before)
  sv_js(b, sprintf("%s.setAccess(true)", sv_access_eng))
})

test_that("access: the contrast tokens beat theme =", {
  skip_if_no_browser()
  app <- sv_start_app("sideview(patients, visits, labs, theme = sv_theme(primary = '#ffcc00'), access = TRUE, run = FALSE)")
  b <- sv_open_page(app$url, 1360, 820, wait_for = sv_access_ready_js)
  withr::defer({
    try(b$close(), silent = TRUE)
    try(app$proc$kill(), silent = TRUE)
  })
  path <- system.file("www", "sideview.css", package = "sideview")
  if (nzchar(sv_pkg_root())) path <- file.path(sv_pkg_root(), "inst", "www", "sideview.css")
  lines <- readLines(path, warn = FALSE)
  block <- function(sel) {
    start <- which(trimws(lines) == paste0(sel, " {"))[1]
    end <- start + which(trimws(lines[(start + 1):length(lines)]) == "}")[1]
    body <- lines[(start + 1):(end - 1)]
    body <- body[grepl("^\\s*--sv-", body)]
    vals <- trimws(sub("\\s*!important\\s*;\\s*$", "", sub("^[^:]+:", "", body)))
    stats::setNames(vals, trimws(sub(":.*$", "", body)))
  }
  r <- sv_js(b, "(() => { const c = document.querySelector('.sideview-container'), s = getComputedStyle(c);
    return { dark: matchMedia('(prefers-color-scheme: dark)').matches, cls: c.className,
             inline: c.style.getPropertyValue('--sv-primary'),
             primaryText: s.getPropertyValue('--sv-primary-text').trim(),
             connector: s.getPropertyValue('--sv-connector-color').trim(),
             ring: s.getPropertyValue('--sv-focus-ring').trim() }; })()")
  expect_match(r$inline, "#ffcc00", fixed = TRUE) # theme = is still written inline
  expect_match(r$cls, "sv-theme-auto", fixed = TRUE)
  expect_match(r$cls, "sv-access", fixed = TRUE)
  want <- block(".sideview-container.sv-access")
  if (isTRUE(r$dark)) want <- block(".sideview-container.sv-access.sv-theme-auto")
  expect_identical(tolower(r$primaryText), tolower(want[["--sv-primary-text"]]))
  expect_identical(tolower(r$connector), tolower(want[["--sv-connector-color"]]))
  expect_identical(tolower(r$ring), tolower(want[["--sv-focus-ring"]]))
})

test_that("access: colour-only badges carry text or a shape", {
  b <- sv_access_page()
  sv_access_join(b)
  r <- sv_js(b, sprintf("(async () => {
    const sleep = ms => new Promise(r => setTimeout(r, ms));
    const e = %s, labs = %s;
    const ids = {}; e.cards.forEach((m, id) => { ids[m.name] = id; });
    e.setCdiscTags({ [ids.labs]: { domain: 'LB', standard: 'SDTM' } });
    for (let i = 0; i < 40 && !document.querySelector('.sideview-step-diag:not(.is-pending)'); i++) await sleep(150);
    const td = labs.querySelector('tbody tr[data-row-index] td');
    td.classList.add('sideview-discrepancy-fuzzy');
    const own = el => el ? (el.textContent || '').trim() : '';
    const before = el => el ? getComputedStyle(el, '::before').content : 'none';
    const badge = document.querySelector('.sideview-badge-cdisc');
    const diag = document.querySelector('.sideview-step-diag');
    const jc = document.querySelector('.sideview-joincheck');
    const jcBefore = cls => { jc.classList.add(cls); const v = getComputedStyle(jc, '::before').content; jc.classList.remove(cls); return v; };
    const out = { cdisc: own(badge), cdiscBefore: before(badge), diag: own(diag), disc: before(td),
                  warn: jcBefore('is-warn'), error: jcBefore('is-error') };
    td.classList.remove('sideview-discrepancy-fuzzy');
    e.setCdiscTags({ [ids.labs]: null });
    return out;
  })()", sv_access_eng, sv_card_js("labs")))
  sv_access_clear(b)
  # A CDISC tag names its standard (colour alone told SDTM, SEND and ADaM apart).
  expect_true(nzchar(r$cdisc))
  expect_match(r$cdiscBefore, "SDTM", fixed = TRUE)
  # The key-check state carries its text.
  expect_true(nzchar(r$diag))
  # The join check box names its severity in text, not by colour alone.
  expect_identical(r$warn, "\"Warning\"")
  expect_identical(r$error, "\"Error\"")
  # A discrepancy mark gets a shape (a ::before mark) as well as its tint.
  expect_false(r$disc %in% c("none", "normal", ""))
})

# ---- derived cards on the canvas (D1, Task 8) ----

sv_dv_app <- paste0(
  "local({ dm <- data.frame(STUDYID = 'SV-001', DOMAIN = 'DM', USUBJID = paste0('SV-001-', 1:4), AGE = c(34, 51, 62, 45), stringsAsFactors = FALSE);",
  "ae <- data.frame(STUDYID = 'SV-001', DOMAIN = 'AE', USUBJID = paste0('SV-001-', c(1:4, 8, 9)), AESEQ = 1:6,",
  "AETERM = c('Headache', 'Nausea', 'Rash', 'Cough', 'Fever', 'Chills'), stringsAsFactors = FALSE);",
  "sideview(ae, dm, run = FALSE) })")

sv_dv_eng <- "document.querySelector('.sideview-container')._sideviewInstance"

sv_dv_open <- function(connect = TRUE) {
  skip_if_no_browser()
  app <- sv_start_app(sv_dv_app)
  b <- sv_open_page(app$url, 1400, 900)
  withr::defer_parent({
    try(b$close(), silent = TRUE)
    try(app$proc$kill(), silent = TRUE)
  })
  if (connect) {
    sv_js(b, sprintf("(() => { const e = %s; e.addConnections([{fromTable: 'ae', fromCol: 'USUBJID', toTable: 'dm', toCol: 'USUBJID', type: 'left_join'}]); return true; })()", sv_dv_eng))
  }
  b
}

sv_dv_card_n <- function(b) sv_js(b, "document.querySelectorAll('.sideview-card').length")

sv_dv_click_offer <- function(b) {
  expect_true(sv_wait_js(b, "!!document.querySelector('.sideview-step-diag.is-ok, .sideview-step-diag.is-warn')", timeout = 60))
  # the step's key check opens the join check in the drawer, where the offer button is
  sv_js(b, "document.querySelector('.sideview-drawer').classList.remove('collapsed'); document.querySelector('.sideview-drawer-tab[data-tab=discrepancy]').click(); true")
  expect_true(sv_wait_js(b, "(() => { const x = document.querySelector('[data-action=\"derive-open\"]'); if (!x) return false; x.scrollIntoView({block: 'center'}); const r = x.getBoundingClientRect(); const h = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2); return !!h && (h === x || x.contains(h)); })()", timeout = 60))
  pt <- sv_js(b, "(() => { const r = document.querySelector('[data-action=\"derive-open\"]').getBoundingClientRect();
    return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; })()")
  for (type in c("mousePressed", "mouseReleased")) {
    b$Input$dispatchMouseEvent(type = type, x = pt$x, y = pt$y, button = "left", clickCount = 1)
  }
}

test_that("a derived card opens from the join check, once, and undo and redo take it away and back", {
  b <- sv_dv_open()
  expect_equal(sv_dv_card_n(b), 2)
  sv_dv_click_offer(b)
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-card').length === 3", timeout = 60))
  # the card is placed clear of the others
  r <- sv_js(b, "[...document.querySelectorAll('.sideview-card')].map(c => { const r = c.getBoundingClientRect();
    return { name: c.getAttribute('data-card-name') || c.dataset.cardName || '', left: r.left, top: r.top, right: r.right, bottom: r.bottom }; })")
  expect_equal(length(r), 3)
  for (i in 1:3) for (j in seq_len(3)) if (i < j) expect_false(rect_overlap(r[[i]], r[[j]]))
  expect_true(sv_js(b, "!!document.querySelector('.sideview-card[data-derived=\"true\"]')"))
  # the step is in the pipeline and the code writes the table
  steps <- sv_js(b, sprintf("%s.pipeline.steps.filter(s => s.kind === 'derive').map(s => s.table)", sv_dv_eng))
  expect_equal(length(steps), 1)
  expect_match(sv_js(b, sprintf("%s.pipeline.compose()", sv_dv_eng)), "dplyr::anti_join(", fixed = TRUE)
  expect_match(sv_js(b, sprintf("%s.pipeline.compose()", sv_dv_eng)), paste0(steps[[1]], " <- "), fixed = TRUE)
  # a second click finds the card there: no second card, no second step
  sv_dv_click_offer(b)
  Sys.sleep(1.5)
  expect_equal(sv_dv_card_n(b), 3)
  expect_equal(sv_js(b, sprintf("%s.pipeline.steps.filter(s => s.kind === 'derive').length", sv_dv_eng)), 1)
  rows <- sv_js(b, "document.querySelector('.sideview-card[data-derived=\"true\"]').querySelectorAll('tbody tr[data-row-index]').length")
  # undo removes exactly the derive step and its card; redo brings both back
  sv_js(b, sprintf("%s.undoPipeline(); true", sv_dv_eng))
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-card').length === 2", timeout = 30))
  expect_equal(sv_js(b, sprintf("%s.pipeline.steps.filter(s => s.kind === 'derive').length", sv_dv_eng)), 0)
  sv_js(b, sprintf("%s.redoPipeline(); true", sv_dv_eng))
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-card').length === 3", timeout = 60))
  expect_equal(sv_js(b, sprintf("%s.pipeline.steps.filter(s => s.kind === 'derive').length", sv_dv_eng)), 1)
  expect_equal(sv_js(b, "document.querySelector('.sideview-card[data-derived=\"true\"]').querySelectorAll('tbody tr[data-row-index]').length"), rows)
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("the Pipeline tab lists the derive step as text", {
  b <- sv_dv_open()
  sv_dv_click_offer(b)
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-card').length === 3", timeout = 60))
  txt <- sv_js(b, "(() => { const s = document.querySelector('.sideview-step.is-derive .sideview-step-text'); return s ? s.textContent : ''; })()")
  expect_match(txt, "^Derived: ae_unmatched_dm from ae and dm")
  # the offer JSON is never put in the page
  expect_false(grepl("{", sv_js(b, "(document.querySelector('.sideview-derive-offers') || {outerHTML: ''}).outerHTML"), fixed = TRUE))
})

test_that("a saved workspace opened with openState() brings its derived card back where it was", {
  b <- sv_dv_open()
  sv_dv_click_offer(b)
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-card').length === 3", timeout = 60))
  st <- sv_js(b, sprintf("JSON.stringify(%s.getState())", sv_dv_eng))
  pos0 <- sv_js(b, sprintf("(() => { const m = [...%s.cards.values()].find(x => x.name === 'ae_unmatched_dm'); return [m.x, m.y]; })()", sv_dv_eng))
  b2 <- sv_dv_open(connect = FALSE)
  expect_equal(sv_dv_card_n(b2), 2)
  # the real Open path: clear, apply, then R builds the derived card from the saved step
  sv_js(b2, sprintf("(() => { %s.openState(%s); return true; })()", sv_dv_eng, st))
  expect_true(sv_wait_js(b2, "document.querySelectorAll('.sideview-card').length === 3", timeout = 60))
  pos1 <- sv_js(b2, sprintf("(() => { const m = [...%s.cards.values()].find(x => x.name === 'ae_unmatched_dm'); return [m.x, m.y]; })()", sv_dv_eng))
  expect_equal(unlist(pos1), unlist(pos0))
  expect_equal(sv_js(b2, sprintf("%s.pipeline.steps.filter(s => s.kind === 'derive').length", sv_dv_eng)), 1)
  expect_equal(sv_js(b2, "document.querySelectorAll('.sideview-toast-danger').length"), 0)
})

test_that("undo while a derive request is in flight: the late card goes, the step does not come back, redo still works", {
  b <- sv_dv_open()
  sv_dv_click_offer(b)
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-card').length === 3", timeout = 60))
  steps_n <- function() sv_js(b, sprintf("%s.pipeline.steps.filter(s => s.kind === 'derive').length", sv_dv_eng))
  # hold the reconcile request back: undo drops the card, redo asks R for it again, the reply is withheld
  sv_js(b, sprintf("(() => { const e = %s; e._held = []; e._origSend = e.send;
    e.send = function (n, v) { if (n === 'derive_request') { e._held.push([n, v]); return true; } return e._origSend.apply(e, arguments); };
    e.undoPipeline(); return true; })()", sv_dv_eng))
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-card').length === 2", timeout = 30))
  expect_equal(steps_n(), 0)
  sv_js(b, sprintf("%s.redoPipeline(); true", sv_dv_eng))
  expect_true(sv_wait_js(b, sprintf("%s._held.length === 1", sv_dv_eng), timeout = 30))
  expect_equal(steps_n(), 1)
  # undo again before R answers
  sv_js(b, sprintf("%s.undoPipeline(); true", sv_dv_eng))
  expect_equal(steps_n(), 0)
  # R answers late
  sv_js(b, sprintf("(() => { const e = %s; e.send = e._origSend; e._held.forEach(h => e.send(h[0], h[1])); return true; })()", sv_dv_eng))
  Sys.sleep(3)
  expect_equal(sv_dv_card_n(b), 2)
  expect_equal(sv_js(b, sprintf("%s.pipeline.steps.filter(s => s.kind === 'derive').length", sv_dv_eng)), 0)
  expect_gte(sv_js(b, sprintf("%s.pipeline.redoStack.length", sv_dv_eng)), 1)
  sv_js(b, sprintf("%s.redoPipeline(); true", sv_dv_eng))
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-card').length === 3", timeout = 60))
  expect_equal(sv_js(b, sprintf("%s.pipeline.steps.filter(s => s.kind === 'derive').length", sv_dv_eng)), 1)
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("module: removing an input removes both derived cards quietly; adding it back brings them back; a failed rebuild is quiet", {
  skip_if_no_browser()
  app <- sv_start_app(paste0(
    "{ dm <<- data.frame(STUDYID = 'SV-001', DOMAIN = 'DM', USUBJID = paste0('SV-001-', 1:4), AGE = c(34, 51, 62, 45), stringsAsFactors = FALSE);",
    "ae <<- data.frame(STUDYID = 'SV-001', DOMAIN = 'AE', USUBJID = paste0('SV-001-', c(1:4, 8, 9)), AESEQ = 1:6, stringsAsFactors = FALSE);",
    "shiny::shinyApp(shiny::fluidPage(sideview::sideviewUI('m', height = '780px')),",
    "function(input, output, session) { px <- sideview::sideviewServer('m', cards = list(ae = ae, dm = dm));",
    "shiny::observeEvent(input$rm, sideview::sv_remove_card(px, input$rm));",
    "shiny::observeEvent(input$add, sideview::sv_add_card(px, ae, 'ae'));",
    "shiny::observeEvent(input$bad, sideview::sv_replace_card(px, 'ae', ae[, c('STUDYID', 'AESEQ')])) }) }"))
  b <- sv_open_page(app$url, 1400, 900, wait_for = sv_acc_ready)
  withr::defer({
    try(b$close(), silent = TRUE)
    try(app$proc$kill(), silent = TRUE)
  })
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-card').length === 2", timeout = 60))
  danger <- function() sv_js(b, "document.querySelectorAll('.sideview-toast-danger').length")
  n_steps <- function() sv_js(b, sprintf("%s.pipeline.steps.filter(s => s.kind === 'derive').length", sv_dv_eng))
  sv_js(b, sprintf("%s.addConnections([{fromTable: 'ae', fromCol: 'USUBJID', toTable: 'dm', toCol: 'USUBJID', type: 'left_join'}]); true", sv_dv_eng))
  sv_dv_click_offer(b)
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-card').length === 3", timeout = 60))
  # the second level: the derived card joined to dm, its own unmatched rows
  sv_js(b, sprintf("%s.addConnections([{fromTable: 'ae_unmatched_dm', fromCol: 'USUBJID', toTable: 'dm', toCol: 'USUBJID', type: 'left_join'}]); true", sv_dv_eng))
  expect_true(sv_wait_js(b, sprintf("Object.values(%s._deriveOffers).some(o => o.inputs[0] === 'ae_unmatched_dm')", sv_dv_eng), timeout = 60))
  sv_js(b, sprintf("(() => { const e = %s; const o = Object.values(e._deriveOffers).find(o => o.inputs[0] === 'ae_unmatched_dm'); return e.requestDerive(o); })()", sv_dv_eng))
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-card').length === 4", timeout = 60))
  expect_equal(n_steps(), 2)
  rows <- function() sv_js(b, "[...document.querySelectorAll('.sideview-card[data-derived=true]')].map(c => c.querySelectorAll('tbody tr[data-row-index]').length).sort()")
  rows0 <- unlist(rows())
  expect_equal(danger(), 0)

  # the host removes the input: both derived cards go, with no refused request and no danger toast
  sv_js(b, "Shiny.setInputValue('rm', 'ae', {priority: 'event'}); true")
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-card').length === 1", timeout = 30))
  Sys.sleep(2)
  expect_equal(sv_dv_card_n(b), 1)
  expect_equal(danger(), 0)
  expect_equal(n_steps(), 2)
  # the input comes back: both derived cards are rebuilt from their steps, with the same content
  sv_js(b, "Shiny.setInputValue('add', Math.random(), {priority: 'event'}); true")
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-card').length === 4", timeout = 90))
  expect_equal(n_steps(), 2)
  expect_equal(unlist(rows()), rows0)
  expect_equal(danger(), 0)

  # a replace R cannot rebuild from: the derived cards are removed, nothing is asked of R again, no danger toast
  sv_js(b, sprintf("(() => { const e = %s; e._sentNames = []; const o = e.send; e.send = function (n, v) { e._sentNames.push(n); return o.apply(e, arguments); }; return true; })()", sv_dv_eng))
  sv_js(b, "Shiny.setInputValue('bad', Math.random(), {priority: 'event'}); true")
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-card[data-derived=true]').length === 0", timeout = 30))
  Sys.sleep(2)
  expect_equal(danger(), 0)
  expect_false("derive_request" %in% unlist(sv_js(b, sprintf("%s._sentNames", sv_dv_eng))))
  expect_equal(n_steps(), 2)
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("module: replacing a SUPP card updates the plan of its derived card, so the code reads the new IDVAR", {
  skip_if_no_browser()
  app <- sv_start_app(paste0(
    "{ sae <<- data.frame(USUBJID = c('S1', 'S2'), AESEQ = 1:2, AESPID = c(7L, 8L), stringsAsFactors = FALSE);",
    "supp <<- data.frame(RDOMAIN = 'AE', USUBJID = c('S1', 'S2', 'S2'), IDVAR = 'AESEQ', IDVARVAL = c('1', '9', 'x'), QNAM = 'AETRTEM', QVAL = 'Y', stringsAsFactors = FALSE);",
    "supp2 <<- rbind(supp, data.frame(RDOMAIN = 'AE', USUBJID = 'S1', IDVAR = 'AESPID', IDVARVAL = '7', QNAM = 'AEX', QVAL = 'N', stringsAsFactors = FALSE));",
    "shiny::shinyApp(shiny::fluidPage(sideview::sideviewUI('m', height = '780px')),",
    "function(input, output, session) { px <- sideview::sideviewServer('m', cards = list(sae = sae, suppae = supp));",
    "shiny::observeEvent(input$rep, sideview::sv_replace_card(px, 'suppae', supp2)) }) }"))
  b <- sv_open_page(app$url, 1400, 900, wait_for = sv_acc_ready)
  withr::defer({
    try(b$close(), silent = TRUE)
    try(app$proc$kill(), silent = TRUE)
  })
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-card').length === 2", timeout = 60))
  sv_js(b, sprintf("%s.requestDerive({op: 'supp_orphans', inputs: ['sae', 'suppae'], args: {rdomain: 'AE'}}); true", sv_dv_eng))
  expect_true(sv_wait_js(b, "document.querySelectorAll('.sideview-card').length === 3", timeout = 60))
  step <- sprintf("%s.pipeline.steps.filter(s => s.kind === 'derive')[0]", sv_dv_eng)
  expect_equal(unlist(sv_js(b, sprintf("%s.args.plan.idvars.map(v => v.idvar)", step))), "AESEQ")
  expect_false(grepl("AESPID", sv_js(b, sprintf("%s.pipeline.compose()", sv_dv_eng)), fixed = TRUE))
  sv_js(b, "Shiny.setInputValue('rep', Math.random(), {priority: 'event'}); true")
  expect_true(sv_wait_js(b, sprintf("%s.args.plan.idvars.some(v => v.idvar === 'AESPID')", step), timeout = 60))
  expect_equal(sv_js(b, sprintf("%s.pipeline.steps.filter(s => s.kind === 'derive').length", sv_dv_eng)), 1)
  expect_true(grepl("AESPID", sv_js(b, sprintf("%s.pipeline.compose()", sv_dv_eng)), fixed = TRUE))
  # the replace made the earlier history stale: one undo must not bring back the old plan
  expect_false(isTRUE(sv_js(b, sprintf("%s.pipeline.canUndo()", sv_dv_eng))))
  sv_js(b, sprintf("%s.pipeline.undo(); true", sv_dv_eng))
  expect_true("AESPID" %in% unlist(sv_js(b, sprintf("%s.args.plan.idvars.map(v => v.idvar)", step))))
  expect_true(grepl("AESPID", sv_js(b, sprintf("%s.pipeline.compose()", sv_dv_eng)), fixed = TRUE))
  expect_equal(sv_dv_card_n(b), 3)
  expect_equal(attr(b, "sv_errors")(), character())
})

# --- Undo and redo keep the splines in line with the join steps ---------------------

test_that("undoing a connection takes its spline off the canvas and the saved state; redo draws it back", {
  skip_if_no_browser()
  b <- sv_shared_page()
  r <- sv_js(b, paste0("(async () => {", sv_pipeline_helpers_js, "
    sv.clearOperations(true); await sleep(300);
    const pat = ", sv_card_js("patients"), ", labs = ", sv_card_js("labs"), ";
    const n = () => ({ conns: sv.getState().connections.length, paths: document.querySelectorAll('.sideview-connector-path').length });
    fire(pat.querySelector('.sideview-col-port[data-col-name=\"patient_id\"]')); await sleep(150);
    fire(labs.querySelector('.sideview-col-port[data-col-name=\"patient_id\"]')); await sleep(500);
    const connected = n();
    sv.undoPipeline(); await sleep(300);
    const undone = n();
    sv.redoPipeline(); await sleep(300);
    const redone = n();
    sv.clearOperations(true); await sleep(300);
    return { connected, undone, redone };
  })()"))
  expect_equal(r$connected$conns, 1)
  expect_equal(r$connected$paths, 1)
  expect_equal(r$undone$conns, 0)
  expect_equal(r$undone$paths, 0)
  expect_equal(r$redone$conns, 1)
  expect_equal(r$redone$paths, 1)
  expect_length(attr(b, "sv_errors")(), 0)
})

# ---- the Stack drawer tab (D2, Task 6) ----

test_that("Stack tab: pick, check, open", {
  skip_if_no_browser()
  app <- sv_start_app(sv_stk_app)
  b <- sv_open_page(app$url, 1400, 900)
  withr::defer(try(b$close(), silent = TRUE))
  withr::defer(try(app$proc$kill(), silent = TRUE))
  expect_true(attr(b, "sv_ready"))
  sv_stk_open_tab(b)
  expect_equal(sv_js(b, "document.querySelector('.sideview-drawer-tab[data-tab=stack]').textContent"), "Stack")
  sv_stk_pick_check(b)
  heads <- unlist(sv_js(b, "[...document.querySelectorAll('.sideview-stack-table thead th')].map(th => th.textContent)"))
  expect_equal(heads, c("Column", "wave2", "wave1", "Status"))
  expect_equal(sv_js(b, "document.querySelector('.sideview-stack-table caption').textContent"), "Columns of the stack, in order")
  expect_equal(sv_js(b, "document.querySelectorAll('.sideview-stack-table thead th[scope=col]').length"), 4)
  # a near-miss checkbox is off by default
  expect_false(sv_js(b, "document.querySelector('[data-stack-rename]').checked"))
  before <- paste(unlist(sv_js(b, "[...document.querySelectorAll('.sideview-stack-text li')].map(x => x.textContent)")), collapse = " | ")
  # change the type of age to num: the check is asked again and the NA count text changes
  sv_js(b, "(() => { const s = document.querySelector('select[data-stack-cast=age]'); s.focus(); s.value = 'num'; s.dispatchEvent(new Event('change', {bubbles: true})); return true; })()")
  expect_true(sv_wait_js(b, "(() => { const s = document.querySelector('select[data-stack-cast=age]'); return !!s && s.value === 'num' && /NA/.test([...document.querySelectorAll('.sideview-stack-text li')].map(x => x.textContent).join(' ')); })()", timeout = 60))
  # the reply re-draws the table, and focus stays on the select that was changed
  expect_true(sv_wait_js(b, "(() => { const s = document.querySelector('select[data-stack-cast=age]'); return document.activeElement === s; })()", timeout = 15))
  after <- paste(unlist(sv_js(b, "[...document.querySelectorAll('.sideview-stack-text li')].map(x => x.textContent)")), collapse = " | ")
  expect_false(identical(before, after))
  # Open: the card is new, clear of the others, and has the sum of the rows
  n0 <- sv_js(b, "document.querySelectorAll('.sideview-card').length")
  sv_stk_click(b, "[data-stack-action=open]")
  expect_true(sv_wait_js(b, "!!document.querySelector('.sideview-card[data-card-name=wave2_stacked]')", timeout = 60))
  expect_equal(sv_js(b, "document.querySelectorAll('.sideview-card').length"), n0 + 1)
  # the badge shows the sum of both inputs' rows (computed from the fixtures)
  badge <- sv_js(b, "document.querySelector('.sideview-card[data-card-name=wave2_stacked] .sideview-badge-dims').textContent")
  expect_equal(as.integer(sub("[^0-9].*$", "", badge)), sv_stk_total_rows())
  # focus is back on Open once the pane has re-rendered for the new card
  expect_true(sv_wait_js(b, "(() => { const a = document.activeElement; return !!a && a.getAttribute('data-stack-action') === 'open'; })()", timeout = 15))
  overlap <- sv_js(b, "(() => { const r = [...document.querySelectorAll('.sideview-card')].map(c => c.getBoundingClientRect()); let n = 0;
    for (let i = 0; i < r.length; i++) for (let j = i + 1; j < r.length; j++) {
      const a = r[i], c = r[j]; if (a.left < c.right - 0.5 && c.left < a.right - 0.5 && a.top < c.bottom - 0.5 && c.top < a.bottom - 0.5) n++; }
    return n; })()")
  expect_equal(overlap, 0)
  # Open again: it zooms to the card and never makes a second one
  sv_stk_click(b, "[data-stack-action=open]")
  Sys.sleep(1)
  expect_equal(sv_js(b, "document.querySelectorAll('.sideview-card[data-card-name^=wave2_stacked]').length"), 1)
  # the pane stays inside the drawer at three sizes
  for (sz in list(c(1400, 900), c(1024, 700), c(560, 520))) {
    sv_set_viewport(b, sz[1], sz[2])
    r <- sv_js(b, "(() => { const p = document.querySelector('[data-pane=stack]'), d = document.querySelector('.sideview-drawer');
      return { pane: p.scrollWidth - p.clientWidth, drawer: d.scrollWidth - d.clientWidth, right: p.getBoundingClientRect().right - d.getBoundingClientRect().right }; })()")
    label <- paste(sz, collapse = "x")
    expect_lte(r$pane, 1, label = paste("pane", label))
    expect_lte(r$drawer, 1, label = paste("drawer", label))
    expect_lte(r$right, 1, label = paste("right edge", label))
  }
  sv_set_viewport(b, 1400, 900)
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("Stack tab: eight long names get a reply", {
  skip_if_no_browser()
  nm <- sprintf("visit_wave_long_name_%02d", 1:8)
  app <- sv_start_app(paste0("local({ ",
    paste(sprintf("%s <- data.frame(id = %dL, age = %d)", nm, 1:8, 30 + 1:8), collapse = "; "),
    "; sideview(", paste(nm, collapse = ", "), ", run = FALSE) })"))
  b <- sv_open_page(app$url, 1400, 900)
  withr::defer(try(b$close(), silent = TRUE))
  withr::defer(try(app$proc$kill(), silent = TRUE))
  sv_stk_open_tab(b)
  for (n in nm) sv_stk_click(b, sprintf("[data-stack-pick=%s]", n))
  eng <- "document.querySelector('.sideview-container')._sideviewInstance"
  expect_equal(unlist(sv_js(b, sprintf("%s._stack.picked", eng))), nm)
  sv_stk_click(b, "[data-stack-action=check]")
  # the request id is short whatever the names: R answers, and the pane is not left on "Checking"
  expect_true(sv_wait_js(b, "!!document.querySelector('.sideview-stack-table')", timeout = 60))
  expect_false(isTRUE(sv_js(b, sprintf("%s._stack.pending", eng))))
  expect_lte(nchar(sv_js(b, sprintf("%s._stack.latest", eng))), 40)
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("Stack tab: ticking a rename drops the cast picked for the renamed column", {
  skip_if_no_browser()
  app <- sv_start_app(sv_stk_app)
  b <- sv_open_page(app$url, 1400, 900)
  withr::defer(try(b$close(), silent = TRUE))
  withr::defer(try(app$proc$kill(), silent = TRUE))
  sv_stk_open_tab(b)
  sv_stk_pick_check(b)
  eng <- "document.querySelector('.sideview-container')._sideviewInstance"
  from <- sv_js(b, "document.querySelector('[data-stack-rename]').getAttribute('data-stack-rename')")
  sv_js(b, sprintf("(() => { %s._stack.fixes.push({column: %s, action: 'cast', to: 'chr'}); return true; })()", eng,
                   jsonlite::toJSON(from, auto_unbox = TRUE)))
  sv_stk_click(b, "[data-stack-rename]")
  expect_true(sv_wait_js(b, "document.querySelector('[data-stack-rename]') && document.querySelector('[data-stack-rename]').checked", timeout = 60))
  fx <- sv_js(b, sprintf("JSON.stringify(%s._stack.fixes)", eng))
  fx <- jsonlite::fromJSON(fx, simplifyDataFrame = FALSE)
  expect_true(any(vapply(fx, function(f) f$action == "rename" && f$column == from, NA)))
  expect_false(any(vapply(fx, function(f) f$action == "cast" && f$column == from, NA)))
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("Stack tab: a hostile table name is literal text and a removed card leaves the picks", {
  skip_if_no_browser()
  app <- sv_start_app(paste0(
    "local({ `a<b>\"c` <- data.frame(x = 1:2); w2 <- data.frame(x = 3L); w3 <- data.frame(x = 4L);",
    "sideview(`a<b>\"c`, w2, w3, run = FALSE) })"))
  b <- sv_open_page(app$url, 1400, 900)
  withr::defer(try(b$close(), silent = TRUE))
  withr::defer(try(app$proc$kill(), silent = TRUE))
  sv_stk_open_tab(b)
  expect_true(sv_wait_js(b, "document.querySelectorAll('[data-pane=stack] [data-stack-pick]').length === 3", timeout = 30))
  expect_equal(sv_js(b, "document.querySelectorAll('[data-pane=stack] .sideview-stack b').length"), 0)
  sv_stk_click(b, "[data-stack-pick=w2]")
  sv_stk_click(b, "[data-stack-pick=w3]")
  eng <- "document.querySelector('.sideview-container')._sideviewInstance"
  expect_equal(unlist(sv_js(b, sprintf("%s._stack.picked", eng))), c("w2", "w3"))
  sv_js(b, sprintf("%s.removeCard('w3'); true", eng))
  expect_equal(unlist(sv_js(b, sprintf("%s._stack.picked", eng))), "w2")
  expect_true(sv_js(b, "document.querySelector('[data-stack-action=check]').disabled"))
})

test_that("the saved widget has no Stack tab, and a stack step opens disabled with the derive toast", {
  skip_if_no_browser()
  env <- list2env(list(
    wave1 = data.frame(id = 1:3, age = c(34, 51, 62)),
    wave2 = data.frame(id = 4:5, age = c(45, 40))))
  dir <- withr::local_tempdir()
  file <- file.path(dir, "stack.html")
  w <- local(sideview_widget(wave1, wave2), envir = env)
  suppressMessages(save_sideview(w, file, selfcontained = FALSE))
  url <- paste0("file:///", gsub("\\\\", "/", normalizePath(file)))
  b <- sv_open_page(url, width = 1400, height = 900,
                    wait_for = "!!document.querySelector('.sideview-card[data-card-name=\"wave2\"]')")
  withr::defer(try(b$close(), silent = TRUE))
  eng <- "document.querySelector('.sideview-container')._sideviewInstance"
  expect_false(sv_js(b, sprintf("%s.hasR()", eng)))
  expect_equal(sv_js(b, "document.querySelectorAll('[data-tab=stack], [data-pane=stack]').length"), 0)
  state <- sv_js(b, sprintf("(() => { const e = %s; e.pipeline.add(SideviewPipeline.deriveStep('wave1_stacked', 'stack', ['wave1', 'wave2'], {fixes: []}), 'derive');
    return e.getState(); })()", eng))
  expect_true(!is.null(state))
  sv_js(b, sprintf("(() => { const e = %s; e.applyState(%s); return true; })()", eng,
                   jsonlite::toJSON(state, auto_unbox = TRUE, null = "null")))
  expect_true(sv_wait_js(b, "/Derived tables are not shown/.test(document.querySelector('.sideview-toast-stack').textContent)", timeout = 15))
  expect_equal(sv_js(b, "document.querySelectorAll('.sideview-card[data-card-name=wave1_stacked]').length"), 0)
  expect_equal(sv_js(b, "document.querySelectorAll('[data-tab=stack]').length"), 0)
})


# ---- the Compare drawer tab (D3, Task 6) ----

test_that("Compare tab: pick, check, open", {
  skip_if_no_browser()
  app <- sv_start_app(sv_cmp_app)
  b <- sv_open_page(app$url, 1400, 900)
  withr::defer(try(b$close(), silent = TRUE))
  withr::defer(try(app$proc$kill(), silent = TRUE))
  expect_true(attr(b, "sv_ready"))
  sv_cmp_open_tab(b)
  expect_equal(sv_js(b, "document.querySelector('.sideview-drawer-tab[data-tab=compare]').textContent"), "Compare")
  # the tab follows Stack
  tabs <- unlist(sv_js(b, "[...document.querySelectorAll('.sideview-drawer-tab')].map(t => t.dataset.tab)"))
  expect_equal(which(tabs == "compare"), which(tabs == "stack") + 1)
  # Check waits for two different cards
  expect_true(sv_js(b, "document.querySelector('[data-compare-action=check]').disabled"))
  expect_equal(sv_js(b, "document.querySelector('[data-compare-select=old]').labels[0].firstChild.textContent.trim()"), "Old version")
  expect_equal(sv_js(b, "document.querySelector('[data-compare-select=new]').labels[0].firstChild.textContent.trim()"), "New version")
  expect_equal(sv_js(b, "document.querySelector('.sideview-compare-keys legend').textContent"), "Key columns")
  sv_cmp_pick_check(b)
  ticked <- function() unlist(sv_js(b, "[...document.querySelectorAll('[data-compare-by]')].filter(c => c.checked).map(c => c.getAttribute('data-compare-by'))"))
  expect_equal(ticked(), c("USUBJID", "AESEQ"))
  expect_match(sv_cmp_text(b), "added 1 · removed 1", fixed = TRUE)
  expect_equal(sv_js(b, "document.querySelector('.sideview-compare-table caption').textContent"), "Changed values by column")
  expect_equal(unlist(sv_js(b, "[...document.querySelectorAll('.sideview-compare-table thead th[scope=col]')].map(t => t.textContent)")),
               c("Column", "Changed rows"))
  # the code previews sit in a details
  expect_equal(sv_js(b, "document.querySelectorAll('.sideview-compare-result details pre').length"), 3)
  # untick AESEQ: the key USUBJID repeats, and the text says so
  before <- sv_cmp_text(b)
  sv_stk_click(b, "[data-compare-by=AESEQ]")
  expect_true(sv_wait_js(b, "/repeat/.test([...document.querySelectorAll('.sideview-compare-text li')].map(x => x.textContent).join(' '))", timeout = 60))
  expect_false(identical(before, sv_cmp_text(b)))
  expect_equal(ticked(), "USUBJID")
  # the checkbox that sent the check keeps focus after the reply is drawn
  expect_true(sv_wait_js(b, "document.activeElement && document.activeElement.getAttribute('data-compare-by') === 'AESEQ'", timeout = 15))
  # tick it again, and the first text is back (changed 1 tells it from the key-USUBJID reply)
  sv_stk_click(b, "[data-compare-by=AESEQ]")
  expect_true(sv_wait_js(b, "/added 1 \\u00b7 removed 1 \u00b7 changed 1/.test([...document.querySelectorAll('.sideview-compare-text li')].map(x => x.textContent).join(' '))", timeout = 60))
  expect_equal(ticked(), c("USUBJID", "AESEQ"))
  # the three Open buttons carry R's labels
  labels <- unlist(sv_js(b, "[...document.querySelectorAll('[data-compare-open]')].map(x => x.textContent.trim())"))
  expect_equal(labels, c("Open added rows (1)", "Open removed rows (1)", "Open changed values (1 row)"))
  # Open changed values: the card is new, clear of the others, and its row badge is changed_values
  n0 <- sv_js(b, "document.querySelectorAll('.sideview-card').length")
  sv_stk_click(b, "[data-compare-open=changed]")
  expect_true(sv_wait_js(b, "!!document.querySelector('.sideview-card[data-card-name=cut2_changed]')", timeout = 60))
  expect_equal(sv_js(b, "document.querySelectorAll('.sideview-card').length"), n0 + 1)
  want <- sv_js(b, sprintf("%s._compare.reply.changed_values", sv_cmp_eng))
  badge <- sv_js(b, "document.querySelector('.sideview-card[data-card-name=cut2_changed] .sideview-badge-dims').textContent")
  expect_equal(as.integer(sub("[^0-9].*$", "", badge)), want)
  overlap <- sv_js(b, "(() => { const r = [...document.querySelectorAll('.sideview-card')].map(c => c.getBoundingClientRect()); let n = 0;
    for (let i = 0; i < r.length; i++) for (let j = i + 1; j < r.length; j++) {
      const a = r[i], c = r[j]; if (a.left < c.right - 0.5 && c.left < a.right - 0.5 && a.top < c.bottom - 0.5 && c.top < a.bottom - 0.5) n++; }
    return n; })()")
  expect_equal(overlap, 0)
  # the picker follows the new card, and focus is back on the Open button
  expect_true(sv_wait_js(b, "!!document.querySelector('[data-compare-select=old] option[value=cut2_changed]')", timeout = 15))
  expect_true(sv_wait_js(b, "(() => { const a = document.activeElement; return !!a && a.getAttribute('data-compare-open') === 'changed'; })()", timeout = 15))
  # Open again zooms to the card and never makes a second one
  sv_stk_click(b, "[data-compare-open=changed]")
  Sys.sleep(1)
  expect_equal(sv_js(b, "document.querySelectorAll('.sideview-card[data-card-name^=cut2_changed]').length"), 1)
  # the pane stays inside the drawer at three sizes
  for (sz in list(c(1400, 900), c(1024, 700), c(560, 520))) {
    sv_set_viewport(b, sz[1], sz[2])
    r <- sv_js(b, "(() => { const p = document.querySelector('[data-pane=compare]'), d = document.querySelector('.sideview-drawer');
      return { pane: p.scrollWidth - p.clientWidth, drawer: d.scrollWidth - d.clientWidth, right: p.getBoundingClientRect().right - d.getBoundingClientRect().right }; })()")
    label <- paste(sz, collapse = "x")
    expect_lte(r$pane, 1, label = paste("pane", label))
    expect_lte(r$drawer, 1, label = paste("drawer", label))
    expect_lte(r$right, 1, label = paste("right edge", label))
  }
  sv_set_viewport(b, 1400, 900)
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("Compare tab: two compare offers with other keys or ops are not the same card", {
  skip_if_no_browser()
  app <- sv_start_app(sv_cmp_app)
  b <- sv_open_page(app$url, 1400, 900)
  withr::defer(try(b$close(), silent = TRUE))
  withr::defer(try(app$proc$kill(), silent = TRUE))
  sv_cmp_open_tab(b)
  sv_cmp_pick_check(b)
  sv_stk_click(b, "[data-compare-open=added]")
  expect_true(sv_wait_js(b, "!!document.querySelector('.sideview-card[data-card-name=cut2_added]')", timeout = 60))
  find <- function(op, by) sv_js(b, sprintf("%s.derivedCardFor({op: '%s', inputs: ['cut1', 'cut2'], args: {by: %s}})", sv_cmp_eng, op,
                                            as.character(jsonlite::toJSON(by))))
  expect_equal(find("compare_added", c("USUBJID", "AESEQ")), "cut2_added")
  expect_null(find("compare_added", "USUBJID"))
  expect_null(find("compare_added", c("AESEQ", "USUBJID")))
  expect_null(find("compare_removed", c("USUBJID", "AESEQ")))
  expect_null(find("compare_changed", c("USUBJID", "AESEQ")))
  # a different key makes its own card, not a zoom to the first
  sv_stk_click(b, "[data-compare-by=AESEQ]")
  expect_true(sv_wait_js(b, "/repeat/.test([...document.querySelectorAll('.sideview-compare-text li')].map(x => x.textContent).join(' '))", timeout = 60))
  sv_stk_click(b, "[data-compare-open=added]")
  expect_true(sv_wait_js(b, "!!document.querySelector('.sideview-card[data-card-name=cut2_added_2]')", timeout = 60))
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("Compare tab: an error keeps the picker, and a removed card clears its pick", {
  skip_if_no_browser()
  app <- sv_start_app(paste0("local({ a <- data.frame(x = 1:2); b <- data.frame(y = 3:4); c <- data.frame(x = 5L);",
                             "sideview(a, b, c, run = FALSE) })"))
  b <- sv_open_page(app$url, 1400, 900)
  withr::defer(try(b$close(), silent = TRUE))
  withr::defer(try(app$proc$kill(), silent = TRUE))
  sv_cmp_open_tab(b)
  for (side in c("old", "new")) {
    sv_js(b, sprintf("(() => { const s = document.querySelector('[data-compare-select=%s]'); s.value = '%s'; s.dispatchEvent(new Event('change', {bubbles: true})); return true; })()",
                     side, if (side == "old") "a" else "b"))
  }
  sv_stk_click(b, "[data-compare-action=check]")
  # a and b share no column: R cannot suggest a key, the error shows and the picker stays
  expect_true(sv_wait_js(b, "!!document.querySelector('[data-compare-result] .sideview-compare-error')", timeout = 60))
  expect_equal(sv_js(b, "document.querySelector('.sideview-compare-error').textContent"), "Pick the key columns.")
  expect_equal(sv_js(b, "document.querySelectorAll('[data-compare-select]').length"), 2)
  sv_js(b, sprintf("%s.removeCard('b'); true", sv_cmp_eng))
  expect_true(sv_wait_js(b, sprintf("!%s._compare.new", sv_cmp_eng), timeout = 15))
  expect_equal(sv_js(b, "document.querySelectorAll('[data-compare-result] .sideview-compare-error').length"), 0)
  expect_true(sv_js(b, "document.querySelector('[data-compare-action=check]').disabled"))
})

test_that("the saved widget has no Compare tab, and a compare step opens disabled with the derive toast", {
  skip_if_no_browser()
  env <- list2env(list(
    cut1 = data.frame(id = 1:3, v = c(34, 51, 62)),
    cut2 = data.frame(id = 2:4, v = c(51, 40, 1))))
  dir <- withr::local_tempdir()
  file <- file.path(dir, "compare.html")
  w <- local(sideview_widget(cut1, cut2), envir = env)
  suppressMessages(save_sideview(w, file, selfcontained = FALSE))
  url <- paste0("file:///", gsub("\\\\", "/", normalizePath(file)))
  b <- sv_open_page(url, width = 1400, height = 900,
                    wait_for = "!!document.querySelector('.sideview-card[data-card-name=\"cut2\"]')")
  withr::defer(try(b$close(), silent = TRUE))
  eng <- "document.querySelector('.sideview-container')._sideviewInstance"
  expect_false(sv_js(b, sprintf("%s.hasR()", eng)))
  expect_equal(sv_js(b, "document.querySelectorAll('[data-tab=compare], [data-pane=compare], [data-sv-tab=compare]').length"), 0)
  state <- sv_js(b, sprintf("(() => { const e = %s; e.pipeline.add(SideviewPipeline.deriveStep('cut2_added', 'compare_added', ['cut1', 'cut2'], {by: ['id']}), 'derive');
    return e.getState(); })()", eng))
  expect_true(!is.null(state))
  sv_js(b, sprintf("(() => { const e = %s; e.applyState(%s); return true; })()", eng,
                   jsonlite::toJSON(state, auto_unbox = TRUE, null = "null")))
  expect_true(sv_wait_js(b, "/Derived tables are not shown/.test(document.querySelector('.sideview-toast-stack').textContent)", timeout = 15))
  expect_equal(sv_js(b, "document.querySelectorAll('.sideview-card[data-card-name=cut2_added]').length"), 0)
  expect_equal(sv_js(b, "document.querySelectorAll('[data-tab=compare]').length"), 0)
})

# ---- pharmaverse code style: the Code select, the step line and the panel line (E1) ----
# A gadget on helper-cdisc.R's cs_ok pair (the SDTM SUPP column set, so combine_supp() applies).
# Every click is real input; a <select> has no real-input path in chromote, so the value is set and
# `change` is dispatched, as the Pipe select's tests do.

test_that("gadget: the Code select writes combine_supp(), the step line and the panel line say so", {
  skip_if_no_browser()
  skip_if_not_installed("metatools")
  root <- sv_pkg_root()
  if (!nzchar(root)) skip("combine_supp browser tests need the source tree (helper-cdisc.R)")
  helper <- normalizePath(file.path(root, "tests", "testthat", "helper-cdisc.R"), winslash = "/")
  app <- sv_start_app(app_expr = sprintf(
    "{ source('%s'); f <- sv_cdisc_fixtures(); sideview(ae = f$cs_ok[[1]], suppae = f$cs_ok[[2]], run = FALSE) }",
    helper))
  withr::defer(try(app$proc$kill(), silent = TRUE))
  b <- sv_open_page(app$url)
  withr::defer(try(b$close(), silent = TRUE))
  expect_true(attr(b, "sv_ready"))
  sv_set_viewport(b, 2300, 900)
  eng <- "window._sideviewInstance"
  root_sel <- ".sideview-container"
  sv_js(b, sprintf("(() => { const e = %s, root = e.container;
    const c = n => root.querySelector('.sideview-card[data-card-name=\"' + n + '\"]');
    [['ae', 20, 90], ['suppae', 1620, 90]].forEach(p => { c(p[0]).style.left = p[1] + 'px'; c(p[0]).style.top = p[2] + 'px'; });
    e.updateConnectors(); return true; })()", eng))
  Sys.sleep(0.3)

  sv_supp_drawer(b, root_sel, open = FALSE)
  sv_supp_click(b, paste(root_sel, '.sideview-card[data-card-name="suppae"] [data-action="supp-merge"]'))
  expect_true(sv_wait_js(b, sprintf("%s.pipeline.steps.some(s => s.kind === 'supp')", eng), 30))
  sv_supp_drawer(b, root_sel, open = TRUE)
  sv_supp_click(b, paste(root_sel, '.sideview-drawer-tab[data-tab="pipeline"]'))
  diag <- sv_json(paste(root_sel, '.sideview-step-list [data-step-action="supp-diag"]'))
  expect_true(sv_wait_js(b, sprintf("(() => { const d = document.querySelector(%s); return !!d && !d.classList.contains('is-pending'); })()", diag), 30))
  state <- function() sv_js(b, sprintf("(() => { const e = %s, d = document.querySelector(%s);
    const sel = document.querySelector('.sideview-code-select');
    return { style: e.pipeline.style, sel: sel ? sel.value : null, opts: sel ? [...sel.options].map(o => o.value) : null,
      aria: sel ? sel.getAttribute('aria-label') : null, label: !!document.querySelector('label.sideview-code-choice'),
      code: document.querySelector('.sideview-code-text').textContent, diag: d.textContent, undo: e.pipeline.undoStack.length,
      field: (e.pipeline.suppCombine[e.pipeline.steps.filter(s => s.kind === 'supp')[0].key] || {}) }; })()", eng, diag))
  s <- state()
  expect_identical(s$style, "dplyr")
  expect_identical(s$sel, "dplyr")
  expect_identical(unlist(s$opts), c("dplyr", "pharmaverse"))
  expect_identical(s$aria, "Code style")
  expect_true(s$label)
  expect_true(s$field$ok)
  expect_no_match(s$code, "metatools::combine_supp(", fixed = TRUE)
  expect_identical(trimws(s$diag), "3 of 3 SUPP rows matched")

  sv_js(b, "(() => { const s = document.querySelector('.sideview-code-select'); s.value = 'pharmaverse';
    s.dispatchEvent(new Event('change', {bubbles: true})); return true; })()")
  expect_true(sv_wait_js(b, "document.querySelector('.sideview-code-text').textContent.includes('metatools::combine_supp(')", 15))
  p <- state()
  expect_identical(p$style, "pharmaverse")
  expect_identical(p$sel, "pharmaverse")
  expect_equal(p$undo, s$undo)  # the style is not an undo step
  expect_identical(trimws(p$diag), "3 of 3 SUPP rows matched · combine_supp()")
  # the composed code runs, and gives the merged columns
  out <- local({
    f <- sv_cdisc_fixtures()
    env <- list2env(list(ae = f$cs_ok[[1]], suppae = f$cs_ok[[2]]), parent = globalenv())
    env$`%>%` <- dplyr::`%>%`
    as.data.frame(eval(parse(text = p$code), envir = env))
  })
  expect_true(all(c("AETRTEM", "AESUBJQ") %in% names(out)))
  expect_equal(nrow(out), 3L)

  # the panel line, from the step line
  sv_supp_click(b, paste(root_sel, '.sideview-step-list [data-step-action="supp-diag"]'))
  expect_true(sv_wait_js(b, "!!document.querySelector('.sideview-joincheck[data-report=supp] .sideview-suppcheck-combine')", 30))
  expect_identical(sv_js(b, "document.querySelector('.sideview-suppcheck-combine').textContent"), "combine_supp(): yes")

  # the report opened the Discrepancy tab; the bar is in the Pipeline tab
  sv_supp_click(b, paste(root_sel, '.sideview-drawer-tab[data-tab="pipeline"]'))
  # 560 x 520: the bar's controls do not intersect, and nothing scrolls sideways
  sv_set_viewport(b, 560, 520)
  expect_true(sv_wait_js(b, "document.querySelector('.sideview-container').classList.contains('sv-narrow')", 15))
  g <- sv_js(b, "(() => { const bar = document.querySelector('.sideview-pipeline-bar');
    // a hidden control (the Spec check toggle with no spec and no RStudio dialog) has no box
    const kids = [...bar.children].filter(k => k.getClientRects().length > 0).map(k => ({ cls: k.className, r: k.getBoundingClientRect() }));
    const sels = ['.sideview-pipe-select', '.sideview-code-select'].map(q => bar.querySelector(q).getBoundingClientRect());
    const hit = (a, c) => a.left < c.right && c.left < a.right && a.top < c.bottom && c.top < a.bottom;
    const all = kids.map(k => k.r).concat(sels);
    let overlap = false;
    for (let i = 0; i < kids.length; i++) for (let j = i + 1; j < kids.length; j++) if (hit(kids[i].r, kids[j].r)) overlap = true;
    const pipeLab = bar.querySelector('.sideview-pipe-choice').getBoundingClientRect(), codeLab = bar.querySelector('.sideview-code-choice').getBoundingClientRect();
    const br = bar.getBoundingClientRect();
    return { n: kids.length, overlap: overlap || hit(sels[0], sels[1]) || hit(pipeLab, codeLab),
      inside: all.every(r => r.left >= br.left - 1 && r.right <= br.right + 1),
      barOverflow: bar.scrollWidth - bar.clientWidth, pageOverflow: document.documentElement.scrollWidth - window.innerWidth,
      visible: sels.every(r => r.width > 10 && r.height > 8), rects: JSON.stringify(sels.concat([br])), count: bar.querySelector('.sideview-step-count').textContent }; })()")
  expect_gte(g$n, 5)
  expect_false(g$overlap)
  expect_true(g$inside)
  expect_lte(g$barOverflow, 1)
  expect_lte(g$pageOverflow, 1)
  expect_true(g$visible, info = g$rects)
  expect_identical(g$count, "1 step")
  sv_set_viewport(b, 2300, 900)

  # back to dplyr: the code and the step line follow
  sv_js(b, "(() => { const s = document.querySelector('.sideview-code-select'); s.value = 'dplyr';
    s.dispatchEvent(new Event('change', {bubbles: true})); return true; })()")
  expect_true(sv_wait_js(b, "!document.querySelector('.sideview-code-text').textContent.includes('metatools::combine_supp(')", 15))
  d <- state()
  expect_identical(trimws(d$diag), "3 of 3 SUPP rows matched")
  expect_equal(attr(b, "sv_errors")(), character())
})

# ---- Columns picker (E2): the drawer and the list view, with real input ----
# A gadget on helper-cdisc.R's dvm_base pair (adae joined to adsl on STUDYID and USUBJID). Clicks and keys are
# real input; a <select> has no real-input path in chromote, so its value is set and `change` is dispatched.

sv_cols_page <- function() {
  skip_if_no_browser()
  root <- sv_pkg_root()
  if (!nzchar(root)) skip("Columns picker browser tests need the source tree (helper-cdisc.R)")
  helper <- normalizePath(file.path(root, "tests", "testthat", "helper-cdisc.R"), winslash = "/")
  app <- sv_start_app(app_expr = sprintf(
    "{ source('%s'); f <- sv_dvm_fixtures()$dvm_base; sideview(adae = f$x, adsl = f$y, run = FALSE) }", helper))
  b <- sv_open_page(app$url)
  withr::defer_parent({ try(b$close(), silent = TRUE); try(app$proc$kill(), silent = TRUE) })
  expect_true(attr(b, "sv_ready"))
  b
}

sv_cols_code <- function(b) sv_js(b, "document.querySelector('.sideview-code-text').textContent")
sv_cols_style <- function(b, value) {
  sv_js(b, sprintf("(() => { const s = document.querySelector('.sideview-code-select'); s.value = %s;
    s.dispatchEvent(new Event('change', {bubbles: true})); return true; })()", sv_json(value)))
}
sv_cols_step <- function(b) sv_js(b, "window._sideviewInstance.pipeline.steps.filter(s => s.kind === 'join').map(s => ({ id: s.id, cols: s.cols === undefined ? null : s.cols }))")

# Rectangles of the picker's boxes and of the join controls of one step (an overlap count and the page overflow).
sv_cols_layout <- function(b, id) sv_js(b, sprintf("(() => {
  const li = document.querySelector('.sideview-step[data-step-id=' + JSON.stringify(%s) + ']');
  const hit = (a, c) => a.left < c.right - 0.5 && c.left < a.right - 0.5 && a.top < c.bottom - 0.5 && c.top < a.bottom - 0.5;
  const rect = e => e.getBoundingClientRect();
  const boxes = [...li.querySelectorAll('.sideview-cols-item')];
  const others = ['.sideview-step-jointype', '.sideview-step-rule', '.sideview-step-strict-label', '.sideview-step-cols']
    .map(q => li.querySelector(q)).filter(Boolean);
  let overlap = 0;
  boxes.forEach(x => others.forEach(o => { if (hit(rect(x), rect(o))) overlap++; }));
  for (let i = 0; i < boxes.length; i++) for (let k = i + 1; k < boxes.length; k++) if (hit(rect(boxes[i]), rect(boxes[k]))) overlap++;
  const row = li.querySelector('.sideview-cols-row'), rr = rect(row);
  const outside = boxes.filter(x => rect(x).left < rr.left - 0.5 || rect(x).right > rr.right + 0.5).length;
  const drawer = document.querySelector('.sideview-drawer');
  return { n: boxes.length, overlap: overlap, outside: outside,
    ownLine: boxes.length > 0 && rect(li.querySelector('.sideview-cols-btn')).bottom <= rect(boxes[0]).top + 1,
    pageOverflow: document.documentElement.scrollWidth - window.innerWidth,
    drawerOverflow: drawer.scrollWidth - drawer.clientWidth, rowOverflow: row.scrollWidth - row.clientWidth }; })()", sv_json(id)))

test_that("gadget: the Columns picker in the drawer, with real input, writes select() and derive_vars_merged()", {
  b <- sv_cols_page()
  eng <- "window._sideviewInstance"
  id <- sv_js(b, sprintf("(() => { const e = %s;
    e.pipeline.add({ kind: 'join', table: 'adae', right: 'adsl', type: 'left_join',
      by: [{ left: 'STUDYID', right: 'STUDYID' }, { left: 'USUBJID', right: 'USUBJID' }] }, 'join');
    return e.pipeline.steps[0].id; })()", eng))
  sv_set_viewport(b, 1400, 900)
  root_sel <- ".sideview-container"
  sv_supp_drawer(b, root_sel, open = TRUE)
  sv_supp_click(b, paste(root_sel, '.sideview-drawer-tab[data-tab="pipeline"]'))
  step <- sprintf('.sideview-step[data-step-id="%s"]', id)
  sv_supp_click(b, paste(step, ".sideview-step-cols"))
  expect_true(sv_wait_js(b, sprintf("!!document.querySelector(%s)", sv_json(paste(step, ".sideview-cols-row"))), 15))
  # Task 5 finding 1: the first open counts the right table's columns (8 minus the 2 keys), no empty-list state
  expect_identical(sv_js(b, sprintf("document.querySelector(%s).textContent", sv_json(paste(step, ".sideview-cols-heading")))),
                   "Columns from adsl (6 of 6)")
  expect_false(grepl("dplyr::select(", sv_cols_code(b), fixed = TRUE))
  # Task 5 finding 2: a box holds the focus on open
  expect_true(sv_js(b, "document.activeElement.classList.contains('sideview-cols-box')"))
  # untick SEX with the mouse
  sv_supp_click(b, paste(step, '.sideview-cols-box[data-col="SEX"]'))
  expect_true(sv_wait_js(b, "document.querySelector('.sideview-code-text').textContent.includes('dplyr::select(')", 15))
  code <- sv_cols_code(b)
  expect_match(code, "dplyr::select(adsl", fixed = TRUE)
  expect_false(grepl("SEX", code, fixed = TRUE))
  expect_identical(sv_js(b, sprintf("document.querySelector(%s).textContent", sv_json(paste(step, ".sideview-cols-heading")))),
                   "Columns from adsl (5 of 6)")
  # the pharmaverse style writes derive_vars_merged() with the same columns
  sv_cols_style(b, "pharmaverse")
  expect_true(sv_wait_js(b, "document.querySelector('.sideview-code-text').textContent.includes('admiral::derive_vars_merged(')", 30))
  code <- sv_cols_code(b)
  expect_false(grepl("SEX", code, fixed = TRUE))
  expect_match(code, "new_vars = admiral::exprs(", fixed = TRUE)
  sv_cols_style(b, "dplyr")
  # the layout, wide and narrow: the boxes wrap onto their own line and touch nothing else
  for (sz in list(c(1400, 900), c(560, 520))) {
    sv_set_viewport(b, sz[1], sz[2])
    sv_supp_drawer(b, root_sel, open = TRUE)
    sv_supp_click(b, paste(root_sel, '.sideview-drawer-tab[data-tab="pipeline"]'))
    expect_true(sv_wait_js(b, sprintf("!!document.querySelector(%s)", sv_json(paste(step, ".sideview-cols-row"))), 15))
    lay <- sv_cols_layout(b, id)
    label <- paste(sz, collapse = "x")
    expect_equal(lay$n, 6, info = label)
    expect_equal(lay$overlap, 0, info = label)
    expect_equal(lay$outside, 0, info = label)
    expect_true(lay$ownLine, info = label)
    expect_lte(lay$pageOverflow, 1)
    expect_lte(lay$drawerOverflow, 1)
    expect_lte(lay$rowOverflow, 1)
  }
  sv_set_viewport(b, 1400, 900)
  expect_equal(attr(b, "sv_errors")(), character())
})

test_that("gadget: the Columns picker in the list view, with real input and the keyboard", {
  b <- sv_cols_page()
  eng <- "window._sideviewInstance"
  sv_set_viewport(b, 1400, 900)
  sv_js(b, paste0(eng, ".setView('list'); true"))
  join <- "document.querySelector('.sideview-listview [data-sv-lv-body=\"join\"]')"
  pick <- function(field, value, idx = 0) sv_js(b, sprintf("(() => { const s = %s.querySelectorAll('select[data-sv-field=%s]')[%d];
    s.value = %s; s.dispatchEvent(new Event('change', {bubbles: true})); return s.value; })()", join, sv_json(field), idx, sv_json(value)))
  heading <- function() sv_js(b, sprintf("(() => { const h = %s.querySelector('.sideview-cols-heading'); return h ? h.textContent : null; })()", join))
  expect_null(heading())
  pick("rule-shape", "none")
  pick("left-table", "adae"); pick("right-table", "adsl")
  # two key pairs: STUDYID in both tables would otherwise clash and keep the step in dplyr
  sv_js(b, sprintf("[...%s.querySelectorAll('button')].find(x => x.textContent === 'Add another key pair').click(); true", join))
  pick("left-column", "STUDYID", 0); pick("right-column", "STUDYID", 0)
  pick("left-column", "USUBJID", 1); pick("right-column", "USUBJID", 1)
  expect_identical(heading(), "Columns from adsl (6 of 6)")
  # real mouse: scroll the box into view, then click it
  box <- '.sideview-listview [data-sv-lv-body="join"] .sideview-cols-box[data-col="SEX"]'
  sv_js(b, sprintf("document.querySelector(%s).scrollIntoView({ block: 'center' }); true", sv_json(box)))
  sv_supp_click(b, box)
  expect_identical(heading(), "Columns from adsl (5 of 6)")
  # the picker's boxes do not touch the form's own controls
  r <- sv_js(b, sprintf("(() => { const hit = (a, c) => a.left < c.right - 0.5 && c.left < a.right - 0.5 && a.top < c.bottom - 0.5 && c.top < a.bottom - 0.5;
    const boxes = [...%s.querySelectorAll('.sideview-cols-item')].map(x => x.getBoundingClientRect());
    const others = [...%s.querySelectorAll('.sideview-lv-field, .sideview-lv-actions button, .sideview-lv-pair')].map(x => x.getBoundingClientRect());
    let n = 0; boxes.forEach(x => others.forEach(o => { if (hit(x, o)) n++; }));
    return { n: n, page: document.documentElement.scrollWidth - window.innerWidth }; })()", join, join))
  expect_equal(r$n, 0)
  expect_lte(r$page, 1)
  # Check join, then Add join step, with real clicks
  btn <- function(label) sprintf("[...document.querySelectorAll('.sideview-listview [data-sv-lv-body=\"join\"] button')].find(x => x.textContent === %s)", sv_json(label))
  click_btn <- function(label) {
    sv_js(b, sprintf("(() => { const x = %s; x.scrollIntoView({ block: 'center' }); x.setAttribute('data-sv-test', 'go'); return true; })()", btn(label)))
    sv_supp_click(b, '.sideview-listview [data-sv-test="go"]')
    sv_js(b, "document.querySelector('[data-sv-test]').removeAttribute('data-sv-test'); true")
  }
  click_btn("Check join")
  expect_true(sv_wait_js(b, sprintf("!%s.disabled", btn("Add join step")), 30))
  click_btn("Add join step")
  expect_true(sv_wait_js(b, sprintf("%s.pipeline.steps.some(s => s.kind === 'join')", eng), 15))
  st <- sv_cols_step(b)
  expect_length(st, 1)
  expect_false("SEX" %in% unlist(st[[1]]$cols))
  expect_true(all(c("AGE", "TRT01A") %in% unlist(st[[1]]$cols)))
  expect_false(grepl("SEX", sv_cols_code(b), fixed = TRUE))
  expect_match(sv_cols_code(b), "dplyr::select(adsl", fixed = TRUE)
  # pharmaverse in the list view
  sv_cols_style(b, "pharmaverse")
  expect_true(sv_wait_js(b, "document.querySelector('.sideview-code-text').textContent.includes('admiral::derive_vars_merged(')", 30))
  expect_false(grepl("SEX", sv_cols_code(b), fixed = TRUE))
  sv_cols_style(b, "dplyr")
  # the Pipeline section's picker: open it with the mouse, Tab and Space edit the step
  id <- st[[1]]$id
  step <- sprintf('.sideview-listview .sideview-step[data-step-id="%s"]', id)
  sv_js(b, sprintf("document.querySelector(%s).scrollIntoView({ block: 'center' }); true", sv_json(paste(step, ".sideview-step-cols"))))
  sv_supp_click(b, paste(step, ".sideview-step-cols"))
  expect_true(sv_wait_js(b, sprintf("!!document.querySelector(%s)", sv_json(paste(step, ".sideview-cols-row"))), 15))
  expect_identical(sv_js(b, sprintf("document.querySelector(%s).textContent", sv_json(paste(step, ".sideview-cols-heading")))),
                   "Columns from adsl (5 of 6)")
  focused <- function() sv_js(b, "(document.activeElement.dataset || {}).col || null")
  first <- focused()
  expect_false(is.null(first))
  sv_key(b, "Tab", "Tab", 9L)
  second <- focused()
  expect_false(is.null(second))
  expect_false(identical(first, second))
  before <- unlist(sv_cols_step(b)[[1]]$cols)
  b$Input$dispatchKeyEvent(type = "keyDown", key = " ", code = "Space", text = " ", windowsVirtualKeyCode = 32L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = " ", code = "Space", windowsVirtualKeyCode = 32L)
  expect_true(sv_wait_js(b, sprintf("%s.pipeline.steps.find(x => x.kind === 'join').cols.length !== %d", eng, length(before)), 15))
  after <- unlist(sv_cols_step(b)[[1]]$cols)
  expect_false(identical(sort(after), sort(before)))
  # the toggled box keeps the focus
  expect_identical(focused(), second)
  expect_equal(attr(b, "sv_errors")(), character())
})
