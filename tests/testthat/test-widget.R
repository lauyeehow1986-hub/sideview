suppressWarnings(suppressPackageStartupMessages({
  library(shiny)
  library(htmlwidgets)
  library(htmltools)
}))

# Source R files if running standalone without package installed
if (!"package:sideview" %in% search()) {
  r_files <- list.files(c("R", "../R", "../../R"), pattern = "\\.[Rr]$", full.names = TRUE)
  for (f in r_files) source(f)
}

test_that("sideview_widget creates S3 object of class c('sideview', 'htmlwidget')", {
  df1 <- data.frame(id = 1:3, name = c("Alpha", "Beta", "Gamma"), stringsAsFactors = FALSE)
  widget <- sideview_widget(df1)

  expect_s3_class(widget, "sideview")
  expect_s3_class(widget, "htmlwidget")
  expect_true(is.list(widget$x))
  expect_true("cards" %in% names(widget$x))
  expect_true("options" %in% names(widget$x))
})

test_that("sideview_widget normalizes various table formats correctly", {
  df1 <- data.frame(a = 1:3, b = c("x", "y", "z"), stringsAsFactors = FALSE)
  tbl <- base::table(c("cat", "dog", "cat", "bird"))
  
  # Multiple tables passed as dots
  w_multi <- sideview_widget(users = df1, counts = tbl)
  expect_equal(length(w_multi$x$cards), 2L)
  expect_equal(w_multi$x$cards[[1]]$name, "users")
  expect_equal(w_multi$x$cards[[2]]$name, "counts")
  expect_equal(w_multi$x$cards[[1]]$type, "grid")
  expect_equal(w_multi$x$cards[[2]]$type, "grid")

  # Passed as a single list of tables
  table_list <- list(t1 = df1, t2 = df1)
  w_list <- sideview_widget(table_list)
  expect_equal(length(w_list$x$cards), 2L)
  expect_equal(w_list$x$cards[[1]]$name, "t1")
  expect_equal(w_list$x$cards[[2]]$name, "t2")

  # Passed pre-normalized sideview_card
  card <- sv_normalize(df1, name = "pre_normalized")
  w_card <- sideview_widget(card)
  expect_equal(length(w_card$x$cards), 1L)
  expect_equal(w_card$x$cards[[1]]$name, "pre_normalized")

  # gt table support (mocked or real)
  gt_card <- structure(
    list(
      id = "card_gt_mock",
      name = "gt_table",
      type = "html",
      data = df1,
      html_content = "<table class='gt_table'><tr><td>gt</td></tr></table>",
      dims = c(3L, 2L),
      col_types = c(a = "integer", b = "character")
    ),
    class = c("sideview_card", "list")
  )
  w_gt <- sideview_widget(gt_card)
  expect_equal(w_gt$x$cards[[1]]$type, "html")
  expect_match(w_gt$x$cards[[1]]$html_content, "gt_table")

  # flextable support (mocked or real)
  ft_card <- structure(
    list(
      id = "card_ft_mock",
      name = "flex_table",
      type = "html",
      data = df1,
      html_content = "<table class='tabwid'><tr><td>ft</td></tr></table>",
      dims = c(3L, 2L),
      col_types = c(a = "integer", b = "character")
    ),
    class = c("sideview_card", "list")
  )
  w_ft <- sideview_widget(ft_card)
  expect_equal(w_ft$x$cards[[1]]$type, "html")
  expect_match(w_ft$x$cards[[1]]$html_content, "tabwid")
})

test_that("sideview_widget encodes payload and custom options properly", {
  df <- data.frame(val = 1:5, label = letters[1:5], stringsAsFactors = FALSE)
  custom_opts <- list(snapToEdge = FALSE, snapThreshold = 40, minScale = 0.5)

  w <- sideview_widget(my_df = df, options = custom_opts)

  expect_equal(w$x$options$snapToEdge, FALSE)
  expect_equal(w$x$options$snapThreshold, 40)
  expect_equal(w$x$options$minScale, 0.5)

  card <- w$x$cards[[1]]
  expect_equal(card$name, "my_df")
  expect_equal(card$dims, c(5L, 2L))
  expect_true(is.data.frame(card$data))
  expect_equal(colnames(card$data), c("val", "label"))
})

test_that("sideview_widget handles empty inputs gracefully", {
  w_empty <- sideview_widget()
  expect_s3_class(w_empty, "sideview")
  expect_s3_class(w_empty, "htmlwidget")
  expect_equal(length(w_empty$x$cards), 0L)
})

test_that("save_sideview exports widget to standalone HTML file on disk", {
  df1 <- data.frame(id = 1:4, product = c("A", "B", "C", "D"), price = c(10, 20, 30, 40), stringsAsFactors = FALSE)
  df2 <- data.frame(product_code = c("A", "B", "E"), stock = c(100, 200, 300), stringsAsFactors = FALSE)
  
  w <- sideview_widget(products = df1, inventory = df2)

  tf <- tempfile(fileext = ".html")
  on.exit(if (file.exists(tf)) unlink(tf), add = TRUE)

  saved_path <- save_sideview(w, file = tf, selfcontained = TRUE)

  expect_true(file.exists(tf))
  expect_equal(saved_path, normalizePath(tf, winslash = "/", mustWork = FALSE))
  file_size <- file.info(tf)$size
  expect_true(file_size > 1000)

  html_lines <- readLines(tf, warn = FALSE, encoding = "UTF-8")
  html_text <- paste(html_lines, collapse = "\n")

  # Verify expected HTML elements and scripts
  expect_true(grepl("sideview", html_text, ignore.case = TRUE))
  expect_true(grepl("htmlwidget", html_text, ignore.case = TRUE))
  expect_true(grepl("products", html_text))
  expect_true(grepl("inventory", html_text))

  # Test auto-creating nested destination subdirectories
  nested_dir <- file.path(tempdir(), paste0("test_nested_", as.integer(runif(1, 1000, 9999))))
  nested_file <- file.path(nested_dir, "report.html")
  on.exit(unlink(nested_dir, recursive = TRUE), add = TRUE)
  ret_nested <- save_sideview(w, file = nested_file, selfcontained = TRUE)
  expect_true(file.exists(nested_file))
  expect_equal(ret_nested, normalizePath(nested_file, winslash = "/", mustWork = FALSE))
})

test_that("save_sideview accepts raw data.frames directly", {
  df <- data.frame(x = 1:10, y = 11:20)
  tf <- tempfile(fileext = ".html")
  on.exit(if (file.exists(tf)) unlink(tf), add = TRUE)

  save_sideview(df, file = tf, selfcontained = TRUE)

  expect_true(file.exists(tf))
  expect_true(file.info(tf)$size > 1000)
})

test_that("sideviewOutput produces a valid shiny.tag container", {
  out <- sideviewOutput("sideview_id", width = "80%", height = "500px")

  expect_true(inherits(out, "shiny.tag") || inherits(out, "shiny.tag.list"))
  tag <- if (inherits(out, "shiny.tag")) out else out[[1]]
  expect_equal(tag$attribs$id, "sideview_id")
  expect_match(tag$attribs$class, "sideview")
  expect_match(tag$attribs$class, "html-widget")
  expect_match(tag$attribs$style, "width:\\s*80%")
  expect_match(tag$attribs$style, "height:\\s*500px")

  # Render to HTML string
  html_str <- as.character(out)
  expect_match(html_str, "id=\"sideview_id\"")
  expect_match(html_str, "sideview html-widget")
})

test_that("renderSideview generates a shiny render function", {
  r_fn <- renderSideview({
    sideview_widget(mtcars)
  })

  expect_true(is.function(r_fn))
  expect_true(inherits(r_fn, "shiny.render.function"))
})

test_that("sideview_widget cuts long data-frame tables to max_rows and flags them", {
  big <- data.frame(id = 1:50, v = rnorm(50))
  small <- data.frame(a = 1:3)
  expect_message(w <- sideview_widget(big, small, max_rows = 10), "first 10 rows of big [(]50 rows[)]")
  cards <- w$x$cards
  expect_equal(nrow(cards[[1]]$data), 10)
  expect_true(isTRUE(cards[[1]]$truncated))
  expect_equal(cards[[1]]$totalRows, 50L)
  expect_equal(nrow(cards[[2]]$data), 3)
  expect_null(cards[[2]]$truncated)
})

test_that("max_rows = Inf embeds every row and stays quiet", {
  big <- data.frame(id = 1:50)
  expect_silent(w <- sideview_widget(big, max_rows = Inf))
  expect_equal(nrow(w$x$cards[[1]]$data), 50)
  expect_null(w$x$cards[[1]]$truncated)
})

test_that("the default cap is 5000 and a bad max_rows is refused", {
  expect_equal(formals(sideview_widget)$max_rows, 5000)
  expect_equal(formals(save_sideview)$max_rows, 5000)
  expect_error(sideview_widget(mtcars, max_rows = 0), "max_rows")
  expect_error(sideview_widget(mtcars, max_rows = "a"), "max_rows")
  expect_error(sideview_widget(mtcars, max_rows = c(1, 2)), "max_rows")
})

test_that("no row-cap message while knitting", {
  old <- options(knitr.in.progress = TRUE)
  on.exit(options(old))
  expect_silent(sideview_widget(data.frame(id = 1:20), max_rows = 5))
})

test_that("save_sideview passes max_rows to the widget it builds", {
  skip_if_not_installed("htmlwidgets")
  out <- tempfile(fileext = ".html")
  on.exit(unlink(out))
  expect_message(save_sideview(data.frame(id = 1:30), file = out, max_rows = 5), "first 5 rows")
  expect_true(file.exists(out))
})

test_that("Positron gets the browser viewer; dialog falls back there with one message", {
  withr::local_envvar(POSITRON = "1")
  expect_true(sv_is_positron())
  expect_identical(deparse(body(sv_default_viewer())), deparse(body(sv_default_viewer())))
  expect_message(v <- sv_resolve_viewer("dialog", "T"), "no dialog viewer")
  expect_identical(format(v), format(shiny::browserViewer()))
  expect_silent(sv_resolve_viewer("browser", "T"))
  expect_identical(format(sv_default_viewer()), format(shiny::browserViewer()))
})

test_that("outside Positron the dialog shorthand is untouched", {
  withr::local_envvar(POSITRON = "", POSITRON_VERSION = "")
  expect_false(sv_is_positron())
  expect_silent(v <- sv_resolve_viewer("dialog", "T"))
  expect_identical(sv_resolve_viewer(shiny::paneViewer(), "T") |> class(), "function")
})

test_that("widget cards carry cdisc and keep labels past max_rows", {
  f <- sv_cdisc_fixtures()
  dm <- f$dm[rep(1:4, 5), ]
  attr(dm$USUBJID, "label") <- "Unique Subject Identifier"
  w <- sideview_widget(dm = dm, max_rows = 5)
  expect_identical(w$x$cards[[1]]$cdisc$domain, "DM")
  expect_identical(w$x$cards[[1]]$col_labels$USUBJID, "Unique Subject Identifier")
})

test_that("evidence is always an array", {
  f <- sv_cdisc_fixtures()
  w <- sideview_widget(dm = f$dm)
  js <- jsonlite::toJSON(w$x$cards[[1]]$cdisc, auto_unbox = TRUE)
  expect_match(as.character(js), "\"evidence\":[[]")
})

test_that("cdisc is checked and passed through save_sideview", {
  expect_error(sideview_widget(mtcars, cdisc = TRUE), "cdisc")
  f <- sv_cdisc_fixtures()
  tf <- tempfile(fileext = ".html")
  on.exit(unlink(tf))
  save_sideview(f$dm, file = tf, cdisc = FALSE)
  expect_false(grepl("\"cdisc\":{", paste(readLines(tf, warn = FALSE), collapse = "\n"), fixed = TRUE))
})

test_that("evidence stays an array when it has one element", {
  f <- sv_cdisc_fixtures()
  w <- sideview_widget(dm = f$dm, cdisc = c(dm = "DM"))
  expect_length(w$x$cards[[1]]$cdisc$evidence, 1L)
  js <- as.character(jsonlite::toJSON(w$x$cards[[1]]$cdisc, auto_unbox = TRUE))
  expect_match(js, "\"evidence\":[[]\"set by cdisc =\"[]]")
})

test_that("save_sideview writes the tag for auto and not for FALSE", {
  skip_if_not(rmarkdown::pandoc_available(), "pandoc is not available")
  f <- sv_cdisc_fixtures()
  read_html <- function(cdisc) {
    tf <- tempfile(fileext = ".html")
    on.exit(unlink(tf))
    save_sideview(f$dm, file = tf, cdisc = cdisc)
    paste(readLines(tf, warn = FALSE), collapse = "
")
  }
  expect_true(grepl("\"cdisc\":{", read_html("auto"), fixed = TRUE))
  expect_false(grepl("\"cdisc\":{", read_html(FALSE), fixed = TRUE))
})

test_that("sideview_widget carries the sideview.shortcuts option", {
  expect_true(sideview_widget(mtcars)$x$options$shortcuts)
  withr::with_options(list(sideview.shortcuts = FALSE),
    expect_false(sideview_widget(mtcars)$x$options$shortcuts))
  expect_false(sideview_widget(mtcars, options = list(shortcuts = FALSE))$x$options$shortcuts)
  withr::with_options(list(sideview.shortcuts = FALSE),
    expect_true(sideview_widget(mtcars, options = list(shortcuts = TRUE))$x$options$shortcuts))
})

test_that("sideview_widget carries view and the sideview.view option", {
  expect_equal(sideview_widget(mtcars)$x$options$view, "canvas")
  expect_equal(sideview_widget(mtcars, view = "list")$x$options$view, "list")
  expect_equal(withr::with_options(list(sideview.view = "list"), sideview_widget(mtcars))$x$options$view, "list")
  expect_error(sideview_widget(mtcars, view = "grid"), "should be one of")
})

test_that("an explicit options$view wins and is validated", {
  expect_equal(sideview_widget(mtcars, options = list(view = "list"))$x$options$view, "list")
  expect_equal(withr::with_options(list(sideview.view = "list"),
                 sideview_widget(mtcars, options = list(view = "canvas"))$x$options$view), "canvas")
  expect_error(sideview_widget(mtcars, options = list(view = "bogus")), "should be one of")
  expect_error(sideview_widget(mtcars, view = NA_character_), "must be NULL|should be one of|'arg'")
  expect_error(sideview_widget(mtcars, view = "List"), "should be one of")
  expect_error(sideview_widget(mtcars, view = c("canvas", "list")), "must be of length 1")
  withr::with_options(list(sideview.view = "bogus"),
    expect_error(sideview_widget(mtcars), "should be one of"))
})

test_that("save_sideview(view =) reaches the widget options", {
  tf <- tempfile(fileext = ".html"); on.exit(unlink(tf))
  save_sideview(mtcars, file = tf, view = "list")
  expect_true(grepl('"view":"list"', paste(readLines(tf, warn = FALSE), collapse = "\n"), fixed = TRUE))
})

# ---- code_style (E1) --------------------------------------------------------

test_that("code_style is match.arg-checked and reaches options$codeStyle", {
  expect_error(sideview_widget(mtcars, code_style = "base"), "should be one of")
  expect_error(sideview(mtcars, code_style = "base", run = FALSE), "should be one of")
  expect_error(sideviewServer("x", code_style = "base"), "should be one of")
  expect_error(save_sideview(mtcars, tempfile(fileext = ".html"), code_style = "base"), "should be one of")
  expect_identical(sideview_widget(mtcars)$x$options$codeStyle, "dplyr")
  expect_identical(sideview_widget(mtcars, code_style = "pharmaverse")$x$options$codeStyle, "pharmaverse")
})

test_that("sideview_ui writes data-sv-code-style", {
  html <- as.character(sideview_ui(list(), code_style = "pharmaverse"))
  expect_match(html, 'data-sv-code-style="pharmaverse"', fixed = TRUE)
  expect_match(as.character(sideview_ui(list())), 'data-sv-code-style="dplyr"', fixed = TRUE)
  expect_error(sideview_ui(list(), code_style = "base"), "should be one of")
})

test_that("save_sideview keeps the widget's style unless code_style is given", {
  skip_if_not_installed("htmlwidgets")
  w <- sideview_widget(mtcars, code_style = "pharmaverse")
  seen <- NULL
  testthat::local_mocked_bindings(saveWidget = function(widget, ...) { seen <<- widget$x$options$codeStyle; invisible() },
                                  .package = "htmlwidgets")
  f <- tempfile(fileext = ".html")
  save_sideview(w, f)
  expect_identical(seen, "pharmaverse")
  save_sideview(w, f, code_style = "dplyr")
  expect_identical(seen, "dplyr")
  save_sideview(mtcars, f, code_style = "pharmaverse")
  expect_identical(seen, "pharmaverse")
  save_sideview(mtcars, f)
  expect_identical(seen, "dplyr")
})

# ---- NaN, Inf and -Inf on the wire -------------------------------------------

special_df <- function() {
  data.frame(x = c(1, NA, NaN, Inf, -Inf), s = c("Inf", "NaN", NA, "-Inf", "NA"), n = 1:5,
             stringsAsFactors = FALSE)
}

test_that("sv_encode_doubles writes NaN and Inf as strings and leaves other columns alone", {
  df <- special_df()
  df$ok <- c(1.5, NA, 2, 3, 4)
  df$d <- as.Date("2024-01-01") + 0:4
  got <- sv_encode_doubles(df)
  expect_identical(got$x, list(1, NULL, "NaN", "Inf", "-Inf"))
  for (col in c("s", "n", "ok", "d")) expect_identical(got[[col]], df[[col]], info = col)
})

test_that("a widget payload carries NaN and Inf and names the columns it encoded", {
  card <- sideview_widget(t = special_df())$x$cards[[1]]
  expect_identical(card$encoded, list("x"))
  json <- as.character(htmlwidgets:::toJSON(card$data))
  expect_match(json, '"x":[1,null,"NaN","Inf","-Inf"]', fixed = TRUE)
  expect_match(json, '"s":["Inf","NaN",null,"-Inf","NA"]', fixed = TRUE)
  # sv_inexact_cols() saw the doubles, not the strings
  expect_identical(card$col_inexact, list("x"))
  js <- run_pipeline_js(paste(wire_js(special_df(), "d"), "out = [d.x.map(String), d.s];"))
  expect_identical(unlist(js[[1]]), c("1", "null", "NaN", "Infinity", "-Infinity"))
  expect_identical(js[[2]], list("Inf", "NaN", NULL, "-Inf", "NA"))
})

test_that("a card without NaN or Inf has the payload it had", {
  df <- data.frame(x = c(1.5, NA, 3), s = c("a", NA, "c"), stringsAsFactors = FALSE)
  card <- sideview_widget(t = df)$x$cards[[1]]
  expect_null(card$encoded)
  expect_identical(card$data, df)
  expect_null(sv_card_payload(sv_normalize(df, name = "t"))$encoded)
})

test_that("sortRows() gives sv_rows_order() with missing values last both ways", {
  columns <- list(num = c(3, NaN, Inf, 1, NA, -Inf, 2, 1, Inf, 0),
                  chr = c("b", NA, "a", "d", "c", NA, "a"),
                  date = c("2024-03-01", NA, "2024-01-15", "2023-12-31", "2024-01-02"))
  for (nm in names(columns)) {
    df <- data.frame(x = columns[[nm]], stringsAsFactors = FALSE)
    for (dir in c("asc", "desc")) {
      js <- run_pipeline_js(paste(
        wire_js(df, "d"),
        sprintf("out = P.sortRows(d.x, '%s', (a, b) => a < b ? -1 : a > b ? 1 : 0);", dir)))
      want <- sv_rows_order(df, sort = list(col = "x", dir = dir))
      expect_identical(as.integer(unlist(js)) + 1L, want, info = paste(nm, dir))
    }
  }
})

test_that("a server-rendered cell marks a missing value and keeps NaN and Inf", {
  df <- data.frame(x = c(1, NA, NaN, Inf, -Inf), s = c("NA", NA, "a", "b", "c"),
                   stringsAsFactors = FALSE)
  rows <- strsplit(as.character(sv_rows_html(df, names(df), 5L)), "\n")[[1]]
  cells <- unlist(regmatches(rows, gregexpr("<td[^>]*>[^<]*</td>", rows)))
  expect_identical(cells[c(1, 3, 5, 7, 9)], c(
    '<td class="is-number">1</td>',
    '<td class="is-number" data-na="1">NA</td>',
    '<td class="is-number" data-na="1">NaN</td>',
    '<td class="is-number">Inf</td>',
    '<td class="is-number">-Inf</td>'))
  expect_identical(cells[c(2, 4)], c("<td>NA</td>", '<td data-na="1">NA</td>'))
  js <- run_pipeline_js("out = [
    String(P.cellValue('NaN', true, true)), P.cellValue('NA', true, true), P.cellValue('NA', false, false),
    String(P.cellValue('-Inf', true, false)), P.cellValue('Inf', false, false), P.cellValue('2', true, false)];")
  expect_identical(js, list("NaN", NULL, "NA", "-Infinity", "Inf", "2"))
})

test_that("a widget card shows, sorts and filters NaN and Inf as R does", {
  skip_if_no_browser()
  df <- data.frame(x = c(3, NaN, Inf, 1, NA, -Inf), s = c("NA", NA, "a", "b", "c", "d"),
                   stringsAsFactors = FALSE)
  dir <- withr::local_tempdir()
  file <- file.path(dir, "w.html")
  suppressMessages(save_sideview(sideview_widget(t = df), file, selfcontained = FALSE))
  b <- chromote::ChromoteSession$new()
  withr::defer(b$close())
  sv_navigate(b, paste0("file:///", normalizePath(file, winslash = "/")))
  sv_wait_js(b, "document.querySelectorAll('.sideview-card tbody td').length > 0")
  column <- function(i) sprintf(
    "Array.from(document.querySelectorAll('.sideview-card tbody tr:not(.sideview-virtual-spacer)')).map(r => r.cells[%d].textContent).join(',')", i)
  expect_identical(sv_js(b, column(0)), "3,NaN,Inf,1,NA,-Inf")
  expect_identical(sv_js(b, column(1)), "NA,NA,a,b,c,d")
  sv_js(b, "document.querySelector('.sideview-card')._virtualTable.sort(0, 'x', 'asc'); true")
  expect_identical(sv_js(b, column(0)), "-Inf,1,3,Inf,NaN,NA")
  sv_js(b, "document.querySelector('.sideview-card')._virtualTable.sort(0, 'x', 'desc'); true")
  expect_identical(sv_js(b, column(0)), "Inf,3,1,-Inf,NaN,NA")
  sv_js(b, "document.querySelector('.sideview-card')._virtualTable.filter(0, 'x', 'gt', '2'); true")
  expect_identical(sv_js(b, column(0)), "Inf,3")
})

test_that("a widget restores a saved is_na filter with its options, and saves it again", {
  skip_if_no_browser()
  df <- data.frame(x = c(3, NaN, Inf, 1, NA, -99), s = c("Unknown", " ", "a", "", NA, "b"),
                   stringsAsFactors = FALSE)
  restored <- function(filter) {
    st <- new_sideview_state(cards = list(list(
      id = "card_1", name = "t", x = 40, y = 40, width = 420, height = 320, minimized = FALSE,
      sorts = list(), filters = list(filter))))
    file <- file.path(withr::local_tempdir(.local_envir = parent.frame()), "w.html")
    suppressMessages(save_sideview(sideview_widget(t = df, state = st), file, selfcontained = FALSE))
    b <- chromote::ChromoteSession$new()
    withr::defer(b$close(), envir = parent.frame())
    sv_navigate(b, paste0("file:///", normalizePath(file, winslash = "/")))
    sv_wait_js(b, "!!(document.querySelector('.sideview-card') || {})._virtualTable && !!document.querySelector('.sideview-card')._virtualTable.currentFilter")
    b
  }
  column <- "Array.from(document.querySelectorAll('.sideview-card tbody tr:not(.sideview-virtual-spacer)')).map(r => r.cells[0].textContent).join(',')"
  saved <- "JSON.stringify(document.querySelector('.sideview-card')._virtualTable.currentFilter)"

  b <- restored(list(col = "x", op = "is_na", val = "", inf = TRUE, sentinels = "-99"))
  expect_identical(sv_js(b, column), "NaN,Inf,NA,-99")
  now <- jsonlite::fromJSON(sv_js(b, saved))
  expect_identical(now[c("operator", "value", "inf", "sentinels")],
                   list(operator = "is_na", value = "", inf = TRUE, sentinels = "-99"))

  b <- restored(list(col = "s", op = "not_na", val = "", blank = TRUE, sentinels = "Unknown"))
  expect_identical(sv_js(b, column), "Inf,-99")
})

test_that("a labelled column filters in the widget as R filters it, and the code says the same", {
  skip_if_no_browser()
  skip_if_not_installed("haven")
  df <- data.frame(n = haven::labelled(c(1, -99, Inf, NA), c(Missing = -99), label = "Score"),
                   s = haven::labelled(c("a", " ", "Unknown", NA), c(A = "a"), label = "Answer"))
  open <- function(filter = NULL) {
    st <- if (!is.null(filter)) new_sideview_state(cards = list(list(
      id = "card_1", name = "t", x = 40, y = 40, width = 420, height = 320, minimized = FALSE,
      sorts = list(), filters = list(filter))))
    file <- file.path(withr::local_tempdir(.local_envir = parent.frame()), "w.html")
    suppressMessages(save_sideview(sideview_widget(t = df, state = st), file, selfcontained = FALSE))
    b <- chromote::ChromoteSession$new()
    withr::defer(b$close(), envir = parent.frame())
    sv_navigate(b, paste0("file:///", normalizePath(file, winslash = "/")))
    sv_wait_js(b, "!!(document.querySelector('.sideview-card') || {})._virtualTable")
    b
  }
  rows <- "Array.from(document.querySelectorAll('.sideview-card tbody tr:not(.sideview-virtual-spacer)')).map(r => +r.dataset.rowIndex + 1).join(',')"
  in_r <- function(filter) paste(sv_rows_order(df, filter = filter), collapse = ",")

  for (filter in list(
    list(col = "n", op = "is_na", val = "", inf = TRUE, sentinels = "-99.0"),
    list(col = "n", op = "not_na", val = "", inf = TRUE, sentinels = "-99.0"),
    list(col = "s", op = "is_na", val = "", blank = TRUE, sentinels = "Unknown"),
    list(col = "s", op = "not_na", val = "", blank = TRUE, sentinels = "Unknown"))) {
    b <- open(filter)
    sv_wait_js(b, "!!document.querySelector('.sideview-card')._virtualTable.currentFilter")
    expect_identical(sv_js(b, rows), in_r(filter), info = paste(filter$col, filter$op))
  }

  # the header popover: the rows and the code it writes read "-99.0" as the number R reads
  b <- open()
  expect_match(sv_js(b, "document.querySelector('.sideview-card th').textContent"), "(haven_labelled)", fixed = TRUE)
  sv_stk_click(b, ".sideview-filter-btn[data-col-name=\"n\"]")
  sv_js(b, "(() => { document.querySelector('.sideview-filter-select').value = 'equals';
    document.querySelector('.sideview-filter-input').value = '-99.0'; return true; })()")
  sv_stk_click(b, ".sideview-filter-apply")
  expect_identical(sv_js(b, rows), in_r(list(col = "n", op = "equals", val = "-99.0")))
  code <- sv_js(b, "document.querySelector('.sideview-container')._sideviewInstance.generatedCode")
  expect_match(code, "dplyr::filter(n == -99", fixed = TRUE)

  # the drawer builder knows the column is numeric too
  sv_js(b, "(() => { document.querySelector('.sideview-container')._sideviewInstance.pipeline.clear(); return true; })()")
  types <- sv_js(b, "document.querySelector('.sideview-container')._sideviewInstance.tableSchemas()[0].columns.map(c => c.type).join(',')")
  expect_identical(types, "numeric,haven_labelled")
})

# SPSS declared-missing values: the browser keeps the value (filters, sorting and keys go by it, as
# R's == and arrange() do) and counts it missing wherever R's is.na() does.
sv_declared_code <- '
dna_df <- data.frame(
  v = haven::labelled_spss(c(1, 99, NA, 120, NaN), na_values = 99),
  r = haven::labelled_spss(c(1, 2, 50, NA, 60), na_range = c(40, 60)),
  s = haven::labelled_spss(c("a", "z", "b", NA, "c"), na_values = "z"))
'

sv_declared_df <- function() {
  env <- new.env()
  eval(parse(text = sv_declared_code), env)
  env$dna_df
}

sv_declared_filters <- list(
  c("v", "equals", "99"), c("v", "not_equals", "1"), c("v", "gt", "50"), c("v", "contains", "9"),
  c("v", "is_na", ""), c("v", "not_na", ""),
  c("r", "equals", "50"), c("r", "gt", "40"), c("r", "contains", "0"), c("r", "is_na", ""), c("r", "not_na", ""),
  c("s", "equals", "z"), c("s", "contains", "z"), c("s", "is_na", ""), c("s", "not_na", ""))

sv_dna_eng <- "document.querySelector('.sideview-container')._sideviewInstance"
sv_dna_rows <- "Array.from(document.querySelectorAll('.sideview-card tbody tr:not(.sideview-virtual-spacer)')).map(r => +r.dataset.rowIndex + 1).join(',')"

# Every filter and both sorts on the card "t" against sv_rows_order(); `names` renames columns.
sv_expect_declared_rows <- function(b, df, names = list()) {
  shown <- function(col) if (is.null(names[[col]])) col else names[[col]]
  for (f in sv_declared_filters) {
    expect_true(sv_js(b, sprintf("%s.applyHeaderFilter('t', {col: '%s', op: '%s', val: '%s'})",
                                 sv_dna_eng, shown(f[1]), f[2], f[3])))
    want <- paste(sv_rows_order(df, filter = list(col = f[1], op = f[2], val = f[3])), collapse = ",")
    expect_identical(sv_js(b, sv_dna_rows), want, info = paste(f, collapse = " "))
  }
  sv_js(b, "document.querySelector('.sideview-card')._virtualTable.clearFilter(); true")
  for (col in base::names(df)) for (dir in c("asc", "desc", "none")) {
    sv_js(b, sprintf("document.querySelector('.sideview-sort-btn[data-col-name=\\'%s\\']').click(); true", shown(col)))
    want <- paste(sv_rows_order(df, sort = list(col = col, dir = dir)), collapse = ",")
    expect_identical(sv_js(b, sv_dna_rows), want, info = paste(col, dir))
  }
}

test_that("a declared missing value keeps its value and is still missing in the widget", {
  skip_if_no_browser()
  skip_if_not_installed("haven")
  df <- sv_declared_df()
  file <- file.path(withr::local_tempdir(), "w.html")
  suppressMessages(save_sideview(sideview_widget(t = df), file, selfcontained = FALSE))
  b <- chromote::ChromoteSession$new()
  withr::defer(b$close())
  sv_navigate(b, paste0("file:///", normalizePath(file, winslash = "/")))
  expect_true(sv_wait_js(b, "!!(document.querySelector('.sideview-card') || {})._virtualTable"))
  cell <- function(row, col) sv_js(b, sprintf(
    "document.querySelector('.sideview-card')._virtualTable.cellText(%d, %d)", row, col))
  expect_identical(c(cell(1, 0), cell(2, 0), cell(1, 2)), c("99", "NA", "z"))
  sv_expect_declared_rows(b, df)

  # the inspector and the codebook count what R's is.na() counts
  for (col in names(df)) {
    want <- sv_column_profile(df[[col]])
    got <- sv_js(b, sprintf("%s.columnProfileFor('t', '%s')", sv_dna_eng, col))
    for (k in c("n", "n_missing", "n_distinct", "unique_key")) {
      expect_equal(got[[k]], want[[k]], info = paste(col, k))
    }
  }
  sv_js(b, paste0(sv_dna_eng, ".exportCodebook(); true"))
  csv <- utils::read.csv(text = sv_js(b, paste0(sv_dna_eng, ".lastCodebookCsv")))
  book <- as.data.frame(sv_codebook(t = df))
  for (k in c("n_missing", "pct_missing", "n_distinct", "unique_key")) {
    expect_equal(csv[[k]], book[[k]], info = k)
  }

  # a UI rename, then a card replaced under the same name
  sv_js(b, "(() => { const th = document.querySelector('th[data-col-name=\\'v\\']');
    th.querySelector('.sideview-col-name').dispatchEvent(new MouseEvent('dblclick', {bubbles: true}));
    const i = th.querySelector('.sideview-rename-input'); i.value = 'w';
    i.dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', bubbles: true})); return true; })()")
  sv_expect_declared_rows(b, df, list(v = "w"))
  expect_equal(sv_js(b, paste0(sv_dna_eng, ".columnProfileFor('t', 'w')"))$n_missing, 3)

  other <- df
  other$v <- haven::labelled_spss(c(99, 1, 99, 120, NA), na_values = 99)
  payload <- jsonlite::toJSON(sv_card_payload(new_sideview_card(name = "t", data = other)),
                              auto_unbox = TRUE, digits = 16, dataframe = "columns", na = "null", null = "null")
  sv_js(b, sprintf("%s.replaceCard(%s); true", sv_dna_eng, payload))
  sv_expect_declared_rows(b, other)
})
