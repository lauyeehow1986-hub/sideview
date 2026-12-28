# pointblankCode(): the validation rules of the canvas as one pointblank script.

# The tables JSON of a dm's cards, as the canvas hands it to setTables().
sv_pb_dm_meta <- function(x) {
  meta <- list()
  for (card in sv_dm_cards(x, NULL)) {
    p <- sv_card_payload(card)
    meta[[p$name]] <- list(lazy = p$lazy, codeRef = p$codeRef, dm = p$dm, dmKeys = p$dmKeys,
                           source = p$dataSource, derived = FALSE,
                           tabular = is.data.frame(card$data),
                           colNames = as.list(names(card$data)))
  }
  as.character(jsonlite::toJSON(meta, auto_unbox = TRUE, null = "null"))
}

# Run `body` (JS, assigns `out`) on a pipeline whose tables are `tables` (a JS object literal).
sv_pb_run <- function(tables, body, pipe = "%>%") {
  run_pipeline_js(sprintf("const p = new P.Pipeline({ pipe: %s });\np.setTables(%s);\n%s",
                          jsonlite::toJSON(pipe, auto_unbox = TRUE), tables, body))
}

# One whitespace between tokens, so a multi-line call can be matched as one line.
sv_pb_flat <- function(code) gsub("\\s+", " ", code)

# Two plain tables, a (child) and b (parent), and one drawn join between them with a check.
sv_pb_join_tables <- "{
  a: { colNames: ['k', 'x'], kinds: { k: 'character', x: 'numeric' } },
  b: { colNames: ['k', 'y'], kinds: { k: 'character', y: 'numeric' } }
}"
sv_pb_join_body <- function(chk, final = "out = p.pointblankCode({ joins: joins, rules: {} }, []);",
                            strict = "false") {
  sprintf("
    p.addJoinKeys('a', 'b', [{ left: 'k', right: 'k' }], 'left_join');
    const step = p.steps.filter(function (s) { return s.kind === 'join'; })[0];
    step.strict = %s;
    const joins = {}; joins[p.joinSig(step)] = %s;
    %s", strict, chk, final)
}
sv_pb_chk <- "{ n_x: 4, matched_x: 3, na_x: 0, n_y: 3, matched_y: 3, na_y: 0, dup_keys_x: 1, dup_keys_y: 0 }"

test_that("a dm's keys are written as rules, with the foreign key as an anti-join", {
  out <- sv_pb_run(sv_pb_dm_meta(sv_dm_fixture()), "out = p.pointblankCode({}, []);")
  code <- out$code
  expect_parses(code)
  flat <- sv_pb_flat(code)
  expect_match(code, "agents <- list(", fixed = TRUE)
  expect_match(code, "for (agent in agents) print(agent)", fixed = TRUE)
  expect_match(code, "failed <- names(agents)[!vapply(agents, pointblank::all_passed, logical(1))]",
               fixed = TRUE)
  expect_match(code, 'if (length(failed)) stop("Validation failed in: ", paste(failed, collapse = ", "), call. = FALSE)',
               fixed = TRUE)
  expect_match(flat, "dm = pointblank::create_agent(tbl = ~ dm, tbl_name = \"dm\", label = \"dm\")",
               fixed = TRUE)
  expect_match(flat, 'pointblank::rows_distinct(columns = c(STUDYID, USUBJID), label = "Primary key is unique")',
               fixed = TRUE)
  expect_match(flat, 'pointblank::rows_complete(columns = c(STUDYID, USUBJID), label = "Primary key has no missing values")',
               fixed = TRUE)
  expect_match(flat, 'pointblank::rows_distinct(columns = SUBJID, label = "Unique key SUBJID is unique")',
               fixed = TRUE)
  expect_match(flat, paste0('pointblank::row_count_match(count = 0, preconditions = function(x) ',
                            'dplyr::anti_join( dplyr::filter(x, !is.na(STUDYID), !is.na(USUBJID)), dm, ',
                            'by = c("STUDYID", "USUBJID")), label = "Every key has a row in dm")'),
               fixed = TRUE)
  expect_match(code, 'by = c("raised_by" = "staff_id")', fixed = TRUE)
  expect_match(code, 'by = c("closed_by" = "staff_id")', fixed = TRUE)
  expect_match(code, "`lab results` = pointblank::create_agent(tbl = ~ `lab results`, tbl_name = \"lab results\"",
               fixed = TRUE)
  expect_match(code, "pointblank::interrogate()", fixed = TRUE)
  # no table without rules gets an agent, and the calls are the whole script
  expect_identical(lengths(regmatches(code, gregexpr("create_agent", code))), 5L)
  expect_identical(length(out$notes), 0L)
})

test_that("a hand-drawn join with a check gives the parent its key rules and the child the foreign key", {
  out <- sv_pb_run(sv_pb_join_tables, sv_pb_join_body(sv_pb_chk))
  expect_parses(out$code)
  flat <- sv_pb_flat(out$code)
  parts <- strsplit(out$code, "\n  b = ", fixed = TRUE)[[1]]
  expect_length(parts, 2)
  expect_match(parts[2], 'rows_distinct(columns = k, label = "Primary key is unique")', fixed = TRUE)
  expect_match(parts[2], 'rows_complete(columns = k, label = "Primary key has no missing values")', fixed = TRUE)
  expect_false(grepl("row_count_match", parts[2], fixed = TRUE))
  expect_match(parts[1], 'dplyr::filter(x, !is.na(k)), b,', fixed = TRUE)
  expect_match(flat, 'by = c("k")', fixed = TRUE)
})

test_that("each inspector rule kind is written, with its ends and its values in the column's kind", {
  tables <- "{ adsl: { colNames: ['AGE', 'SEX', 'D', 'N', 'my col'],
    kinds: { AGE: 'numeric', SEX: 'character', D: 'Date', N: 'numeric', 'my col': 'numeric' } } }"
  out <- sv_pb_run(tables, "
    out = p.pointblankCode({}, [
      { table: 'adsl', column: 'AGE', kind: 'range', left: 0, right: 150 },
      { table: 'adsl', column: 'N', kind: 'range', left: 18, right: null },
      { table: 'adsl', column: 'my col', kind: 'range', right: '2.5' },
      { table: 'adsl', column: 'D', kind: 'range', left: '2020-01-01', right: '2024-12-31' },
      { table: 'adsl', column: 'D', kind: 'range', right: '2024-12-31' },
      { table: 'adsl', column: 'SEX', kind: 'in_set', set: ['M', 'F'] },
      { table: 'adsl', column: 'N', kind: 'in_set', set: [1, 2, 3] },
      { table: 'adsl', column: 'D', kind: 'in_set', set: ['2024-01-01', '2024-02-02'] },
      { table: 'adsl', column: 'AGE', kind: 'not_null' },
      { table: 'adsl', column: 'SEX', kind: 'distinct' }
    ]);")
  expect_parses(out$code)
  flat <- sv_pb_flat(out$code)
  has <- function(x) expect_match(flat, x, fixed = TRUE)
  has('pointblank::col_vals_between(columns = AGE, left = 0, right = 150, na_pass = TRUE, label = "AGE between 0 and 150")')
  has('pointblank::col_vals_gte(columns = N, value = 18, na_pass = TRUE, label = "N is at least 18")')
  has('pointblank::col_vals_lte(columns = `my col`, value = 2.5, na_pass = TRUE, label = "my col is at most 2.5")')
  has('pointblank::col_vals_between(columns = D, left = as.Date("2020-01-01"), right = as.Date("2024-12-31"), na_pass = TRUE')
  has('pointblank::col_vals_lte(columns = D, value = as.Date("2024-12-31"), na_pass = TRUE')
  has('pointblank::col_vals_in_set(columns = SEX, set = c("M", "F"), label = "SEX is one of the allowed values")')
  has("pointblank::col_vals_in_set(columns = N, set = c(1, 2, 3),")
  has('pointblank::col_vals_in_set(columns = D, set = c(as.Date("2024-01-01"), as.Date("2024-02-02")),')
  has('pointblank::col_vals_not_null(columns = AGE, label = "AGE has no missing values")')
  has('pointblank::rows_distinct(columns = SEX, label = "SEX is unique")')
  # the table's agent
  has('adsl = pointblank::create_agent(tbl = ~ adsl, tbl_name = "adsl", label = "adsl")')
})

test_that("an inspector Unique or No-missing rule on a one-column primary key is written once", {  # (d)
  out <- sv_pb_run(sv_pb_dm_meta(sv_dm_fixture()), "
    out = p.pointblankCode({}, [
      { table: 'staff', column: 'staff_id', kind: 'distinct' },
      { table: 'staff', column: 'staff_id', kind: 'not_null' },
      { table: 'staff', column: 'role', kind: 'distinct' }
    ]);")
  expect_parses(out$code)
  expect_identical(lengths(regmatches(out$code, gregexpr("rows_distinct(columns = staff_id", out$code, fixed = TRUE))), 1L)
  expect_false(grepl("col_vals_not_null(columns = staff_id", out$code, fixed = TRUE))
  expect_match(out$code, "rows_distinct(columns = role", fixed = TRUE)
  expect_match(out$code, "rows_complete(columns = staff_id", fixed = TRUE)
})

test_that("a Strict join adds no rule, and a derived card gets no agent", {
  loose <- sv_pb_run(sv_pb_join_tables, sv_pb_join_body(sv_pb_chk))
  strict <- sv_pb_run(sv_pb_join_tables, sv_pb_join_body(sv_pb_chk, strict = "true"))
  expect_identical(strict$code, loose$code)
  none <- sv_pb_run(sv_pb_join_tables, sv_pb_join_body("null"))
  expect_identical(none$code, "")

  out <- sv_pb_run("{ a: { colNames: ['k'] }, d: { derived: true, colNames: ['k'] } }", "
    out = p.pointblankCode({}, [
      { table: 'a', column: 'k', kind: 'not_null' },
      { table: 'd', column: 'k', kind: 'not_null' }
    ]);")
  expect_parses(out$code)
  expect_false(grepl("create_agent(tbl = ~ d", out$code, fixed = TRUE))
  expect_identical(unlist(out$notes), "d: the table is not on the canvas, so its rules are left out")
})

test_that("a rule whose column or table is gone is left out, with a note", {
  out <- sv_pb_run("{ adsl: { colNames: ['AGE'] } }", "
    out = p.pointblankCode({}, [
      { table: 'adsl', column: 'AGE', kind: 'not_null' },
      { table: 'adsl', column: 'SEX', kind: 'in_set', set: ['M'] },
      { table: 'ae', column: 'AEDECOD', kind: 'distinct' }
    ]);")
  expect_parses(out$code)
  expect_identical(unlist(out$notes), c(
    "adsl.SEX: the column is not on the canvas, so its rule is left out",
    "ae: the table is not on the canvas, so its rules are left out"))
  expect_match(out$code, "# adsl.SEX: the column is not on the canvas, so its rule is left out\n", fixed = TRUE)
  expect_match(out$code, "# ae: the table is not on the canvas, so its rules are left out\n", fixed = TRUE)
  expect_false(grepl("col_vals_in_set", out$code, fixed = TRUE))
  # only rules that cannot be written: no code, but the notes
  out <- sv_pb_run("{ adsl: { colNames: ['AGE'] } }",
                   "out = p.pointblankCode({}, [{ table: 'adsl', column: 'X', kind: 'distinct' }]);")
  expect_identical(out$code, "")
  expect_length(out$notes, 1)
})

test_that("tables on different sources keep their own keys; the foreign key is left out with a note", {  # (g)
  tables <- "{
    a: { source: { id: 'memory' }, colNames: ['k', 'x'] },
    b: { source: { id: 'duckdb:1', label: 'duckdb' }, colNames: ['k', 'y'] }
  }"
  out <- sv_pb_run(tables, sv_pb_join_body(
    "{ n_x: 3, matched_x: 3, na_x: 1, n_y: 3, matched_y: 3, na_y: 0, dup_keys_x: 1, dup_keys_y: 0 }"))
  expect_parses(out$code)
  expect_match(out$code, "b = pointblank::create_agent(tbl = ~ b", fixed = TRUE)
  expect_match(out$code, 'rows_distinct(columns = k, label = "Primary key is unique")', fixed = TRUE)
  expect_false(grepl("create_agent(tbl = ~ a", out$code, fixed = TRUE))
  expect_false(grepl("anti_join", out$code, fixed = TRUE))
  expect_true("a: the key to b is left out because the two tables are on different sources" %in% unlist(out$notes))

  # a note only dm code needs (missing parent keys, orphans) is not written here
  same <- sv_pb_run(sv_pb_join_tables, sv_pb_join_body(
    "{ n_x: 4, matched_x: 2, na_x: 0, n_y: 3, matched_y: 3, na_y: 1, dup_keys_x: 1, dup_keys_y: 0 }"))
  expect_false(grepl("dm_examine_constraints", paste(same$code, unlist(same$notes)), fixed = TRUE))
  expect_length(same$notes, 0)
})

test_that("an Arrow card is read through to_duckdb(), with a note", {
  out <- sv_pb_run("{ a: { lazy: 'arrow', colNames: ['k'], dmKeys: { pk: ['k'], uks: [], fks: [] } } }",
                   "out = p.pointblankCode({}, []);")
  expect_parses(out$code)
  expect_match(out$code, 'a = pointblank::create_agent(tbl = ~ arrow::to_duckdb(a), tbl_name = "a"', fixed = TRUE)
  expect_identical(unlist(out$notes), "a is an Arrow table: the script needs the duckdb package")
  expect_match(out$code, "# a is an Arrow table: the script needs the duckdb package\n", fixed = TRUE)
})

test_that("the canvas's pipe is the script's pipe", {
  tables <- "{ a: { colNames: ['k'], dmKeys: { pk: ['k'], uks: [], fks: [] } } }"
  pipe <- sv_pb_run(tables, "out = p.pointblankCode({}, []);", pipe = "|>")$code
  expect_parses(pipe)
  expect_match(pipe, ") |>\n", fixed = TRUE)
  expect_false(grepl("%>%", pipe, fixed = TRUE))
  magrittr <- sv_pb_run(tables, "out = p.pointblankCode({}, []);")$code
  expect_parses(magrittr)
  expect_match(magrittr, ") %>%\n", fixed = TRUE)
  expect_false(grepl("|>", magrittr, fixed = TRUE))
})

test_that("a %>% script binds magrittr's pipe once, a |> script does not", {
  tables <- "{ a: { colNames: ['k'], dmKeys: { pk: ['k'], uks: [], fks: [] } } }"
  bind <- "`%>%` <- magrittr::`%>%`"
  mg <- sv_pb_run(tables, "out = p.pointblankCode({}, []);")$code
  expect_parses(mg)
  expect_identical(lengths(regmatches(mg, gregexpr(bind, mg, fixed = TRUE))), 1L)
  expect_lt(regexpr(bind, mg, fixed = TRUE)[[1]], regexpr("agents <- list(", mg, fixed = TRUE)[[1]])
  nat <- sv_pb_run(tables, "out = p.pointblankCode({}, []);", pipe = "|>")$code
  expect_false(grepl("magrittr", nat, fixed = TRUE))
  none <- sv_pb_run("{ a: { colNames: ['k'] } }", "out = p.pointblankCode({}, []);")$code
  expect_false(grepl("magrittr", none, fixed = TRUE))
})

test_that("allowed values with quotes, backslashes and non-ASCII text stay one valid string each", {  # Review Focus 2
  vals <- c('say "hi"', "back\\slash", "café")
  tables <- "{ t: { colNames: ['w'], kinds: { w: 'character' } } }"
  body <- sprintf("out = p.pointblankCode({}, [{ table: 't', column: 'w', kind: 'in_set', set: %s }]);",
                  as.character(jsonlite::toJSON(vals)))
  out <- sv_pb_run(tables, body)
  expect_parses(out$code)
  exprs <- parse(text = out$code, encoding = "UTF-8")
  agents_call <- Filter(function(e) is.call(e) && identical(e[[2]], quote(agents)), as.list(exprs))[[1]][[3]]
  step <- agents_call[[2]]
  # walk to the in_set call and evaluate only its set
  find_set <- function(e) {
    if (is.call(e)) {
      if (identical(e[[1]], quote(pointblank::col_vals_in_set))) return(e$set)
      for (i in seq_along(e)) {
        r <- find_set(e[[i]])
        if (!is.null(r)) return(r)
      }
    }
    NULL
  }
  expect_identical(eval(find_set(step)), vals)
})

test_that("a count above 0 is marked on its rule; an unknown count is not", {  # (k)
  tables <- "{
    t: { colNames: ['id', 'AGE', 'SEX'], kinds: { AGE: 'numeric', SEX: 'character' },
         dmKeys: { pk: ['id'], uks: [], fks: [] } },
    lb: { partial: true, colNames: ['id', 'v'], dmKeys: { pk: ['id'], uks: [], fks: [] } }
  }"
  body <- function(rules_js, extra = "") sprintf("
    const R = {};
    %s
    out = p.pointblankCode({ joins: {}, rules: R }, [
      { table: 't', column: 'AGE', kind: 'range', left: 0, right: 150 },
      { table: 't', column: 'SEX', kind: 'in_set', set: ['M', 'F'] },
      { table: 't', column: 'AGE', kind: 'not_null' }
    ]);", rules_js)
  id <- function(cols, rule) sprintf("P.ruleId('t', %s, %s)", cols, rule)
  rules_js <- paste0(
    "R[", id("['AGE']", "{ kind: 'range', left: 0, right: 150 }"), "] = { n: 5, n_fail: 1 };\n",
    "R[", id("['SEX']", "{ kind: 'in_set', set: ['M', 'F'] }"), "] = { n: 5, n_fail: 2 };\n",
    "R[", id("['AGE']", "{ kind: 'not_null' }"), "] = { n: 5, n_fail: 0 };\n",
    "R[", id("['id']", "{ kind: 'distinct' }"), "] = { n: 5, n_fail: 3 };\n",
    "R[", id("['id']", "{ kind: 'not_null' }"), "] = { error: 'failed' };\n")
  out <- sv_pb_run(tables, body(rules_js))
  expect_parses(out$code)
  code <- out$code
  expect_match(code, "# fails on this cut: 3 rows\n    pointblank::rows_distinct(columns = id", fixed = TRUE)
  expect_match(code, "# fails on this cut: 1 row\n    pointblank::col_vals_between(columns = AGE", fixed = TRUE)
  expect_match(code, "# fails on this cut: 2 rows\n    pointblank::col_vals_in_set(columns = SEX", fixed = TRUE)
  # none for 0 (not_null), an error (rows_complete) or a missing check
  expect_identical(lengths(regmatches(code, gregexpr("# fails on this cut", code))), 3L)
  expect_false(grepl("# fails on this cut: [^\n]*\n    pointblank::col_vals_not_null", code))
  expect_false(grepl("# fails on this cut: [^\n]*\n    pointblank::rows_complete", code))
  # a preview card's rules are not marked, and say why
  partial <- sv_pb_run(tables, "
    const R = {}; R[P.ruleId('lb', ['id'], { kind: 'distinct' })] = { n: 5, n_fail: 3 };
    out = p.pointblankCode({ joins: {}, rules: R }, []);")
  expect_false(grepl("fails on this cut", partial$code, fixed = TRUE))
  expect_true("lb is a preview here, so its rules were not checked on this cut" %in% unlist(partial$notes))
})

test_that("a foreign key is marked with its orphan count, at least when the count may be short", {
  one_wide <- function(chk, join_cols = "[{ left: 'k', right: 'k' }]") sv_pb_run(sv_pb_join_tables, sv_pb_join_body(chk))
  one <- one_wide(sv_pb_chk)
  expect_match(one$code, "# fails on this cut: 1 row of a has no row in b\n", fixed = TRUE)
  zero <- one_wide("{ n_x: 4, matched_x: 4, na_x: 0, n_y: 3, matched_y: 3, na_y: 0, dup_keys_x: 1, dup_keys_y: 0 }")
  expect_false(grepl("fails on this cut", zero$code, fixed = TRUE))
  many <- one_wide("{ n_x: 9, matched_x: 6, na_x: 0, n_y: 3, matched_y: 3, na_y: 0, dup_keys_x: 1, dup_keys_y: 0 }")
  expect_match(many$code, "# fails on this cut: 3 rows of a have no row in b\n", fixed = TRUE)
  err <- one_wide("{ error: 'x' }")
  expect_false(grepl("fails on this cut", err$code, fixed = TRUE))

  # a wide key with missing parts on both sides: the count may be short
  wide <- run_pipeline_js("
    const p = new P.Pipeline({ pipe: '%>%' });
    p.setTables({ a: { colNames: ['k1', 'k2'] }, b: { colNames: ['k1', 'k2'] } });
    p.addJoinKeys('a', 'b', [{ left: 'k1', right: 'k1' }, { left: 'k2', right: 'k2' }], 'left_join');
    const step = p.steps.filter(function (s) { return s.kind === 'join'; })[0];
    const joins = {};
    joins[p.joinSig(step)] = { n_x: 20, matched_x: 5, na_x: 1, n_y: 9, matched_y: 9, na_y: 1,
      dup_keys_x: 1, dup_keys_y: 0 };
    out = p.pointblankCode({ joins: joins, rules: {} }, []);")
  expect_parses(wide$code)
  expect_match(wide$code, "# fails on this cut: at least [0-9]+ rows? of a ha(s|ve) no row in b\n")
})

test_that("a preview card's foreign key count makes no mark", {  # Review Focus 4
  out <- sv_pb_run("{
    a: { partial: true, colNames: ['k', 'x'] }, b: { colNames: ['k', 'y'] } }",
    sv_pb_join_body("{ n_x: 4, matched_x: 3, na_x: 0, n_y: 3, matched_y: 3, na_y: 0, dup_keys_x: 1, dup_keys_y: 0 }"))
  expect_false(grepl("fails on this cut", out$code, fixed = TRUE))
})

test_that("an empty canvas, and tables with no keys or rules, give no code", {
  expect_identical(sv_pb_run("{}", "out = p.pointblankCode({}, []);")$code, "")
  out <- sv_pb_run("{ a: { colNames: ['k'] }, b: { colNames: ['k'] } }", "out = p.pointblankCode({}, []);")
  expect_identical(out$code, "")
  expect_identical(unlist(out$notes), NULL)
})

test_that("ruleId is a signature of the table, columns and rule, never of the values seen", {
  out <- run_pipeline_js("
    const base = { kind: 'range', left: 0, right: 150 };
    out = { id: P.ruleId('adsl', ['AGE'], base),
            same: P.ruleId('adsl', ['AGE'], { kind: 'range', left: 0, right: 150, seen: [1, 2] }),
            moved: P.ruleId('adsl', ['AGE'], { kind: 'range', left: 0, right: 100 }),
            open: P.ruleId('adsl', ['AGE'], { kind: 'range', left: 0 }),
            other: P.ruleId('adsl', ['AGE'], { kind: 'range', left: 0, right: null }) };")
  expect_identical(out$id, '["adsl",["AGE"],"range",0,150,null]')
  expect_identical(out$same, out$id)
  expect_false(identical(out$moved, out$id))
  expect_identical(out$open, out$other)
})

test_that("the composed script runs: reports are printed, and it stops when a rule fails", {
  skip_if_not_installed("pointblank")
  skip_if_not_installed("dm")
  skip_if_not_installed("dplyr")
  skip_if_not_installed("duckdb")
  f <- sv_cdisc_fixtures()
  adsl <- f$adsl
  adsl$SEX <- c("M", "F", "M", "F")
  adsl$AGE[2] <- 999
  keys_dm <- function(d) {
    d <- dm::dm_add_pk(d, dm, c(STUDYID, USUBJID))
    d <- dm::dm_add_pk(d, ae, c(STUDYID, USUBJID, AESEQ))
    dm::dm_add_fk(d, ae, c(STUDYID, USUBJID), dm)
  }
  good <- keys_dm(dm::dm(dm = f$dm, ae = f$ae))
  bad <- keys_dm(dm::dm(dm = f$dm[-4, ], ae = f$ae))

  meta <- jsonlite::fromJSON(sv_pb_dm_meta(good), simplifyVector = FALSE)
  # the dm's cards are read from the user's `my_dm`; the plain adsl card is read by its name
  for (nm in names(meta)) {
    meta[[nm]]$codeRef <- sprintf("dm::pull_tbl(my_dm, %s)", nm)
    meta[[nm]]$kinds <- list()
  }
  meta$adsl <- list(colNames = as.list(names(adsl)), codeRef = "adsl",
                    kinds = list(AGE = "numeric", SEX = "character"))
  tables <- as.character(jsonlite::toJSON(meta, auto_unbox = TRUE, null = "null"))
  out <- sv_pb_run(tables, "
    out = p.pointblankCode({}, [
      { table: 'adsl', column: 'AGE', kind: 'range', left: 0, right: 150 },
      { table: 'adsl', column: 'SEX', kind: 'in_set', set: ['M', 'F'] }
    ]);")
  expect_parses(out$code)

  run <- function(my_dm, adsl, con = NULL) {
    env <- new.env(parent = globalenv())
    env$my_dm <- my_dm
    env$adsl <- adsl
    printed <- character()
    res <- NULL
    printed <- utils::capture.output(res <- tryCatch(
      eval(parse(text = out$code), envir = env), error = function(e) e))
    list(res = res, printed = printed)
  }
  r <- run(bad, adsl)
  expect_s3_class(r$res, "error")
  expect_match(conditionMessage(r$res), "Validation failed in: ae, adsl", fixed = TRUE)
  # a report was printed for each of dm, ae and adsl, before the error (print(agent) writes pointblank's
  # HTML report under Rscript; it does not error without a viewer, so the script keeps print())
  expect_identical(sum(grepl('id="pb_agent"', r$printed, fixed = TRUE)), 3L)
  for (nm in c("dm", "ae", "adsl")) expect_true(any(grepl(sprintf(">%s<", nm), r$printed, fixed = TRUE)), info = nm)

  adsl_ok <- adsl
  adsl_ok$AGE[2] <- 40
  ok <- run(good, adsl_ok)
  expect_false(inherits(ok$res, "error"))
  expect_identical(sum(grepl('id="pb_agent"', ok$printed, fixed = TRUE)), 3L)

  # the same on a duckdb dm
  con <- suppressMessages(DBI::dbConnect(duckdb::duckdb()))
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  bad_db <- suppressMessages(dm::copy_dm_to(con, bad, set_key_constraints = FALSE))
  good_db <- suppressMessages(dm::copy_dm_to(con, good, set_key_constraints = FALSE,
                                             table_names = function(x) paste0("g_", x)))
  r2 <- suppressMessages(run(bad_db, adsl))
  expect_s3_class(r2$res, "error")
  expect_match(conditionMessage(r2$res), "Validation failed in: ae, adsl", fixed = TRUE)
  ok2 <- suppressMessages(run(good_db, adsl_ok))
  expect_false(inherits(ok2$res, "error"))
})

test_that("a logical column's allowed values are written bare, and the script parses", {  # final review I1
  tables <- "{ t: { colNames: ['f'], kinds: { f: 'logical' } } }"
  out <- sv_pb_run(tables, "
    out = p.pointblankCode({}, [{ table: 't', column: 'f', kind: 'in_set', set: ['TRUE', 'FALSE'] }]);")
  expect_parses(out$code)
  expect_match(sv_pb_flat(out$code), "pointblank::col_vals_in_set(columns = f, set = c(TRUE, FALSE),", fixed = TRUE)
  odd <- sv_pb_run(tables, "
    out = p.pointblankCode({}, [{ table: 't', column: 'f', kind: 'in_set', set: ['TRUE', 'maybe'] }]);")
  expect_parses(odd$code)
})

test_that("a card name with a line break cannot start a new line in a foreign key's mark", {  # final review I2
  out <- run_pipeline_js("
    const p = new P.Pipeline({ pipe: '%>%' });
    p.setTables({ 'a\\nINJECTED <- 1': { colNames: ['k'] }, 'b\\nINJECTED2 <- 2': { colNames: ['k'] } });
    p.addJoinKeys('a\\nINJECTED <- 1', 'b\\nINJECTED2 <- 2', [{ left: 'k', right: 'k' }], 'left_join');
    const step = p.steps.filter(function (s) { return s.kind === 'join'; })[0];
    const joins = {};
    joins[p.joinSig(step)] = { n_x: 4, matched_x: 3, na_x: 0, n_y: 3, matched_y: 3, na_y: 0,
      dup_keys_x: 1, dup_keys_y: 0 };
    out = p.pointblankCode({ joins: joins, rules: {} }, []);")
  expect_parses(out$code)
  expect_true("    # fails on this cut: 1 row of a INJECTED <- 1 has no row in b INJECTED2 <- 2" %in% strsplit(out$code, "\n")[[1]])
})

test_that("a numeric range bound must be a finite number, or the rule is left out with a note", {  # final review (c)
  tables <- "{ t: { colNames: ['n'], kinds: { n: 'numeric' } } }"
  for (bad in c("Infinity", "1e999", "0x10")) {
    out <- sv_pb_run(tables, sprintf(
      "out = p.pointblankCode({}, [{ table: 't', column: 'n', kind: 'range', left: '%s' }]);", bad))
    expect_false(grepl("col_vals_gte", out$code, fixed = TRUE), info = bad)
    expect_true(any(grepl(bad, unlist(out$notes), fixed = TRUE)), info = bad)
  }
  ok <- sv_pb_run(tables, "out = p.pointblankCode({}, [{ table: 't', column: 'n', kind: 'range', left: '1e3' }]);")
  expect_match(ok$code, "value = 1000", fixed = TRUE)
})

test_that("Inf in the allowed values of a number is written as a number, and NaN never passes", {
  skip_if_not_installed("pointblank")
  t <- data.frame(x = c(1, 1e5, Inf, -Inf, NaN, NA, 7))
  tables <- "{ t: { colNames: ['x'], kinds: { x: 'numeric' } } }"
  one <- function(set) {
    sv_pb_run(tables, sprintf("out = p.pointblankCode({}, [{ table: 't', column: 'x', kind: 'in_set', set: %s }]);", set))
  }
  sets <- list(
    list(js = "[1, 1e5, 'Inf']", code = "set = c(1, 100000, Inf)", card = list(1, 1e5, "Inf")),
    list(js = "['1', 'Inf', '-Inf']", code = "set = c(1, Inf, -Inf)", card = list("1", "Inf", "-Inf")),
    list(js = "[1, 'NaN']", code = "set = c(1)", card = list(1, "NaN")))
  for (s in sets) {
    code <- one(s$js)$code
    expect_parses(code)
    expect_match(sv_pb_flat(code), s$code, fixed = TRUE)
    set <- eval(parse(text = sub("^set = ", "", s$code)))
    agent <- pointblank::interrogate(pointblank::col_vals_in_set(pointblank::create_agent(t), "x", set), progress = FALSE)
    card <- sv_rule_check(t, "x", list(kind = "in_set", set = s$card))
    expect_equal(agent$validation_set$n_failed, card$n_fail, info = s$js)
  }
  # nothing that can pass is left: no rule, and a note says so
  none <- one("['NaN']")
  expect_no_match(none$code, "col_vals_in_set", fixed = TRUE)
  expect_match(unlist(none$notes), "no allowed values", fixed = TRUE)
})
