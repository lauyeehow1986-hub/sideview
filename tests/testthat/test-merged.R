# derive_vars_merged() rules (E2): the join facts, the known columns before a join, and the eight
# rules that decide whether a left join may be written with admiral. Pure browser logic (Node).

# A pharmaverse pipeline with adae and adsl left-joined on both keys, facts stored (no repeats, no
# error). `pre` runs before that join (earlier steps), `setup` after it. In both, `p`, `tbl` (the
# table meta), `J()` (the adae-adsl join step) and `sig` are in scope; `out` is set from mergedFor(J()).
merged_js <- function(setup = "", pre = "", facts = TRUE, style = "pharmaverse", expr = "p.mergedFor(J())") {
  res <- run_pipeline_js(sprintf("
    const p = new P.Pipeline(); p.setStyle(%s);
    const tbl = {
      adae: { columns: ['STUDYID', 'USUBJID', 'AESEQ', 'AETERM', 'AESEV'] },
      adsl: { columns: ['STUDYID', 'USUBJID', 'SUBJID', 'TRT01A', 'TRTSDT', 'SEX', 'AGE'] },
      ex: { columns: ['USUBJID', 'EXTRT', 'EXDOSE'] }
    };
    const J = () => p.steps.filter(s => s.kind === 'join' && s.right === 'adsl')[0];
    %s
    p.setTables(tbl);
    p.addJoinKeys('adae', 'adsl', [{left: 'STUDYID', right: 'STUDYID'}, {left: 'USUBJID', right: 'USUBJID'}], 'left_join');
    const sig = p.joinSig(J());
    if (%s) p.setJoinFacts(sig, {dup_keys_y: 0, error: false});
    %s
    const r = %s;
    out = r;",
    jsonlite::toJSON(style, auto_unbox = TRUE), pre, tolower(as.character(facts)), setup, expr))
  res
}

expect_merged <- function(res, ok, reason, rule) {
  expect_identical(res$ok, ok)
  expect_identical(res$reason, reason)
  expect_equal(res$rule, rule)
}

test_that("an eligible left join passes every rule", {
  expect_merged(merged_js(), TRUE, NULL, NULL)
})

test_that("the dplyr style, semi and anti joins, and a pending check are told apart", {
  expect_merged(merged_js(style = "dplyr"), FALSE, NULL, "style")
  expect_merged(merged_js(style = "dplyr", facts = FALSE), FALSE, NULL, "style")
  expect_merged(merged_js("J().type = 'semi_join';"), FALSE, NULL, "type")
  expect_merged(merged_js("J().type = 'anti_join';"), FALSE, NULL, "type")
  expect_merged(merged_js(facts = FALSE), FALSE, NULL, "pending")
  # mergedApplies is the same decision without the style test
  expect_identical(merged_js(style = "dplyr", expr = "p.mergedApplies(J())")$ok, TRUE)
  expect_identical(merged_js(facts = FALSE, expr = "p.mergedApplies(J())"), list(ok = FALSE, reason = NULL))
})

test_that("rule 1: only a left join", {
  for (ty in c("inner_join", "right_join", "full_join")) {
    expect_merged(merged_js(sprintf("J().type = '%s';", ty)), FALSE, "derive_vars_merged() is a left join", 1L)
  }
  # shown before the check reply arrives
  expect_merged(merged_js("J().type = 'inner_join';", facts = FALSE), FALSE, "derive_vars_merged() is a left join", 1L)
})

test_that("rule 2: a date rule has no form", {
  rule <- "p.setJoinRule(J().id, {shape: 'window', xCol: 'AESTDT', yCol: 'TRTSDT', from: -7, to: 7});"
  expect_merged(merged_js(rule), FALSE, "a date rule has no derive_vars_merged() form", 2L)
  expect_merged(merged_js(rule, facts = FALSE), FALSE, "a date rule has no derive_vars_merged() form", 2L)
})

test_that("rule 3: lazy tables on the chain", {
  expect_merged(merged_js("tbl.adsl.lazy = 'arrow'; p.setTables(tbl);"), FALSE,
                "derive_vars_merged() needs data frames: adsl is an arrow table", 3L)
  expect_merged(merged_js("tbl.adae.lazy = 'duckdb'; p.setTables(tbl);"), FALSE,
                "derive_vars_merged() needs data frames: adae is a duckdb table", 3L)
  # an earlier join of adae to a duckdb table moves the chain out of memory
  pre <- "tbl.ex.lazy = 'duckdb'; p.addJoinKey('adae', 'ex', 'USUBJID', 'USUBJID', 'left_join');"
  expect_merged(merged_js(pre = pre), FALSE, "derive_vars_merged() needs data frames: ex is a duckdb table", 3L)
})

test_that("rule 4: the right table has steps of its own", {
  own <- "p.add({kind: 'filter', table: 'adsl', col: 'SEX', op: '==', value: 'F'});"
  expect_merged(merged_js(own), FALSE, "adsl has steps of its own", 4L)
  expect_merged(merged_js(paste(own, "p.toggle(p.steps[p.steps.length - 1].id);")), TRUE, NULL, NULL)
  # a custom step does not count for rule 4 (it makes adsl's columns unknown, so choose them)
  expect_merged(merged_js("p.add({kind: 'custom', table: 'adsl', code: 'x'}); p.setJoinCols(J().id, ['TRT01A']);"), TRUE, NULL, NULL)
})

test_that("rule 5: the check failed or saw part of the right table", {
  expect_merged(merged_js("p.setJoinFacts(sig, {dup_keys_y: 0, error: true});"), FALSE, "the join check failed", 5L)
  expect_merged(merged_js("tbl.adsl.partial = true; p.setTables(tbl);"), FALSE,
                "the join check saw only part of adsl", 5L)
})

test_that("rule 6: repeated keys in the right table, singular and plural", {
  expect_merged(merged_js("p.setJoinFacts(sig, {dup_keys_y: 1, error: false});"), FALSE,
                "1 key repeats in adsl; derive_vars_merged() would stop", 6L)
  expect_merged(merged_js("p.setJoinFacts(sig, {dup_keys_y: 3, error: false});"), FALSE,
                "3 keys repeat in adsl; derive_vars_merged() would stop", 6L)
})

test_that("rule 7: columns in both tables, or not known", {
  clash <- function(cols) sprintf("tbl.adae.columns = tbl.adae.columns.concat(%s); p.setTables(tbl);",
                                  jsonlite::toJSON(cols))
  expect_merged(merged_js(clash("AGE")), FALSE, "AGE is in both tables", 7L)
  expect_merged(merged_js(clash(c("AGE", "SEX"))), FALSE, "SEX, AGE are in both tables", 7L)
  expect_merged(merged_js(clash(c("SUBJID", "TRT01A", "SEX", "AGE"))), FALSE,
                "SUBJID, TRT01A, SEX and 1 more are in both tables", 7L)
  # a clash on a column the join does not bring in is fine
  expect_merged(merged_js(paste(clash("AGE"), "p.setJoinCols(J().id, ['TRT01A']);")), TRUE, NULL, NULL)
  # the left table's columns are not known
  expect_merged(merged_js("delete tbl.adae.columns; p.setTables(tbl);"), FALSE,
                "the columns of adae before this join are not known", 7L)
  # nor the right table's, when the join brings all of them
  expect_merged(merged_js("delete tbl.adsl.columns; p.setTables(tbl);"), FALSE,
                "the columns of adsl before this join are not known", 7L)
  expect_merged(merged_js("delete tbl.adsl.columns; p.setTables(tbl); p.setJoinCols(J().id, ['TRT01A']);"),
                TRUE, NULL, NULL)
})

test_that("rule 8: Strict's unmatched = \"error\"", {
  strict <- "p.setJoinStrict(J().id, true); p.setJoinCheck(sig, {left_join: %s});"
  expect_merged(merged_js(sprintf(strict, "{relationship: 'many-to-one', unmatched: 'error'}")), FALSE,
                "Strict's unmatched = \"error\" has no derive_vars_merged() form", 8L)
  # a relationship alone is written as relationship = "..."
  expect_merged(merged_js(sprintf(strict, "{relationship: 'many-to-one'}")), TRUE, NULL, NULL)
  # Strict off: the stored arguments are not used
  expect_merged(merged_js("p.setJoinCheck(sig, {left_join: {relationship: 'many-to-one', unmatched: 'error'}});"),
                TRUE, NULL, NULL)
})

test_that("the rules run in order: 1 to 4 need no facts, 'pending' comes before 5 to 8", {
  expect_merged(merged_js("J().type = 'inner_join'; tbl.adsl.partial = true; p.setTables(tbl);"), FALSE,
                "derive_vars_merged() is a left join", 1L)
  expect_merged(merged_js("tbl.adsl.partial = true; p.setTables(tbl);", facts = FALSE), FALSE, NULL, "pending")
  expect_merged(merged_js("p.setJoinFacts(sig, {dup_keys_y: 2, error: true});"), FALSE, "the join check failed", 5L)
})

test_that("knownColumnsBefore follows the steps before a join", {
  kb <- function(setup = "", pre = "") merged_js(setup, pre, expr = "p.knownColumnsBefore(J())")
  expect_identical(unlist(kb()), c("STUDYID", "USUBJID", "AESEQ", "AETERM", "AESEV"))
  # a mutate of adae
  expect_identical(unlist(kb(pre = "p.add({kind: 'mutate', table: 'adae', name: 'AEDUR', expr: '1'});")),
                   c("STUDYID", "USUBJID", "AESEQ", "AETERM", "AESEV", "AEDUR"))
  # an earlier join to ex with chosen columns adds them
  expect_identical(unlist(kb(pre = "p.addJoinKey('adae', 'ex', 'USUBJID', 'USUBJID', 'left_join');
                                    p.setTables(tbl); p.setJoinCols(p.steps[0].id, ['EXTRT']);")),
                   c("STUDYID", "USUBJID", "AESEQ", "AETERM", "AESEV", "EXTRT"))
  # an earlier join to ex with all columns adds all but the right key
  expect_identical(unlist(kb(pre = "p.addJoinKey('adae', 'ex', 'USUBJID', 'USUBJID', 'left_join');")),
                   c("STUDYID", "USUBJID", "AESEQ", "AETERM", "AESEV", "EXTRT", "EXDOSE"))
  # an earlier semi join adds nothing
  expect_identical(unlist(kb(pre = "p.addJoinKey('adae', 'ex', 'USUBJID', 'USUBJID', 'semi_join');")),
                   c("STUDYID", "USUBJID", "AESEQ", "AETERM", "AESEV"))
  # a name the earlier join brings that is already there, or a summarise: not known
  expect_null(kb(pre = "tbl.ex.columns.push('AETERM'); p.addJoinKey('adae', 'ex', 'USUBJID', 'USUBJID', 'left_join');"))
  expect_null(kb(pre = "p.add({kind: 'summarise', table: 'adae', by: ['USUBJID'], aggs: [{fn: 'n'}]});"))
})

test_that("knownColumnsBefore: two joins, and the same table joined twice", {
  # the second join (adsl, after ex) sees the first one's EXTRT, EXDOSE
  two <- merged_js(pre = "p.addJoinKey('adae', 'ex', 'USUBJID', 'USUBJID', 'left_join');",
                   expr = "p.knownColumnsBefore(J())")
  expect_identical(unlist(two), c("STUDYID", "USUBJID", "AESEQ", "AETERM", "AESEV", "EXTRT", "EXDOSE"))
  # ex also has TRT01A: adsl would bring it again, so the second join cannot rely on the columns
  clash <- merged_js(pre = "tbl.ex.columns.push('TRT01A'); p.addJoinKey('adae', 'ex', 'USUBJID', 'USUBJID', 'left_join');",
                     expr = "{ known: p.knownColumnsBefore(J()), merged: p.mergedFor(J()) }")
  expect_identical(unlist(clash$known), c("STUDYID", "USUBJID", "AESEQ", "AETERM", "AESEV", "EXTRT", "EXDOSE", "TRT01A"))
  expect_merged(clash$merged, FALSE, "TRT01A is in both tables", 7L)
  # the same table joined twice (as adsl and adsl2, equal columns): the second clashes unless its
  # columns avoid the first's
  twice <- function(setup) run_pipeline_js(sprintf("
    const p = new P.Pipeline(); p.setStyle('pharmaverse');
    p.setTables({adae: {columns: ['USUBJID', 'AETERM']}, adsl: {columns: ['USUBJID', 'TRT01A', 'SEX']},
                 adsl2: {columns: ['USUBJID', 'TRT01A', 'SEX']}});
    p.addJoinKey('adae', 'adsl', 'USUBJID', 'USUBJID', 'left_join');
    p.addJoinKey('adae', 'adsl2', 'USUBJID', 'USUBJID', 'left_join');
    const second = p.steps[1];
    p.setJoinFacts(p.joinSig(second), {dup_keys_y: 0, error: false});
    %s
    out = { known: p.knownColumnsBefore(second), merged: p.mergedFor(second) };", setup))
  all <- twice("")
  expect_identical(unlist(all$known), c("USUBJID", "AETERM", "TRT01A", "SEX"))
  expect_merged(all$merged, FALSE, "TRT01A, SEX are in both tables", 7L)
  none <- twice("p.setJoinCols(second.id, []);")
  expect_merged(none$merged, TRUE, NULL, NULL)
})

test_that("Review focus 3: a refreshed right card does not widen a join with chosen columns", {
  res <- merged_js("
    p.setJoinCols(J().id, ['TRT01A']);
    tbl.adsl.columns = tbl.adsl.columns.concat(['RACE']); p.setTables(tbl);
    tbl.adae.columns = tbl.adae.columns.concat(['RACE']); p.setTables(tbl);",
    expr = "{ eff: p.effectiveCols(J()), merged: p.mergedFor(J()) }")
  expect_identical(unlist(res$eff), "TRT01A")
  expect_merged(res$merged, TRUE, NULL, NULL)
  # with no chosen columns, the new column is brought in and clashes with adae's
  res2 <- merged_js("
    tbl.adsl.columns = tbl.adsl.columns.concat(['RACE']); tbl.adae.columns = tbl.adae.columns.concat(['RACE']);
    p.setTables(tbl);")
  expect_merged(res2, FALSE, "RACE is in both tables", 7L)
})

test_that("Review focus 4: facts for an old signature do not apply after the keys change", {
  res <- merged_js("p.addJoinKey('adae', 'adsl', 'AESEQ', 'SUBJID', 'left_join');",
                   expr = "{ merged: p.mergedFor(J()), code: p.compose() }")
  expect_merged(res$merged, FALSE, NULL, "pending")
  expect_false(grepl("admiral::", res$code, fixed = TRUE))
})

test_that("setJoinFacts emits once per change, and clearJoinChecks empties both maps", {
  res <- run_pipeline_js("
    const p = new P.Pipeline(); let n = 0;
    p.onChange = function (q, why) { if (why === 'checks') n++; };
    const a = p.setJoinFacts('s', {dup_keys_y: 0, error: false});
    const b = p.setJoinFacts('s', {dup_keys_y: 0, error: false});
    const c = p.setJoinFacts('s', {dup_keys_y: '2', error: 1});
    p.setJoinCheck('s', {left_join: {relationship: 'many-to-one'}});
    const after = n;
    const stored = JSON.parse(JSON.stringify(p.joinFacts));
    const cleared = p.clearJoinChecks();
    const again = p.clearJoinChecks();
    const gone = p.setJoinFacts('s', null);
    out = { a: a, b: b, c: c, after: after, stored: stored, cleared: cleared, again: again, gone: gone,
            maps: [Object.keys(p.checks).length, Object.keys(p.joinFacts).length] };")
  expect_identical(c(res$a, res$b, res$c), c(TRUE, FALSE, TRUE))
  expect_identical(res$after, 3L)
  expect_equal(res$stored$s$dup_keys_y, 2)
  expect_identical(res$stored$s$error, FALSE)  # only a true boolean counts
  expect_identical(c(res$cleared, res$again, res$gone), c(TRUE, FALSE, FALSE))
  expect_equal(unlist(res$maps), c(0, 0))
})

# ---- the admiral form in compose(), proven against admiral ----

dvm_eligible <- c("dvm_base", "dvm_subset", "dvm_none", "dvm_nonsyn", "dvm_renamed", "dvm_fct",
                  "dvm_tbl", "dvm_strict_rel")

test_that("admiral call layout", {
  fx <- sv_dvm_fixtures()
  sub <- dvm_compose(fx$dvm_subset, "pharmaverse")
  expect_true(grepl(paste0("admiral::derive_vars_merged(\n    dataset_add = adsl,\n",
                           "    by_vars = admiral::exprs(STUDYID, USUBJID),\n",
                           "    new_vars = admiral::exprs(TRT01A, TRTSDT)\n  )"), sub, fixed = TRUE))
  expect_false(grepl("left_join", sub, fixed = TRUE))
  expect_false(grepl("new_vars", dvm_compose(fx$dvm_base, "pharmaverse"), fixed = TRUE))
  expect_true(grepl("new_vars = admiral::exprs()", dvm_compose(fx$dvm_none, "pharmaverse"), fixed = TRUE))
  expect_true(grepl("admiral::exprs(STUDYID, USUBJID = SUBJ)", dvm_compose(fx$dvm_renamed, "pharmaverse"), fixed = TRUE))
  expect_true(grepl("`TRT 01P`", dvm_compose(fx$dvm_nonsyn, "pharmaverse"), fixed = TRUE))
  expect_true(grepl(",\n    relationship = \"many-to-one\"\n  )", dvm_compose(fx$dvm_strict_rel, "pharmaverse"), fixed = TRUE))
  for (nm in dvm_eligible) for (pipe in c("%>%", "|>")) {
    code <- dvm_compose(fx[[nm]], "pharmaverse", pipe)
    expect_true(grepl("admiral::derive_vars_merged(", code, fixed = TRUE), info = nm)
    expect_parses(code, paste(nm, pipe))
  }
})

test_that("dplyr style is unchanged", {
  fx <- sv_dvm_fixtures()
  for (nm in names(fx)) for (pipe in c("%>%", "|>")) {
    code <- dvm_compose(fx[[nm]], "dplyr", pipe)
    expect_identical(code, dvm_compose(fx[[nm]], NULL, pipe), info = nm)
    expect_false(grepl("admiral::", code, fixed = TRUE), info = nm)
  }
})

test_that("pharmaverse equals dplyr on every eligible fixture", {
  skip_if_not_installed("admiral", "1.1.0")
  skip_if_not_installed("dplyr")
  fx <- sv_dvm_fixtures()
  for (nm in dvm_eligible) for (pipe in c("%>%", "|>")) {
    f <- fx[[nm]]
    pharma <- dvm_compose(f, "pharmaverse", pipe)
    expect_true(grepl("admiral::derive_vars_merged(", pharma, fixed = TRUE), info = nm)
    expect_true(dvm_same(dvm_run(pharma, f), dvm_run(dvm_compose(f, "dplyr", pipe), f)), info = paste(nm, pipe))
  }
})

test_that("admiral stops where the rules say no", {
  skip_if_not_installed("admiral", "1.1.0")
  fx <- sv_dvm_fixtures()
  rules <- c(dvm_clash = 7L, dvm_dup = 6L, dvm_dup_na = 6L)
  for (nm in names(rules)) {
    f <- fx[[nm]]
    code <- dvm_compose(f, "pharmaverse")
    expect_false(grepl("admiral::", code, fixed = TRUE), info = nm)
    why <- run_pipeline_js(sprintf("
      const p = new P.Pipeline(); p.setStyle('pharmaverse');
      p.setTables({adae: {columns: %s}, adsl: {columns: %s}});
      p.addJoinKeys('adae', 'adsl', [{left: 'STUDYID', right: 'STUDYID'}, {left: 'USUBJID', right: 'USUBJID'}], 'left_join');
      p.setJoinFacts(p.joinSig(p.steps[0]), {dup_keys_y: %d, error: false});
      out = p.mergedFor(p.steps[0]);", jsonlite::toJSON(as.list(names(f$x)), auto_unbox = TRUE), jsonlite::toJSON(as.list(names(f$y)), auto_unbox = TRUE),
      if (nm == "dvm_clash") 0L else 1L))
    expect_equal(why$rule, rules[[nm]], info = nm)
    expect_error(suppressMessages(dvm_run(
      "adae %>% admiral::derive_vars_merged(dataset_add = adsl, by_vars = admiral::exprs(STUDYID, USUBJID))", f)),
      info = nm)
  }
})

test_that("later cut stops loudly", {
  skip_if_not_installed("admiral", "1.1.0")
  fx <- sv_dvm_fixtures()
  base <- fx$dvm_base
  code <- dvm_compose(base, "pharmaverse")
  expect_true(grepl("admiral::derive_vars_merged(", code, fixed = TRUE))
  dplyr_code <- dvm_compose(base, "dplyr")
  for (nm in c("dvm_cut_dup", "dvm_cut_clash")) {
    cut <- fx[[nm]]$y
    expect_error(suppressMessages(dvm_run(code, base, adsl = cut)), info = nm)
    # the dplyr code does not stop on the same cut: it carries on (rows or columns differ)
    expect_no_error(res <- suppressWarnings(suppressMessages(dvm_run(dplyr_code, base, adsl = cut))))
    if (nm == "dvm_cut_dup") expect_gt(nrow(res), nrow(base$x)) else expect_true(all(c("AESEV.x", "AESEV.y") %in% names(res)))
  }
})

# ---- final-review fixes ----

test_that("cols from a state are cleaned: strings only, no blanks, no repeats, no keys", {
  for (style in c("pharmaverse", "dplyr")) for (pipe in c("%>%", "|>")) {
    res <- run_pipeline_js(sprintf("
      const p = new P.Pipeline(); p.setStyle(%s); p.setPipe(%s);
      p.setTables({adae: {columns: ['STUDYID', 'USUBJID', 'AETERM']},
                   adsl: {columns: ['STUDYID', 'USUBJID', 'TRT01A', 'SEX']}});
      p.load({style: %s, pipe: %s, steps: [{kind: 'join', type: 'left_join', table: 'adae', right: 'adsl',
        by: [{left: 'USUBJID', right: 'USUBJID'}], cols: ['', 'TRT01A', 'TRT01A', 3, 'USUBJID', null]}]});
      p.setJoinFacts(p.joinSig(p.steps[0]), {dup_keys_y: 0, error: false});
      out = { cols: p.steps[0].cols, code: p.compose() };",
      jsonlite::toJSON(style, auto_unbox = TRUE), jsonlite::toJSON(pipe, auto_unbox = TRUE),
      jsonlite::toJSON(style, auto_unbox = TRUE), jsonlite::toJSON(pipe, auto_unbox = TRUE)))
    expect_identical(unlist(res$cols), "TRT01A", info = paste(style, pipe))
    expect_parses(res$code, paste(style, pipe))
    expect_equal(lengths(regmatches(res$code, gregexpr("TRT01A", res$code, fixed = TRUE))), 1L, info = paste(style, pipe))
  }
})

test_that("a join check reply without a usable dup_keys_y is unknown, not zero", {
  for (facts in c("{error: false}", "{dup_keys_y: null, error: false}", "{dup_keys_y: NaN, error: false}",
                  "{dup_keys_y: 'NA', error: false}")) {
    res <- merged_js(sprintf("p.setJoinFacts(sig, %s);", facts), facts = FALSE,
                     expr = "{ merged: p.mergedFor(J()), has: Object.keys(p.joinFacts).length, code: p.compose() }")
    expect_merged(res$merged, FALSE, NULL, "pending")
    expect_equal(res$has, 0, info = facts)
    expect_false(grepl("admiral::", res$code, fixed = TRUE), info = facts)
  }
  # an error reply keeps rule 5 even without a count
  res <- merged_js("p.setJoinFacts(sig, {error: true});", facts = FALSE)
  expect_merged(res, FALSE, "the join check failed", 5L)
})

test_that("rule 3: a lazy SUPP table of an earlier supp step on the left chain", {
  pre <- "tbl.suppae = { columns: ['USUBJID', 'QNAM'], lazy: 'duckdb' };
          p.add({kind: 'supp', table: 'adae', supp: 'suppae', rdomain: 'AE', keys: [], idvars: [], qnams: []});"
  expect_merged(merged_js(pre = pre), FALSE, "derive_vars_merged() needs data frames: suppae is a duckdb table", 3L)
  # a disabled supp step does not count
  pre2 <- paste(pre, "p.toggle(p.steps[p.steps.length - 1].id);")
  expect_merged(merged_js(pre = pre2), TRUE, NULL, NULL)
})
