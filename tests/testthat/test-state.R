# Source R files if running standalone without package installed
if (!"package:sideview" %in% search()) {
  r_files <- list.files(c("R", "../R", "../../R"), pattern = "\\.[Rr]$", full.names = TRUE)
  for (f in r_files) source(f)
}

test_that("new_sideview_state creates valid sideview_state object", {
  state <- new_sideview_state()
  expect_s3_class(state, "sideview_state")
  expect_s3_class(state, "list")
  expect_equal(state$version, "0.3.0")
  expect_type(state$canvas, "list")
  expect_equal(state$canvas$zoom, 1)
  expect_equal(state$canvas$pan_x, 0)
  expect_equal(state$canvas$pan_y, 0)
  expect_true(is.list(state$cards))
  expect_equal(length(state$cards), 0)
  expect_true(is.list(state$connections))
  expect_equal(length(state$connections), 0)
  expect_type(state$pipeline, "list")
  expect_equal(state$pipeline$active_tab, "pipeline")
})

test_that("sv_save_state and sv_load_state roundtrip with JSON", {
  tf <- tempfile(fileext = ".json")
  on.exit(unlink(tf), add = TRUE)
  
  sample_state <- new_sideview_state(
    version = "0.2.0",
    canvas = list(zoom = 1.5, pan_x = 100.0, pan_y = -50.0),
    cards = list(
      list(
        id = "card_1",
        name = "orders",
        x = 50.0,
        y = 100.0,
        width = 400.0,
        height = 300.0,
        sorts = list(list(col = "order_date", dir = "desc")),
        filters = list(list(col = "status", op = "==", val = "completed"))
      ),
      list(
        id = "card_2",
        name = "customers",
        x = 500.0,
        y = 100.0,
        width = 380.0,
        height = 280.0,
        sorts = list(),
        filters = list()
      )
    ),
    connections = list(
      list(
        from_table = "orders",
        from_col = "customer_id",
        to_table = "customers",
        to_col = "id",
        join_type = "left_join"
      )
    ),
    pipeline = list(
      code = "orders %>% left_join(customers, by = c('customer_id' = 'id'))",
      active_tab = "pipeline"
    )
  )
  
  res <- sv_save_state(sample_state, tf)
  expect_equal(res, tf)
  expect_true(file.exists(tf))
  
  # Verify JSON content
  raw_txt <- readLines(tf, warn = FALSE)
  expect_true(any(grepl("\"version\": \"0.2.0\"", raw_txt) | grepl("\"version\":\\s*\"0.2.0\"", raw_txt)))
  
  # Load state
  loaded <- sv_load_state(tf)
  expect_s3_class(loaded, "sideview_state")
  expect_s3_class(loaded, "list")
  expect_equal(loaded$version, "0.3.0")
  expect_equal(loaded$canvas$zoom, 1.5)
  expect_equal(loaded$canvas$pan_x, 100.0)
  expect_equal(loaded$canvas$pan_y, -50.0)
  expect_equal(length(loaded$cards), 2)
  expect_equal(loaded$cards[[1]]$id, "card_1")
  expect_equal(loaded$cards[[1]]$name, "orders")
  expect_equal(loaded$cards[[1]]$x, 50.0)
  expect_equal(loaded$cards[[1]]$y, 100.0)
  expect_equal(loaded$cards[[1]]$width, 400.0)
  expect_equal(loaded$cards[[1]]$height, 300.0)
  expect_equal(loaded$cards[[1]]$sorts[[1]]$col, "order_date")
  expect_equal(loaded$cards[[1]]$filters[[1]]$val, "completed")
  expect_equal(length(loaded$connections), 1)
  expect_equal(loaded$connections[[1]]$from_table, "orders")
  expect_equal(loaded$connections[[1]]$to_table, "customers")
  expect_equal(loaded$connections[[1]]$join_type, "left_join")
  expect_equal(loaded$pipeline$active_tab, "pipeline")
  expect_equal(loaded$pipeline$code, sample_state$pipeline$code)
})

test_that("sv_save_state and sv_load_state roundtrip with RDS", {
  tf <- tempfile(fileext = ".rds")
  on.exit(unlink(tf), add = TRUE)
  
  sample_state <- new_sideview_state(
    version = "0.2.0",
    canvas = list(zoom = 0.8, pan_x = -200, pan_y = 120),
    cards = list(
      list(
        id = "card_a",
        name = "mtcars",
        x = 10,
        y = 20,
        width = 300,
        height = 200,
        sorts = list(),
        filters = list()
      )
    ),
    connections = list(),
    pipeline = list(code = "", active_tab = "pipeline")
  )
  
  res <- sv_save_state(sample_state, tf)
  expect_equal(res, tf)
  expect_true(file.exists(tf))
  
  loaded <- sv_load_state(tf)
  expect_s3_class(loaded, "sideview_state")
  expect_equal(loaded, utils::modifyList(sample_state, list(version = "0.3.0")), ignore_attr = FALSE)
})

test_that("sv_save_state supports explicit format argument", {
  tf_json <- tempfile(fileext = ".custom_json")
  tf_rds <- tempfile(fileext = ".custom_rds")
  on.exit(unlink(c(tf_json, tf_rds)), add = TRUE)
  
  st <- new_sideview_state()
  sv_save_state(st, tf_json, format = "json")
  sv_save_state(st, tf_rds, format = "rds")
  
  expect_true(file.exists(tf_json))
  expect_true(file.exists(tf_rds))
  
  # Loading custom extensions if format can be inferred or supported
  expect_error(sv_load_state(tf_json), "Invalid or unsupported")
  
  # Reading with fromJSON should work on tf_json
  parsed <- jsonlite::fromJSON(tf_json, simplifyVector = FALSE)
  expect_equal(parsed$version, "0.3.0")
})

test_that("sv_save_state and sv_load_state error handling", {
  st <- new_sideview_state()
  
  # Invalid format in save
  expect_error(sv_save_state(st, tempfile(), format = "xml"), "Invalid format")

  # Unrecognized extension without format in save
  expect_error(sv_save_state(st, tempfile(fileext = ".xyz")), "Cannot infer format")
  
  # Non-existent file in load
  expect_error(sv_load_state("non_existent_state_file_12345.json"), "does not exist")
  
  # Invalid extension in load
  tf_txt <- tempfile(fileext = ".txt")
  writeLines("hello", tf_txt)
  on.exit(unlink(tf_txt), add = TRUE)
  expect_error(sv_load_state(tf_txt), "Invalid or unsupported")

  # Invalid format in load
  expect_error(sv_load_state(tf_txt, format = "xml"), "Invalid format")
})

test_that("sv_load_state loads non-standard extensions when format is explicitly specified", {
  tf_custom <- tempfile(fileext = ".canvas")
  on.exit(unlink(tf_custom), add = TRUE)

  st <- new_sideview_state(
    version = "0.2.0",
    canvas = list(zoom = 1.25, pan_x = 42, pan_y = -10)
  )
  sv_save_state(st, tf_custom, format = "json")

  # Without format, loading non-standard extension fails
  expect_error(sv_load_state(tf_custom), "Invalid or unsupported")

  # With explicit format = "json", it succeeds
  loaded <- sv_load_state(tf_custom, format = "json")
  expect_s3_class(loaded, "sideview_state")
  expect_equal(loaded$version, "0.3.0")
  expect_equal(loaded$canvas$zoom, 1.25)
  expect_equal(loaded$canvas$pan_x, 42)
})

test_that("sv_save_state creates missing nested directories", {
  nested_dir <- file.path(tempdir(), paste0("test_nested_", as.integer(runif(1, 1000, 9999))), "deep", "nested")
  tf_nested <- file.path(nested_dir, "state.json")
  on.exit(unlink(dirname(dirname(nested_dir)), recursive = TRUE), add = TRUE)

  expect_false(dir.exists(nested_dir))

  st <- new_sideview_state()
  res <- sv_save_state(st, tf_nested)
  expect_equal(res, tf_nested)
  expect_true(dir.exists(nested_dir))
  expect_true(file.exists(tf_nested))

  loaded <- sv_load_state(tf_nested)
  expect_s3_class(loaded, "sideview_state")
})

test_that("sv_load_state rejects corrupted non-list state files with informative error", {
  tf_json <- tempfile(fileext = ".json")
  tf_rds <- tempfile(fileext = ".rds")
  on.exit(unlink(c(tf_json, tf_rds)), add = TRUE)

  # Non-list JSON scalar
  writeLines('"not a list or object"', tf_json)
  expect_error(sv_load_state(tf_json), "root object must be a list")

  # Non-list RDS scalar
  saveRDS("not a list or object", tf_rds)
  expect_error(sv_load_state(tf_rds), "root object must be a list")
})

test_that("print.sideview_state displays clean summary", {
  st <- new_sideview_state(
    version = "0.2.0",
    canvas = list(zoom = 1.25, pan_x = 50, pan_y = -30),
    cards = list(
      list(id = "c1", name = "table1"),
      list(id = "c2", name = "table2")
    ),
    connections = list(
      list(from_table = "table1", from_col = "id", to_table = "table2", to_col = "id")
    )
  )
  
  out <- capture.output(print(st))
  expect_true(any(grepl("<sideview_state v0.2.0>", out)))
  expect_true(any(grepl("Cards:\\s*2", out)))
  expect_true(any(grepl("Connections:\\s*1", out)))
  expect_true(any(grepl("Canvas:", out)))
})

test_that("sv_load_state with launch=TRUE returns state when non-interactive", {
  tf <- tempfile(fileext = ".json")
  on.exit(unlink(tf), add = TRUE)
  
  st <- new_sideview_state()
  sv_save_state(st, tf)
  
  # In automated/testthat runs interactive() is FALSE
  res <- sv_load_state(tf, launch = TRUE)
  expect_s3_class(res, "sideview_state")
  expect_equal(res$version, "0.3.0")
})

state_json_fixture <- paste0(
  '{"version":"0.3.0","canvas":{"zoom":0.8333333,"pan_x":12.25,"pan_y":-3},',
  '"cards":[{"id":"c1","name":"a","x":1.125,"y":40,"width":null,"height":310,"minimized":false,',
  '"sorts":[],"filters":[{"col":"x","op":"gt","val":"5"}]}],',
  '"connections":[{"from_table":"a","from_col":"id","to_table":"b","to_col":"id","join_type":"left_join"}],',
  '"pipeline":{"code":"a %>% filter(x > 5)","active_tab":"pipeline",',
  '"steps":[{"kind":"filter","table":"a","conds":["x > 5"],"id":"s1","enabled":true}],"pipe":"|>"}}'
)

test_that("sv_state_json keeps nulls, one-element arrays and full precision", {
  st <- sv_state_from_json(state_json_fixture)
  expect_s3_class(st, "sideview_state")
  js <- sv_state_json(st)
  expect_match(js, '"conds":["x > 5"]', fixed = TRUE)
  expect_match(js, '"sorts":[]', fixed = TRUE)
  expect_match(js, '"width":null', fixed = TRUE)
  expect_match(js, '"zoom":0.8333333', fixed = TRUE)
  expect_match(js, '"x":1.125', fixed = TRUE)
  # Stable through a file round trip.
  tf <- tempfile(fileext = ".json")
  on.exit(unlink(tf), add = TRUE)
  sv_save_state(st, tf)
  expect_identical(sv_state_json(sv_load_state(tf)), js)
  expect_error(sv_state_from_json("[1, 2]"), "root object must be a list")
  expect_error(sv_state_from_json(""), "expected JSON text")
})

test_that("a card's optional user_sized flag survives JSON and a file round trip", {
  js <- paste0('{"version":"0.3.0","canvas":{"zoom":1,"pan_x":0,"pan_y":0},"cards":[',
               '{"id":"c1","name":"a","x":0,"y":0,"width":500,"height":300,"minimized":false,"sorts":[],"filters":[],"user_sized":true},',
               '{"id":"c2","name":"b","x":0,"y":0,"width":640,"height":427,"minimized":false,"sorts":[],"filters":[]}],',
               '"connections":[],"pipeline":{"code":"","active_tab":"pipeline"}}')
  st <- sv_state_from_json(js)
  expect_true(st$cards[[1]]$user_sized)
  expect_null(st$cards[[2]]$user_sized)
  out <- sv_state_json(st)
  expect_match(out, '"user_sized":true', fixed = TRUE)
  expect_equal(lengths(regmatches(out, gregexpr("user_sized", out, fixed = TRUE))), 1)
  tf <- tempfile(fileext = ".json")
  on.exit(unlink(tf), add = TRUE)
  sv_save_state(st, tf)
  expect_identical(sv_state_json(sv_load_state(tf)), out)
})

test_that("sv_as_state accepts NULL, a state, a list or a file path", {
  expect_null(sv_as_state(NULL))
  st <- sv_as_state(list(version = "0.3.0", cards = list()))
  expect_s3_class(st, "sideview_state")
  tf <- tempfile(fileext = ".json")
  on.exit(unlink(tf), add = TRUE)
  sv_save_state(new_sideview_state(canvas = list(zoom = 2, pan_x = 1, pan_y = 2)), tf)
  expect_equal(sv_as_state(tf)$canvas$zoom, 2)
  expect_error(sv_as_state(42), "must be a sideview_state")
})

test_that("sideview_ui embeds the state as escaped JSON for the engine", {
  st <- new_sideview_state(
    cards = list(list(name = "mtcars", x = 10, y = 20)),
    pipeline = list(code = "# </script><b>x</b>", active_tab = "pipeline")
  )
  html <- as.character(sideview_ui(list(sv_normalize(mtcars, name = "mtcars")), gadget = TRUE, state = st))
  expect_match(html, '<script type="application/json" class="sideview-state">', fixed = TRUE)
  expect_false(grepl("</script><b>", html, fixed = TRUE))
  body <- regmatches(html, regexpr('(?s)class="sideview-state">.*?</script>', html, perl = TRUE))
  json <- sub('(?s)^class="sideview-state">(.*)</script>$', "\\1", body, perl = TRUE)
  expect_identical(jsonlite::fromJSON(json)$pipeline$code, "# </script><b>x</b>")
  expect_false(grepl("sideview-state", as.character(sideview_ui(list(), gadget = TRUE)), fixed = TRUE))
})

test_that("Save/Open go through R only when RStudio's file dialog exists", {
  cards <- list(sv_normalize(mtcars, name = "mtcars"))
  testthat::local_mocked_bindings(sv_has_file_dialog = function() TRUE)
  expect_match(as.character(sideview_ui(cards, gadget = TRUE)), 'data-sv-file-dialog="r"', fixed = TRUE)
  expect_false(grepl("data-sv-file-dialog", as.character(sideview_ui(cards, gadget = FALSE)), fixed = TRUE))
  testthat::local_mocked_bindings(sv_has_file_dialog = function() FALSE)
  expect_false(grepl("data-sv-file-dialog", as.character(sideview_ui(cards, gadget = TRUE)), fixed = TRUE))
})

test_that("sideview() and sideview_widget() pass state through", {
  tf <- tempfile(fileext = ".json")
  on.exit(unlink(tf), add = TRUE)
  sv_save_state(new_sideview_state(cards = list(list(name = "mtcars", x = 5, y = 6))), tf)
  got <- NULL
  testthat::local_mocked_bindings(sideview_ui = function(..., state = NULL) {
    got <<- state
    htmltools::div()
  })
  sideview(mtcars, state = tf, run = FALSE)
  expect_s3_class(got, "sideview_state")
  expect_equal(got$cards[[1]]$x, 5)

  w <- sideview_widget(mtcars, state = tf)
  expect_type(w$x$options$state, "character")
  expect_identical(jsonlite::fromJSON(w$x$options$state)$cards$name, "mtcars")
  expect_null(sideview_widget(mtcars)$x$options$state)
})

test_that("sv_load_state(launch = TRUE) launches sideview() with the state and its tables", {
  tf <- tempfile(fileext = ".json")
  on.exit(unlink(tf), add = TRUE)
  sv_save_state(new_sideview_state(cards = list(list(name = "pts_state_test"), list(name = "gone"))), tf)
  pts_state_test <- data.frame(id = 1:3)
  other_tbl <- data.frame(z = 1)
  got <- NULL
  testthat::local_mocked_bindings(
    sv_interactive = function() TRUE,
    sideview = function(...) { got <<- list(...); "launched" }
  )
  expect_identical(sv_load_state(tf, launch = TRUE, viewer = "pane"), "launched")
  expect_named(got[[1]], "pts_state_test")
  expect_s3_class(got$state, "sideview_state")
  expect_identical(got$viewer, "pane")

  # Explicit tables win.
  sv_load_state(tf, tables = list(x = mtcars), launch = TRUE)
  expect_named(got[[1]], "x")

  tf2 <- tempfile(fileext = ".json")
  on.exit(unlink(tf2), add = TRUE)
  sv_save_state(new_sideview_state(cards = list(list(name = "no_such_table_xyz"))), tf2)
  f <- function() sv_load_state(tf2, launch = TRUE)
  expect_error(f(), "None of the saved tables \\(no_such_table_xyz\\)")
})

test_that("sv_choose_state_path writes a new file in getwd() without RStudio", {
  testthat::local_mocked_bindings(sv_has_file_dialog = function() FALSE)
  withr::local_dir(withr::local_tempdir())
  p1 <- sv_choose_state_path()
  expect_identical(basename(p1), "sideview-workspace.json")
  writeLines("{}", p1)
  expect_identical(basename(sv_choose_state_path()), "sideview-workspace_2.json")
  expect_error(sv_choose_state_path(existing = TRUE), "No file dialog")
})

test_that("the server saves the canvas state and opens one from the file dialog", {
  cards <- list(sv_normalize(data.frame(id = 1:3, x = c(4, 6, 8)), name = "a"))
  tf <- tempfile(fileext = ".json")
  on.exit(unlink(tf), add = TRUE)
  testthat::local_mocked_bindings(sv_choose_state_path = function(existing = FALSE) tf)
  shiny::testServer(sideview_server(cards), {
    last_msg <- function() {
      msgs <- session$userData$custom_messages
      msgs[[length(msgs)]]
    }
    session$setInputs(state_save = list(json = state_json_fixture, nonce = 1))
    m <- last_msg()
    expect_identical(m$type, "sideview_state_saved")
    expect_equal(m$message$n_cards, 1)
    expect_true(file.exists(tf))
    saved <- sv_load_state(tf)
    expect_equal(saved$cards[[1]]$x, 1.125)
    expect_identical(saved$pipeline$steps[[1]]$conds, list("x > 5"))

    session$setInputs(state_open_request = 2)
    m <- last_msg()
    expect_identical(m$type, "sideview_state_loaded")
    expect_identical(m$message$json, sv_state_json(sv_state_from_json(state_json_fixture)))

    session$setInputs(state_save = list(json = "[1, 2]", nonce = 3))
    expect_match(last_msg()$message$error, "root object must be a list")
  })
  testthat::local_mocked_bindings(sv_choose_state_path = function(existing = FALSE) NULL)
  shiny::testServer(sideview_server(cards), {
    session$setInputs(state_open_request = 1)
    msgs <- session$userData$custom_messages
    expect_true(isTRUE(msgs[[length(msgs)]]$message$cancelled))
  })
})

test_that("an old or unversioned state is stamped with the current schema", {
  old <- sv_state_from_json('{"canvas":{"zoom":1},"cards":[],"connections":[],"pipeline":{"code":"x"}}')
  expect_equal(old$version, "0.3.0")
  expect_equal(old$pipeline$code, "x")
  v2 <- sv_state_from_json('{"version":"0.2.1","cards":[]}')
  expect_equal(v2$version, "0.3.0")
  cur <- sv_state_from_json('{"version":"0.3.0","cards":[]}')
  expect_equal(cur$version, "0.3.0")
})

test_that("a newer state loads with one warning and is left as it is", {
  expect_warning(st <- sv_state_from_json('{"version":"9.0.0","cards":[],"future":1}'), "newer sideview")
  expect_equal(st$version, "9.0.0")
  expect_equal(st$future, 1)
  tf <- tempfile(fileext = ".json")
  on.exit(unlink(tf))
  writeLines('{"version":"9.0.0","cards":[]}', tf)
  expect_warning(sv_load_state(tf), "newer sideview")
})

test_that("an unreadable version is left alone, and migrations run in order", {
  st <- sv_state_from_json('{"version":"banana","cards":[]}')
  expect_equal(st$version, "banana")
  local_mocked_bindings(sv_state_migrations = list("0.2.0" = function(s) { s$migrated <- TRUE; s }))
  m <- sv_migrate_state(list(version = "0.2.0", cards = list()))
  expect_true(m$migrated)
  expect_equal(m$version, "0.3.0")
})

test_that("a saved state round-trips with the current version", {
  tf <- tempfile(fileext = ".json")
  on.exit(unlink(tf))
  sv_save_state(new_sideview_state(), tf)
  expect_silent(st <- sv_load_state(tf))
  expect_equal(st$version, "0.3.0")
})

test_that("labels_row survives a JSON round trip", {
  st <- sv_state_from_json(sv_state_json(list(version = "0.3.0", view = list(labels_row = TRUE))))
  expect_true(st$view$labels_row)
  st <- sv_state_from_json(sv_state_json(list(version = "0.3.0", view = list(labels_row = FALSE))))
  expect_false(st$view$labels_row)
})

test_that("a state without view still loads", {
  st <- sv_state_from_json(sv_state_json(new_sideview_state()))
  expect_null(st$view)
  expect_equal(st$version, "0.3.0")
})

test_that("state never carries cdisc", {
  ae <- data.frame(STUDYID = "S", DOMAIN = "AE", USUBJID = "1", AETERM = "x")
  card <- sv_normalize(ae, name = "ae")
  expect_false(is.null(card$cdisc))
  st <- new_sideview_state(cards = list(c(unclass(card), list(x = 1, y = 2))), pipeline = list(code = ""))
  expect_false(grepl('"cdisc"', sv_state_json(st), fixed = TRUE))
})

test_that("view.mode survives a JSON round trip and an invalid one is dropped", {
  txt <- '{"version":"0.3.0","view":{"labels_row":true,"mode":"list"}}'
  st <- sv_state_from_json(txt)
  expect_equal(st$view$mode, "list")
  expect_true(st$view$labels_row)
  back <- sv_state_from_json(sv_state_json(st))
  expect_equal(back$view, list(labels_row = TRUE, mode = "list"))
  st <- sv_state_from_json('{"version":"0.3.0","view":{"mode":"canvas"}}')
  expect_equal(st$view$mode, "canvas")
  st <- sv_state_from_json('{"version":"0.3.0","view":{"labels_row":true,"mode":"grid"}}')
  expect_null(st$view$mode)
  expect_true(st$view$labels_row)
  st <- sv_state_from_json('{"version":"0.3.0","view":{"labels_row":true}}')
  expect_null(st$view$mode)
  expect_false(grepl("mode", sv_state_json(st), fixed = TRUE))
  expect_false(grepl('"mode"', sv_state_json(list(version = "0.3.0", view = list(mode = c("list", "x")))),
                     fixed = TRUE))
})

test_that("an invalid view$mode is dropped on RDS save and on load", {
  tf <- tempfile(fileext = ".rds"); on.exit(unlink(tf))
  sv_save_state(list(version = "0.3.0", view = list(labels_row = TRUE, mode = "grid")), tf)
  st <- sv_load_state(tf)
  expect_null(st$view$mode)
  expect_true(st$view$labels_row)
  saveRDS(list(version = "0.3.0", view = list(mode = "grid")), tf)
  expect_null(sv_load_state(tf)$view$mode)
  saveRDS(list(version = "0.3.0", view = list(mode = "list")), tf)
  expect_equal(sv_load_state(tf)$view$mode, "list")
})

test_that("sv_derive_from_state builds derive steps in order and skips what fails", {
  ae <- data.frame(USUBJID = c("a", "z"), stringsAsFactors = FALSE)
  dm <- data.frame(USUBJID = "a", stringsAsFactors = FALSE)
  cards <- list(new_sideview_card(name = "ae", data = ae), new_sideview_card(name = "dm", data = dm))
  by <- list(list(x = "USUBJID", y = "USUBJID"))
  st <- list(pipeline = list(steps = list(
    list(kind = "filter", table = "ae"),
    list(kind = "derive", table = "second", op = "unmatched", inputs = list("first", "dm"),
         args = list(by = by, side = "x")),
    list(kind = "derive", table = "first", op = "unmatched", inputs = list("ae", "dm"),
         args = list(by = by, side = "x")),
    list(kind = "derive", table = "bad", op = "unmatched", inputs = list("ae", "gone"),
         args = list(by = by, side = "x")))))
  out <- sv_derive_from_state(cards, st)
  # `second` reads `first`, which comes later in the steps: skipped until its input exists
  expect_identical(vapply(out, function(cd) cd$name, ""), c("ae", "dm", "first"))
  expect_identical(out[[3L]]$derived$inputs, c("ae", "dm"))
  expect_identical(sv_derive_from_state(cards, list()), cards)
  expect_identical(sv_derive_from_state(cards, NULL), cards)
})

test_that("sv_derive_from_state keeps the exact table name: a name make.names would change is skipped", {
  cards <- list(new_sideview_card(name = "ae", data = data.frame(USUBJID = c("a", "z"), stringsAsFactors = FALSE)),
                new_sideview_card(name = "dm", data = data.frame(USUBJID = "a", stringsAsFactors = FALSE)))
  by <- list(list(x = "USUBJID", y = "USUBJID"))
  step <- function(tbl) list(kind = "derive", table = tbl, op = "unmatched", inputs = list("ae", "dm"),
                             args = list(by = by, side = "x"))
  out <- sv_derive_from_state(cards, list(pipeline = list(steps = list(step("my table"), step("my_table")))))
  expect_identical(vapply(out, function(cd) cd$name, ""), c("ae", "dm", "my_table"))
})

test_that("pipeline style round-trips through the state JSON; a state without it gains none", {
  st <- new_sideview_state(pipeline = list(code = "", active_tab = "pipeline", steps = list(), pipe = "|>",
                                           style = "pharmaverse"))
  back <- sv_state_from_json(sv_state_json(st))
  expect_identical(back$pipeline$style, "pharmaverse")
  old <- new_sideview_state(pipeline = list(code = "", active_tab = "pipeline", steps = list(), pipe = "|>"))
  json <- sv_state_json(old)
  expect_false(grepl("style", json, fixed = TRUE))
  back <- sv_state_from_json(json)
  expect_null(back$pipeline$style)
  expect_false(grepl("style", sv_state_json(back), fixed = TRUE))
})

test_that("chosen columns of a join round-trip through the state JSON and the pipeline", {
  js <- paste0('{"version":"0.3.0","cards":[],"pipeline":{"code":"","active_tab":"pipeline","pipe":"%>%",',
               '"steps":[{"kind":"join","table":"adae","right":"adsl","type":"left_join",',
               '"by":[{"left":"USUBJID","right":"USUBJID"}],"id":"s1","enabled":true,"cols":["TRT01A"]},',
               '{"kind":"join","table":"adae","right":"adlb","type":"left_join",',
               '"by":[{"left":"USUBJID","right":"USUBJID"}],"id":"s2","enabled":true}]}}')
  st <- sv_state_from_json(js)
  expect_identical(st$pipeline$steps[[1]]$cols, list("TRT01A"))
  expect_null(st$pipeline$steps[[2]]$cols)
  out <- sv_state_json(st)
  expect_match(out, '"cols":["TRT01A"]', fixed = TRUE)
  expect_equal(lengths(regmatches(out, gregexpr('"cols"', out, fixed = TRUE))), 1)
  json <- jsonlite::toJSON(jsonlite::fromJSON(out, simplifyVector = FALSE)$pipeline, auto_unbox = TRUE)
  res <- run_pipeline_js(sprintf("
    const p = new P.Pipeline();
    p.load(JSON.parse(%s));
    out = {first: p.steps[0].cols, second: 'cols' in p.steps[1], code: p.compose()};
  ", jsonlite::toJSON(as.character(json), auto_unbox = TRUE)))
  expect_identical(unlist(res$first), "TRT01A")
  expect_false(res$second)
  expect_match(res$code, "dplyr::select(adsl, USUBJID, TRT01A)", fixed = TRUE)
  expect_false(grepl("select(adlb", res$code, fixed = TRUE))
})

test_that("rules survive a JSON round trip: one-element set, null left", {
  txt <- paste0('{"version":"0.3.0","rules":[',
                '{"table":"a","column":"x","kind":"in_set","set":["M"]},',
                '{"table":"a","column":"age","kind":"range","left":null,"right":120},',
                '{"table":"a","columns":["id","visit"],"kind":"distinct"}]}')
  st <- sv_state_from_json(txt)
  expect_length(st$rules, 3L)
  js <- sv_state_json(st)
  expect_match(js, '"set":["M"]', fixed = TRUE)
  expect_match(js, '"left":null', fixed = TRUE)
  expect_match(js, '"columns":["id","visit"]', fixed = TRUE)
  tf <- tempfile(fileext = ".json")
  on.exit(unlink(tf), add = TRUE)
  sv_save_state(st, tf)
  expect_identical(sv_state_json(sv_load_state(tf)), js)
  expect_null(sv_state_from_json('{"version":"0.3.0"}')$rules)
})

test_that("the na_never flag of a join round-trips through the state JSON and the pipeline", {
  json <- paste0('{"version":"0.3.0","pipeline":{"active_tab":"pipeline","pipe":"|>",',
                 '"steps":[{"kind":"join","table":"a","right":"b","type":"left_join",',
                 '"by":[{"left":"id","right":"id"}],"na_never":true,"id":"s1","enabled":true}]}}')
  state <- sv_state_from_json(json)
  back <- sv_state_json(state)
  expect_match(back, "\"na_never\": ?true")
  code <- run_pipeline_js(sprintf(
    "const p = new P.Pipeline(); p.load(%s.pipeline); out = [p.steps[0].na_never, p.compose()];", back))
  expect_true(code[[1]])
  expect_match(code[[2]], "na_matches = \"never\"", fixed = TRUE)
})

# A widget over `df` restored from a state file, ready in a browser.
sv_state_widget <- function(df, state, env = parent.frame()) {
  file <- file.path(withr::local_tempdir(.local_envir = env), "w.html")
  suppressMessages(save_sideview(sideview_widget(t = df, state = state), file, selfcontained = FALSE))
  b <- sv_open_page(paste0("file:///", normalizePath(file, winslash = "/")),
                    wait_for = "!!(document.querySelector('.sideview-card') || {})._virtualTable")
  withr::defer(try(b$close(), silent = TRUE), envir = env)
  b
}

sv_state_engine <- "document.querySelector('.sideview-container')._sideviewInstance"
sv_state_rows <- "[...document.querySelectorAll('.sideview-card tbody tr:not(.sideview-virtual-spacer)')].map(r => +r.dataset.rowIndex + 1).join(',')"

test_that("a saved is missing filter keeps its operator and options through a state file", {
  skip_if_no_browser()
  df <- data.frame(s = c("a", "", "NA", NA, "Unknown", "b"), stringsAsFactors = FALSE)
  b <- sv_state_widget(df, NULL)
  expect_true(sv_js(b, paste0(sv_state_engine,
    ".applyHeaderFilter('t', {col: 's', op: 'is_na', blank: true, sentinels: 'Unknown'})")))
  rows <- sv_js(b, sv_state_rows)
  code <- sv_js(b, paste0(sv_state_engine, ".generatedCode"))
  wire <- sv_js(b, paste0("JSON.stringify(", sv_state_engine, ".getState())"))

  path <- withr::local_tempfile(fileext = ".json")
  sv_save_state(sv_state_from_json(wire), path)
  loaded <- sv_load_state(path, launch = FALSE)
  expect_identical(loaded$cards[[1]]$filters[[1]][c("col", "op", "val", "blank", "sentinels")],
                   list(col = "s", op = "is_na", val = "", blank = TRUE, sentinels = "Unknown"))

  again <- sv_state_widget(df, loaded)
  expect_true(sv_wait_js(again, paste0("!!document.querySelector('.sideview-card')._virtualTable.currentFilter")))
  expect_identical(sv_js(again, sv_state_rows), rows)
  expect_identical(rows, paste(sv_rows_order(df, filter = loaded$cards[[1]]$filters[[1]]), collapse = ","))
  expect_identical(sv_js(again, paste0(sv_state_engine, ".generatedCode")), code)
  # the popover of the restored card shows the saved choices
  sv_stk_click(again, ".sideview-filter-btn[data-col-name=\"s\"]")
  expect_identical(sv_js(again, "(() => { const p = document.querySelector('.sideview-filter-popover');
    return [p.querySelector('.sideview-filter-select').value, String(p.querySelector('.sideview-filter-blank').checked),
            p.querySelector('.sideview-filter-sentinels').value].join(); })()"), "is_na,true,Unknown")
  expect_identical(attr(again, "sv_errors")(), character())
})

test_that("a 0.17 workspace with a contains filter loads with the same rows and code", {
  skip_if_no_browser()
  df <- data.frame(s = c("apple", "Apple", NA, "grape", "kiwi"), stringsAsFactors = FALSE)
  json <- paste0(
    '{"schema_version":"0.3.0","cards":[{"id":"card_1","name":"t","x":40,"y":40,"width":420,"height":320,',
    '"minimized":false,"sorts":[],"filters":[{"col":"s","op":"contains","val":"ap"}]}],"connections":[],',
    '"pipeline":{"code":"","active_tab":"pipeline","pipe":"native","style":"dplyr","steps":[{"id":"s1",',
    '"kind":"filter","key":"[\\"header-filter\\",\\"t\\"]","table":"t","enabled":true,"source":"header",',
    '"conds":["grepl(\\"ap\\", s, fixed = TRUE)"],"specs":[{"col":"s","op":"contains","val":"ap",',
    '"numeric":false,"type":"character","header":true}],"condCols":["s"]}]}}')
  path <- withr::local_tempfile(fileext = ".json")
  writeLines(json, path)
  b <- sv_state_widget(df, sv_load_state(path, launch = FALSE))
  expect_true(sv_wait_js(b, paste0("!!document.querySelector('.sideview-card')._virtualTable.currentFilter")))
  expect_identical(sv_js(b, sv_state_rows), "1,4")
  expect_match(sv_js(b, paste0(sv_state_engine, ".generatedCode")),
               'dplyr::filter(grepl("ap", s, fixed = TRUE))', fixed = TRUE)
  expect_identical(attr(b, "sv_errors")(), character())
})

test_that("a missing-rows card survives a state round trip", {
  cards <- list(new_sideview_card(name = "t", data = data.frame(n = c(1, NA, NaN), v = 1:3)))
  st <- list(pipeline = list(steps = list(
    list(kind = "derive", table = "t_missing_n", op = "missing", inputs = list("t"), args = list(col = "n")))))
  back <- sv_state_from_json(sv_state_json(new_sideview_state(
    pipeline = list(code = "", active_tab = "pipeline", steps = st$pipeline$steps, pipe = "|>"))))
  out <- sv_derive_from_state(cards, back)
  expect_identical(vapply(out, function(cd) cd$name, ""), c("t", "t_missing_n"))
  expect_identical(out[[2L]]$data$v, 2:3)
  expect_identical(out[[2L]]$derived, list(op = "missing", inputs = "t", args = list(col = "n")))
})

# The two files in fixtures/ were saved by sideview 0.17.0 (commit 1e47fcb) through the gadget's own
# state_save, over these synthetic tables: a header filter, a drawer "is missing" step, a plain join,
# a date-window join and a stacked card. One was saved over data frames, one over duckdb tables.
sv_ws017_tables <- '
patients <- data.frame(
  patient_id = c("P1", "P2", "P3", "P4", "P5", NA),
  sex = c("Male", "Female", NA, "", "female", "Male"),
  age = c(34, NA, NaN, 51, Inf, 62),
  enrolled = as.Date("2024-01-01") + 0:5,
  discharged = as.Date("2024-03-01") + 0:5,
  stringsAsFactors = FALSE)
visits <- data.frame(
  patient_id = c("P1", "P1", "P2", "P5", NA, "P9"),
  visit_date = as.Date("2024-01-01") + c(10, 90, 20, 30, 40, 50),
  sbp = c(120, NA, 135, NaN, NA, 150),
  stringsAsFactors = FALSE)
labs <- data.frame(patient_id = c("P1", "P2", NA, "P4"), value = c(1.5, NA, 3, 4), stringsAsFactors = FALSE)
extra <- data.frame(patient_id = c("P5", NA), value = c(5, 6), stringsAsFactors = FALSE)
'

sv_ws017_duck <- '
con <- DBI::dbConnect(duckdb::duckdb())
for (nm in c("patients", "visits", "labs", "extra")) {
  DBI::dbWriteTable(con, nm, get(nm))
  assign(nm, dplyr::tbl(con, nm))
}
'

# The result of composed pipeline code, run over the fixture tables, rows in one order.
sv_ws017_run <- function(code, duck) {
  env <- new.env(parent = globalenv())
  env[["%>%"]] <- dplyr::`%>%`
  eval(parse(text = sv_ws017_tables), env)
  if (duck) {
    eval(parse(text = sv_ws017_duck), env)
    on.exit(DBI::dbDisconnect(env$con, shutdown = TRUE))
  }
  out <- eval(parse(text = code), env)
  stacked <- as.data.frame(dplyr::collect(env$labs_stacked))
  order_rows <- function(d) {
    d <- d[do.call(order, unname(as.list(d))), , drop = FALSE]
    rownames(d) <- NULL
    d
  }
  list(result = order_rows(as.data.frame(out)), stacked = order_rows(stacked))
}

for (sv_ws017_kind in c("data frame", "duckdb")) local({
  duck <- sv_ws017_kind == "duckdb"
  test_that(paste("a 0.17 workspace opens with the same filters, joins and rows:", sv_ws017_kind), {
    skip_if_no_browser()
    skip_if_not_installed("dplyr")
    if (duck) skip_if_not_installed("duckdb")
    path <- normalizePath(test_path("fixtures", paste0("workspace-0.17", if (duck) "-duckdb", ".json")),
                          winslash = "/", mustWork = TRUE)
    expect_no_warning(saved <- sv_load_state(path, launch = FALSE))
    expect_identical(saved$version, "0.3.0")

    app <- sv_start_app(paste0("local({", sv_ws017_tables, if (duck) sv_ws017_duck,
                               "sideview(patients, visits, labs, extra, state = ",
                               deparse(path), ", run = FALSE) })"))
    withr::defer(app$proc$kill())
    b <- sv_open_page(app$url)
    withr::defer(try(b$close(), silent = TRUE))
    # the stacked card is built by R from its saved step, after the page is up
    cards <- "[...document.querySelectorAll('.sideview-card')]"
    rows_js <- paste0("JSON.stringify(", cards, ".map(c => [c.getAttribute('data-card-name'), ",
      "[...c.querySelectorAll('tbody tr:not(.sideview-virtual-spacer)')]",
      ".map(r => +r.dataset.rowIndex + 1).join(',')]))")
    want_rows <- paste0('[["patients","1,2,5,6"],["visits","1,2,3,4,5,6"],["labs","1,2,3,4"],',
                        '["extra","1,2"],["labs_stacked","1,2,3,4,5,6"]]')
    expect_true(sv_wait_js(b, paste0(rows_js, " === '", want_rows, "'"), timeout = 60))
    expect_identical(sv_js(b, rows_js), want_rows)

    now <- sv_state_from_json(sv_js(b, paste0("JSON.stringify(", sv_state_engine, ".getState())")))
    filters <- function(state) stats::setNames(lapply(state$cards, function(c) c$filters),
                                                vapply(state$cards, function(c) c$name, ""))
    expect_identical(filters(now), filters(saved))
    expect_identical(now$connections, saved$connections)
    # steps: kind, tables, conditions, keys and date rule, not the ids
    steps <- function(state) lapply(state$pipeline$steps, function(s)
      s[intersect(c("kind", "table", "right", "type", "by", "rule", "conds", "specs", "combine",
                    "op", "inputs", "enabled"), names(s))])
    expect_identical(steps(now), steps(saved))

    # Code: 0.17's, except that 0.18 names na_matches on a plain join of lazy tables.
    was <- saved$pipeline$code
    code <- sv_js(b, paste0(sv_state_engine, ".generatedCode"))
    want <- was
    if (duck) {
      plain <- 'dplyr::left_join(labs, by = "patient_id")'
      expect_true(grepl(plain, was, fixed = TRUE))
      want <- sub(plain, 'dplyr::left_join(labs, by = "patient_id", na_matches = "na")', was, fixed = TRUE)
    }
    # the gadget's lazy code ends with collect(); whitespace at the end is not compared
    expect_identical(trimws(code), trimws(want))
    expect_identical(attr(b, "sv_errors")(), character())

    old <- sv_ws017_run(was, duck)
    new <- sv_ws017_run(code, duck)
    expect_identical(new$stacked, old$stacked)
    expect_identical(nrow(old$stacked), 6L)
    if (!duck) {
      expect_identical(new$result, old$result)
    } else {
      # na_matches: 0.17 left the missing patient_id without its lab on duckdb; 0.18 joins it, as
      # dplyr does in memory. Nothing else differs.
      no_id <- function(d) d[is.na(d$patient_id), "value"]
      expect_identical(no_id(old$result), NA_real_)
      expect_identical(no_id(new$result), 3)
      expect_identical(new$result[!is.na(new$result$patient_id), ],
                       old$result[!is.na(old$result$patient_id), ])
      # NaN: a 0.17 drawer step keeps no parts to rewrite, so its is.na(sbp) stays as it was and on
      # duckdb does not count NaN. In memory it does.
      p5_date <- function(d) d[d$patient_id %in% "P5", "visit_date"]
      expect_true(is.na(p5_date(new$result)))
      expect_false(is.na(p5_date(sv_ws017_run(sv_load_state(sub("-duckdb", "", path),
        launch = FALSE)$pipeline$code, FALSE)$result)))
    }
  })
})
