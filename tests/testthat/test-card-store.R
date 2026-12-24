test_that("store keeps order and finds by name or id", {
  st <- sv_card_store()
  a <- sv_normalize(mtcars, name = "a")
  b <- sv_normalize(iris, name = "b")
  st$add(a)
  st$add(b)
  expect_identical(st$get("b"), st$get(b$id))
  expect_equal(st$names(), c("a", "b"))
  expect_true(st$has("a"))
  expect_false(st$has("zz"))

  a2 <- sv_normalize(head(mtcars, 3), name = "a")
  st$replace("a", a2)
  expect_equal(st$names(), c("a", "b"))
  expect_equal(nrow(st$get("a")$data), 3L)
  expect_equal(names(st$all()), c("a", "b"))

  st$remove("a")
  expect_equal(st$names(), "b")
  expect_null(st$get("a"))
})

test_that("payload cuts to the preview and keeps the true row count", {
  big <- mtcars[rep(1:32, 20), ]
  card <- sv_normalize(big, name = "big")
  p <- sv_card_payload(card, preview_rows = 500)
  expect_equal(nrow(p$data), 500L)
  expect_identical(p$totalRows, 640L)
  expect_true(isTRUE(p$remote))
  p2 <- sv_card_payload(card)
  expect_equal(nrow(p2$data), 640L)
  expect_null(p2$remote)
})

test_that("payload of a zero-row frame", {
  p <- sv_card_payload(sv_normalize(mtcars[0, ], name = "z"))
  expect_identical(p$totalRows, 0L)
  expect_equal(nrow(p$data), 0L)
})

test_that("payload never carries source", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  con <- DBI::dbConnect(duckdb::duckdb())
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "mt", mtcars)
  card <- sv_normalize(dplyr::tbl(con, "mt"), name = "mt")
  p <- sv_card_payload(card)
  expect_null(p$source)
  expect_equal(p$lazy, "duckdb")
})

test_that("sv_normalize_cards names unnamed tables", {
  cs <- sv_normalize_cards(list(mtcars, b = iris))
  expect_equal(vapply(cs, function(c) c$name, ""), c("Table_1", "b"))
  expect_length(sv_normalize_cards(NULL), 0L)
  expect_length(sv_normalize_cards(mtcars), 1L)
})

test_that("one lazy env per session", {
  session <- shiny::MockShinySession$new()
  e1 <- sv_session_lazy_env(session)
  e2 <- sv_session_lazy_env(session)
  expect_true(is.environment(e1))
  expect_identical(e1, e2)
})

test_that("a derived card's payload carries derived (JSON-safe) and never source", {
  card <- new_sideview_card(name = "ae_unmatched_dm", type = "grid", data = data.frame(a = 1:2),
    derived = list(op = "unmatched", inputs = c("ae", "dm"),
                   args = list(by = list(list(x = "k", y = "k")), side = "x")))
  expect_identical(card$derived$op, "unmatched")
  p <- sv_card_payload(card)
  expect_identical(p$derived$op, "unmatched")
  expect_identical(p$derived$inputs, list("ae", "dm"))
  expect_identical(p$derived$args$by[[1]]$x, "k")
  expect_null(p$source)
  json <- jsonlite::toJSON(p, auto_unbox = TRUE, force = TRUE)
  expect_match(json, '"inputs":["ae","dm"]', fixed = TRUE)
  # a plain card has none
  expect_null(sv_card_payload(new_sideview_card(name = "p", data = data.frame(a = 1)))$derived)
  # a one-key plan still goes out as an array
  s <- new_sideview_card(name = "s", data = data.frame(a = 1),
    derived = list(op = "supp_orphans", inputs = c("ae", "supp"),
                   args = list(rdomain = "AE", plan = list(keys = "USUBJID", idvars = list()))))
  js <- jsonlite::toJSON(sv_card_payload(s), auto_unbox = TRUE, force = TRUE)
  expect_match(js, '"keys":["USUBJID"]', fixed = TRUE)
})

test_that("the payload keeps declared-missing values and says which rows R counts as missing", {
  skip_if_not_installed("haven")
  df <- data.frame(v = haven::labelled_spss(c(1, 99, NA, NaN), na_values = 99),
                   r = haven::labelled_spss(c(50, 2, 60, 1), na_range = c(40, 60)),
                   s = haven::labelled_spss(c("a", "z", "b", NA), na_values = "z"),
                   n = c(1, NA, 3, 4))
  p <- sv_card_payload(new_sideview_card(name = "t", data = df), encode = FALSE)
  expect_identical(p$data$v, c(1, 99, NA, NaN))
  expect_identical(p$data$s, c("a", "z", "b", NA))
  # 0-based row positions under the source name; true NA and NaN are not listed
  expect_identical(p$declared_na, list(v = list(1L), r = list(0L, 2L), s = list(1L)))
  expect_match(as.character(jsonlite::toJSON(p$declared_na, auto_unbox = TRUE)), '"v":[1]', fixed = TRUE)
  plain <- sv_card_payload(new_sideview_card(name = "t", data = data.frame(n = c(1, NA))))
  expect_null(plain$declared_na)
})
