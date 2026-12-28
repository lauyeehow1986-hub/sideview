# sv_start_app() of helper-browser.R: every app gets its own port and leaves the seed alone.

# A small app whose one table names it.
sv_named_app <- function(name) {
  sprintf("local({ %s <- data.frame(a = 1); sideview(%s, run = FALSE) })", name, name)
}

sv_app_port <- function(app) sub(".*:", "", sub("/$", "", app$url))

sv_app_html <- function(app) paste(readLines(app$url, warn = FALSE), collapse = "\n")

sv_stop_app <- function(app) {
  try(app$proc$kill(), silent = TRUE)
  try(app$proc$wait(10000), silent = TRUE)
}

test_that("apps started after the same seed never share a port, and each url is its own app", {
  skip_if_no_browser()
  withr::local_preserve_seed()
  apps <- list()
  withr::defer(for (app in apps) sv_stop_app(app))
  start <- function(name) {
    set.seed(42)
    apps[[name]] <<- sv_start_app(sv_named_app(name))
    expect_match(sv_app_html(apps[[name]]), sprintf("data-card-name=\"%s\"", name), fixed = TRUE)
  }
  start("first_app")
  start("second_app")
  sv_stop_app(apps$first_app)
  sv_stop_app(apps$second_app)
  start("third_app")
  ports <- vapply(apps, sv_app_port, "")
  expect_identical(anyDuplicated(ports), 0L, info = paste(ports, collapse = ", "))
})

test_that("starting an app leaves the random seed as it was, for an expression and for a file", {
  skip_if_no_browser()
  withr::local_preserve_seed()
  apps <- list()
  withr::defer(for (app in apps) sv_stop_app(app))
  set.seed(42)
  before <- get(".Random.seed", envir = globalenv())
  apps$expr <- sv_start_app(sv_named_app("seeded_app"))
  apps$file <- sv_start_app(app_file = sv_example_app("proxy"))
  expect_identical(get(".Random.seed", envir = globalenv()), before)
  expect_match(apps$file$url, "^http://127\\.0\\.0\\.1:[0-9]+")
  expect_match(sv_app_html(apps$file), "data-sv-ns=\"a-\"", fixed = TRUE)
})

test_that("a url file that is missing, unreadable or not yet whole reads as not there yet", {
  path <- withr::local_tempfile()
  expect_null(sv_read_app_url(path))
  # a directory exists and cannot be opened, like a new file another Windows process still holds
  held <- withr::local_tempdir()
  expect_silent(got <- sv_read_app_url(held))
  expect_null(got)
  for (text in list(character(), "", "http://127.0.0.1", "http://127.0.0.1:", "http://127.0.0.1:12x")) {
    writeLines(text, path)
    expect_null(sv_read_app_url(path), info = paste(text, collapse = ""))
  }
  writeLines("http://127.0.0.1:4321", path)
  expect_identical(sv_read_app_url(path), "http://127.0.0.1:4321")
})
