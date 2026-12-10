# The report_export input, its reply and the R-only options (gadget, module, widget).

rs_pts <- data.frame(pid = 1:3, name = c("Ann Tan", "Bo Lim", "Di Koh"), stringsAsFactors = FALSE)
rs_vis <- data.frame(pid = c(1, 1, 2), visit = 1:3)
rs_cards <- function() {
  list(sv_normalize(rs_pts, name = "patients"), sv_normalize(rs_vis, name = "visits"))
}
rs_input <- function(...) {
  x <- list(
    steps = list("left join visits on pid"), code = "patients |> left_join(visits, by = \"pid\")",
    joins = list(list(left = "patients", right = "visits",
                      by = list(list(left = "pid", right = "pid")), type = "left_join")),
    render = FALSE)
  args <- list(...)
  for (n in names(args)) x[[n]] <- args[[n]]
  x
}
rs_msgs <- function(session, type) {
  Filter(function(m) identical(m$type, type), session$userData$custom_messages)
}

test_that("the gadget writes the report where the dialog says", {
  path <- tempfile(fileext = ".qmd")
  withr::defer(unlink(path))
  testthat::local_mocked_bindings(sv_choose_report_path = function() path)
  shiny::testServer(sideview_server(rs_cards()), {
    session$setInputs(report_export = rs_input())
    m <- rs_msgs(session, "sideview_report_saved")
    expect_length(m, 1L)
    expect_null(m[[1]]$message$error)
    expect_equal(m[[1]]$message$n_tables, 2L)
    expect_equal(m[[1]]$message$rows_shown, 0L)
    expect_true(file.exists(path))
    qmd <- paste(readLines(path, warn = FALSE), collapse = "\n")
    expect_match(qmd, "1. left join visits on pid", fixed = TRUE)
    expect_match(qmd, "### patients", fixed = TRUE)
    expect_false(grepl("Ann Tan", qmd, fixed = TRUE))
    expect_length(rs_msgs(session, "sideview_toast"), 0L)
  })
})

test_that("a cancelled save writes nothing and says so", {
  testthat::local_mocked_bindings(sv_choose_report_path = function() NULL)
  shiny::testServer(sideview_server(rs_cards()), {
    session$setInputs(report_export = rs_input())
    m <- rs_msgs(session, "sideview_report_saved")
    expect_true(isTRUE(m[[1]]$message$cancelled))
  })
})

test_that("a module gets the text and never renders", {
  testthat::local_mocked_bindings(sv_report_render = function(...) stop("a module must not render"))
  shiny::testServer(sideviewServer, args = list(id = "cv", cards = list(patients = rs_pts, visits = rs_vis)), {
    session$setInputs(report_export = rs_input(render = TRUE))
    m <- rs_msgs(session, "sideview_report_saved")
    expect_length(m, 1L)
    expect_null(m[[1]]$message$error)
    expect_match(m[[1]]$message$qmd, "^---\n")
    expect_equal(m[[1]]$message$filename, "report.qmd")
    expect_null(m[[1]]$message$path)
    expect_match(m[[1]]$message$ns, "^cv")
  })
})

test_that("report_rows shows rows, warns that the file has data, and report_hide blanks columns", {
  path <- tempfile(fileext = ".qmd")
  withr::defer(unlink(path))
  testthat::local_mocked_bindings(sv_choose_report_path = function() path)
  shiny::testServer(sideview_server(rs_cards(), report_rows = 2, report_hide = c("patients.name", "patients.nope")), {
    session$setInputs(report_export = rs_input())
    m <- rs_msgs(session, "sideview_report_saved")
    expect_equal(m[[1]]$message$rows_shown, 2L)
    qmd <- paste(readLines(path, warn = FALSE), collapse = "\n")
    expect_match(qmd, "Hidden columns: patients.name, patients.nope", fixed = TRUE)
    expect_false(grepl("Ann Tan", qmd, fixed = TRUE))
    toasts <- vapply(rs_msgs(session, "sideview_toast"), function(t) t$message$text, "")
    expect_true(any(grepl("data rows", toasts)))
    expect_true(any(grepl("patients.nope", toasts)))
  })
})

test_that("a forged input cannot add a table or run anything", {
  testthat::local_mocked_bindings(sv_choose_report_path = function() tempfile(fileext = ".qmd"))
  shiny::testServer(sideview_server(rs_cards()), {
    forged <- rs_input(joins = list(list(left = "secrets", right = "visits",
                                         by = list(list(left = "x", right = "pid")), type = "left_join")))
    session$setInputs(report_export = forged)
    m <- rs_msgs(session, "sideview_report_saved")
    expect_null(m[[1]]$message$error)
    expect_equal(m[[1]]$message$n_tables, 2L)
  })
  shiny::testServer(sideview_server(rs_cards()), {
    session$setInputs(report_export = rs_input(steps = as.list(rep("x", 501))))
    m <- rs_msgs(session, "sideview_report_saved")
    expect_match(m[[1]]$message$error, "501")
  })
})

test_that("the R-only options are checked at every entry and sent to the widget", {
  w <- sideview_widget(rs_pts, report_rows = 99, report_hide = "rs_pts.name")
  expect_equal(w$x$options$reportRows, 20L)
  expect_equal(w$x$options$reportHide, list("rs_pts.name"))
  w0 <- sideview_widget(rs_pts)
  expect_equal(w0$x$options$reportRows, 0L)
  expect_error(sideview_widget(rs_pts, report_rows = "a"), "report_rows")
  expect_error(sideview_server(rs_cards(), report_rows = -1), "report_rows")
  expect_error(sideviewServer("x", report_hide = 1), "report_hide")
  expect_error(sideview(rs_pts, report_rows = "a", run = FALSE), "report_rows")
})

test_that("a report with too many joins, or a join with too many keys, is refused", {
  path <- tempfile(fileext = ".qmd")
  withr::defer(unlink(path))
  testthat::local_mocked_bindings(sv_choose_report_path = function() path)
  one <- rs_input()$joins[[1]]
  shiny::testServer(sideview_server(rs_cards()), {
    session$setInputs(report_export = rs_input(joins = rep(list(one), 51)))
    m <- rs_msgs(session, "sideview_report_saved")
    expect_match(m[[1]]$message$error, "51 joins is more than 50", fixed = TRUE)
    wide <- one
    wide$by <- rep(list(list(left = "pid", right = "pid")), 21)
    session$setInputs(report_export = rs_input(joins = list(wide)))
    m <- rs_msgs(session, "sideview_report_saved")
    expect_match(m[[2]]$message$error, "more than 20 keys", fixed = TRUE)
    expect_false(file.exists(path))
  })
})

test_that("a module raises the report's warnings on the R console", {
  shiny::testServer(sideviewServer, args = list(id = "cv", cards = list(patients = rs_pts, visits = rs_vis),
                                                report_rows = 1L, report_hide = "patients.nmae"), {
    expect_warning(session$setInputs(`report_export` = rs_input()), "patients.nmae")
  })
})

test_that("a column hidden on one card is also hidden in a derived card", {
  path <- tempfile(fileext = ".qmd")
  withr::defer(unlink(path))
  testthat::local_mocked_bindings(sv_choose_report_path = function() path)
  cards <- list(sv_normalize(rs_pts, name = "patients"),
                new_sideview_card(name = "joined", type = "grid", data = rs_pts,
                                   derived = list(op = "join", inputs = c("patients", "visits"))))
  shiny::testServer(sideview_server(cards, report_rows = 2L, report_hide = "patients.name"), {
    session$setInputs(report_export = rs_input(joins = list()))
    qmd <- paste(readLines(path, warn = FALSE), collapse = "\n")
    expect_false(grepl("Ann Tan", qmd, fixed = TRUE))
  })
})

test_that("the gadget says it is rendering first, then sends the result", {
  path <- tempfile(fileext = ".qmd")
  withr::defer(unlink(path))
  testthat::local_mocked_bindings(
    sv_choose_report_path = function() path,
    sv_report_render_async = function(qmd, done) {
      later::later(function() done(list(html = sub("qmd$", "html", qmd), note = NULL)), 0)
    })
  shiny::testServer(sideview_server(rs_cards()), {
    session$setInputs(report_export = rs_input(render = TRUE))
    toast <- rs_msgs(session, "sideview_toast")
    expect_length(toast, 1L)
    expect_match(toast[[1]]$message$text, "HTML", fixed = TRUE)
    expect_true(file.exists(path))
    later::run_now()
    m <- rs_msgs(session, "sideview_report_saved")
    expect_length(m, 1L)
    expect_match(m[[1]]$message$html, "html", fixed = TRUE)
    expect_equal(m[[1]]$message$n_tables, 2L)
  })
})
