skip_if_not_installed("pointblank")

d <- data.frame(
  USUBJID = c("1", "1", "2", NA, NA),
  AGE = c(30, 999, NA, 40, 40),
  SEX = c("M", "Mlae", "F", NA, "M"),
  D = as.Date(c("2024-01-01", "2025-06-01", NA, "2023-12-31", "2024-03-03")),
  stringsAsFactors = FALSE
)

pb_fail <- function(step) {
  agent <- pointblank::interrogate(step(pointblank::create_agent(tbl = d)))
  rep <- as.data.frame(pointblank::get_agent_report(agent, display_table = FALSE))
  as.integer(rep$units - rep$n_pass)
}

test_that("range counts what pointblank counts", {
  expect_equal(
    sv_rule_check(d, "AGE", list(kind = "range", left = 0, right = 150))$n_fail,
    pb_fail(function(a) pointblank::col_vals_between(a, "AGE", 0, 150, na_pass = TRUE))
  )
  expect_equal(
    sv_rule_check(d, "AGE", list(kind = "range", left = 35, right = NULL))$n_fail,
    pb_fail(function(a) pointblank::col_vals_gte(a, "AGE", 35, na_pass = TRUE))
  )
  expect_equal(
    sv_rule_check(d, "AGE", list(kind = "range", left = NULL, right = 100))$n_fail,
    pb_fail(function(a) pointblank::col_vals_lte(a, "AGE", 100, na_pass = TRUE))
  )
  expect_equal(
    sv_rule_check(d, "D", list(kind = "range", left = "2024-01-01", right = "2024-12-31"))$n_fail,
    pb_fail(function(a) pointblank::col_vals_between(
      a, "D", as.Date("2024-01-01"), as.Date("2024-12-31"), na_pass = TRUE))
  )
  res <- sv_rule_check(d, "AGE", list(kind = "range", left = 0, right = 150))
  expect_equal(res$n, 5L)
  expect_null(res$seen)
})

test_that("in_set counts missing values and values outside the set", {
  expect_equal(
    sv_rule_check(d, "SEX", list(kind = "in_set", set = c("M", "F")))$n_fail,
    pb_fail(function(a) pointblank::col_vals_in_set(a, "SEX", c("M", "F")))
  )
  expect_equal(
    sv_rule_check(d, "AGE", list(kind = "in_set", set = c(30, 40)))$n_fail,
    pb_fail(function(a) pointblank::col_vals_in_set(a, "AGE", c(30, 40)))
  )
})

test_that("not_null counts a row once", {
  # pointblank makes one step per column: here each fails one row (the two
  # missing values sit in different rows), so the steps add up to the row count
  expect_equal(
    sv_rule_check(d, c("AGE", "SEX"), list(kind = "not_null"))$n_fail,
    sum(pb_fail(function(a) pointblank::col_vals_not_null(a, c("AGE", "SEX"))))
  )
  # a row missing both counts once, where the per-column steps would add two
  both <- data.frame(a = c(NA, 1, NA), b = c(NA, NA, 2))
  expect_equal(sv_rule_check(both, c("a", "b"), list(kind = "not_null"))$n_fail, 3L)
})

test_that("distinct counts every row of a repeated key, missing parts as values", {
  expect_equal(
    sv_rule_check(d, "USUBJID", list(kind = "distinct"))$n_fail,
    pb_fail(function(a) pointblank::rows_distinct(a, columns = pointblank::vars(USUBJID)))
  )
  expect_equal(
    sv_rule_check(d, c("USUBJID", "SEX"), list(kind = "distinct"))$n_fail,
    pb_fail(function(a) pointblank::rows_distinct(
      a, columns = pointblank::vars(USUBJID, SEX)))
  )
})

test_that("seen lists distinct values only on request and up to 50", {
  expect_equal(
    sv_rule_check(d, "SEX", list(kind = "not_null"), seen = TRUE)$seen,
    c("F", "M", "Mlae")
  )
  expect_null(sv_rule_check(d, "SEX", list(kind = "not_null"))$seen)
  big <- data.frame(v = as.character(seq_len(51)))
  expect_null(sv_rule_check(big, "v", list(kind = "not_null"), seen = TRUE)$seen)
  num <- data.frame(v = c(10, 9, 100, NA))
  expect_equal(sv_rule_check(num, "v", list(kind = "not_null"), seen = TRUE)$seen, c(9, 10, 100))
  # a Date is listed as text, in date order
  expect_equal(
    sv_rule_check(d, "D", list(kind = "not_null"), seen = TRUE)$seen,
    c("2023-12-31", "2024-01-01", "2024-03-03", "2025-06-01")
  )
  # nothing but missing values, or no rows: an empty list, not NULL
  expect_identical(
    sv_rule_check(data.frame(v = c(NA_character_, NA)), "v", list(kind = "not_null"), seen = TRUE)$seen,
    character(0)
  )
  expect_identical(
    sv_rule_check(data.frame(v = c(NA_real_, NA)), "v", list(kind = "not_null"), seen = TRUE)$seen,
    numeric(0)
  )
  expect_identical(
    sv_rule_check(data.frame(v = numeric(0)), "v", list(kind = "not_null"), seen = TRUE)$seen,
    numeric(0)
  )
})

test_that("bad input errors clearly", {
  expect_error(sv_rule_check(d, "AGE", list(kind = "bogus")), "Unknown rule kind")
  expect_error(sv_rule_check(d, "NOPE", list(kind = "not_null")), "NOPE")
  expect_error(sv_rule_check(d, "SEX", list(kind = "range", left = 0, right = 1)), "numeric or Date")
})

# The browser twin, SideviewPipeline.ruleCheck(), gives what sv_rule_check() gives.
js_rule_check <- function(x, columns, rule, seen = FALSE) {
  cols <- lapply(columns, function(cn) {
    v <- x[[cn]]
    if (inherits(v, "Date")) v <- format(v)
    v
  })
  first <- x[[columns[1]]]
  type <- if (inherits(first, "Date")) "Date" else if (is.logical(first)) "logical" else if (is.numeric(first)) "numeric" else "character"
  run_pipeline_js(sprintf(
    "out = P.ruleCheck(%s, %s, { type: %s, seen: %s });",
    jsonlite::toJSON(cols, na = "null", auto_unbox = FALSE, digits = NA),
    jsonlite::toJSON(rule, auto_unbox = TRUE, null = "null", digits = NA),
    jsonlite::toJSON(type, auto_unbox = TRUE),
    if (seen) "true" else "false"
  ))
}

expect_rule_twin <- function(x, columns, rule, seen = FALSE) {
  r <- sv_rule_check(x, columns, rule, seen = seen)
  j <- js_rule_check(x, columns, rule, seen = seen)
  expect_equal(j$n, r$n)
  expect_equal(j$n_fail, r$n_fail)
  if (is.null(r$seen)) {
    expect_null(j$seen)
  } else {
    expect_equal(as.vector(unlist(j$seen)), if (length(r$seen)) r$seen else NULL)
  }
}

test_that("ruleCheck equals sv_rule_check", {
  expect_rule_twin(d, "AGE", list(kind = "range", left = 0, right = 150))
  expect_rule_twin(d, "AGE", list(kind = "range", left = 35))
  expect_rule_twin(d, "AGE", list(kind = "range", right = 100))
  expect_rule_twin(d, "D", list(kind = "range", left = "2024-01-01", right = "2024-12-31"))
  expect_rule_twin(d, "SEX", list(kind = "in_set", set = c("M", "F")))
  expect_rule_twin(d, "AGE", list(kind = "in_set", set = c(30, 40)))
  expect_rule_twin(d, c("AGE", "SEX"), list(kind = "not_null"))
  both <- data.frame(a = c(NA, 1, NA), b = c(NA, NA, 2))
  expect_rule_twin(both, c("a", "b"), list(kind = "not_null"))
  expect_rule_twin(d, "USUBJID", list(kind = "distinct"))
  expect_rule_twin(d, c("USUBJID", "SEX"), list(kind = "distinct"))
  expect_rule_twin(data.frame(k = c(1, 1, 1, 2, 2, 3)), "k", list(kind = "distinct"))
})

test_that("ruleCheck treats a logical column as TRUE/FALSE text", {
  lg <- data.frame(f = c(TRUE, FALSE, NA, TRUE))
  expect_rule_twin(lg, "f", list(kind = "in_set", set = c("TRUE", "FALSE")), seen = TRUE)
  expect_rule_twin(lg, "f", list(kind = "in_set", set = list("TRUE")), seen = TRUE)
  expect_rule_twin(lg, "f", list(kind = "in_set", set = list("true")))
  expect_equal(js_rule_check(lg, "f", list(kind = "in_set", set = c("TRUE", "FALSE")))$n_fail, 1L)
  expect_equal(unlist(js_rule_check(lg, "f", list(kind = "not_null"), seen = TRUE)$seen), c("FALSE", "TRUE"))
})

test_that("ruleCheck lists seen values as sv_rule_check does", {
  nn <- list(kind = "not_null")
  expect_rule_twin(d, "SEX", nn, seen = TRUE)
  expect_rule_twin(d, "SEX", nn)
  expect_rule_twin(data.frame(v = as.character(seq_len(51))), "v", nn, seen = TRUE)
  expect_rule_twin(data.frame(v = c(10, 9, 100, NA)), "v", nn, seen = TRUE)
  expect_rule_twin(d, "D", nn, seen = TRUE)
  expect_rule_twin(data.frame(v = c(NA_character_, NA)), "v", nn, seen = TRUE)
  expect_rule_twin(data.frame(v = c(NA_real_, NA)), "v", nn, seen = TRUE)
  expect_rule_twin(data.frame(v = numeric(0)), "v", nn, seen = TRUE)
})

test_that("ruleCheck errors like sv_rule_check", {
  js_err <- function(cols, rule, type) {
    run_pipeline_js(sprintf(
      "try { P.ruleCheck(%s, %s, { type: %s }); out = 'no error'; } catch (e) { out = e.message; }",
      cols, rule, jsonlite::toJSON(type, auto_unbox = TRUE)))
  }
  expect_match(js_err('[[1]]', '{"kind":"bogus"}', "numeric"), "Unknown rule kind")
  expect_match(js_err('[["a"]]', '{"kind":"range","left":0,"right":1}', "character"), "numeric or Date")
  expect_match(js_err('[]', '{"kind":"not_null"}', "numeric"), "Column not in the table")
})

# ---- the server's rule check ----------------------------------------------------------

rule_server_cards <- function() {
  list(sv_normalize(data.frame(id = c(1, 2, 2, 4), age = c(10, 20, NA, 99),
                               sex = c("M", "F", "F", "X"), stringsAsFactors = FALSE),
                    name = "pts"))
}
last_rule_msg <- function(session) {
  m <- Filter(function(x) identical(x$type, "sideview_rule_check"), session$userData$custom_messages)
  m[[length(m)]]$message
}

test_that("the server counts the rows a rule fails, and refuses what it cannot check", {
  shiny::testServer(sideview_server(rule_server_cards()), {
    session$setInputs(rule_check_request = list(
      id = "r1", table = "pts", columns = list("age"), rule = list(kind = "range", left = 0, right = 50)))
    m <- last_rule_msg(session)
    expect_identical(m$id, "r1")
    expect_equal(m$n, 4)
    expect_equal(m$n_fail, 1)
    expect_null(m$error)

    session$setInputs(rule_check_request = list(
      id = "r2", table = "pts", columns = list("sex"), rule = list(kind = "in_set", set = list("M", "F")),
      seen = TRUE))
    m <- last_rule_msg(session)
    expect_equal(m$n_fail, 1)
    expect_identical(unlist(m$seen), c("F", "M", "X"))

    session$setInputs(rule_check_request = list(
      id = "r3", table = "pts", columns = list("id"), rule = list(kind = "distinct")))
    expect_equal(last_rule_msg(session)$n_fail, 2)

    session$setInputs(rule_check_request = list(
      id = "r4", table = "nope", columns = list("id"), rule = list(kind = "not_null")))
    expect_match(last_rule_msg(session)$error, "nope")
    session$setInputs(rule_check_request = list(
      id = "r5", table = "pts", columns = list("zzz"), rule = list(kind = "not_null")))
    expect_match(last_rule_msg(session)$error, "zzz")
    session$setInputs(rule_check_request = list(
      id = "r6", table = "pts", columns = list("age"), rule = list(kind = "bogus")))
    expect_match(last_rule_msg(session)$error, "kind")
    session$setInputs(rule_check_request = list(
      id = "r7", table = "pts", columns = list("age"), rule = list(kind = "range", left = list(1, 2))))
    expect_match(last_rule_msg(session)$error, "left")
    session$setInputs(rule_check_request = list(
      id = "r8", table = "pts", columns = list("sex"), rule = list(kind = "in_set", set = list(list("a")))))
    expect_match(last_rule_msg(session)$error, "set")
    expect_identical(last_rule_msg(session)$id, "r8")
    session$setInputs(rule_check_request = list(
      id = "r9", table = "pts", columns = list("sex", "id"), rule = list(kind = "in_set", set = list("M"))))
    expect_match(last_rule_msg(session)$error, "exactly one column")
  })
})

long_rule_id <- function(set) {
  jsonlite::toJSON(list("pts", list("sex"), "in_set", NULL, NULL, as.list(set)), auto_unbox = TRUE, null = "null")
}

test_that("a rule with 50 values has a long id and is still answered; refusals are answered too", {
  shiny::testServer(sideview_server(rule_server_cards()), {
    set50 <- sprintf("value-%02d-%s", 1:50, strrep("x", 40))
    id <- as.character(long_rule_id(set50))
    expect_gt(nchar(id), 200L)
    ask <- function(id, set, columns = list("sex")) {
      session$setInputs(rule_check_request = list(
        id = id, table = "pts", columns = columns, rule = list(kind = "in_set", set = as.list(set)), seen = TRUE))
      last_rule_msg(session)
    }
    m <- ask(id, set50)
    expect_identical(m$id, id)
    expect_null(m$error)
    expect_equal(m$n_fail, 4)
    expect_true(m$seen_asked)
    # more than 50 values, a string over 100 characters: refused, and the reply carries the id
    id51 <- as.character(long_rule_id(c(set50, "one-more")))
    m <- ask(id51, c(set50, "one-more"))
    expect_identical(m$id, id51)
    expect_match(m$error, "more than 50")
    m <- ask("r-long", strrep("y", 101))
    expect_identical(m$id, "r-long")
    expect_match(m$error, "longer than 100")
    # an id past the cap is answered with an error, not dropped
    huge <- strrep("z", 60000L)
    m <- ask(huge, "M")
    expect_identical(m$id, huge)
    expect_match(m$error, "too long")
    # a mixed set on a numeric column gives no warning
    session$setInputs(rule_check_request = list(
      id = "mix", table = "pts", columns = list("age"), rule = list(kind = "in_set", set = list("a", 10))))
    expect_equal(last_rule_msg(session)$n_fail, 3)
  })
})

test_that("a lazy card that is only a preview replies 'not checked: preview only'", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  skip_if_not_installed("DBI")
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(suppressWarnings(try(DBI::dbDisconnect(con, shutdown = TRUE), silent = TRUE)))
  DBI::dbWriteTable(con, "v", data.frame(id = 1:1000, x = rep(c(1, NA), 500)))
  card <- sv_normalize(dplyr::tbl(con, "v"), name = "v")
  shiny::testServer(sideview_server(list(card)), {
    session$setInputs(rule_check_request = list(
      id = "l1", table = "v", columns = list("x"), rule = list(kind = "not_null")))
    m <- last_rule_msg(session)
    expect_equal(m$n, 1000)       # the whole table, not the 50-row preview
    expect_equal(m$n_fail, 500)
  })
  withr::local_options(sideview.use_duckdb = FALSE)
  shiny::testServer(sideview_server(list(card)), {
    session$setInputs(rule_check_request = list(
      id = "l2", table = "v", columns = list("x"), rule = list(kind = "not_null")))
    m <- last_rule_msg(session)
    expect_identical(m$error, "not checked: preview only")
    expect_null(m$n_fail)
  })
})

# ---- the engine's rules store (real browser, gadget: R answers the counts) -------------

test_that("the engine keeps rules, counts them in R, and saves and restores them", {
  skip_if_no_browser()
  app <- sv_start_app("sideview(patients, visits, run = FALSE)")
  b <- sv_open_page(app$url)
  withr::defer({
    try(b$close(), silent = TRUE)
    try(app$proc$kill(), silent = TRUE)
  })
  expect_true(attr(b, "sv_ready"))
  r <- sv_js(b, "(async () => {
    const sv = window._sideviewInstance;
    const sleep = ms => new Promise(r => setTimeout(r, ms));
    const until = async (f, ms) => { for (let t = 0; t < ms; t += 50) { if (f()) return true; await sleep(50); } return false; };
    const out = {};
    out.empty_state = 'rules' in sv.getState();
    sv.addRule({ table: 'patients', column: 'age', kind: 'range', left: 0, right: 120 });
    sv.addRule({ table: 'patients', column: 'sex', kind: 'in_set', set: ['Male'] });
    sv.addRule({ table: 'patients', columns: ['patient_id'], kind: 'distinct' });
    sv.addRule({ table: 'patients', column: 'age', kind: 'range', left: 30, right: null });
    out.n_rules = sv.rules.length;
    out.age_rules = sv.rulesFor('patients', 'age').length;
    out.age_left = sv.rulesFor('patients', 'age')[0].left;
    out.pending = sv.ruleCheckFor('patients', ['age'], sv.rulesFor('patients', 'age')[0]);
    await until(() => sv.ruleCheckFor('patients', ['age'], sv.rulesFor('patients', 'age')[0]), 8000);
    out.check = sv.ruleCheckFor('patients', ['age'], sv.rulesFor('patients', 'age')[0]);
    const setRule = sv.rulesFor('patients', 'sex')[0];
    sv.ruleCheckFor('patients', ['sex'], setRule);
    await until(() => sv.ruleCheckFor('patients', ['sex'], setRule), 8000);
    sv.ruleCheckFor('patients', ['sex'], setRule, { seen: true });
    await until(() => sv.ruleCheckFor('patients', ['sex'], setRule, { seen: true }).seen, 8000);
    out.seen = sv.ruleCheckFor('patients', ['sex'], setRule, { seen: true }).seen;
    const st = JSON.parse(JSON.stringify(sv.getState()));
    out.state_rules = st.rules;
    sv.removeRule('patients', 'sex', 'in_set');
    out.after_remove = sv.rules.length;
    sv.rules = [];
    sv.applyState(Object.assign({}, st, { rules: st.rules.concat([{ table: 'nowhere', column: 'x', kind: 'not_null' }]) }));
    out.set_json = JSON.stringify(st.rules.filter(r => r.kind === 'in_set')[0].set);
    sv.onRuleCheck({ id: 'not-asked', n: 1, n_fail: 0 });
    out.stale = 'not-asked' in sv.ruleChecks;
    out.restored = sv.rules.length;
    out.kept_missing = sv.rulesFor('nowhere').length;
    return out;
  })()")
  expect_false(r$empty_state)
  expect_equal(r$n_rules, 3)                  # the second age range replaced the first
  expect_equal(r$age_rules, 1)
  expect_equal(r$age_left, 30)
  expect_null(r$pending)
  expect_equal(r$check$n, 200)
  eval(parse(text = sv_fixture_code))
  expect_equal(r$check$n_fail, sum(patients$age < 30, na.rm = TRUE))
  expect_identical(r$set_json, '["Male"]')
  expect_false(r$stale)
  expect_true("Male" %in% unlist(r$seen))
  expect_length(r$state_rules, 3)
  expect_equal(r$after_remove, 2)
  expect_equal(r$restored, 4)
  expect_equal(r$kept_missing, 1)
  expect_length(attr(b, "sv_errors")(), 0)
})

test_that("the saved widget counts rules in the browser, and says a preview was not checked", {
  skip_if_no_browser()
  url <- sv_widget_url("sideview_widget(patients, visits)")
  b <- sv_open_page(url, wait_for = "!!document.querySelector('.sideview-card .sideview-col-port')")
  withr::defer(try(b$close(), silent = TRUE))
  expect_true(attr(b, "sv_ready"))
  r <- sv_js(b, "(() => {
    const sv = document.querySelector('.sideview-container')._sideviewInstance;
    const out = {};
    const rule = sv.addRule({ table: 'patients', column: 'age', kind: 'range', left: 30, right: null });
    out.chk = sv.ruleCheckFor('patients', ['age'], rule);
    const dist = sv.addRule({ table: 'patients', columns: ['patient_id'], kind: 'distinct' });
    out.dist = sv.ruleCheckFor('patients', ['patient_id'], dist);
    out.gone = sv.ruleCheckFor('nowhere', ['x'], { kind: 'not_null' });
    out.gone_cached = Object.keys(sv.ruleChecks).length;
    sv.cardElByName('patients').dataset.rowsBasis = 'preview';
    sv.ruleChecks = {};
    out.preview = sv.ruleCheckFor('patients', ['age'], rule);
    return out;
  })()")
  eval(parse(text = sv_fixture_code))
  expect_equal(r$chk$n, 200)
  expect_equal(r$chk$n_fail, sum(patients$age < 30, na.rm = TRUE))
  expect_equal(r$dist$n_fail, 0)
  expect_match(r$gone$error, "nowhere")
  expect_equal(r$gone_cached, 2)             # the missing table is not remembered
  expect_identical(r$preview$error, "not checked: preview only")
})
