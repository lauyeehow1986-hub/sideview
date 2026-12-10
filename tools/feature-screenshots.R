# Capture the feature screenshots (0.6 to 0.17) for the articles with headless Chrome.
# Needs chromote, callr, pkgload, magick, metacore, metatools, dm and Chrome. Synthetic data only.
# Usage: Rscript tools/feature-screenshots.R . <app: cdisc|cuts> <out dir> [shot names...]
args <- commandArgs(TRUE)
root <- normalizePath(args[1], winslash = "/")
which_app <- args[2]
out <- args[3]
only <- args[-(1:3)]
dir.create(out, showWarnings = FALSE, recursive = TRUE)
`%||%` <- function(a, b) if (is.null(a)) b else a

fixtures <- list(
cdisc = '
n <- 12
usub <- paste0("SV-001-", sprintf("%03d", seq_len(n)))
dm <- data.frame(STUDYID = "SV-001", DOMAIN = "DM", USUBJID = usub, SUBJID = sprintf("%03d", seq_len(n)),
                 AGE = c(34, 51, 62, 45, 58, 39, 47, 66, 53, 41, 60, 36),
                 SEX = c("F", "M", "F", "M", "F", "M", "F", "M", "Mlae", "M", "F", "M"),
                 ARM = rep(c("Drug A", "Placebo"), each = 6), stringsAsFactors = FALSE)
attr(dm$USUBJID, "label") <- "Unique Subject Identifier"
attr(dm$AGE, "label") <- "Age"
attr(dm, "label") <- "Demographics"
who <- c(usub[c(1, 2, 3, 3, 5, 7, 8, 11)], "SV-001-099")
seqs <- c(1, 1, 1, 2, 1, 1, 1, 1, 1)
ae <- data.frame(STUDYID = "SV-001", DOMAIN = "AE", USUBJID = who, AESEQ = seqs,
                 AETERM = c("Headache", "Nausea", "Rash", "Cough", "Dizziness", "Fatigue", "Nausea", "Headache", "Rash"),
                 AEDECOD = c("HEADACHE", "NAUSEA", "RASH", "COUGH", "DIZZINESS", "FATIGUE", "NAUSEA", "HEADACHE", "RASH"),
                 AESEV = c("MILD", "MODERATE", "MILD", "SEVERE", "MILD", "MODERATE", "MILD", "MILD", "MILD"),
                 AESTDTC = c("2024-01-02", "2024-01-05", "2024-02-01", "2024-02-09", "2024-02-11", "2024-03-02",
                             "2024-03-05", "2024-03-18", "2024-03-20"),
                 stringsAsFactors = FALSE)
attr(ae$AETERM, "label") <- "Reported Term for the Adverse Event"
attr(ae, "label") <- "Adverse Events"
suppae <- data.frame(STUDYID = "SV-001", RDOMAIN = "AE", USUBJID = rep(who[1:8], 2),
                     IDVAR = "AESEQ", IDVARVAL = as.character(rep(seqs[1:8], 2)),
                     QNAM = rep(c("AETRTEM", "AESOSP"), each = 8),
                     QLABEL = rep(c("Treatment Emergent", "Serious Outcome Specified"), each = 8),
                     QVAL = c("Y", "Y", "N", "Y", "Y", "Y", "N", "Y", "N", "N", "N", "Y", "N", "N", "N", "N"),
                     stringsAsFactors = FALSE)
adsl <- data.frame(STUDYID = "SV-001", USUBJID = usub, TRT01P = rep(c("Drug A", "Placebo"), each = 6),
                   AGE = c(dm$AGE[1:11], 999), SAFFL = "Y", stringsAsFactors = FALSE)
spec <- suppressWarnings(sv_spec(metacore::metacore_example("p21_mock.xlsx")))
',
cuts = '
ae_old <- data.frame(USUBJID = c("S-01", "S-02", "S-03", "S-04"), AESEQ = 1L,
                     AETERM = c("Headache", "Nausea", "Rash", "Cough"),
                     AESEV = c("MILD", "MODERATE", "MILD", "SEVERE"), stringsAsFactors = FALSE)
ae_new <- data.frame(USUBJID = c("S-01", "S-02", "S-04", "S-05"), AESEQ = 1L,
                     AETERM = c("Headache", "Nausea", "Cough", "Dizziness"),
                     AESEV = c("MILD", "SEVERE", "SEVERE", "MILD"), stringsAsFactors = FALSE)
wave1 <- data.frame(ID = 1:4, AGE = c(40L, 52L, 33L, 61L), SITE = c("North", "South", "East", "West"))
wave2 <- data.frame(ID = 5:8, Age = c(61, 47, 58, 44), SITE = c("North", "North", "East", "South"),
                    BMI = c(24.1, 27.9, 31.2, 22.5))
set.seed(7)
visits <- data.frame(USUBJID = rep(c("S-01", "S-02", "S-03"), each = 3), VISIT = rep(c("Baseline", "Week 4", "Week 12"), 3),
                     VISITDT = as.Date("2025-01-06") + rep(c(0, 28, 84), 3) + rep(0:2, each = 3))
labs <- data.frame(USUBJID = sample(c("S-01", "S-02", "S-03"), 24, TRUE),
                   LBDT = as.Date("2025-01-01") + sample(0:95, 24, TRUE),
                   LBTEST = sample(c("HbA1c", "LDL", "eGFR"), 24, TRUE),
                   LBVAL = round(rlnorm(24, 1.5, 0.5), 2))
'
)

apps <- list(
  cdisc = 'sideview(dm, ae, suppae, adsl, spec = spec, code_style = "pharmaverse", theme = "light", run = FALSE)',
  cuts = 'sideview(ae_old, ae_new, wave1, wave2, visits, labs, theme = "light", run = FALSE)'
)

shots <- list(cdisc = c("unmatched", "derived", "suppmerge", "datamodel", "spec", "listview", "rules"),
              cuts = c("stack", "compare", "datewindow"))

port <- httpuv::randomPort()
proc <- callr::r_bg(function(root, fixture, app_expr, port, wd) {
  suppressMessages(pkgload::load_all(root, quiet = TRUE, export_all = FALSE))
  setwd(wd)
  eval(parse(text = fixture), envir = globalenv())
  app <- eval(parse(text = app_expr), envir = globalenv())
  shiny::runApp(app, port = port, launch.browser = FALSE)
}, args = list(root, fixtures[[which_app]], apps[[which_app]], port, tempdir()), stdout = "|", stderr = "|")
on.exit(proc$kill(), add = TRUE)
url <- sprintf("http://127.0.0.1:%d", port)
for (i in 1:240) {
  if (!proc$is_alive()) stop(proc$read_all_error())
  ok <- tryCatch({ con <- url(url); on.exit(close(con), add = TRUE); length(readLines(con, 1, warn = FALSE)) > 0 },
                 error = function(e) FALSE)
  if (isTRUE(ok)) break
  Sys.sleep(0.25)
}

W <- 1360; H <- 820
b <- chromote::ChromoteSession$new(width = W, height = H)
b$Emulation$setDeviceMetricsOverride(width = W, height = H, deviceScaleFactor = 1.5, mobile = FALSE)
js <- function(expr) {
  r <- b$Runtime$evaluate(expr, returnByValue = TRUE, awaitPromise = TRUE)
  if (!is.null(r$exceptionDetails)) stop("JS: ", r$exceptionDetails$exception$description %||% r$exceptionDetails$text)
  r$result$value
}
b$Page$navigate(url, wait_ = FALSE); b$Page$loadEventFired()
for (i in 1:240) { if (isTRUE(tryCatch(js("window.sideviewInitialized === true"), error = function(e) FALSE))) break; Sys.sleep(0.25) }
Sys.sleep(1.5)

key <- function(k, code, vk, modifiers = 0) {
  b$Input$dispatchKeyEvent(type = "rawKeyDown", key = k, code = code, windowsVirtualKeyCode = vk, modifiers = modifiers)
  b$Input$dispatchKeyEvent(type = "keyUp", key = k, code = code, windowsVirtualKeyCode = vk, modifiers = modifiers)
}
click_at <- function(x, y) for (t in c("mouseMoved", "mousePressed", "mouseReleased"))
  b$Input$dispatchMouseEvent(type = t, x = x, y = y, button = "left", clickCount = if (t == "mouseMoved") 0 else 1)
# a real click on the first element matching a CSS selector (inside card `in_card` when given)
click_sel <- function(sel, in_card = NULL) {
  root_js <- if (is.null(in_card)) "document" else sprintf("card('%s')", in_card)
  p <- run(sprintf("const el = %s.querySelector('%s'); if (!el) return null; el.scrollIntoView({block: 'nearest'});
                    const r = el.getBoundingClientRect(); return {x: r.x + r.width / 2, y: r.y + r.height / 2};",
                   root_js, gsub("'", "\\\\'", sel)))
  if (is.null(p)) stop("not found: ", sel)
  click_at(p$x, p$y); Sys.sleep(0.4)
}
shot <- function(name, crop = NULL) {
  Sys.sleep(0.6)
  png <- b$Page$captureScreenshot(format = "png")$data
  img <- magick::image_read(jsonlite::base64_dec(png))
  if (identical(crop, "drawer")) crop <- c(W - 860, 0, 860, H)
  if (!is.null(crop)) img <- magick::image_crop(img, magick::geometry_area(crop[3] * 1.5, crop[4] * 1.5, crop[1] * 1.5, crop[2] * 1.5))
  img <- magick::image_quantize(img, max = 256, dither = FALSE)
  magick::image_write(img, file.path(out, paste0(name, ".png")), format = "png")
  cat("saved", name, "\n")
}

H_JS <- "
  const sleep = ms => new Promise(r => setTimeout(r, ms));
  const sv = document.querySelector('.sideview-container')._sideviewInstance;
  const q = s => document.querySelector(s);
  const card = n => [...document.querySelectorAll('.sideview-card')].find(c => c.getAttribute('data-card-name') === n);
  const fire = el => { const x = el.getBoundingClientRect(); ['pointerdown','mousedown','pointerup','mouseup','click'].forEach(t => el.dispatchEvent(new MouseEvent(t, {bubbles: true, button: 0, clientX: x.x + 2, clientY: x.y + 2}))); };
  const setVal = (el, v) => { el.value = v; el.dispatchEvent(new Event('input', {bubbles: true})); el.dispatchEvent(new Event('change', {bubbles: true})); };
  const tab = name => q('.sideview-drawer-tabs [data-tab=\"' + name + '\"]').click();
  const until = async (f, ms) => { for (let t = 0; t < ms; t += 50) { if (f()) return true; await sleep(50); } return false; };
  const openDrawer = () => { const d = q('.sideview-drawer'); if (d.classList.contains('collapsed')) q('[data-action=\"toggle-drawer\"]').click(); };
  const closeDrawer = () => { const d = q('.sideview-drawer'); if (!d.classList.contains('collapsed')) q('[data-action=\"toggle-drawer\"]').click(); };
  const toasts = () => document.querySelectorAll('.sideview-toast').forEach(t => t.remove());
  const connect = async (a, ca, b2, cb) => {
    fire(card(a).querySelector('.sideview-col-port[data-col-name=\"' + ca + '\"]')); await sleep(200);
    fire(card(b2).querySelector('.sideview-col-port[data-col-name=\"' + cb + '\"]')); await sleep(400);
    await until(() => q('.sideview-step-diag.is-ok, .sideview-step-diag.is-warn, .sideview-step-diag.is-error'), 8000);
    await sleep(300); toasts();
  };
"
run <- function(body) js(paste0("(async () => {", H_JS, body, "})()"))
reset <- function() {
  run("q('[data-action=\"clear-operation\"]').click(); await sleep(300);
       document.querySelectorAll('.sideview-filter-popover, .sideview-search-scrim, .sideview-shortcuts-scrim').forEach(e => e.remove());
       closeDrawer(); toasts(); return 1;")
  js("(() => { document.activeElement && document.activeElement.blur(); return 1; })()")
  key("f", "KeyF", 70); Sys.sleep(0.6)
}
want <- function(n) (!length(only) && (n %in% shots[[which_app]])) || n %in% only


if (want("stack")) {
  reset()
  run("openDrawer(); tab('stack'); await sleep(400);
       for (const n of ['wave1', 'wave2']) { const c = q('[data-stack-pick=\"' + n + '\"]'); c.click(); await sleep(150); }
       q('[data-stack-action=\"check\"]').click();
       await until(() => q('[data-stack-result]') && q('[data-stack-result]').children.length > 0, 10000);
       await sleep(600); toasts(); return 1;")
  shot("stack", crop = "drawer")
}

if (want("compare")) {
  reset()
  run("openDrawer(); tab('compare'); await sleep(400);
       setVal(q('[data-compare-select=\"old\"]'), 'ae_old'); await sleep(300);
       setVal(q('[data-compare-select=\"new\"]'), 'ae_new'); await sleep(600);
       q('[data-compare-action=\"check\"]').click();
       await until(() => q('[data-compare-result]') && q('[data-compare-result]').children.length > 0, 10000);
       await sleep(600); toasts(); return 1;")
  shot("compare", crop = "drawer")
}


if (want("datewindow")) {
  reset()
  run("await connect('visits', 'USUBJID', 'labs', 'USUBJID'); openDrawer(); tab('pipeline'); await sleep(500);
       q('[data-step-action=\"rule\"]').click(); await sleep(400);
       setVal(q('.sideview-rule-shape'), 'window'); await sleep(400);
       setVal(q('[data-slot=\"xCol\"]'), 'VISITDT'); setVal(q('[data-slot=\"yCol\"]'), 'LBDT');
       setVal(q('.sideview-rule-from'), '-7'); setVal(q('.sideview-rule-to'), '7'); await sleep(300);
       q('.sideview-rule-apply').click();
       await sleep(2500); toasts(); return 1;")
  shot("datewindow", crop = "drawer")
}

if (want("unmatched")) {
  reset()
  run("await connect('ae', 'USUBJID', 'dm', 'USUBJID'); openDrawer(); tab('discrepancy');
       await until(() => q('.sideview-derive-btn'), 6000); await sleep(800); toasts();
       const d = q('.sideview-derive-offers'); if (d) d.scrollIntoView({block: 'center'}); return 1;")
  shot("unmatched", crop = "drawer")
}

if (want("derived")) {
  reset()
  run("await connect('ae', 'USUBJID', 'dm', 'USUBJID'); openDrawer(); tab('discrepancy');
       await until(() => q('.sideview-derive-btn'), 6000); await sleep(500); return 1;")
  click_sel(".sideview-derive-btn"); Sys.sleep(1.5)
  print(run("return [...document.querySelectorAll('.sideview-card')].map(c => c.getAttribute('data-card-name')).join(',') + ' | ' +
             [...document.querySelectorAll('[role=dialog], .sideview-derive-dialog')].map(d => d.className).join(',');"))
  run("await until(() => [...document.querySelectorAll('.sideview-card')].length > 4, 6000); closeDrawer(); await sleep(500); toasts(); return 1;")
  key("f", "KeyF", 70); Sys.sleep(0.8)
  shot("derived")
}

if (want("suppmerge")) {
  reset()
  click_sel("[data-action=\"supp-merge\"]", in_card = "suppae"); Sys.sleep(2.5)
  run("openDrawer(); tab('pipeline'); await sleep(500); setVal(q('.sideview-code-select'), 'pharmaverse'); await sleep(2000); toasts(); return 1;")
  shot("suppmerge", crop = "drawer")
}

if (want("datamodel")) {
  reset()
  run("await connect('ae', 'USUBJID', 'dm', 'USUBJID'); await connect('adsl', 'USUBJID', 'dm', 'USUBJID');
       openDrawer(); tab('pipeline'); await sleep(400); return 1;")
  click_sel(".sideview-drawer [data-action=\"show-data-model\"]"); Sys.sleep(2)
  run("toasts(); const p = q('.sideview-dm-panel'); if (p) p.scrollIntoView({block: 'start'}); return 1;")
  shot("datamodel", crop = "drawer")
}

if (want("spec")) {
  reset()
  run("openDrawer(); tab('pipeline'); await sleep(400); return 1;")
  click_sel(".sideview-drawer [data-action=\"show-spec-check\"]"); Sys.sleep(1.5)
  run("toasts(); const p = q('.sv-spec-panel'); if (p) p.scrollIntoView({block: 'start'}); return 1;")
  shot("spec", crop = "drawer")
  run("closeDrawer(); await sleep(400); return 1;"); key("f", "KeyF", 70); Sys.sleep(0.8)
  shot("specbadges")
}

if (want("listview")) {
  reset()
  click_sel("[data-action=\"toggle-view\"]"); Sys.sleep(1.5)
  run("toasts(); return 1;")
  shot("listview")
  click_sel("[data-action=\"toggle-view\"]"); Sys.sleep(0.8)
}

if (want("rules")) {
  reset()
  click_sel("[data-action=\"inspect-col\"][data-col-name=\"AGE\"]", in_card = "adsl"); Sys.sleep(1.5)
  insp <- "[data-pane=inspect]"
  click_sel(paste(insp, "[data-rules-focus=\"add:range\"]")); Sys.sleep(0.8)
  run("const f = q('[data-pane=inspect] .sideview-rules-form');
       setVal(f.querySelector('[data-rules-focus=\"form:left\"]'), '18'); setVal(f.querySelector('[data-rules-focus=\"form:right\"]'), '90');
       await sleep(200); return 1;")
  click_sel(paste(insp, "[data-rules-focus=\"form:submit\"]")); Sys.sleep(1)
  click_sel(paste(insp, "[data-rules-focus=\"add:not_null\"]")); Sys.sleep(1.5)
  run("toasts(); const r = q('[data-pane=inspect] .sideview-rules'); if (r) r.scrollIntoView({block: 'center'}); await sleep(300); return 1;")
  shot("rules", crop = "drawer")
  run("tab('pipeline'); await sleep(400); return 1;")
  click_sel(".sideview-drawer [data-action=\"show-pointblank\"]"); Sys.sleep(1.5)
  run("toasts(); const p = q('.sideview-pb-panel'); if (p) p.scrollIntoView({block: 'start'}); return 1;")
  shot("pointblank", crop = "drawer")
}
