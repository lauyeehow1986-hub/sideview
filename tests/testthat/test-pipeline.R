# Slow file: skipped for CRAN (NOT_CRAN not true). The "slow tests" CI job runs it
# (.github/scripts/run-lazy-tests.R), so it is still tested on every push.
skip_on_cran()

# Tests for the browser-side composable pipeline (inst/www/sv-pipeline.js).
# The composer runs under Node; every script it produces must parse() in R and,
# for the core verbs, give the same result as hand-written dplyr.

test_that("every step kind composes into code that parses", {
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    p.add({kind:'arrange', key:'a', table:'visits', cols:[{col:'visit date', desc:true}, {col:'id'}]});
    p.addJoinKey('patients', 'visits', 'patient_id', 'patient_id');
    p.addJoinKey('patients', 'visits', 'site', 'site code');
    p.add({kind:'filter', table:'patients', conds:[P.condition('age', 'gt', '50', true),
      P.condition('sex', 'in', 'F, M', false), P.condition('note', 'contains', 'a\"b\\\\c', false),
      P.condition('dose', 'is_na', '', true)], combine:'or'});
    p.add({kind:'recode', table:'patients', col:'sex', map:[{from:'f',to:'F'},{from:'female',to:'F'},{from:'NA',to:'U'}]});
    p.add({kind:'mutate', table:'patients', name:'age group', expr:'age %/% 10'});
    p.add({kind:'rename', table:'patients', from:'age group', to:'decade'});
    p.add({kind:'summarise', table:'patients', groups:['sex'], aggs:[{fn:'n'},{fn:'mean',col:'age'},{fn:'n_distinct',col:'site'}]});
    p.add({kind:'custom', code:'x <- 1 + 1'});
    const a = p.compose();
    p.setPipe('|>');
    out = { magrittr: a, native: p.compose(), steps: p.steps.length };
  ")
  # the two join keys share one join step
  expect_equal(out$steps, 8)
  expect_parses(out$magrittr)
  expect_parses(out$native)
  expect_match(out$magrittr, "visits_prep <- visits %>%", fixed = TRUE)
  expect_match(out$magrittr, 'by = c("patient_id", "site" = "site code")', fixed = TRUE)
  expect_match(out$magrittr, "dplyr::desc(`visit date`)", fixed = TRUE)
  expect_match(out$magrittr, "dplyr::case_when(", fixed = TRUE)
  expect_false(grepl("case_match", out$magrittr, fixed = TRUE))
  expect_false(grepl("%>%", out$native, fixed = TRUE))
})

test_that("keyed steps replace, join keys merge, and undo/redo walk history", {
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    const k = JSON.stringify(['arrange', 'df']);
    p.add({kind:'arrange', key:k, table:'df', cols:[{col:'x'}]});
    p.add({kind:'arrange', key:k, table:'df', cols:[{col:'y', desc:true}]});
    const afterReplace = p.compose();
    p.addJoinKey('df', 'lk', 'a', 'a');
    p.addJoinKey('df', 'lk', 'b', 'b2');
    p.addJoinKey('df', 'lk', 'a', 'a');
    const joinSteps = p.steps.filter(s => s.kind === 'join').length;
    const merged = p.compose();
    p.removeJoinKey('df', 'lk', 'a', 'a');
    const oneKey = p.compose();
    p.removeJoinKey('df', 'lk', 'b', 'b2');
    const noJoin = p.compose();
    p.undo(); const undone = p.compose();
    p.redo(); const redone = p.compose();
    const id = p.steps[0].id; p.toggle(id); const disabled = p.compose();
    p.clear(); const cleared = p.compose(); p.undo();
    out = { afterReplace, joinSteps, merged, oneKey, noJoin, undone, redone, disabled, cleared,
            restored: p.compose(), canRedo: p.canRedo() };
  ")
  expect_identical(out$afterReplace, "df %>%\n  dplyr::arrange(dplyr::desc(y))")
  expect_equal(out$joinSteps, 1)
  expect_match(out$merged, 'by = c("a", "b" = "b2")', fixed = TRUE)
  expect_match(out$oneKey, 'by = c("b" = "b2")', fixed = TRUE)
  expect_false(grepl("join", out$noJoin))
  expect_identical(out$undone, out$oneKey)
  expect_identical(out$redone, out$noJoin)
  expect_identical(out$disabled, "")
  expect_identical(out$cleared, "")
  expect_identical(out$restored, out$disabled)
  expect_true(out$canRedo)
})

test_that("identifiers and literals are escaped for R", {
  out <- run_pipeline_js("
    out = {
      plain: P.ident('age'), space: P.ident('visit date'), dotnum: P.ident('.2x'),
      reserved: P.ident('if'), tick: P.ident('a`b'), already: P.ident('`x y`'),
      str: P.str('say \"hi\"\\\\'), na: P.literal('NA', false), num: P.literal(' 3.50 ', true),
      numText: P.literal('3.5', false)
    };
  ")
  expect_identical(out$plain, "age")
  expect_identical(out$space, "`visit date`")
  expect_identical(out$dotnum, "`.2x`")
  expect_identical(out$reserved, "`if`")
  expect_identical(eval(parse(text = out$str)), 'say "hi"\\')
  expect_identical(out$na, "NA")
  expect_identical(out$num, "3.5")
  expect_identical(out$numText, '"3.5"')
  df <- data.frame(check.names = FALSE, `a\`b` = 1)
  expect_identical(eval(parse(text = out$tick), df), 1)
  expect_identical(out$already, "`x y`")
})

test_that("a join cycle still composes and parses", {
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    p.addJoinKey('a', 'b', 'id', 'id');
    p.addJoinKey('b', 'a', 'id', 'id');
    p.add({kind:'arrange', table:'a', cols:[{col:'id'}]});
    out = p.compose();
  ")
  expect_parses(out)
  expect_match(out, "b_prep <- b %>%", fixed = TRUE)
})

test_that("composed code gives the same answer as hand-written dplyr", {
  skip_if_not_installed("dplyr")
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    p.add({kind:'filter', table:'labs', conds:[P.condition('value', 'gte', '2', true)]});
    p.add({kind:'arrange', table:'labs', cols:[{col:'value', desc:true}]});
    p.addJoinKey('patients', 'labs', 'patient_id', 'pid');
    p.add({kind:'recode', table:'patients', col:'sex', map:[{from:'f',to:'F'},{from:'m',to:'M'}]});
    p.add({kind:'summarise', table:'patients', groups:['sex'], aggs:[{fn:'n'},{fn:'mean',col:'value'}]});
    out = p.compose();
  ")
  patients <- data.frame(patient_id = 1:4, sex = c("f", "m", "F", "x"))
  labs <- data.frame(pid = c(1, 1, 2, 3, 4, 4), value = c(1, 2, 3, 4, 5, NA))
  env <- new.env()
  env$patients <- patients
  env$labs <- labs
  env$`%>%` <- dplyr::`%>%`
  got <- NULL
  expect_silent(got <- eval(parse(text = out), envir = env))
  want <- patients %>%
    dplyr::left_join(labs %>% dplyr::filter(value >= 2), by = c("patient_id" = "pid")) %>%
    dplyr::mutate(sex = dplyr::case_when(sex == "f" ~ "F", sex == "m" ~ "M", .default = sex)) %>%
    dplyr::group_by(sex) %>%
    dplyr::summarise(n = dplyr::n(), mean_value = mean(value, na.rm = TRUE), .groups = "drop")
  expect_equal(as.data.frame(got), as.data.frame(want))
})

# ---- addJoinKeys: a key set as one undo step ---------------------------------------------------

test_that("addJoinKeys adds a key set as one step and one undo", {
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    p.addJoinKeys('adae', 'ae', [{left:'STUDYID',right:'STUDYID'},{left:'USUBJID',right:'USUBJID'},
                                 {left:'AESEQ',right:'AESEQ'}], 'left_join');
    const n = p.steps.length, by = p.steps[0].by.length, depth = p.undoStack.length;
    p.undo();
    out = { n: n, by: by, depth: depth, afterUndo: p.steps.length };
  ")
  expect_equal(out$n, 1)
  expect_equal(out$by, 3)
  expect_equal(out$depth, 1)
  expect_equal(out$afterUndo, 0)
})

test_that("addJoinKeys adds only missing pairs and leaves a no-op out of history", {
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    p.addJoinKeys('adae', 'ae', [{left:'STUDYID',right:'STUDYID'},{left:'USUBJID',right:'USUBJID'}]);
    p.addJoinKeys('adae', 'ae', [{left:'USUBJID',right:'USUBJID'},{left:'AESEQ',right:'AESEQ'}]);
    const n = p.steps.length, by = p.steps[0].by.length, depth = p.undoStack.length;
    p.addJoinKeys('adae', 'ae', [{left:'AESEQ',right:'AESEQ'}]);
    out = { n: n, by: by, depth: depth, depthAfterNoop: p.undoStack.length };
  ")
  expect_equal(out$n, 1)
  expect_equal(out$by, 3)
  expect_equal(out$depth, 2)
  expect_equal(out$depthAfterNoop, 2)
})

test_that("addJoinKeys merges into the reverse join, swapped, keeping its direction", {
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    p.addJoinKey('ae', 'adae', 'USUBJID', 'USUBJID');
    p.addJoinKeys('adae', 'ae', [{left:'USUBJID',right:'USUBJID'},{left:'AESEQ',right:'AESEQ'}]);
    out = { n: p.steps.length, table: p.steps[0].table, by: p.steps[0].by };
  ")
  expect_equal(out$n, 1)
  expect_equal(out$table, "ae")
  expect_equal(length(out$by), 2)
  expect_equal(out$by[[2]]$left, "AESEQ")
  expect_equal(out$by[[2]]$right, "AESEQ")
})

test_that("addJoinKeys composes parseable code with dplyr's row count", {
  skip_if_not_installed("dplyr")
  fx <- sv_cdisc_fixtures()
  groups <- list(
    trace   = list(l = "adae_pfx", r = "ae", keys = c("STUDYID", "USUBJID", "AESEQ")),
    subject = list(l = "ae", r = "dm", keys = c("STUDYID", "USUBJID")),
    visit   = list(l = "lb", r = "sv", keys = c("STUDYID", "USUBJID", "VISITNUM"))
  )
  for (kind in names(groups)) {
    g <- groups[[kind]]
    pairs <- paste(sprintf("{left:'%s',right:'%s'}", g$keys, g$keys), collapse = ",")
    code <- run_pipeline_js(sprintf("
      const p = new P.Pipeline();
      p.addJoinKeys('%s', '%s', [%s]);
      out = p.compose();", g$l, g$r, pairs))
    expect_parses(code)
    env <- new.env()
    env[[g$l]] <- fx[[g$l]]
    env[[g$r]] <- fx[[g$r]]
    env$`%>%` <- dplyr::`%>%`
    got <- eval(parse(text = code), envir = env)
    want <- dplyr::left_join(fx[[g$l]], fx[[g$r]], by = g$keys)
    expect_equal(nrow(got), nrow(want), info = kind)
  }
})

# ---- lazy (arrow / duckdb) tables -------------------------------------------------------------
# Code for a lazy card keeps the work in arrow or the database and ends in one collect().
# Known limit (Task 10 documents it for users): a factor column holding NA segfaults duckdb 1.4.x
# when an arrow table is scanned through it, so no fixture below has one.

lazy_ref <- function(kind, name) {
  if (identical(kind, "duckdb")) sprintf('dplyr::tbl(con, "%s")', name) else name
}
# The meta Pipeline$setTables() takes, as JSON text.
lazy_meta_json <- function(visits = NULL, patients = NULL) {
  one <- function(kind, name) {
    list(lazy = kind, codeRef = lazy_ref(kind, name))
  }
  jsonlite::toJSON(list(visits = one(visits, "visits"), patients = one(patients, "patients")),
                   auto_unbox = TRUE, null = "null")
}
# Compose a pipeline: `body` is JS that adds steps to `p`.
compose_lazy <- function(meta_json, body, pipe = "|>") {
  run_pipeline_js(sprintf(
    "const p = new P.Pipeline(); p.setPipe(%s); p.setTables(%s);\n%s\nout = p.compose();",
    jsonlite::toJSON(pipe, auto_unbox = TRUE), meta_json, body))
}
join_js <- "p.addJoinKey('visits', 'patients', 'id', 'id', '%s');"
n_collect <- function(x) lengths(regmatches(x, gregexpr("collect()", x, fixed = TRUE)))

test_that("joins across arrow, duckdb and data frames follow the design table, with one collect()", {
  join_code <- function(l, r, pipe = "|>") {
    compose_lazy(lazy_meta_json(l, r), sprintf(join_js, "left_join"), pipe)
  }
  tbl_v <- 'dplyr::tbl(con, "visits")'
  tbl_p <- 'dplyr::tbl(con, "patients")'
  expect_identical(join_code("duckdb", NULL), paste0(
    tbl_v, ' |>\n  dplyr::left_join(patients, by = "id", na_matches = "na", copy = TRUE) |>\n  dplyr::collect()'))
  expect_identical(join_code("arrow", NULL),
                   'visits |>\n  dplyr::left_join(patients, by = "id", na_matches = "na") |>\n  dplyr::collect()')
  expect_identical(join_code("duckdb", "arrow"), paste0(
    tbl_v, ' |>\n  dplyr::left_join(dplyr::compute(arrow::to_duckdb(patients, con = dbplyr::remote_con(', tbl_v,
    '))), by = "id", na_matches = "na") |>\n  dplyr::collect()'))
  expect_identical(join_code("arrow", "duckdb"), paste0(
    'dplyr::compute(arrow::to_duckdb(visits, con = dbplyr::remote_con(', tbl_p, '))) |>\n  dplyr::left_join(',
    tbl_p, ', by = "id", na_matches = "na") |>\n  dplyr::collect()'))
  expect_identical(join_code("arrow", "arrow"),
                   'visits |>\n  dplyr::left_join(patients, by = "id", na_matches = "na") |>\n  dplyr::collect()')
  expect_identical(join_code(NULL, "duckdb"), paste0(
    'dplyr::copy_to(dbplyr::remote_con(', tbl_p, '), visits, name = "sideview_visits", overwrite = TRUE) |>\n',
    '  dplyr::left_join(', tbl_p, ', by = "id", na_matches = "na") |>\n  dplyr::collect()'))
  expect_identical(join_code(NULL, "arrow"),
                   'arrow::arrow_table(visits) |>\n  dplyr::left_join(patients, by = "id", na_matches = "na") |>\n  dplyr::collect()')
  expect_identical(join_code("duckdb", "duckdb"), paste0(
    tbl_v, ' |>\n  dplyr::left_join(', tbl_p, ', by = "id", na_matches = "na") |>\n  dplyr::collect()'))
  # two data frames: no collect()
  expect_identical(join_code(NULL, NULL), 'visits |>\n  dplyr::left_join(patients, by = "id")')
  # the magrittr pipe is used when asked for
  expect_match(join_code("arrow", NULL, "%>%"), "visits %>%\n  dplyr::left_join", fixed = TRUE)
  # steps before a cross-kind join move into the engine with the left side
  moved <- compose_lazy(lazy_meta_json(NULL, "duckdb"), paste(
    "p.add({kind:'filter', table:'visits', conds:[P.condition('sbp', 'gt', '1', true)]});",
    sprintf(join_js, "left_join")))
  expect_parses(moved)
  expect_match(moved, "visits |>\n    dplyr::filter(sbp > 1),\n  name = \"sideview_visits\"", fixed = TRUE)
  expect_equal(n_collect(moved), 1L)
})

test_that("contains on a lazy table uses str_detect; collect() is one call and last", {
  out <- run_pipeline_js("
    out = {
      chr: P.condition('note', 'contains', 'x\"y', false, 'duckdb'),
      num: P.condition('id', 'contains', '12', true, 'arrow'),
      df: P.condition('note', 'contains', 'x', false),
      dfNum: P.condition('id', 'contains', '12', true, null),
      eq: P.condition('id', 'equals', '1', true, 'duckdb'),
      meta: P.condition('note', 'contains', 'a.b[1]', false, 'arrow'),
      slash: P.condition('note', 'contains', String.fromCharCode(99, 58, 92, 120), false, 'duckdb')
    };
    const p = new P.Pipeline();
    p.setTables({ v: { lazy: 'duckdb', codeRef: 'v' }, d: { lazy: null, codeRef: 'd' } });
    p.add({kind:'filter', table:'v', conds:[out.chr]});
    p.add({kind:'arrange', table:'v', cols:[{col:'id'}]});
    p.add({kind:'summarise', table:'v', groups:['id'], aggs:[{fn:'n'}]});
    out.chain = p.compose();
    const q = new P.Pipeline();
    q.setTables({ d: { lazy: null, codeRef: 'd' } });
    q.add({kind:'filter', table:'d', conds:[out.df]});
    out.dfChain = q.compose();
  ")
  expect_identical(out$chr, 'stringr::str_detect(note, "x\\"y")')
  expect_identical(out$num, 'stringr::str_detect(as.character(id), "12")')
  # the pattern is an escaped regex (fixed() is a plain regex on duckdb); the R literal doubles each backslash
  expect_identical(out$meta, 'stringr::str_detect(note, "a\\\\.b\\\\[1\\\\]")')
  expect_identical(out$slash, 'stringr::str_detect(note, "c:\\\\\\\\x")')
  expect_identical(parse(text = out$meta)[[1]][[3]], "a\\.b\\[1\\]")
  expect_identical(out$df, 'grepl("x", note, fixed = TRUE)')
  expect_identical(out$dfNum, 'grepl("12", id, fixed = TRUE)')
  expect_identical(out$eq, "id == 1")
  expect_equal(n_collect(out$chain), 1L)
  expect_match(out$chain, "\n  dplyr::collect\\(\\)$")
  expect_false(grepl("collect", out$dfChain, fixed = TRUE))
  expect_parses(out$chain)
})

test_that("a lazy table that another chain joins is prepared lazily and collected once", {
  out <- compose_lazy(lazy_meta_json("duckdb", NULL), paste(
    "p.addJoinKey('patients', 'visits', 'id', 'id');",
    "p.add({kind:'filter', table:'visits', conds:['sbp > 1']});"))
  expect_parses(out)
  expect_match(out, 'visits_prep <- dplyr::tbl(con, "visits") |>\n  dplyr::filter(sbp > 1)\n\n', fixed = TRUE)
  # the data frame joins a lazy table: it moves into the engine under its own name
  expect_match(out, 'dplyr::copy_to(dbplyr::remote_con(visits_prep), patients, name = "sideview_patients"', fixed = TRUE)
  expect_equal(n_collect(out), 1L)
  expect_match(out, "dplyr::collect\\(\\)$")
})

test_that("reshape runs lazily on duckdb and in R on arrow", {
  steps <- "
    p.add({kind:'filter', table:'r', conds:['sbp > 1']});
    p.add({kind:'reshape', type:'pivot_longer', table:'r', cols:['sbp','dbp'], namesTo:'measure', valuesTo:'mmHg'});
    p.add({kind:'arrange', table:'r', cols:[{col:'id'}]});"
  wide <- "p.add({kind:'reshape', type:'pivot_wider', table:'r', namesFrom:'visit', valuesFrom:'sbp'});"
  meta <- function(kind) {
    jsonlite::toJSON(list(r = list(lazy = kind, codeRef = "r")), auto_unbox = TRUE, null = "null")
  }
  arrow_long <- compose_lazy(meta("arrow"), steps, "%>%")
  duck_long <- compose_lazy(meta("duckdb"), steps, "%>%")
  df_long <- compose_lazy(meta(NULL), steps, "%>%")
  arrow_wide <- compose_lazy(meta("arrow"), wide)
  duck_wide <- compose_lazy(meta("duckdb"), wide)
  # arrow: collect() just before the pivot, with the comment; none at the end
  expect_match(arrow_long, "  dplyr::filter(sbp > 1) %>%\n  # reshape runs in R\n  dplyr::collect() %>%\n  tidyr::pivot_longer(", fixed = TRUE)
  expect_equal(n_collect(arrow_long), 1L)
  expect_match(arrow_long, "dplyr::arrange\\(id\\)$")
  expect_match(arrow_wide, "# reshape runs in R", fixed = TRUE)
  expect_equal(n_collect(arrow_wide), 1L)
  # duckdb: pivots in SQL, one collect() at the end, no comment
  expect_false(grepl("reshape runs in R", duck_long, fixed = TRUE))
  expect_equal(n_collect(duck_long), 1L)
  expect_match(duck_long, "dplyr::arrange\\(id\\) %>%\n  dplyr::collect\\(\\)$")
  expect_match(duck_long, 'tidyr::pivot_longer(cols = c(sbp, dbp), names_to = "measure", values_to = "mmHg")', fixed = TRUE)
  expect_match(duck_wide, "tidyr::pivot_wider(names_from = visit, values_from = sbp)", fixed = TRUE)
  expect_equal(n_collect(duck_wide), 1L)
  # a data frame has no collect()
  expect_equal(n_collect(df_long), 0L)
  for (code in list(arrow_long, duck_long, df_long, arrow_wide, duck_wide)) expect_parses(code)
})

test_that("recode closes with a TRUE arm on arrow only", {
  body <- "p.add({kind:'recode', table:'t', col:'sex', map:[{from:'f',to:'F'}]});"
  meta <- function(kind) jsonlite::toJSON(list(t = list(lazy = kind, codeRef = "t")), auto_unbox = TRUE, null = "null")
  arrow <- compose_lazy(meta("arrow"), body)
  expect_match(arrow, 'sex == "f" ~ "F", TRUE ~ sex))', fixed = TRUE)
  expect_false(grepl(".default", arrow, fixed = TRUE))
  expect_match(compose_lazy(meta("duckdb"), body), ".default = sex))", fixed = TRUE)
  expect_match(compose_lazy(meta(NULL), body), ".default = sex))", fixed = TRUE)
})

test_that("a data-frame-only pipeline composes to exactly the code it always did", {
  # Recorded from the composer before lazy tables existed (v0.3.x).
  magrittr <- paste(c(
    "visits_prep <- visits %>%",
    "  dplyr::arrange(dplyr::desc(`visit date`), id)",
    "",
    "patients %>%",
    "  dplyr::left_join(visits_prep, by = c(\"patient_id\", \"site\" = \"site code\")) %>%",
    "  dplyr::filter(age > 50 | sex %in% c(\"F\", \"M\") | grepl(\"a\\\"b\\\\c\", note, fixed = TRUE) | is.na(dose)) %>%",
    "  dplyr::mutate(sex = dplyr::case_when(sex %in% c(\"f\", \"female\") ~ \"F\", is.na(sex) ~ \"U\", .default = sex)) %>%",
    "  dplyr::mutate(`age group` = age %/% 10) %>%",
    "  dplyr::rename(decade = `age group`) %>%",
    "  dplyr::group_by(sex) %>%",
    "  dplyr::summarise(n = dplyr::n(), mean_age = mean(age, na.rm = TRUE), n_distinct_site = dplyr::n_distinct(site), .groups = \"drop\")",
    "",
    "x <- 1 + 1"), collapse = "\n")
  build <- "
    const build = (withMeta) => {
      const p = new P.Pipeline();
      if (withMeta) p.setTables({ visits: { lazy: null, codeRef: 'visits' }, patients: { lazy: null, codeRef: 'patients' } });
      p.add({kind:'arrange', key:'a', table:'visits', cols:[{col:'visit date', desc:true}, {col:'id'}]});
      p.addJoinKey('patients', 'visits', 'patient_id', 'patient_id');
      p.addJoinKey('patients', 'visits', 'site', 'site code');
      p.add({kind:'filter', table:'patients', conds:[P.condition('age', 'gt', '50', true),
        P.condition('sex', 'in', 'F, M', false), P.condition('note', 'contains', 'a\"b\\\\c', false),
        P.condition('dose', 'is_na', '', true)], combine:'or'});
      p.add({kind:'recode', table:'patients', col:'sex', map:[{from:'f',to:'F'},{from:'female',to:'F'},{from:'NA',to:'U'}]});
      p.add({kind:'mutate', table:'patients', name:'age group', expr:'age %/% 10'});
      p.add({kind:'rename', table:'patients', from:'age group', to:'decade'});
      p.add({kind:'summarise', table:'patients', groups:['sex'], aggs:[{fn:'n'},{fn:'mean',col:'age'},{fn:'n_distinct',col:'site'}]});
      p.add({kind:'custom', code:'x <- 1 + 1'});
      const a = p.compose(); p.setPipe('|>');
      return { magrittr: a, native: p.compose() };
    };
    out = { plain: build(false), withMeta: build(true) };"
  out <- run_pipeline_js(build)
  expect_identical(out$plain$magrittr, magrittr)
  expect_identical(out$plain$native, gsub("%>%", "|>", magrittr, fixed = TRUE))
  expect_identical(out$withMeta, out$plain)
})

test_that("the pipeline knows when it touches a lazy table", {
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    const none = p.hasLazy();
    const meta = { v: { lazy: 'duckdb', codeRef: 'v' }, d: { lazy: null, codeRef: 'd' } };
    const changed = p.setTables(meta);
    const same = p.setTables(JSON.parse(JSON.stringify(meta)));
    p.add({kind:'filter', table:'d', conds:['x > 1']});
    const dfOnly = p.hasLazy();
    p.add({kind:'arrange', table:'v', cols:[{col:'x'}]});
    const lazyStep = p.hasLazy();
    p.clear(); p.add({kind:'custom', code:'v |> head()'});
    const custom = p.hasLazy();
    out = { none, changed, same, dfOnly, lazyStep, custom, kind: p.lazyKind('v'), kindD: p.lazyKind('d'),
            ref: p.refFor('v'), weird: p.refFor('my table') };
  ")
  expect_false(out$none)
  expect_true(out$changed)
  expect_false(out$same)
  expect_false(out$dfOnly)
  expect_true(out$lazyStep)
  expect_true(out$custom)
  expect_identical(out$kind, "duckdb")
  expect_null(out$kindD)
  expect_identical(out$ref, "v")
  expect_identical(out$weird, "`my table`")
})

# ---- the generated lazy code runs, and equals the data-frame code -----------------------------

lazy_fixtures <- function() {
  list(
    visits = data.frame(
      id = c(1L, 1L, 2L, 3L, 4L, 4L, 5L, 9L, NA),
      sbp = c(120, 150, 160, 130, NA, 142, 155, 138, 133),
      dbp = c(80, 95, 100, 85, 70, 90, 99, 88, 84),
      site = c("A", "B", "A", "C", "B", "A", " A", NA, "C"),
      stringsAsFactors = FALSE
    ),
    patients = data.frame(
      id = 1:7,
      name = c(" Ann ", "bob", "CARL", "Dee", NA, "eve", "Fay"),
      age = c(30L, 45L, 52L, 61L, 70L, 28L, 39L),
      sex = c("f", "m", "F", "x", "m", NA, "f"),
      stringsAsFactors = FALSE
    ),
    readings = data.frame(
      id = c(1L, 1L, 2L, 2L, 3L),
      visit = c("v1", "v2", "v1", "v2", "v1"),
      sbp = c(120, 150, 160, 130, 142),
      dbp = c(80, 95, 100, 85, 90),
      stringsAsFactors = FALSE
    )
  )
}

# An environment where each fixture is the kind asked for (NULL = data frame). Every fixture
# is also a table in the duckdb connection, whatever its kind, so code that wrongly wrote
# under a fixture's name would be caught. `tbl_<name>` is the duckdb handle.
lazy_env <- function(kinds = list(), frame = parent.frame()) {
  fx <- lazy_fixtures()
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE), envir = frame)
  env <- new.env(parent = globalenv())
  env$con <- con
  for (nm in names(fx)) {
    DBI::dbWriteTable(con, nm, fx[[nm]])
    kind <- kinds[[nm]]
    if (identical(kind, "arrow")) env[[nm]] <- arrow::arrow_table(fx[[nm]])
    else if (!identical(kind, "duckdb")) env[[nm]] <- fx[[nm]]
  }
  env
}

# Build the lazy query, run the garbage collector, then collect. A table that to_duckdb()
# registered and nothing holds is dropped by the collector: the generated code must survive that.
run_code <- function(code, env) {
  query <- sub("\\s*(%>%|\\|>)\\s*dplyr::collect\\(\\)\\s*$", "", code)
  q <- eval(parse(text = query), envir = env)
  invisible(gc())
  dplyr::collect(q)
}

expect_same_rows <- function(got, want, info = NULL) {
  norm <- function(x) {
    x <- as.data.frame(x)
    x <- x[, sort(names(x)), drop = FALSE]  # pivot_wider may order new columns differently
    x[do.call(order, unname(as.list(x))), , drop = FALSE] |> `rownames<-`(NULL)
  }
  expect_equal(norm(got), norm(want), tolerance = 1e-12, info = info)
}

skip_unless_lazy_stack <- function() {
  for (pkg in c("duckdb", "DBI", "dbplyr", "arrow", "stringr", "tidyr", "dplyr", "withr")) {
    skip_if_not_installed(pkg)
  }
}

test_that("lazy pipelines run: every join of the design equals the data-frame join", {
  skip_unless_lazy_stack()
  kinds <- list(
    list("duckdb", NULL), list("arrow", NULL), list("duckdb", "arrow"), list("arrow", "duckdb"),
    list("arrow", "arrow"), list(NULL, "duckdb"), list(NULL, "arrow"), list("duckdb", "duckdb")
  )
  body <- paste(
    "p.add({kind:'filter', table:'visits', conds:[P.condition('sbp', 'gte', '130', true)]});",
    "p.addJoinKey('visits', 'patients', 'id', 'id', '%s');",
    "p.add({kind:'arrange', table:'visits', cols:[{col:'id'}, {col:'sbp'}]});")
  for (k in kinds) {
    for (type in c("left_join", "inner_join")) {
      for (pipe in c("%>%", "|>")) {
        label <- sprintf("%s x %s (%s, %s)", k[[1]] %||% "df", k[[2]] %||% "df", type, pipe)
        code <- compose_lazy(lazy_meta_json(k[[1]], k[[2]]), sprintf(body, type), pipe)
        expect_parses(code, label)
        env <- lazy_env(list(visits = k[[1]], patients = k[[2]]))
        # the duckdb handles the card code names
        env$`%>%` <- dplyr::`%>%`
        got <- tryCatch(run_code(code, env), error = function(e) {
          fail(paste0(label, ": ", conditionMessage(e), "\n", code)); NULL
        })
        if (is.null(got)) next
        want_env <- lazy_env()
        want_env$`%>%` <- dplyr::`%>%`
        want <- run_code(compose_lazy(lazy_meta_json(), sprintf(body, type), pipe), want_env)
        expect_same_rows(got, want, info = label)
        # copy_to under the data frame's own name must not replace the database table of that name
        expect_equal(DBI::dbGetQuery(env$con, "select count(*) as n from patients")$n, 7, info = label)
        expect_equal(DBI::dbGetQuery(env$con, "select count(*) as n from visits")$n, 9, info = label)
      }
    }
  }
})

test_that("lazy pipelines run: filter, rename, mutate, recode, arrange, summarise equal the data frame", {
  skip_unless_lazy_stack()
  rows <- "
    p.add({kind:'filter', table:'visits', conds:[P.condition('site', 'contains', 'A', false, LAZY),
      P.condition('id', 'contains', '1', true, LAZY), P.condition('sbp', 'gte', '120', true)]});
    p.add({kind:'rename', table:'visits', from:'sbp', to:'sys'});
    p.add({kind:'mutate', table:'visits', name:'ratio', expr:'sys / dbp'});
    p.add({kind:'recode', table:'visits', col:'site', map:[{from:'A', to:'Alpha'}, {from:'B', to:'Beta'}]});
    p.add({kind:'arrange', table:'visits', cols:[{col:'sys', desc:true}, {col:'id'}]});"
  summ <- "
    p.add({kind:'filter', table:'visits', conds:[P.condition('site', 'contains', 'A', false, LAZY)]});
    p.add({kind:'recode', table:'visits', col:'site', map:[{from:'A', to:'Alpha'}]});
    p.add({kind:'summarise', table:'visits', groups:['site'], aggs:[{fn:'n'}, {fn:'mean', col:'sbp'},
      {fn:'n_distinct', col:'id'}, {fn:'min', col:'sbp'}, {fn:'max', col:'dbp'}, {fn:'sum', col:'dbp'}]});"
  for (kind in c("duckdb", "arrow")) {
    for (body in c(rows, summ)) {
      for (pipe in c("%>%", "|>")) {
        meta <- jsonlite::toJSON(list(visits = list(lazy = kind, codeRef = lazy_ref(kind, "visits"))), auto_unbox = TRUE)
        code <- compose_lazy(meta, gsub("LAZY", shQuote(kind, "cmd"), body, fixed = TRUE), pipe)
        label <- paste(kind, pipe, code)
        expect_parses(code, label)
        expect_equal(n_collect(code), 1L, info = label)
        env <- lazy_env(list(visits = kind))
        env$`%>%` <- dplyr::`%>%`
        got <- tryCatch(run_code(code, env), error = function(e) {
          fail(paste0(label, ": ", conditionMessage(e))); NULL
        })
        if (is.null(got)) next
        want_env <- lazy_env()
        want_env$`%>%` <- dplyr::`%>%`
        want_meta <- jsonlite::toJSON(list(visits = list(lazy = NULL, codeRef = "visits")), auto_unbox = TRUE, null = "null")
        want <- run_code(compose_lazy(want_meta, gsub("LAZY", "null", body, fixed = TRUE), pipe), want_env)
        expect_same_rows(got, want, info = label)
      }
    }
  }
})

test_that("lazy pipelines run: a prepared lazy table, and reshape on arrow and duckdb", {
  skip_unless_lazy_stack()
  steps <- paste("p.addJoinKey('patients', 'visits', 'id', 'id');",
                 "p.add({kind:'filter', table:'visits', conds:[P.condition('sbp', 'gt', '125', true)]});")
  want <- {
    env <- lazy_env()
    env$`%>%` <- dplyr::`%>%`
    run_code(compose_lazy(lazy_meta_json(), steps), env)
  }
  for (right in c("duckdb", "arrow")) {
    code <- compose_lazy(jsonlite::toJSON(list(
      visits = list(lazy = right, codeRef = lazy_ref(right, "visits")),
      patients = list(lazy = NULL, codeRef = "patients")), auto_unbox = TRUE, null = "null"), steps)
    expect_parses(code)
    got <- tryCatch(run_code(code, lazy_env(list(visits = right))), error = function(e) {
      fail(paste0(right, ": ", conditionMessage(e), "\n", code)); NULL
    })
    if (!is.null(got)) expect_same_rows(got, want, info = right)
  }

  long <- "
    p.add({kind:'filter', table:'readings', conds:[P.condition('sbp', 'gt', '121', true)]});
    p.add({kind:'reshape', type:'pivot_longer', table:'readings', cols:['sbp', 'dbp'], namesTo:'measure', valuesTo:'mmHg'});
    p.add({kind:'arrange', table:'readings', cols:[{col:'id'}]});"
  wide <- "p.add({kind:'reshape', type:'pivot_wider', table:'readings', namesFrom:'visit', valuesFrom:'sbp'});"
  for (kind in c("duckdb", "arrow")) {
    for (body in c(long, wide)) {
      meta <- jsonlite::toJSON(list(readings = list(lazy = kind, codeRef = lazy_ref(kind, "readings"))), auto_unbox = TRUE)
      code <- compose_lazy(meta, body)
      expect_parses(code)
      got <- tryCatch(run_code(code, lazy_env(list(readings = kind))), error = function(e) {
        fail(paste0(kind, ": ", conditionMessage(e), "\n", code)); NULL
      })
      want_meta <- jsonlite::toJSON(list(readings = list(lazy = NULL, codeRef = "readings")), auto_unbox = TRUE, null = "null")
      want_long <- run_code(compose_lazy(want_meta, body), lazy_env())
      if (!is.null(got)) expect_same_rows(got, want_long, info = paste(kind, code))
    }
  }
})

test_that("lazy contains matches the text itself, dots and brackets included, on duckdb and arrow", {
  skip_unless_lazy_stack()
  frame <- data.frame(
    id = 1:8,
    x = c("a.b", "axb", "50%", "a_b", "[z]", "c:\\x", "q", NA),
    stringsAsFactors = FALSE
  )
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "m", frame)
  for (kind in c("duckdb", "arrow")) {
    env <- new.env(parent = globalenv())
    env$con <- con
    if (kind == "arrow") env$m <- arrow::arrow_table(frame)
    meta <- jsonlite::toJSON(list(m = list(lazy = kind, codeRef = lazy_ref(kind, "m"))), auto_unbox = TRUE)
    for (pat in c(".", "a.b", "%", "_", "[z]", "c:\\x", "(", "*", "^a", "b$")) {
      body <- sprintf("p.add({kind:'filter', table:'m', conds:[P.condition('x', 'contains', %s, false, %s)]});",
                      jsonlite::toJSON(pat, auto_unbox = TRUE), jsonlite::toJSON(kind, auto_unbox = TRUE))
      code <- compose_lazy(meta, body)
      got <- tryCatch(run_code(code, env), error = function(e) {
        fail(paste0(kind, " ", pat, ": ", conditionMessage(e), "\n", code)); NULL
      })
      want <- frame[grepl(pat, frame$x, fixed = TRUE), ]
      if (!is.null(got)) expect_equal(sort(got$id), sort(want$id), info = paste(kind, "contains", pat))
    }
  }
})

# ---- fix round 1: "contains" is written for the engine the chain is in when the step runs ----------
# A data-frame card's filter is built with the data-frame form (grepl(fixed = TRUE)) because that
# is what the card is on its own. After a join into duckdb or arrow the chain is lazy, and duckdb
# cannot translate grepl(fixed = TRUE): compose() must write str_detect() for that step instead.

contains_step <- function(col, val, numeric = FALSE) {
  # what the browser adds for a data-frame card: the data-frame condition text plus the spec
  sprintf("p.add({kind:'filter', table:'visits', conds:[P.condition(%s, 'contains', %s, %s)],
           specs:[{col:%s, op:'contains', val:%s, numeric:%s}]});",
          jsonlite::toJSON(col, auto_unbox = TRUE), jsonlite::toJSON(val, auto_unbox = TRUE),
          tolower(numeric), jsonlite::toJSON(col, auto_unbox = TRUE),
          jsonlite::toJSON(val, auto_unbox = TRUE), tolower(numeric))
}

test_that("a contains filter added after a join into duckdb or arrow is written for that engine", {
  join <- sprintf(join_js, "left_join")
  for (right in c("duckdb", "arrow")) {
    meta <- lazy_meta_json(NULL, right)
    after <- compose_lazy(meta, paste(join, contains_step("site", "a.b")))
    expect_parses(after)
    expect_match(after, 'dplyr::filter(stringr::str_detect(site, "a\\\\.b"))', fixed = TRUE, info = right)
    expect_false(grepl("grepl", after, fixed = TRUE), info = right)
    expect_false(grepl("fixed", after, fixed = TRUE), info = right)
    expect_equal(n_collect(after), 1L, info = right)
    # numeric column: as.character() inside str_detect
    num <- compose_lazy(meta, paste(join, contains_step("id", "12", TRUE)))
    expect_match(num, 'stringr::str_detect(as.character(id), "12")', fixed = TRUE, info = right)
    # before the join the chain is still in R, so the same step keeps the data-frame form
    before <- compose_lazy(meta, paste(contains_step("site", "a.b"), join))
    expect_parses(before)
    expect_match(before, 'grepl("a.b", site, fixed = TRUE)', fixed = TRUE, info = right)
    expect_false(grepl("str_detect", before, fixed = TRUE), info = right)
  }
  # a chain that never leaves R is unchanged
  df <- compose_lazy(lazy_meta_json(), paste(join, contains_step("site", "a.b")))
  expect_match(df, 'dplyr::filter(grepl("a.b", site, fixed = TRUE))', fixed = TRUE)
  expect_false(grepl("str_detect|collect", df))
  # a step without a spec (older state, a custom condition) is left as written
  plain <- compose_lazy(lazy_meta_json(NULL, "duckdb"), paste(join,
    "p.add({kind:'filter', table:'visits', conds:['sbp > 1']});"))
  expect_match(plain, "dplyr::filter(sbp > 1)", fixed = TRUE)
})

test_that("a contains filter added after a join into duckdb or arrow runs and equals the data frame", {
  skip_unless_lazy_stack()
  join <- sprintf(join_js, "left_join")
  steps <- list(
    paste(join, contains_step("site", "A")),
    paste(join, contains_step("site", ".")),      # a regex dot would match every row on duckdb
    paste(join, contains_step("site", "A"), contains_step("id", "1", TRUE)),
    paste(contains_step("site", "A"), join)       # before the join: stays in R
  )
  for (right in c("duckdb", "arrow")) {
    for (i in seq_along(steps)) {
      label <- sprintf("%s, case %d", right, i)
      code <- compose_lazy(lazy_meta_json(NULL, right), steps[[i]])
      expect_parses(code, label)
      got <- tryCatch(run_code(code, lazy_env(list(patients = right))), error = function(e) {
        fail(paste0(label, ": ", conditionMessage(e), "\n", code)); NULL
      })
      want_env <- lazy_env()
      want_env$`%>%` <- dplyr::`%>%`
      want <- run_code(compose_lazy(lazy_meta_json(), steps[[i]]), want_env)
      if (!is.null(got)) expect_same_rows(got, want, info = label)
    }
  }
})

test_that("a three-way chain across duckdb, a data frame and arrow equals the data-frame result", {
  skip_unless_lazy_stack()
  three_meta <- function(a, b, c) {
    one <- function(kind, name) list(lazy = kind, codeRef = lazy_ref(kind, name))
    jsonlite::toJSON(list(visits = one(a, "visits"), patients = one(b, "patients"),
                          readings = one(c, "readings")), auto_unbox = TRUE, null = "null")
  }
  body <- paste(
    "p.addJoinKey('visits', 'patients', 'id', 'id', 'left_join');",
    "p.addJoinKey('patients', 'readings', 'id', 'id', 'left_join');",
    "p.add({kind:'filter', table:'visits', conds:[P.condition('age', 'gte', '40', true)]});",
    "p.add({kind:'arrange', table:'visits', cols:[{col:'id'}, {col:'age'}, {col:'visit'}]});")
  want_env <- lazy_env()
  want_env$`%>%` <- dplyr::`%>%`
  # patients and readings both repeat an id: the many-to-many join is the point, so mute dplyr's note
  want <- suppressWarnings(run_code(compose_lazy(three_meta(NULL, NULL, NULL), body), want_env))
  orders <- list(
    list("duckdb", NULL, "arrow"), list("arrow", NULL, "duckdb"), list(NULL, "duckdb", "arrow"),
    list("arrow", "duckdb", NULL), list("duckdb", "arrow", NULL), list(NULL, "arrow", "duckdb")
  )
  for (k in orders) {
    label <- paste(vapply(k, function(x) x %||% "df", ""), collapse = " <- ")
    code <- compose_lazy(three_meta(k[[1]], k[[2]], k[[3]]), body)
    expect_parses(code, label)
    expect_equal(n_collect(code), 1L, info = label)
    env <- lazy_env(list(visits = k[[1]], patients = k[[2]], readings = k[[3]]))
    got <- tryCatch(run_code(code, env), error = function(e) {
      fail(paste0(label, ": ", conditionMessage(e), "\n", code)); NULL
    })
    if (!is.null(got)) expect_same_rows(got, want, info = label)
  }
})

test_that("refit clears undo and redo when the step changed, and keeps them when it did not", {
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    p.add({kind:'arrange', key:'a', table:'labs', cols:[{col:'id'}]});
    p.add(P.deriveStep('lab_orph', 'supp_orphans', ['sae', 'suppae'], {rdomain: 'AE', plan: {idvars: [{idvar: 'AESEQ'}]}}));
    p.add({kind:'arrange', key:'b', table:'labs', cols:[{col:'val'}]});
    p.undo();
    const had = [p.canUndo(), p.canRedo()];
    const step = p.steps.filter(s => s.kind === 'derive')[0];
    const noop = p.refit(step.id, { args: JSON.parse(JSON.stringify(step.args)) });
    const kept = [p.canUndo(), p.canRedo()];
    const changed = p.refit(step.id, { args: {rdomain: 'AE', plan: {idvars: [{idvar: 'AESPID'}]}} });
    out = { had: had, noop: noop, kept: kept, changed: changed, canUndo: p.canUndo(), canRedo: p.canRedo(),
            idvar: step.args.plan.idvars[0].idvar, undone: p.undo() };
  ")
  expect_equal(unlist(out$had), c(TRUE, TRUE))
  expect_false(out$noop)
  expect_equal(unlist(out$kept), c(TRUE, TRUE))
  expect_true(out$changed)
  expect_false(out$canUndo)
  expect_false(out$canRedo)
  expect_equal(out$idvar, "AESPID")
  expect_false(out$undone)
})

test_that("disableMissing keeps steps whose columns exist", {
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    p.add({kind:'arrange', key:'a', table:'labs', cols:[{col:'id'}]});
    p.add({kind:'filter', table:'labs', conds:[P.condition('val', 'gt', '1', true)], condCols:['val'], combine:'and'});
    const n = p.undoStack.length;
    const r = p.disableMissing('labs', ['id', 'val']);
    out = { r: r, en: p.steps.map(s => s.enabled), same: p.undoStack.length === n };
  ")
  expect_length(out$r$disabled, 0)
  expect_length(out$r$missing, 0)
  expect_equal(unlist(out$en), c(TRUE, TRUE))
  expect_true(out$same)
})

test_that("disableMissing disables a filter on a dropped column", {
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    p.add({kind:'arrange', key:'a', table:'labs', cols:[{col:'id'}]});
    const f = p.add({kind:'filter', table:'labs', conds:[P.condition('lab_dt', 'is_na', '', true)], condCols:['lab_dt'], combine:'and'});
    const r = p.disableMissing('labs', ['id', 'val']);
    out = { r: r, fid: f.id, en: p.steps.map(s => s.enabled), u: p.undoStack.length, d: p.redoStack.length };
  ")
  expect_equal(out$r$disabled[[1]]$id, out$fid)
  expect_equal(out$r$disabled[[1]]$kind, "filter")
  expect_equal(unlist(out$r$disabled[[1]]$missing), "lab_dt")
  expect_equal(unlist(out$r$missing), "lab_dt")
  expect_equal(unlist(out$en), c(TRUE, FALSE))
  expect_equal(c(out$u, out$d), c(0, 0))
})

test_that("disableMissing follows renames and mutates", {
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    p.add({kind:'rename', table:'labs', from:'lab_dt', to:'d'});
    p.add({kind:'arrange', key:'a', table:'labs', cols:[{col:'d'}]});
    p.add({kind:'mutate', table:'labs', name:'z', expr:'1'});
    p.add({kind:'filter', table:'labs', conds:[P.condition('z', 'gt', '0', true)], condCols:['z'], combine:'and'});
    const r = p.disableMissing('labs', ['lab_dt', 'val']);
    out = { r: r, en: p.steps.map(s => s.enabled) };
  ")
  expect_length(out$r$disabled, 0)
  expect_equal(unlist(out$en), rep(TRUE, 4))
})

test_that("disableMissing stops checking after a summarise", {
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    p.add({kind:'summarise', table:'labs', groups:['id'], aggs:[{fn:'n'}]});
    p.add({kind:'filter', table:'labs', conds:[P.condition('nope', 'gt', '0', true)], condCols:['nope'], combine:'and'});
    const r = p.disableMissing('labs', ['id']);
    out = { r: r, en: p.steps.map(s => s.enabled) };
  ")
  expect_length(out$r$disabled, 0)
  expect_equal(unlist(out$en), c(TRUE, TRUE))
})

test_that("disableMissing checks both sides of a join", {
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    p.addJoinKey('visits', 'labs', 'id', 'pid');
    const left = p.disableMissing('visits', ['id']);
    const right = p.disableMissing('labs', ['id', 'val']);
    out = { left: left, right: right, en: p.steps.map(s => s.enabled) };
  ")
  expect_length(out$left$disabled, 0)
  expect_equal(unlist(out$right$disabled[[1]]$missing), "pid")
  expect_equal(unlist(out$right$missing), "pid")
  expect_equal(unlist(out$en), FALSE)
})

test_that("disableMissing with null disables everything on the table", {
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    p.add({kind:'arrange', key:'a', table:'labs', cols:[{col:'id'}]});
    p.add({kind:'arrange', key:'b', table:'visits', cols:[{col:'id'}]});
    p.addJoinKey('visits', 'labs', 'id', 'pid');
    const r = p.disableMissing('labs', null);
    out = { r: r, en: p.steps.map(s => s.enabled), u: p.undoStack.length };
  ")
  expect_length(out$r$disabled, 2)
  expect_length(out$r$missing, 0)
  expect_equal(unlist(out$en), c(FALSE, TRUE, FALSE))
  expect_equal(out$u, 0)
})

test_that("disableMissing checks mutate expressions against the dropped columns", {
  out <- run_pipeline_js("
    const old = ['id', 'weight', 'height', 'lab value'];
    const t = (expr, now, name) => {
      const p = new P.Pipeline();
      const s = p.add({kind:'mutate', table:'t', name: name || 'z', expr: expr});
      const r = p.disableMissing('t', now, old);
      return { en: p.steps[0].enabled, miss: r.missing, off: r.disabled.length };
    };
    out = {
      dropped: t('weight / height^2', ['id', 'weight', 'lab value'], 'bmi'),
      other_dropped: t('weight / height^2', ['id', 'weight', 'height'], 'bmi'),
      backtick: t('`lab value` * 2', ['id', 'weight', 'height']),
      in_string: t('paste0(\"height\", id)', ['id', 'weight', 'lab value']),
      in_string_single: t(\"paste('height', id)\", ['id', 'weight', 'lab value']),
      function_name: t('round(weight, 1)', ['id', 'weight', 'height', 'lab value']),
      fn_named_like_col: t('height(weight)', ['id', 'weight', 'lab value']),
      new_variable: t('bmi_old * 2', ['id', 'weight', 'height']),
      list_member: t('x$height + weight', ['id', 'weight', 'lab value']),
      arg_name: t('round(weight, digits = 1)', ['id', 'weight', 'lab value']),
      no_old: (() => { const p = new P.Pipeline();
        p.add({kind:'mutate', table:'t', name:'z', expr:'height * 2'});
        const r = p.disableMissing('t', ['id']); return { en: p.steps[0].enabled, off: r.disabled.length }; })()
    };
  ")
  expect_false(out$dropped$en)
  expect_equal(unlist(out$dropped$miss), "height")
  expect_true(out$other_dropped$en)
  expect_false(out$backtick$en)
  expect_equal(unlist(out$backtick$miss), "lab value")
  expect_true(out$in_string$en)
  expect_true(out$in_string_single$en)
  expect_true(out$function_name$en)
  expect_true(out$fn_named_like_col$en)
  expect_true(out$new_variable$en)
  expect_true(out$list_member$en)
  expect_true(out$arg_name$en)
  # without the old columns the check cannot tell a function from a column: the step is kept
  expect_true(out$no_old$en)
})

test_that("disableMissing: a column made by an earlier step is not a dropped column", {
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    p.add({kind:'mutate', table:'t', name:'height', expr:'1'});
    p.add({kind:'mutate', table:'t', name:'z', expr:'height * 2'});
    const r = p.disableMissing('t', ['id'], ['id', 'height']);
    out = { en: p.steps.map(s => s.enabled), off: r.disabled.length };
  ")
  expect_equal(unlist(out$en), c(TRUE, TRUE))
})

test_that("disableMissing covers join rule, recode, reshape and filters without condCols", {
  out <- run_pipeline_js("
    const rule = new P.Pipeline();
    rule.addJoinKey('visits', 'labs', 'id', 'id');
    rule.setTables({visits: {kinds: {visit_date: 'Date'}}, labs: {kinds: {lab_date: 'Date'}}});
    rule.setJoinRule(rule.steps[0].id, {shape: 'window', xCol: 'visit_date', yCol: 'lab_date', from: -7, to: 7});
    const rl = rule.disableMissing('visits', ['id']);
    const rr = new P.Pipeline();
    rr.addJoinKey('visits', 'labs', 'id', 'id');
    rr.setTables({visits: {kinds: {visit_date: 'Date'}}, labs: {kinds: {lab_date: 'Date'}}});
    rr.setJoinRule(rr.steps[0].id, {shape: 'window', xCol: 'visit_date', yCol: 'lab_date', from: -7, to: 7});
    const rrr = rr.disableMissing('labs', ['id']);

    const rec = new P.Pipeline();
    rec.add({kind:'recode', table:'t', col:'sex', map:[{from:'f', to:'F'}]});
    const rc = rec.disableMissing('t', ['id']);

    const lng = new P.Pipeline();
    lng.add({kind:'reshape', type:'pivot_longer', table:'t', cols:['sbp','dbp'], namesTo:'m', valuesTo:'v'});
    const rs = lng.disableMissing('t', ['id', 'sbp']);
    const wid = new P.Pipeline();
    wid.add({kind:'reshape', type:'pivot_wider', table:'t', namesFrom:'visit', valuesFrom:'sbp'});
    const rw = wid.disableMissing('t', ['id', 'visit']);

    const nocols = new P.Pipeline();
    nocols.add({kind:'filter', table:'t', conds:['gone > 1'], combine:'and'});
    const rn = nocols.disableMissing('t', ['id']);
    out = { rl: rl, rrr: rrr, rc: rc, rs: rs, rw: rw, rn: rn, nocols: nocols.steps[0].enabled };
  ")
  expect_equal(unlist(out$rl$missing), "visit_date")
  expect_equal(unlist(out$rrr$missing), "lab_date")
  expect_equal(unlist(out$rc$missing), "sex")
  expect_equal(unlist(out$rs$missing), "dbp")
  expect_equal(unlist(out$rw$missing), "sbp")
  expect_length(out$rn$disabled, 0)
  expect_true(out$nocols)
})

test_that("compose skips disabled steps and still parses", {
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    p.add({kind:'arrange', key:'a', table:'labs', cols:[{col:'id'}]});
    p.add({kind:'filter', table:'labs', conds:[P.condition('lab_dt', 'is_na', '', true)], condCols:['lab_dt'], combine:'and'});
    p.addJoinKey('visits', 'labs', 'id', 'pid');
    p.disableMissing('labs', ['id', 'val']);
    out = p.compose();
  ")
  expect_parses(out)
  expect_false(grepl("lab_dt", out, fixed = TRUE))
  expect_false(grepl("pid", out, fixed = TRUE))
})

# ---- the supp merge step (SUPP-- rows folded into the parent domain) -------------------------

# The check's JSON (plan included) for a parent and a SUPP table, as sv_supp_check() gives it.
supp_chk_json <- function(parent, supp, parent_name = "ae", supp_name = "suppae", rdomain = "AE") {
  chk <- sv_supp_check(parent, supp, parent_name, supp_name, rdomain = rdomain)
  if (!is.null(chk$error)) stop(chk$error)
  sv_supp_check_json(chk)
}

# supp_compose(), supp_run() and supp_stop() live in helper-cdisc.R (test-supp.R uses them too).

# The merge written by hand: one pivot per IDVAR level, joined on the converted key.
supp_hand_merge <- function(parent, supp, keys = c("STUDYID", "USUBJID"), idvar = "AESEQ",
                            convert = as.integer, labels = NULL) {
  skip_if_not_installed("tidyr")
  supp$IDVAR[is.na(supp$IDVAR)] <- ""
  out <- parent
  lv <- supp[supp$IDVAR == idvar, , drop = FALSE]
  if (nrow(lv)) {
    lv[[idvar]] <- convert(lv$IDVARVAL)
    lv <- lv[!is.na(lv[[idvar]]), , drop = FALSE]
    lv <- tidyr::pivot_wider(lv[c(keys, idvar, "QNAM", "QVAL")], names_from = QNAM, values_from = QVAL)
    out <- dplyr::left_join(out, lv, by = c(keys, idvar))
  }
  sj <- supp[supp$IDVAR == "", , drop = FALSE]
  if (nrow(sj)) {
    sj <- tidyr::pivot_wider(sj[c(keys, "QNAM", "QVAL")], names_from = QNAM, values_from = QVAL)
    out <- dplyr::left_join(out, sj, by = keys)
  }
  for (nm in names(labels)) attr(out[[nm]], "label") <- labels[[nm]]
  out
}

test_that("supp code equals hand merge", {
  skip_if_not_installed("tidyr")
  fx <- sv_cdisc_fixtures()
  code <- supp_compose(supp_chk_json(fx$ae, fx$suppae2))
  expect_parses(code)
  expect_match(code, 'suppae_q <- suppae %>%\n  dplyr::filter(RDOMAIN == "AE")', fixed = TRUE)
  expect_match(code, "suppae_aeseq <- tidyr::pivot_wider(suppae_aeseq, names_from = QNAM, values_from = QVAL)",
               fixed = TRUE)
  expect_match(code, 'suppae_labels <- c(AETRTEM = "Label AETRTEM", AESOC2 = "Label AESOC2")', fixed = TRUE)
  expect_match(code, 'ae %>%\n  dplyr::left_join(suppae_aeseq, by = c("STUDYID", "USUBJID", "AESEQ")) %>%\n',
               fixed = TRUE)
  got <- supp_run(code, ae = fx$ae, suppae = fx$suppae2)
  # written independently of the generator
  aeseq <- fx$suppae2 |>
    dplyr::filter(IDVAR == "AESEQ") |>
    dplyr::transmute(STUDYID, USUBJID, AESEQ = as.integer(IDVARVAL), QNAM, QVAL) |>
    tidyr::pivot_wider(names_from = QNAM, values_from = QVAL)
  subj <- fx$suppae2 |>
    dplyr::filter(IDVAR == "") |>
    dplyr::select(STUDYID, USUBJID, QNAM, QVAL) |>
    tidyr::pivot_wider(names_from = QNAM, values_from = QVAL)
  want <- fx$ae |>
    dplyr::left_join(aeseq, by = c("STUDYID", "USUBJID", "AESEQ")) |>
    dplyr::left_join(subj, by = c("STUDYID", "USUBJID"))
  attr(want$AETRTEM, "label") <- "Label AETRTEM"
  attr(want$AESOC2, "label") <- "Label AESOC2"
  expect_equal(got, want)
  expect_identical(attr(got$AETRTEM, "label"), "Label AETRTEM")
  expect_identical(got$AETRTEM, structure(c("Y", "Y", NA, NA), label = "Label AETRTEM"))
})

test_that("supp code with |>", {
  fx <- sv_cdisc_fixtures()
  code <- supp_compose(supp_chk_json(fx$ae, fx$suppae2), pipe = "|>")
  expect_parses(code)
  expect_false(grepl("%>%", code, fixed = TRUE))
  got <- supp_run(code, ae = fx$ae, suppae = fx$suppae2)
  want <- supp_hand_merge(fx$ae, fx$suppae2,
                          labels = c(AETRTEM = "Label AETRTEM", AESOC2 = "Label AESOC2"))
  expect_equal(got, want)
})

test_that("supp guards stop", {
  fx <- sv_cdisc_fixtures()
  # a new IDVAR level after the plan was made
  code <- supp_compose(supp_chk_json(fx$ae, fx$suppae2))
  extra <- rbind(fx$suppae2, transform(fx$suppae2[1, ], IDVAR = "AEGRPID", IDVARVAL = "G1"))
  expect_identical(supp_stop(code, ae = fx$ae, suppae = extra),
                   "suppae has IDVAR values this merge does not handle: AEGRPID. Refresh the merge step.")
  # a QNAM that is a parent column
  code <- supp_compose(supp_chk_json(fx$ae, fx$supp_clash))
  expect_parses(code)
  expect_identical(supp_stop(code, ae = fx$ae, suppae = fx$supp_clash),
                   "suppae QNAMs clash with ae columns: AESEV")
  # a QNAM at two IDVAR levels
  code <- supp_compose(supp_chk_json(fx$ae, fx$supp_two_level))
  expect_parses(code)
  expect_identical(supp_stop(code, ae = fx$ae, suppae = fx$supp_two_level),
                   "suppae QNAMs are at two levels: AETRTEM")
  # "01" and "1" are one record once converted
  code <- supp_compose(supp_chk_json(fx$ae, fx$supp_repeat))
  expect_parses(code)
  expect_identical(supp_stop(code, ae = fx$ae, suppae = fx$supp_repeat),
                   "suppae repeats a QNAM for 1 record(s), first: SV-001-001 AESEQ 1 AETRTEM")
  # the subject level has its own repeat guard
  code <- supp_compose(supp_chk_json(fx$ae, fx$suppae2))
  twice <- rbind(fx$suppae2, fx$suppae2[3, ])
  expect_identical(supp_stop(code, ae = fx$ae, suppae = twice),
                   "suppae repeats a QNAM for 1 record(s), first: SV-001-001 AESOC2")
  # a level the plan does not have is unhandled too, and named
  code <- supp_compose(supp_chk_json(fx$ae, fx$suppae))
  expect_identical(supp_stop(code, ae = fx$ae, suppae = fx$suppae2),
                   "suppae has IDVAR values this merge does not handle: (subject level). Refresh the merge step.")
})

test_that("supp code on a double key converts IDVARVAL like the check", {
  ae <- data.frame(STUDYID = "S1", USUBJID = c("P1", "P1", "P2"), AESEQ = c(1, 2, 1),
                   AETERM = c("HEAD", "NAUS", "RASH"), stringsAsFactors = FALSE)
  sr <- function(u, v, q, val) {
    data.frame(STUDYID = "S1", RDOMAIN = "AE", USUBJID = u, IDVAR = "AESEQ", IDVARVAL = v, QNAM = q,
               QLABEL = if (q == "AETRTEM") "Treatment Emergent" else "Other Site", QVAL = val,
               stringsAsFactors = FALSE)
  }
  # "1.0" and " 1 " both convert to 1; "x" does not and is dropped (bad_idvarval)
  suppae <- rbind(sr("P1", "1.0", "AETRTEM", "Y"), sr("P1", " 1 ", "AESOSP", "LEFT ARM"),
                  sr("P2", " 1 ", "AETRTEM", "N"), sr("P1", "x", "AETRTEM", "Q"))
  chk <- sv_supp_check(ae, suppae, "ae", "suppae", rdomain = "AE")
  expect_identical(chk$plan$idvars[[1]]$type, "double")
  expect_identical(chk$bad_idvarval$n, 1L)
  expect_identical(chk$n_matched, 3L)
  code <- supp_compose(sv_supp_check_json(chk))
  expect_parses(code)
  expect_match(code, "as.numeric(dplyr::if_else(grepl(", fixed = TRUE)
  got <- supp_run(code, ae = ae, suppae = suppae)
  expect_identical(got$AESEQ, c(1, 2, 1))
  expect_identical(as.vector(got$AETRTEM), c("Y", NA, "N"))
  expect_identical(as.vector(got$AESOSP), c("LEFT ARM", NA, NA))
  expect_identical(attr(got$AETRTEM, "label"), "Treatment Emergent")
  expect_identical(attr(got$AESOSP, "label"), "Other Site")
  expect_identical(nrow(got), 3L)
  want <- supp_hand_merge(ae, suppae, convert = function(x) suppressWarnings(as.numeric(x)),
                          labels = c(AETRTEM = "Treatment Emergent", AESOSP = "Other Site"))
  expect_equal(got, want)
})

test_that("supp merge without STUDYID, without RDOMAIN, on a character key", {
  fx <- sv_cdisc_fixtures()
  # no STUDYID: USUBJID alone
  code <- supp_compose(supp_chk_json(fx$ae_nostudy, fx$suppae_nostudy))
  expect_parses(code)
  expect_match(code, 'by = c("USUBJID", "AESEQ")', fixed = TRUE)
  expect_false(grepl("STUDYID", code, fixed = TRUE))
  got <- supp_run(code, ae = fx$ae_nostudy, suppae = fx$suppae_nostudy)
  want <- supp_hand_merge(fx$ae_nostudy, fx$suppae_nostudy, keys = "USUBJID",
                          labels = c(AETRTEM = "Treatment Emergent"))
  expect_equal(got, want)
  # no RDOMAIN column: no filter
  nord <- fx$suppae2[, setdiff(names(fx$suppae2), "RDOMAIN")]
  code <- supp_compose(supp_chk_json(fx$ae, nord))
  expect_parses(code)
  expect_false(grepl("RDOMAIN", code, fixed = TRUE))
  got <- supp_run(code, ae = fx$ae, suppae = nord)
  expect_equal(got, supp_hand_merge(fx$ae, nord,
                                    labels = c(AETRTEM = "Label AETRTEM", AESOC2 = "Label AESOC2")))
  # a character key is used as it is
  code <- supp_compose(supp_chk_json(fx$ae_grp, fx$suppae_grp))
  expect_parses(code)
  expect_match(code, "AEGRPID = IDVARVAL", fixed = TRUE)
  got <- supp_run(code, ae = fx$ae_grp, suppae = fx$suppae_grp)
  expect_equal(got, supp_hand_merge(fx$ae_grp, fx$suppae_grp, idvar = "AEGRPID", convert = identity,
                                    labels = c(AEGRPQ = "Label AEGRPQ")))
})

test_that("supp merge: other RDOMAIN rows are dropped, bad IDVARVAL rows join nothing", {
  fx <- sv_cdisc_fixtures()
  code <- supp_compose(supp_chk_json(fx$ae, fx$suppqual, supp_name = "suppqual"), supp = "suppqual")
  expect_parses(code)
  got <- supp_run(code, ae = fx$ae, suppqual = fx$suppqual)
  expect_equal(got, supp_hand_merge(fx$ae, fx$suppqual[fx$suppqual$RDOMAIN == "AE", ],
                                    labels = c(AETRTEM = "Label AETRTEM")))
  expect_false("CMPRESP" %in% names(got))
  # "x" and "1.5" on an integer key do not convert; they are dropped, not joined as NA
  code <- supp_compose(supp_chk_json(fx$ae, fx$supp_bad))
  got <- supp_run(code, ae = fx$ae, suppae = fx$supp_bad)
  expect_identical(nrow(got), nrow(fx$ae))
  expect_true(all(is.na(got$AETRTEM)))
})

test_that("supp merge: the SUPP card's own steps come first", {
  fx <- sv_cdisc_fixtures()
  code <- supp_compose(supp_chk_json(fx$ae, fx$suppae2), before =
    "p.add({kind:'filter', table:'suppae', conds:[P.condition('USUBJID', 'not_equals', 'SV-001-002', false)],
            condCols:['USUBJID'], combine:'and'});")
  expect_parses(code)
  expect_match(code, 'suppae_prep <- suppae %>%\n  dplyr::filter(USUBJID != "SV-001-002")', fixed = TRUE)
  expect_match(code, "suppae_q <- suppae_prep %>%", fixed = TRUE)
  expect_lt(regexpr("suppae_prep <-", code), regexpr("suppae_q <-", code))
  got <- supp_run(code, ae = fx$ae, suppae = fx$suppae2)
  kept <- fx$suppae2[fx$suppae2$USUBJID != "SV-001-002", ]
  expect_equal(got, supp_hand_merge(fx$ae, kept,
                                    labels = c(AETRTEM = "Label AETRTEM", AESOC2 = "Label AESOC2")))
})

test_that("supp merge on a lazy parent equals the in-memory result", {
  skip_unless_lazy_stack()
  fx <- sv_cdisc_fixtures()
  chk <- supp_chk_json(fx$ae, fx$suppae2)
  labels <- c(AETRTEM = "Label AETRTEM", AESOC2 = "Label AESOC2")
  want <- supp_hand_merge(fx$ae, fx$suppae2, labels = labels)
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "ae", fx$ae)
  DBI::dbWriteTable(con, "suppae_db", fx$suppae2)
  cases <- list(
    duckdb = list(meta = '{"ae": {"lazy": "duckdb", "codeRef": "dplyr::tbl(con, \\"ae\\")"}}',
                  ae = NULL, supp = fx$suppae2, pattern = "copy = TRUE", n = 1L),
    arrow = list(meta = '{"ae": {"lazy": "arrow", "codeRef": "ae"}}',
                 ae = arrow::arrow_table(fx$ae), supp = fx$suppae2,
                 pattern = "dplyr::left_join(suppae_aeseq, by", n = 1L),
    lazy_supp = list(meta = '{"suppae": {"lazy": "arrow", "codeRef": "suppae"}}',
                     ae = fx$ae, supp = arrow::arrow_table(fx$suppae2),
                     pattern = "dplyr::collect() %>%\n  dplyr::mutate(IDVAR", n = 1L),
    both = list(meta = '{"ae": {"lazy": "duckdb", "codeRef": "dplyr::tbl(con, \\"ae\\")"},
                         "suppae": {"lazy": "duckdb", "codeRef": "dplyr::tbl(con, \\"suppae_db\\")"}}',
                ae = NULL, supp = NULL, pattern = "copy = TRUE", n = 2L))
  for (nm in names(cases)) {
    cs <- cases[[nm]]
    code <- supp_compose(chk, meta = cs$meta)
    expect_parses(code, nm)
    expect_match(code, cs$pattern, fixed = TRUE, info = nm)
    expect_equal(n_collect(code), cs$n, info = nm)
    args <- list(code = code, con = con)
    if (!is.null(cs$ae)) args$ae <- cs$ae
    if (!is.null(cs$supp)) args$suppae <- cs$supp
    got <- tryCatch(do.call(supp_run, args), error = function(e) {
      fail(paste0(nm, ": ", conditionMessage(e), "\n", code)); NULL
    })
    if (is.null(got)) next
    for (lab in names(labels)) expect_identical(attr(got[[lab]], "label"), labels[[lab]], info = nm)
    expect_same_rows(got, want, info = nm)
  }
  # a lazy parent's chain prepared for another chain stays lazy and gets no labels
  code <- supp_compose(chk, meta = cases$duckdb$meta,
                       after = "p.addJoinKey('dm', 'ae', 'USUBJID', 'USUBJID');")
  expect_parses(code)
  expect_match(code, "ae_prep <- dplyr::tbl(con, \"ae\") %>%", fixed = TRUE)
  expect_false(grepl("suppae_labels", code, fixed = TRUE))
})

test_that("supp merge on an arrow parent with an int64 key joins on the parent's type", {
  skip_if_not_installed("arrow")
  skip_if_not_installed("tidyr")
  fx <- sv_cdisc_fixtures()
  meta <- '{"ae": {"lazy": "arrow", "codeRef": "ae"}}'
  labels <- c(AETRTEM = "Label AETRTEM", AESOC2 = "Label AESOC2")
  int64_ae <- function(df) {
    sch <- arrow::schema(lapply(df, function(x) if (is.character(x)) arrow::utf8() else arrow::int64()))
    arrow::Table$create(df, schema = sch)
  }
  # an integer key (as.integer gives int32) and a parquet-style int64 parent
  ae64 <- int64_ae(fx$ae)
  expect_identical(ae64$schema[["AESEQ"]]$type$ToString(), "int64")
  code <- supp_compose(supp_chk_json(fx$ae, fx$suppae2), meta = meta)
  expect_parses(code)
  got <- supp_run(code, ae = ae64, suppae = fx$suppae2)
  want <- supp_hand_merge(fx$ae, fx$suppae2, labels = labels)
  expect_same_rows(got, want)
  # a double key (plan type "double") on an int64 parent; "1.5" joins nothing
  ae_dbl <- fx$ae
  ae_dbl$AESEQ <- as.numeric(ae_dbl$AESEQ)
  supp_dbl <- rbind(fx$suppae2, transform(fx$suppae2[1, ], IDVARVAL = "1.5", QNAM = "AEXTRA"))
  chk <- sv_supp_check(ae_dbl, supp_dbl, "ae", "suppae", rdomain = "AE")
  expect_identical(chk$plan$idvars[[1]]$type, "double")
  code <- supp_compose(sv_supp_check_json(chk), meta = meta)
  expect_parses(code)
  got <- supp_run(code, ae = ae64, suppae = supp_dbl)
  want <- supp_hand_merge(fx$ae, supp_dbl, convert = function(x) suppressWarnings(as.numeric(x)))
  want$AESEQ <- as.integer(want$AESEQ)
  got[] <- lapply(got, function(x) { attr(x, "label") <- NULL; x })
  expect_same_rows(got, want)
  expect_true(all(is.na(got$AEXTRA)))
  # an in-memory or duckdb parent's code is unchanged: no cast
  plain <- supp_compose(supp_chk_json(fx$ae, fx$suppae2))
  expect_false(grepl("as_arrow_table", plain, fixed = TRUE))
})

test_that("non-finite double IDVARVAL (1e999, -1e999) in the generated code is dropped like the check, on arrow int64, duckdb and memory", {
  skip_if_not_installed("arrow")
  skip_if_not_installed("tidyr")
  fx <- sv_cdisc_fixtures()
  ae_dbl <- fx$ae
  ae_dbl$AESEQ <- as.numeric(ae_dbl$AESEQ)
  supp_x <- rbind(fx$suppae2,
                  transform(fx$suppae2[1, ], IDVARVAL = "1e999", QNAM = "AEINF"),
                  transform(fx$suppae2[1, ], IDVARVAL = "-1e999", QNAM = "AENEG"),
                  transform(fx$suppae2[1, ], IDVARVAL = "NaN", QNAM = "AENAN"))
  chk <- sv_supp_check(ae_dbl, supp_x, "ae", "suppae", rdomain = "AE")
  expect_identical(chk$bad_idvarval$n, 3L)
  expect_identical(chk$n_orphan, 0L)
  sch <- arrow::schema(lapply(ae_dbl, function(x) if (is.character(x)) arrow::utf8() else arrow::int64()))
  ae64 <- arrow::Table$create(ae_dbl, schema = sch)
  conv <- function(x) suppressWarnings(as.numeric(x))
  want <- supp_hand_merge(fx$ae, supp_x[!supp_x$QNAM %in% c("AEINF", "AENEG", "AENAN"), ], convert = conv)
  want$AESEQ <- as.integer(want$AESEQ)
  clean <- function(d) { d <- as.data.frame(d); d[] <- lapply(d, function(x) { attr(x, "label") <- NULL; x }); d }
  # arrow int64 parent: used to stop in the cast ("1e999" -> Inf -> int64)
  code <- supp_compose(sv_supp_check_json(chk), meta = '{"ae": {"lazy": "arrow", "codeRef": "ae"}}')
  expect_parses(code)
  got <- supp_run(code, ae = ae64, suppae = supp_x)
  got <- clean(got)
  expect_false(any(c("AEINF", "AENEG", "AENAN") %in% names(got)))
  # Arrow's hash join does not keep row order
  expect_same_rows(got[names(want)], clean(want)[names(want)])
  # in-memory parent
  code <- supp_compose(sv_supp_check_json(chk))
  got <- clean(supp_run(code, ae = ae_dbl, suppae = supp_x))
  expect_false(any(c("AEINF", "AENEG", "AENAN") %in% names(got)))
  want_dbl <- want
  want_dbl$AESEQ <- as.numeric(want_dbl$AESEQ)
  expect_same_rows(got[names(want)], clean(want_dbl)[names(want)])
  # duckdb parent
  skip_unless_lazy_stack()
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "ae", ae_dbl)
  code <- supp_compose(sv_supp_check_json(chk), meta = '{"ae": {"lazy": "duckdb", "codeRef": "dplyr::tbl(con, \\"ae\\")"}}')
  expect_parses(code)
  got <- clean(dplyr::collect(supp_run(code, con = con, suppae = supp_x)))
  expect_false(any(c("AEINF", "AENEG", "AENAN") %in% names(got)))
  expect_same_rows(got[names(want)], clean(want_dbl)[names(want)])
})

test_that("the generated code converts IDVARVAL as the check does: ASCII whitespace only, nothing past 1e308", {
  skip_if_not_installed("tidyr")
  fx <- sv_cdisc_fixtures()
  base <- fx$suppae2[1, ]
  vals <- c(W_TAB = "\t1", W_VT = "\v1", W_FFCR = "\f1\r", W_SP = " 1 ",
            B_NBSP = " 1", B_NBSP2 = "1 ", B_LS = " 1", B_BOM = "﻿1", B_IDSP = "　1")
  big <- c(B_MAX = "1.7976931348623158e308", B_15 = "1.5e308")
  mk <- function(v) {
    s <- base[rep(1, length(v)), ]
    s$IDVARVAL <- unname(v)
    s$QNAM <- names(v)
    s
  }
  ae_dbl <- fx$ae
  ae_dbl$AESEQ <- as.numeric(ae_dbl$AESEQ)
  for (case in list(list(parent = fx$ae, s = mk(vals)), list(parent = ae_dbl, s = mk(c(vals, big))))) {
    chk <- sv_supp_check(case$parent, case$s, "ae", "suppae", rdomain = "AE")
    good <- grep("^W_", case$s$QNAM, value = TRUE)
    expect_identical(chk$bad_idvarval$n, sum(!grepl("^W_", case$s$QNAM)))
    expect_identical(chk$n_matched, length(good))
    code <- supp_compose(sv_supp_check_json(chk))
    expect_parses(code)
    got <- supp_run(code, ae = case$parent, suppae = case$s)
    expect_setequal(intersect(names(got), case$s$QNAM), good)
    expect_true(all(got[got$USUBJID == base$USUBJID & got$AESEQ == 1, good] == base$QVAL))
  }
})

test_that("an NA QNAM is merged as a column named NA, and the code parses", {
  skip_if_not_installed("tidyr")
  fx <- sv_cdisc_fixtures()
  s <- fx$suppae2
  s$QNAM[2] <- NA
  chk <- sv_supp_check(fx$ae, s, "ae", "suppae", rdomain = "AE")
  code <- supp_compose(sv_supp_check_json(chk))
  expect_parses(code)
  got <- supp_run(code, ae = fx$ae, suppae = s)
  expect_true("NA" %in% names(got))
  expect_identical(got[["NA"]][2], "Y")
})

test_that("an NA QNAM and a QNAM \"NA\" are one name to the code guards, as to the check", {
  skip_if_not_installed("tidyr")
  fx <- sv_cdisc_fixtures()
  s <- fx$suppae2
  s$QNAM[2] <- NA
  code <- supp_compose(sv_supp_check_json(sv_supp_check(fx$ae, s, "ae", "suppae", rdomain = "AE")))
  # the same record gets QNAM "NA" too: one repeated QNAM
  s_rep <- rbind(s, transform(s[2, ], QNAM = "NA"))
  expect_identical(sv_supp_check(fx$ae, s_rep, "ae", "suppae", rdomain = "AE")$status, "error")
  expect_match(supp_stop(code, ae = fx$ae, suppae = s_rep), "suppae repeats a QNAM for 1 record(s)", fixed = TRUE)
  # "NA" at the subject level as well: one QNAM at two levels
  s_lv <- rbind(s, transform(s[4, ], QNAM = "NA"))
  expect_identical(sv_supp_check(fx$ae, s_lv, "ae", "suppae", rdomain = "AE")$status, "error")
  expect_identical(supp_stop(code, ae = fx$ae, suppae = s_lv), "suppae QNAMs are at two levels: NA")
  # a parent column named NA clashes with the NA QNAM
  ae_na <- fx$ae
  ae_na[["NA"]] <- 1
  expect_identical(supp_stop(code, ae = ae_na, suppae = s), "suppae QNAMs clash with ae columns: NA")
})

test_that("supp merge with NA keys: duckdb and arrow match NA to NA, as the check and memory do", {
  skip_unless_lazy_stack()
  fx <- sv_cdisc_fixtures()
  ae <- fx$ae
  ae$USUBJID[2] <- NA
  s <- fx$suppae2
  s$USUBJID[c(2, 4)] <- NA
  chk <- supp_chk_json(ae, s)
  expect_identical(sv_supp_check(ae, s, "ae", "suppae", rdomain = "AE")$n_orphan, 0L)
  code <- supp_compose(chk)
  want <- supp_run(code, ae = ae, suppae = s)
  expect_false(all(is.na(want$AETRTEM[2])))   # the NA record did match in memory
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "ae", ae)
  cases <- list(
    duckdb = list(meta = '{"ae": {"lazy": "duckdb", "codeRef": "dplyr::tbl(con, \\"ae\\")"}}', ae = NULL),
    arrow = list(meta = '{"ae": {"lazy": "arrow", "codeRef": "ae"}}', ae = arrow::arrow_table(ae)))
  for (nm in names(cases)) {
    cs <- cases[[nm]]
    code <- supp_compose(chk, meta = cs$meta)
    expect_parses(code, nm)
    args <- list(code = code, con = con, suppae = s)
    if (!is.null(cs$ae)) args$ae <- cs$ae
    got <- tryCatch(do.call(supp_run, args), error = function(e) {
      fail(paste0(nm, ": ", conditionMessage(e))); NULL
    })
    if (is.null(got)) next
    expect_same_rows(got, want, info = nm)
  }
})

test_that("supp merge on an arrow float32 key matches what the check counts (no rounding to the parent's type)", {
  skip_if_not_installed("arrow")
  skip_if_not_installed("tidyr")
  fx <- sv_cdisc_fixtures()
  ae <- data.frame(STUDYID = "SV-001", USUBJID = paste0("U", 1:4), AESEQ = c(0.1, 0.5, 16777217, 2.25),
                   stringsAsFactors = FALSE)
  s <- fx$suppae[rep(1, 4), ]
  s$USUBJID <- ae$USUBJID
  s$IDVARVAL <- c("0.1", "0.5", "16777217", "2.25")
  s$QNAM <- "Q"
  f32 <- arrow::Table$create(ae, schema = arrow::schema(STUDYID = arrow::utf8(), USUBJID = arrow::utf8(),
                                                       AESEQ = arrow::float32()))
  # the check sees the float32 values as doubles: 0.1 and 16777217 are not in the parent
  chk <- sv_lazy_supp_check(f32, s, "ae", "suppae", rdomain = "AE")
  expect_identical(c(chk$n_matched, chk$n_orphan), c(2L, 2L))
  code <- supp_compose(sv_supp_check_json(chk), meta = '{"ae": {"lazy": "arrow", "codeRef": "ae"}}')
  expect_parses(code)
  got <- as.data.frame(supp_run(code, ae = f32, suppae = s))
  expect_identical(got$Q[order(got$USUBJID)], c(NA, "Y", NA, "Y")[c(1, 2, 3, 4)])
})

test_that("supp merge on a narrow arrow key type drops keys the type cannot hold, as the check does", {
  skip_if_not_installed("arrow")
  skip_if_not_installed("tidyr")
  fx <- sv_cdisc_fixtures()
  # each key either matches exactly or is one the parent type cannot hold: the check calls it an
  # orphan (or bad), so the code must merge nothing onto it and must not stop in the cast
  cases <- list(
    int8 = list(ty = arrow::int8(), seq = c(1, 2, 3), vals = c("1", "300", "3"), q = c("Y", NA, "Y")),
    uint8 = list(ty = arrow::uint8(), seq = c(1, 2), vals = c("1", "-1"), q = c("Y", NA)),
    int16 = list(ty = arrow::int16(), seq = c(1, 2), vals = c("1", "70000"), q = c("Y", NA)),
    int64 = list(ty = arrow::int64(), seq = c(1, 2, 3, 4), vals = c("1", "1e19", "-1e19", "9.3e18"),
                 q = c("Y", NA, NA, NA)),
    # a decimal cast rounds: 0.125 -> 0.12 and 1.004 -> 1.00 would land on the parent records
    decimal = list(ty = arrow::decimal128(10, 2), seq = c(0.12, 1, 2.5, 3), vals = c("0.125", "1.004", "2.5", "1e19"),
                   q = c(NA, NA, "Y", NA)))
  for (nm in names(cases)) {
    cs <- cases[[nm]]
    n <- length(cs$seq)
    ae <- data.frame(STUDYID = "SV-001", USUBJID = paste0("U", seq_len(n)), AESEQ = cs$seq,
                     stringsAsFactors = FALSE)
    s <- fx$suppae[rep(1, n), ]
    s$USUBJID <- ae$USUBJID
    s$IDVARVAL <- cs$vals
    s$QNAM <- "Q"
    tbl <- arrow::Table$create(ae, schema = arrow::schema(STUDYID = arrow::utf8(), USUBJID = arrow::utf8(),
                                                         AESEQ = cs$ty))
    chk <- sv_lazy_supp_check(tbl, s, "ae", "suppae", rdomain = "AE")
    expect_identical(chk$n_matched, sum(!is.na(cs$q)), info = nm)
    code <- supp_compose(sv_supp_check_json(chk), meta = '{"ae": {"lazy": "arrow", "codeRef": "ae"}}')
    expect_parses(code, nm)
    got <- tryCatch(as.data.frame(supp_run(code, ae = tbl, suppae = s)), error = function(e) {
      fail(paste0(nm, ": ", conditionMessage(e))); NULL
    })
    if (is.null(got)) next
    expect_identical(got$Q[order(got$USUBJID)], cs$q, info = nm)
  }
})

test_that("supp clash guard reads an arrow query's columns", {
  skip_if_not_installed("arrow")
  skip_if_not_installed("tidyr")
  fx <- sv_cdisc_fixtures()
  code <- supp_compose(supp_chk_json(fx$ae, fx$supp_clash),
                       meta = '{"ae": {"lazy": "arrow", "codeRef": "ae"}}')
  expect_parses(code)
  q <- dplyr::filter(arrow::arrow_table(fx$ae), AESEQ > 0)
  expect_identical(supp_stop(code, ae = q, suppae = fx$supp_clash),
                   "suppae QNAMs clash with ae columns: AESEV")
})

test_that("odd QNAM and QLABEL parse", {
  fx <- sv_cdisc_fixtures()
  odd <- fx$suppae
  odd$QNAM <- "AE TRT"
  odd$QLABEL <- 'He said "x" \\ y'
  code <- supp_compose(supp_chk_json(fx$ae, odd))
  expect_parses(code)
  got <- supp_run(code, ae = fx$ae, suppae = odd)
  expect_identical(attr(got$`AE TRT`, "label"), 'He said "x" \\ y')
  expect_equal(got, supp_hand_merge(fx$ae, odd, labels = c(`AE TRT` = 'He said "x" \\ y')))
  # a supp card name that is not syntactic goes through ident()
  code <- supp_compose(supp_chk_json(fx$ae, odd, supp_name = "supp ae"), supp = "supp ae")
  expect_parses(code)
  expect_match(code, "`supp ae_q` <- `supp ae` %>%", fixed = TRUE)
  env_args <- list(code = code, ae = fx$ae)
  env_args[["supp ae"]] <- odd
  expect_identical(attr(do.call(supp_run, env_args)$`AE TRT`, "label"), 'He said "x" \\ y')
})

test_that("factor keys run", {
  fx <- sv_cdisc_fixtures()
  ae_f <- fx$ae
  ae_f$STUDYID <- factor(ae_f$STUDYID)
  ae_f$USUBJID <- factor(ae_f$USUBJID)
  code <- supp_compose(supp_chk_json(ae_f, fx$suppae2))
  expect_parses(code)
  got <- supp_run(code, ae = ae_f, suppae = fx$suppae2)
  want <- supp_hand_merge(ae_f, fx$suppae2,
                          labels = c(AETRTEM = "Label AETRTEM", AESOC2 = "Label AESOC2"))
  expect_equal(got, want)
  expect_identical(got$AETRTEM[1:2], c("Y", "Y"))
})

test_that("supp merge without labels writes no labels", {
  fx <- sv_cdisc_fixtures()
  nolab <- fx$suppae[, setdiff(names(fx$suppae), "QLABEL")]
  code <- supp_compose(supp_chk_json(fx$ae, nolab))
  expect_parses(code)
  expect_false(grepl("labels", code, fixed = TRUE))
  got <- supp_run(code, ae = fx$ae, suppae = nolab)
  expect_equal(got, supp_hand_merge(fx$ae, nolab))
})

test_that("supp step: describe, disableMissing and the parent's columns", {
  fx <- sv_cdisc_fixtures()
  chk <- supp_chk_json(fx$ae, fx$suppae2)
  out <- run_pipeline_js(sprintf("
    const chk = %s;
    const mk = () => { const p = new P.Pipeline(); p.add(P.suppStep('ae', 'suppae', 'AE', chk.plan)); return p; };
    const aeCols = ['STUDYID', 'DOMAIN', 'USUBJID', 'AESEQ', 'AETERM', 'AEDECOD', 'AESEV', 'AESTDTC'];
    const gone = mk();
    const rg = gone.disableMissing('suppae', null);
    const nokey = mk();
    const rk = nokey.disableMissing('ae', aeCols.filter(c => c !== 'AESEQ'));
    const later = mk();
    later.add({kind:'arrange', table:'ae', cols:[{col:'AETRTEM'}, {col:'AESOC2'}]});
    later.add({kind:'filter', table:'ae', conds:[P.condition('AETRTEM', 'equals', 'Y', false)],
               condCols:['AETRTEM'], combine:'and'});
    const rl = later.disableMissing('ae', aeCols);
    const keep = mk();
    const rs = keep.disableMissing('suppae', ['STUDYID', 'RDOMAIN', 'USUBJID', 'IDVAR', 'IDVARVAL', 'QNAM', 'QLABEL', 'QVAL']);
    const noq = mk();
    const rq = noq.disableMissing('suppae', ['STUDYID', 'RDOMAIN', 'USUBJID', 'IDVAR', 'IDVARVAL', 'QVAL']);
    const s = gone.steps[0];
    out = { desc: P.describe(s), descP: gone.describe(s), key: s.key,
            rg: rg, gone: gone.steps[0].enabled, rk: rk, nokey: nokey.steps[0].enabled,
            rl: rl, later: later.steps.map(x => x.enabled), rs: rs, keep: keep.steps[0].enabled,
            rq: rq, noq: noq.steps[0].enabled, one: P.describe(P.suppStep('ae', 'suppae', 'AE',
              { keys: ['USUBJID'], idvars: [{ idvar: 'AESEQ', type: 'integer' }],
                qnams: [{ qnam: 'A', label: '', idvar: 'AESEQ' }], rdomain_col: true })),
            strict: (() => { const p = mk(); p.addJoinKey('ae', 'dm', 'USUBJID', 'USUBJID');
                             return p.strictApplies(p.steps[1]).ok; })(),
            lazy: (() => { const p = mk(); p.setTables({ suppae: { lazy: 'arrow', codeRef: 'suppae' } });
                           return p.hasLazy(); })() };
  ", chk))
  expect_identical(out$desc, "merge SUPPAE (2 QNAMs on AESEQ and subject)")
  expect_identical(out$descP, out$desc)
  expect_identical(out$one, "merge SUPPAE (1 QNAMs on AESEQ)")
  expect_identical(out$key, '["supp","ae","suppae"]')
  expect_false(out$gone)
  expect_length(out$rg$disabled, 1)
  expect_false(out$nokey)
  expect_equal(unlist(out$rk$missing), "AESEQ")
  # the QNAM columns are known after the merge
  expect_equal(unlist(out$later), c(TRUE, TRUE, TRUE))
  expect_length(out$rl$disabled, 0)
  expect_true(out$keep)
  expect_false(out$noq)
  expect_equal(unlist(out$rq$missing), "QNAM")
  # not row-changing: a later join can still be Strict
  expect_true(out$strict)
  expect_true(out$lazy)
})

test_that("supp step state round trip", {
  fx <- sv_cdisc_fixtures()
  chk <- supp_chk_json(fx$ae, fx$suppae2)
  chk1 <- supp_chk_json(fx$ae, fx$suppae)
  first <- run_pipeline_js(sprintf("
    const p = new P.Pipeline();
    p.add(P.suppStep('ae', 'suppae', 'AE', (%s).plan), 'merge');
    out = { state: JSON.stringify({ version: '0.3.0', pipeline: { steps: p.toJSON().steps, pipe: p.pipe } }),
            code: p.compose() };
  ", chk))
  # through R's state reader and writer, as a saved workspace goes
  st <- sv_state_from_json(first$state)
  back <- sv_state_json(st)
  out <- run_pipeline_js(sprintf("
    const st = %s;
    const q = new P.Pipeline();
    q.load(st.pipeline);
    const code = q.compose();
    // plain table meta (cards without CDISC tags, cdisc = FALSE): the step carries its plan
    const bare = new P.Pipeline();
    bare.setTables({ ae: { lazy: null, codeRef: 'ae' }, suppae: { lazy: null, codeRef: 'suppae' } });
    bare.load(JSON.parse(JSON.stringify(st.pipeline)));
    const n = q.undoStack.length;
    q.add(P.suppStep('ae', 'suppae', 'AE', (%s).plan), 'merge');
    out = { code: code, bare: bare.compose(), n: q.steps.length, undo: q.undoStack.length - n,
            qnams: q.steps[0].qnams.map(x => x.qnam), kind: q.steps[0].kind };
  ", back, chk1))
  expect_identical(out$code, first$code)
  expect_identical(out$bare, first$code)
  # re-adding with the same key replaces the step, one undo step
  expect_equal(out$n, 1)
  expect_equal(out$undo, 1)
  expect_equal(unlist(out$qnams), "AETRTEM")
  expect_identical(out$kind, "supp")
})

# ---- the pharmaverse code style (E1): combine_supp() for an eligible merge ----

cs_field_js <- function(ok = TRUE, rdomain = FALSE, idvar_na = FALSE, reason = NULL) {
  jsonlite::toJSON(list(ok = ok, reason = reason, prep = list(rdomain = rdomain, idvar_na = idvar_na)),
                   auto_unbox = TRUE, null = "null")
}

test_that("pharmaverse code parses with and without each prep line, %>% and |>", {
  fx <- sv_cdisc_fixtures()
  chk <- supp_chk_json(fx$cs_ok[[1]], fx$cs_ok[[2]])
  for (pipe in c("%>%", "|>")) {
    for (rd in c(FALSE, TRUE)) {
      for (na in c(FALSE, TRUE)) {
        info <- paste(pipe, rd, na)
        code <- supp_compose(chk, pipe = pipe, style = "pharmaverse",
                             combine = cs_field_js(rdomain = rd, idvar_na = na))
        expect_parses(code, info)
        expect_match(code, "metatools::combine_supp\\(", info = info)
        expect_no_match(code, "_labels", info = info)
        expect_no_match(code, "pivot_wider|left_join", info = info)
        expect_identical(grepl('dplyr::filter(RDOMAIN == "AE")', code, fixed = TRUE), rd, info = info)
        expect_identical(grepl('dplyr::mutate(IDVAR = dplyr::na_if(trimws(IDVAR), ""))', code, fixed = TRUE),
                         na, info = info)
        # no prep line, no SUPP chain: no suppae_q, the guards and the call read suppae
        expect_identical(grepl("suppae_q", code, fixed = TRUE), rd || na, info = info)
        call <- if (rd || na) "metatools::combine_supp(suppae_q)" else "metatools::combine_supp(suppae)"
        expect_match(code, paste0("ae ", pipe, "\n  ", call), fixed = TRUE, info = info)
        expect_identical(grepl("%>%", code, fixed = TRUE), pipe == "%>%", info = info)
        # the text-match guard on the numeric AESEQ level, scipen-free by number
        expect_match(code, 'sprintf("%.17g", ', fixed = TRUE, info = info)
        expect_match(code, "stringr::str_trim(as.character(", fixed = TRUE, info = info)
        expect_match(code, "as a number but not as text in combine_supp(); use the dplyr code style for this merge",
                     fixed = TRUE, info = info)
      }
    }
  }
  expect_match(code, 'suppae_q <- suppae |>\n  dplyr::filter(RDOMAIN == "AE") |>\n  dplyr::mutate(IDVAR = dplyr::na_if(trimws(IDVAR), ""))',
               fixed = TRUE)
  # a character level writes the trim guard and the DOMAIN guard, not the by-number guard
  code <- supp_compose(supp_chk_json(fx$cs_chr[[1]], fx$cs_chr[[2]]), style = "pharmaverse",
                       combine = cs_field_js())
  expect_parses(code)
  expect_no_match(code, "as a number but not as text", fixed = TRUE)
  expect_match(code, "only when trimmed, as in combine_supp(); use the dplyr code style for this merge", fixed = TRUE)
  expect_match(code, " does not match RDOMAIN ", fixed = TRUE)
  expect_match(code, "metatools::combine_supp(suppae)", fixed = TRUE)
})

test_that("dplyr style, a not-ok field, a missing field, or drift compose the 0.7.0 code", {
  fx <- sv_cdisc_fixtures()
  chk <- supp_chk_json(fx$cs_ok[[1]], fx$cs_ok[[2]])
  mut <- "p.add({kind:'mutate', table:'ae', name:'X', expr:'1'});"
  for (pipe in c("%>%", "|>")) {
    base <- supp_compose(chk, pipe = pipe, style = NULL)
    expect_match(base, "suppae_labels <-", fixed = TRUE)
    ok <- cs_field_js(idvar_na = TRUE)
    expect_identical(supp_compose(chk, pipe = pipe, style = "dplyr", combine = ok), base)
    expect_identical(supp_compose(chk, pipe = pipe, style = "dplyr"), base)
    expect_identical(supp_compose(chk, pipe = pipe, style = "pharmaverse",
                                  combine = cs_field_js(ok = FALSE, reason = "x")), base)
    expect_identical(supp_compose(chk, pipe = pipe, style = "pharmaverse"), base)
    drift <- cs_field_js(ok = FALSE, reason = "Merge needs refreshing", idvar_na = TRUE)
    expect_identical(supp_compose(chk, pipe = pipe, style = "pharmaverse", combine = drift), base)
    # rule 6: a mutate before the merge
    expect_identical(supp_compose(chk, pipe = pipe, style = "pharmaverse", combine = ok, before = mut),
                     supp_compose(chk, pipe = pipe, style = NULL, before = mut))
    # the check's own field when it is not ok
    k01 <- supp_chk_json(fx$cs_key01[[1]], fx$cs_key01[[2]])
    expect_identical(supp_compose(k01, pipe = pipe, style = "pharmaverse", combine = "chk.combine_supp"),
                     supp_compose(k01, pipe = pipe, style = NULL))
  }
})

test_that("combineSuppApplies: rule 6, and combineSuppFor: the one decision", {
  fx <- sv_cdisc_fixtures()
  chk <- supp_chk_json(fx$cs_ok[[1]], fx$cs_ok[[2]])
  out <- run_pipeline_js(sprintf("
    const chk = %s;
    const mk = (before, after) => {
      const p = new P.Pipeline();
      (before || []).forEach(s => p.add(s));
      const st = p.add(P.suppStep('ae', 'suppae', 'AE', chk.plan), 'merge');
      (after || []).forEach(s => p.add(s));
      return { p: p, st: st };
    };
    const flt = (t) => ({kind:'filter', table:t, conds:['AESEQ > 0'], combine:'and'});
    const mut = {kind:'mutate', table:'ae', name:'X', expr:'1'};
    const arr = {kind:'arrange', table:'ae', cols:[{col:'AESEQ'}]};
    const ap = (m) => m.p.combineSuppApplies(m.st);
    const off = mk([mut]); off.p.toggle(off.p.steps[0].id);
    const field = chk.combine_supp;
    const fr = (m, style, f) => { m.p.setStyle(style); m.p.setSuppCheck(m.st.key, f); return m.p.combineSuppFor(m.st); };
    out = {
      plain: ap(mk()), filter: ap(mk([flt('ae'), arr])), mutate: ap(mk([mut])),
      supp: ap(mk([flt('suppae')])), suppAfter: ap(mk([], [flt('suppae')])),
      off: ap(off), mutAfter: ap(mk([], [mut])), notSupp: mk().p.combineSuppApplies(mut),
      forOk: fr(mk(), 'pharmaverse', field), forDplyr: fr(mk(), 'dplyr', field),
      forNone: fr(mk(), 'pharmaverse', null),
      forBad: fr(mk([mut]), 'pharmaverse', {ok: false, reason: 'Merge needs refreshing', prep: field.prep}),
      forRule: fr(mk([mut]), 'pharmaverse', field)
    };", chk))
  expect_true(out$plain$ok)
  expect_true(out$filter$ok)
  expect_identical(out$mutate, list(ok = FALSE, reason = "ae has steps before the merge that combine_supp() cannot check"))
  expect_identical(out$supp, list(ok = FALSE, reason = "suppae has steps before the merge"))
  expect_identical(out$suppAfter$reason, "suppae has steps before the merge")
  expect_true(out$off$ok)
  expect_identical(out$mutAfter,
                   list(ok = FALSE, reason = "ae has steps after the merge that combine_supp() cannot check"))
  expect_false(out$notSupp$ok)
  expect_true(out$forOk$ok)
  expect_null(out$forOk$reason)
  expect_false(out$forDplyr$ok)
  expect_identical(out$forDplyr$rule, "style")
  expect_false(out$forNone$ok)
  expect_identical(out$forNone$rule, "check")
  # the stored field's reason comes first, then rule 6
  expect_identical(out$forBad[c("ok", "reason", "rule")],
                   list(ok = FALSE, reason = "Merge needs refreshing", rule = "check"))
  expect_identical(out$forRule[c("ok", "reason", "rule")],
                   list(ok = FALSE, reason = "ae has steps before the merge that combine_supp() cannot check",
                        rule = "steps"))
})

test_that("combineSuppApplies: rule 6 also holds the parent's steps after the merge", {
  fx <- sv_cdisc_fixtures()
  chk <- supp_chk_json(fx$cs_ok[[1]], fx$cs_ok[[2]])
  out <- run_pipeline_js(sprintf("
    const chk = %s;
    const mk = (after) => {
      const p = new P.Pipeline();
      const st = p.add(P.suppStep('ae', 'suppae', 'AE', chk.plan), 'merge');
      after(p);
      return { p: p, st: st };
    };
    const add = (s) => (p) => p.add(s);
    const ap = (m) => m.p.combineSuppApplies(m.st);
    const mut = {kind:'mutate', table:'ae', name:'AETRTEM', expr:'dplyr::if_else(AETRTEM == \"Y\", \"yes\", \"no\")'};
    const ren = {kind:'rename', table:'ae', from:'AETRTEM', to:'TRTEM'};
    const sum = {kind:'summarise', table:'ae', groups:['USUBJID'], aggs:[{fn:'n'}]};
    const flt = {kind:'filter', table:'ae', conds:['AETRTEM == \"Y\"'], combine:'and'};
    const arr = {kind:'arrange', table:'ae', cols:[{col:'AETERM'}]};
    const off = mk(add(mut)); off.p.toggle(off.p.steps[1].id);
    const gone = mk(add(mut)); gone.p.remove(gone.p.steps[1].id);
    const other = mk(add({kind:'mutate', table:'dm', name:'X', expr:'1'}));
    const custom = mk(add({kind:'custom', code:'x <- 1'}));
    const two = mk((p) => p.add(P.suppStep('ae', 'suppfa', 'AE', chk.plan), 'merge2'));
    const fr = (m) => { m.p.setStyle('pharmaverse'); m.p.setSuppCheck(m.st.key, chk.combine_supp); return m.p.combineSuppFor(m.st); };
    out = {
      mutate: ap(mk(add(mut))), rename: ap(mk(add(ren))), summarise: ap(mk(add(sum))),
      join: ap(mk((p) => p.addJoinKey('ae', 'dm', 'USUBJID', 'USUBJID'))),
      filter: ap(mk(add(flt))), arrange: ap(mk(add(arr))), supp: ap(two),
      off: ap(off), gone: ap(gone), other: ap(other), custom: ap(custom),
      forMut: fr(mk(add(mut))), forFlt: fr(mk(add(flt)))
    };", chk))
  why <- "ae has steps after the merge that combine_supp() cannot check"
  for (nm in c("mutate", "rename", "summarise", "join")) {
    expect_identical(out[[nm]], list(ok = FALSE, reason = why), info = nm)
  }
  for (nm in c("filter", "arrange", "supp", "off", "gone", "other", "custom")) {
    expect_identical(out[[nm]], list(ok = TRUE, reason = ""), info = nm)
  }
  expect_identical(out$forMut[c("ok", "reason", "rule")], list(ok = FALSE, reason = why, rule = "steps"))
  expect_true(out$forFlt$ok)
})

test_that("a step after the merge: compose() writes combine_supp() only for the allowed kinds", {
  fx <- sv_cdisc_fixtures()
  chk <- supp_chk_json(fx$cs_ok[[1]], fx$cs_ok[[2]])
  mut <- "p.add({kind:'mutate', table:'ae', name:'X', expr:'1'});"
  arr <- "p.add({kind:'arrange', table:'ae', cols:[{col:'AETERM'}]});"
  for (pipe in c("%>%", "|>")) {
    expect_identical(supp_compose(chk, pipe = pipe, style = "pharmaverse", combine = "chk.combine_supp", after = mut),
                     supp_compose(chk, pipe = pipe, style = NULL, after = mut))
    expect_match(supp_compose(chk, pipe = pipe, style = "pharmaverse", combine = "chk.combine_supp", after = arr),
                 "metatools::combine_supp(suppae_q)", fixed = TRUE)
    # disabled again: combine_supp() is back
    expect_match(supp_compose(chk, pipe = pipe, style = "pharmaverse", combine = "chk.combine_supp",
                              after = paste(mut, "p.toggle(p.steps[1].id);")),
                 "metatools::combine_supp(suppae_q)", fixed = TRUE)
  }
})

test_that("style round-trips through toJSON/load; a state without style is dplyr", {
  fx <- sv_cdisc_fixtures()
  chk <- supp_chk_json(fx$cs_ok[[1]], fx$cs_ok[[2]])
  out <- run_pipeline_js(sprintf("
    const chk = %s;
    const seen = [];
    const p = new P.Pipeline({ onChange: (x, label) => seen.push(label) });
    const st = p.add(P.suppStep('ae', 'suppae', 'AE', chk.plan), 'merge');
    const undo0 = p.undoStack.length;
    p.setStyle('pharmaverse');
    const c1 = p.setSuppCheck(st.key, chk.combine_supp);
    const c2 = p.setSuppCheck(st.key, JSON.parse(JSON.stringify(chk.combine_supp)));
    const json = JSON.parse(JSON.stringify(p.toJSON()));
    const q = new P.Pipeline(); q.load(json);
    const old = new P.Pipeline(); old.load({ steps: json.steps, pipe: '%%>%%' });
    const was = new P.Pipeline({ style: 'pharmaverse' }); was.load({ steps: json.steps, pipe: '%%>%%' });
    const bad = new P.Pipeline({ style: 'pharmaverse' }); bad.load({ steps: json.steps, style: 'tidy' });
    const c3 = p.setSuppCheck(st.key, null);
    const c4 = p.setSuppCheck(st.key, null);
    out = { keys: Object.keys(json), style: json.style, q: q.style, old: old.style, was: was.style, bad: bad.style,
            fresh: new P.Pipeline().style,
            opt: new P.Pipeline({ style: 'pharmaverse' }).style, bogus: (() => { const r = new P.Pipeline();
              r.setStyle('tidy'); return r.style; })(),
            undo: p.undoStack.length - undo0, seen: seen, c: [c1, c2, c3, c4],
            saved: JSON.stringify(json).indexOf('combine') };", chk))
  expect_identical(unlist(out$keys), c("steps", "pipe", "style"))
  expect_identical(out$style, "pharmaverse")
  expect_identical(out$q, "pharmaverse")
  expect_identical(out$old, "dplyr")
  # a state without a valid style loads as dplyr even into a pharmaverse pipeline
  expect_identical(out$was, "dplyr")
  expect_identical(out$bad, "dplyr")
  expect_identical(out$fresh, "dplyr")
  expect_identical(out$opt, "pharmaverse")
  expect_identical(out$bogus, "dplyr")
  # setStyle and setSuppCheck push no undo; 'checks' only on a change; the field is never saved
  expect_equal(out$undo, 0)
  expect_identical(unlist(out$seen), c("merge", "style", "checks", "checks"))
  expect_identical(unlist(out$c), c(TRUE, FALSE, TRUE, FALSE))
  expect_equal(out$saved, -1)
})

# ---- derive steps (D1 task 7) ----

derive_js <- function(extra = "") {
  paste0("
    const p = new P.Pipeline();
    p.setPipe('%>%');
    p.setTables({ ae: { lazy: null, codeRef: 'ae' }, dm: { lazy: null, codeRef: 'dm' } });
    const by = [{x: 'USUBJID', y: 'USUBJID'}];
    const step = P.deriveStep('ae_unmatched_dm', 'unmatched', ['ae', 'dm'], {by: by, side: 'x'});
    p.add(step);
  ", extra)
}

test_that("a derive step composes to one assignment, and a chain on it follows after a blank line", {
  out <- run_pipeline_js(derive_js("
    const alone = p.compose();
    p.add({kind: 'filter', table: 'ae_unmatched_dm', conds: ['term == \"a\"'], condCols: ['term']});
    out = { alone: alone, chained: p.compose(), live: p.deriveLive(step), kind: p.lazyKind('ae_unmatched_dm'),
            ref: p.refFor('ae_unmatched_dm') };
  "))
  line <- 'ae_unmatched_dm <- dplyr::anti_join(ae, dm, by = "USUBJID", na_matches = "na")'
  expect_identical(out$alone, line)
  expect_identical(out$chained, paste0(line, "\n\nae_unmatched_dm %>%\n  dplyr::filter(term == \"a\")"))
  expect_true(out$live)
  expect_null(out$kind)
  expect_identical(out$ref, "ae_unmatched_dm")
  expect_parses(out$chained)
})

test_that("a derive step whose input is missing is not written and is not live", {
  out <- run_pipeline_js(derive_js("
    p.setTables({ ae: { lazy: null, codeRef: 'ae' } });
    out = { code: p.compose(), live: p.deriveLive(step) };
  "))
  expect_false(out$live)
  expect_identical(out$code, "")
})

test_that("disableMissing leaves a derive step alone, and undo, redo and a JSON round trip keep it", {
  out <- run_pipeline_js(derive_js("
    const r1 = p.disableMissing('dm', null);
    const r2 = p.disableMissing('ae_unmatched_dm', null);
    const enabled = p.steps[0].enabled;
    const json = JSON.stringify(p.toJSON());
    const q = new P.Pipeline();
    q.setTables({ ae: { lazy: null, codeRef: 'ae' }, dm: { lazy: null, codeRef: 'dm' } });
    q.load(JSON.parse(json));
    p.undo();
    const undone = p.steps.length;
    p.redo();
    out = { n1: r1.disabled.length, n2: r2.disabled.length, enabled: enabled, loaded: q.steps[0],
            code: q.compose(), undone: undone, redone: p.steps.length };
  "))
  expect_equal(out$n1, 0)
  expect_equal(out$n2, 0)
  expect_true(out$enabled)
  expect_identical(out$loaded$kind, "derive")
  expect_identical(out$loaded$op, "unmatched")
  expect_identical(out$loaded$args$side, "x")
  expect_match(out$code, "anti_join(ae, dm", fixed = TRUE)
  expect_equal(out$undone, 0)
  expect_equal(out$redone, 1)
})

test_that("an older sideview that does not know a derive step still loads the state", {
  # a step of a kind this version has no verbs for is kept as data: normalize() keeps unknown fields
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    p.load({ steps: [{ kind: 'derive', key: 'k', table: 't', op: 'unmatched', inputs: ['a', 'b'],
                       args: { by: [{x: 'i', y: 'i'}], side: 'x', future: 1 } }] });
    out = { step: p.steps[0], code: p.compose() };
  ")
  expect_identical(out$step$args$future, 1L)
  expect_identical(out$code, "")
})

test_that("lazyKind of a derived table follows its inputs and whether a rule is set", {
  js <- function(rule, kx = "arrow", ky = "arrow") {
    run_pipeline_js(sprintf("
      const p = new P.Pipeline();
      p.setTables({ ae: { lazy: %s, codeRef: 'ae' }, dm: { lazy: %s, codeRef: 'dm' } });
      const args = { by: [{x: 'id', y: 'id'}], side: 'x'%s };
      p.add(P.deriveStep('d', '%s', ['ae', 'dm'], args));
      out = { kind: p.lazyKind('d'), code: p.compose() };
    ", if (is.null(kx)) "null" else paste0("'", kx, "'"), if (is.null(ky)) "null" else paste0("'", ky, "'"),
    if (is.null(rule)) "" else paste0(", rule: ", rule),
    if (is.null(rule)) "unmatched" else "outside_window"))
  }
  expect_identical(js(NULL)$kind, "arrow")
  expect_null(js(NULL, NULL, NULL)$kind)
  r <- "{shape: 'between', xCol: 'a', yFrom: 'b', yTo: 'c'}"
  expect_identical(js(r)$kind, "duckdb")
  expect_identical(js(r, "duckdb", "duckdb")$kind, "duckdb")
  expect_parses(js(NULL)$code)
  expect_parses(js(r)$code)
})

test_that("a derived-of-derived chain writes the first assignment before the second and lazyKind propagates", {
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    p.setTables({ ae: { lazy: 'duckdb', codeRef: 'ae' }, dm: { lazy: 'duckdb', codeRef: 'dm' },
                  ex: { lazy: 'duckdb', codeRef: 'ex' } });
    p.add(P.deriveStep('ae_unmatched_dm', 'unmatched', ['ae', 'dm'], {by: [{x: 'id', y: 'id'}], side: 'x'}));
    p.add(P.deriveStep('d2', 'unmatched', ['ae_unmatched_dm', 'ex'], {by: [{x: 'id', y: 'id'}], side: 'x'}));
    out = { code: p.compose(), k1: p.lazyKind('ae_unmatched_dm'), k2: p.lazyKind('d2'), live: p.deriveLive(p.steps[1]) };
  ")
  expect_true(out$live)
  expect_identical(out$k1, "duckdb")
  expect_identical(out$k2, "duckdb")
  parts <- strsplit(out$code, "\n\n", fixed = TRUE)[[1]]
  expect_match(parts[1], "^ae_unmatched_dm <- ")
  expect_match(parts[2], "^d2 <- dplyr::anti_join\\(ae_unmatched_dm, ex")
  expect_parses(out$code)
})

test_that("every derive form parses, for both sides, every rule shape and the SUPP ops", {
  rules <- c(
    "{shape:'between', xCol:'a', yFrom:'b', yTo:'c'}",
    "{shape:'overlaps', xFrom:'a', xTo:'a2', yFrom:'b', yTo:'c'}",
    "{shape:'window', xCol:'a', yCol:'b', from:-7, to:7}",
    "{shape:'before', xCol:'a', yCol:'b', inclusive:false}",
    "{shape:'after', xCol:'a', yCol:'b', inclusive:true}")
  for (kinds in list(c(NA, NA), c("duckdb", "duckdb"), c("arrow", "arrow"), c(NA, "duckdb"), c("arrow", "duckdb"))) {
    for (side in c("x", "y")) {
      for (r in c(NA, rules)) {
        meta <- jsonlite::toJSON(list(
          ae = list(lazy = if (is.na(kinds[1])) NULL else kinds[1], codeRef = "ae", kinds = list(a = "Date", a2 = "Date", b = "Date", c = "Date")),
          dm = list(lazy = if (is.na(kinds[2])) NULL else kinds[2], codeRef = "dm", kinds = list(a = "Date"))),
          auto_unbox = TRUE, null = "null")
        op <- if (is.na(r)) "unmatched" else "outside_window"
        out <- run_pipeline_js(sprintf("
          const p = new P.Pipeline();
          p.setTables(%s);
          p.add(P.deriveStep('d', '%s', ['ae', 'dm'], {by: [{x: 'my key', y: 'k'}, {x: 'id', y: 'id'}], side: '%s'%s}));
          out = p.compose();", meta, op, side, if (is.na(r)) "" else paste0(", rule: ", r)))
        expect_parses(out, paste(paste(kinds, collapse = "/"), side, r))
        expect_false(grepl("collect()", out, fixed = TRUE))
        expect_match(out, "na_matches", fixed = TRUE)
      }
    }
  }
  plan <- "{keys: ['STUDYID', 'USUBJID'], idvars: [{idvar: 'AESEQ', type: 'integer'}, {idvar: '', type: null}], rdomain_col: true}"
  for (op in c("supp_orphans", "supp_bad_idvarval")) {
    for (lz in c("null", "'duckdb'", "'arrow'")) {
      out <- run_pipeline_js(sprintf("
        const p = new P.Pipeline();
        p.setTables({ ae: { lazy: %s, codeRef: 'ae' }, suppae: { lazy: %s, codeRef: 'suppae' } });
        p.add(P.deriveStep('d', '%s', ['ae', 'suppae'], {rdomain: 'AE', plan: %s}));
        out = p.compose();", lz, lz, op, plan))
      expect_parses(out, paste(op, lz))
    }
  }
})

test_that("compose writes a producer derive step before its consumer, however they were added", {
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    p.setTables({ ae: { lazy: null, codeRef: 'ae' }, dm: { lazy: null, codeRef: 'dm' }, ex: { lazy: null, codeRef: 'ex' } });
    const d1 = P.deriveStep('d1', 'unmatched', ['ae', 'dm'], {by: [{x: 'id', y: 'id'}], side: 'x'});
    const d2 = P.deriveStep('d2', 'unmatched', ['d1', 'ex'], {by: [{x: 'id', y: 'id'}], side: 'x'});
    p.add(d2);
    const first = { code: p.compose(), live: p.deriveLive(p.steps[0]) };
    p.add(d1);
    const added = p.compose();
    p.add(d2);
    p.add(d1);
    out = { first: first, added: added, readded: p.compose(), order: p.steps.map(function (s) { return s.table; }) };
  ")
  expect_false(out$first$live)
  expect_identical(out$first$code, "")
  for (code in c(out$added, out$readded)) {
    parts <- strsplit(code, "

", fixed = TRUE)[[1]]
    expect_match(parts[1], "^d1 <- ")
    expect_match(parts[2], "^d2 <- ")
    expect_parses(code)
  }
  expect_identical(unlist(out$order), c("d2", "d1"))
})

# ---- stack steps (D2 task 4) ----

stack_pipe_js <- function(extra = "") {
  a <- data.frame(AGE = c(34, 51), RACE = c("a", "b"), stringsAsFactors = FALSE)
  attr(a$RACE, "label") <- "Race"
  b <- data.frame(AGE = c("29", "x"), RACE = c("c", "d"), SITE = 1:2, stringsAsFactors = FALSE)
  d <- data.frame(AGE = 60, RACE = "f", stringsAsFactors = FALSE)
  plan <- sv_stack_plan(list(a = a, b = b, d = d))
  paste0(sprintf("
    const plan = %s;
    const p = new P.Pipeline();
    p.setPipe('%%>%%');
    p.setTables({ a: { lazy: null, codeRef: 'a' }, b: { lazy: null, codeRef: 'b' }, d: { lazy: null, codeRef: 'd' } });
    const step = P.deriveStep('stk', 'stack', ['a', 'b', 'd'], { fixes: [], id_col: 'source', plan: plan });
    p.add(step);
  ", jsonlite::toJSON(plan, auto_unbox = TRUE, null = "null", na = "null", digits = NA)), extra)
}

test_that("a stack step of 3 inputs is live, is written before the chains, and says what it stacks", {
  out <- run_pipeline_js(stack_pipe_js("
    p.add({kind: 'filter', table: 'stk', conds: ['AGE != \"x\"'], condCols: ['AGE']});
    p.add({kind: 'filter', table: 'a', conds: ['AGE > 1'], condCols: ['AGE']});
    const composed = p.compose();
    const live = p.deriveLive(step);
    p.setTables({ a: { lazy: null, codeRef: 'a' }, b: { lazy: null, codeRef: 'b' } });
    out = { composed: composed, live: live, liveGone: p.deriveLive(step), codeGone: p.compose(),
            label: p.describe(step), kind: p.lazyKind('stk') };
  "))
  expect_true(out$live)
  expect_false(out$liveGone)
  expect_false(grepl("stk <-", out$codeGone, fixed = TRUE))
  expect_identical(out$label, "stack of a + b + d")
  expect_null(out$kind)
  expect_match(out$composed, "^stk <- dplyr::mutate\\(dplyr::bind_rows\\(a = dplyr::mutate\\(a")
  parts <- strsplit(out$composed, "\n\n", fixed = TRUE)[[1]]
  expect_match(parts[1], "^stk <- ")
  expect_match(parts[2], "^stk %>%")
  expect_parses(out$composed)
  # the rows of the three tables, one under another
  a <- data.frame(AGE = c(34, 51), RACE = c("a", "b"), stringsAsFactors = FALSE)
  b <- data.frame(AGE = c("29", "x"), RACE = c("c", "d"), SITE = 1:2, stringsAsFactors = FALSE)
  d <- data.frame(AGE = 60, RACE = "f", stringsAsFactors = FALSE)
  env <- list2env(list(a = a, b = b, d = d), parent = globalenv())
  eval(parse(text = out$composed), env)
  expect_equal(nrow(env$stk), 5L)
  expect_equal(names(env$stk), c("source", "AGE", "RACE", "SITE"))
})

test_that("only a stack takes 2 to 8 inputs; any other derive step needs exactly 2", {
  out <- run_pipeline_js("
    const names = ['t1','t2','t3','t4','t5','t6','t7','t8','t9'];
    const tbls = {}; names.forEach(n => { tbls[n] = { lazy: null, codeRef: n }; });
    const p = new P.Pipeline();
    p.setTables(tbls);
    const live = k => p.deriveLive(P.deriveStep('s', 'stack', names.slice(0, k), {}));
    out = { one: live(1), two: live(2), eight: live(8), nine: live(9),
            three_unmatched: p.deriveLive(P.deriveStep('u', 'unmatched', ['t1', 't2', 't3'], {})),
            noPlan: p.deriveExpr(P.deriveStep('s', 'stack', ['t1', 't2'], {})) };
  ")
  expect_false(out$one)
  expect_true(out$two)
  expect_true(out$eight)
  expect_false(out$nine)
  expect_false(out$three_unmatched)
  expect_identical(out$noPlan$code, "")
  expect_null(out$noPlan$kind)
})

test_that("undo and redo of a stack step, and a state round trip, keep args.plan", {
  out <- run_pipeline_js(stack_pipe_js("
    const before = JSON.stringify(p.steps[0].args);
    const code = p.compose();
    p.undo();
    const undone = p.steps.length;
    p.redo();
    const redone = JSON.stringify(p.steps[0].args);
    const json = JSON.stringify(p.toJSON());
    const q = new P.Pipeline();
    q.setTables({ a: { lazy: null, codeRef: 'a' }, b: { lazy: null, codeRef: 'b' }, d: { lazy: null, codeRef: 'd' } });
    q.load(JSON.parse(json));
    out = { before: before, undone: undone, redone: redone, steps: p.steps.length,
            loaded: JSON.stringify(q.steps[0].args), op: q.steps[0].op, inputs: q.steps[0].inputs,
            same: q.compose() === code, code: code };
  "))
  expect_equal(out$undone, 0)
  expect_equal(out$steps, 1)
  expect_identical(out$redone, out$before)
  expect_identical(out$loaded, out$before)
  expect_identical(out$op, "stack")
  expect_identical(unlist(out$inputs), c("a", "b", "d"))
  expect_true(out$same)
  expect_match(out$code, "^stk <- dplyr::mutate\\(dplyr::bind_rows")
})

# ---- compare steps (D3 task 4) ----

compare_pipe_js <- function(extra = "") {
  cut1 <- data.frame(id = 1:4, sev = c("MILD", "MILD", "SEVERE", "MILD"), stringsAsFactors = FALSE)
  cut2 <- data.frame(id = 2:5, sev = c("MILD", "MODERATE", "SEVERE", "MILD"), stringsAsFactors = FALSE)
  plan <- sv_compare_plan(cut1, cut2, "id", "cut1", "cut2")
  paste0(sprintf("
    const plan = %s;
    const p = new P.Pipeline();
    p.setPipe('%%>%%');
    p.setTables({ cut1: { lazy: null, codeRef: 'cut1' }, cut2: { lazy: null, codeRef: 'cut2' } });
    const added = P.deriveStep('cut2_added', 'compare_added', ['cut1', 'cut2'], { by: 'id', plan: plan });
    const removed = P.deriveStep('cut1_removed', 'compare_removed', ['cut1', 'cut2'], { by: 'id', plan: plan });
    const changed = P.deriveStep('cut2_changed', 'compare_changed', ['cut1', 'cut2'], { by: 'id', plan: plan });
    p.add(added);
    p.add(removed);
    p.add(changed);
  ", jsonlite::toJSON(plan, auto_unbox = TRUE, null = "null", na = "null", digits = NA)), extra)
}

test_that("the three compare steps of a pair are live, written first in the order added, and say what they hold", {
  out <- run_pipeline_js(compare_pipe_js("
    p.add({kind: 'filter', table: 'cut2_changed', conds: ['column == \"sev\"'], condCols: ['column']});
    p.add({kind: 'filter', table: 'cut1', conds: ['id > 1'], condCols: ['id']});
    const composed = p.compose();
    const live = [added, removed, changed].map(s => p.deriveLive(s));
    const labels = [added, removed, changed].map(s => p.describe(s));
    const kinds = ['cut2_added', 'cut1_removed', 'cut2_changed'].map(n => p.lazyKind(n));
    p.setTables({ cut1: { lazy: null, codeRef: 'cut1' } });
    out = { composed: composed, live: live, labels: labels, kinds: kinds,
            liveGone: [added, removed, changed].map(s => p.deriveLive(s)), codeGone: p.compose() };
  "))
  expect_identical(unlist(out$live), c(TRUE, TRUE, TRUE))
  expect_identical(unlist(out$liveGone), c(FALSE, FALSE, FALSE))
  expect_identical(unlist(out$labels), c("added rows of cut2 vs cut1", "removed rows of cut1 vs cut2",
                                         "changed values of cut2 vs cut1"))
  expect_true(all(vapply(out$kinds, is.null, NA)))
  expect_false(grepl("_added <-|_removed <-|_changed <-", out$codeGone))
  parts <- strsplit(out$composed, "\n\n", fixed = TRUE)[[1]]
  expect_match(parts[1], "^cut2_added <- dplyr::anti_join\\(")
  expect_match(parts[2], "^cut1_removed <- dplyr::anti_join\\(")
  expect_match(parts[3], "^cut2_changed <- local\\(\\{")
  expect_true(any(grepl("^cut2_changed %>%", parts[-(1:3)])))
  expect_true(any(grepl("^cut1 %>%", parts[-(1:3)])))
  expect_parses(out$composed)
  cut1 <- data.frame(id = 1:4, sev = c("MILD", "MILD", "SEVERE", "MILD"), stringsAsFactors = FALSE)
  cut2 <- data.frame(id = 2:5, sev = c("MILD", "MODERATE", "SEVERE", "MILD"), stringsAsFactors = FALSE)
  env <- list2env(list(cut1 = cut1, cut2 = cut2), parent = globalenv())
  eval(parse(text = out$composed), env)
  r <- sv_compare(cut1, cut2, by = "id")
  expect_equal(env$cut2_added, r$added, ignore_attr = TRUE)
  expect_equal(env$cut1_removed, r$removed, ignore_attr = TRUE)
  expect_equal(nrow(r$changed), 2L)
  expect_equal(as.data.frame(env$cut2_changed), as.data.frame(r$changed), ignore_attr = TRUE)
})

test_that("undo and redo of compare steps, and a state round trip, keep args.plan", {
  out <- run_pipeline_js(compare_pipe_js("
    const before = p.steps.map(s => JSON.stringify(s.args));
    const code = p.compose();
    p.undo();
    const undone = p.steps.map(s => s.op);
    p.redo();
    const redone = p.steps.map(s => JSON.stringify(s.args));
    const json = JSON.stringify(p.toJSON());
    const q = new P.Pipeline();
    q.setTables({ cut1: { lazy: null, codeRef: 'cut1' }, cut2: { lazy: null, codeRef: 'cut2' } });
    q.load(JSON.parse(json));
    out = { before: before, undone: undone, redone: redone, ops: p.steps.map(s => s.op),
            loaded: q.steps.map(s => JSON.stringify(s.args)), plan: q.steps[2].args.plan,
            same: q.compose() === code };
  "))
  expect_identical(unlist(out$undone), c("compare_added", "compare_removed"))
  expect_identical(unlist(out$ops), c("compare_added", "compare_removed", "compare_changed"))
  expect_identical(out$redone, out$before)
  expect_identical(out$loaded, out$before)
  expect_identical(out$plan$by, "id")
  expect_identical(out$plan$compared[[1]]$name, "sev")
  expect_true(out$same)
})

# ---- chosen columns on a join (cols) ------------------------------------------------------------

cols_js <- "
  const mk = (pipe, type) => {
    const p = new P.Pipeline({pipe: pipe || '%>%'});
    p.addJoinKey('adae', 'adsl', 'STUDYID', 'STUDYID', type || 'left_join');
    p.addJoinKey('adae', 'adsl', 'USUBJID', 'USUBJID');
    p.setTables({adae: {columns: ['STUDYID', 'USUBJID', 'AEDECOD']},
                 adsl: {columns: ['STUDYID', 'USUBJID', 'SUBJID', 'TRT01A', 'TRTSDT', 'SEX']}});
    return p;
  };
"

test_that("select wraps the right table only with cols", {
  out <- run_pipeline_js(paste0(cols_js, "
    const res = {};
    ['%>%', '|>'].forEach(pipe => {
      const plain = mk(pipe).compose();
      const p = mk(pipe);
      const id = p.steps[0].id;
      p.setJoinCols(id, ['TRT01A', 'SEX']);
      const withCols = p.compose();
      p.setJoinCols(id, null);
      res[pipe] = {plain: plain, withCols: withCols, cleared: p.compose(), ok: 'cols' in p.steps[0]};
    });
    out = res;
  "))
  for (pipe in c("%>%", "|>")) {
    r <- out[[pipe]]
    expect_match(r$withCols, "dplyr::left_join(dplyr::select(adsl, STUDYID, USUBJID, TRT01A, SEX), by = ",
                 fixed = TRUE)
    expect_parses(r$withCols)
    # cleared, the code is the code of a join that never had cols
    expect_identical(r$cleared, r$plain)
    expect_false(r$ok)
    expect_identical(r$plain, paste0("adae ", pipe, "\n  dplyr::left_join(adsl, by = c(\"STUDYID\", \"USUBJID\"))"))
  }
})

test_that("an empty cols list selects the keys only, and odd names are backticked", {
  out <- run_pipeline_js(paste0(cols_js, "
    const p = mk();
    const id = p.steps[0].id;
    p.setJoinCols(id, []);
    const none = p.compose();
    const noneText = p.describe(p.steps[0]);
    p.setJoinCols(id, ['TRT 01P']);
    out = {none: none, noneText: noneText, odd: p.compose(), stored: p.steps[0].cols};
  "))
  expect_match(out$none, "dplyr::select(adsl, STUDYID, USUBJID)", fixed = TRUE)
  expect_parses(out$none)
  expect_match(out$noneText, " · no columns", fixed = TRUE)
  expect_match(out$odd, "dplyr::select(adsl, STUDYID, USUBJID, `TRT 01P`)", fixed = TRUE)
  expect_parses(out$odd)
})

test_that("a key added later is selected once and leaves effectiveCols", {
  out <- run_pipeline_js(paste0(cols_js, "
    const p = mk();
    const id = p.steps[0].id;
    p.setJoinCols(id, ['SUBJID', 'SEX']);
    p.addJoinKey('adae', 'adsl', 'USUBJID', 'SUBJID');
    out = {eff: p.effectiveCols(p.steps[0]), code: p.compose(), text: p.describe(p.steps[0]),
           stored: p.steps[0].cols};
  "))
  expect_identical(unlist(out$eff), "SEX")
  sel <- regmatches(out$code, regexpr("dplyr::select[(][^)]*[)]", out$code))
  expect_identical(lengths(regmatches(sel, gregexpr("[ ,(]SUBJID[,)]", sel))), 1L)
  expect_match(out$code, "dplyr::select(adsl, STUDYID, USUBJID, SUBJID, SEX)", fixed = TRUE)
  expect_true(endsWith(out$text, " · SEX"))
  # the stored list is left alone
  expect_identical(unlist(out$stored), c("SUBJID", "SEX"))
})

test_that("a semi or anti join ignores cols, and left brings the select back", {
  out <- run_pipeline_js(paste0(cols_js, "
    const semiPlain = mk('%>%', 'semi_join').compose();
    const p = mk();
    const id = p.steps[0].id;
    p.setJoinCols(id, ['TRT01A']);
    const left1 = p.compose();
    p.update(id, {type: 'semi_join'});
    const semi = p.compose();
    const eff = p.effectiveCols(p.steps[0]);
    const text = p.describe(p.steps[0]);
    const refused = p.setJoinCols(id, ['SEX']);
    p.update(id, {type: 'left_join'});
    out = {semiPlain: semiPlain, semi: semi, eff: eff, text: text, refused: refused,
           left1: left1, left2: p.compose(), stored: p.steps[0].cols};
  "))
  expect_identical(out$semi, out$semiPlain)
  expect_null(out$eff)
  expect_false(grepl("TRT01A", out$text, fixed = TRUE))
  expect_false(out$refused)
  expect_identical(out$left2, out$left1)
  expect_match(out$left2, "dplyr::select(adsl, STUDYID, USUBJID, TRT01A)", fixed = TRUE)
  expect_identical(unlist(out$stored), "TRT01A")
})

test_that("setJoinCols orders, clears and counts undo steps", {
  out <- run_pipeline_js(paste0(cols_js, "
    const p = mk();
    const id = p.steps[0].id;
    const depth = () => p.undoStack.length;
    const d0 = depth();
    const first = p.setJoinCols(id, ['SEX', 'TRT01A', 'SEX', 'USUBJID']);
    const stored = p.steps[0].cols.slice();
    const d1 = depth();
    const again = p.setJoinCols(id, ['TRT01A', 'SEX']);
    const d2 = depth();
    const second = p.setJoinCols(id, ['TRT01A', 'SEX', 'NEWCOL']);
    const withNew = p.steps[0].cols.slice();
    const third = p.setJoinCols(id, ['SUBJID', 'TRT01A', 'TRTSDT', 'SEX']);
    const full = 'cols' in p.steps[0];
    const d3 = depth();
    const fourth = p.setJoinCols(id, ['TRT01A']);
    const d4 = depth();
    const cleared = p.setJoinCols(id, null);
    const d5 = depth();
    p.undo();
    const restored = p.steps[0].cols.slice();
    // the right table's columns are not known: the given order stays
    const q = new P.Pipeline();
    q.addJoinKey('a', 'b', 'id', 'id');
    q.setJoinCols(q.steps[0].id, ['z', 'y']);
    out = {first: first, stored: stored, again: again, d0: d0, d1: d1, d2: d2, second: second, withNew: withNew,
           third: third, full: full, d3: d3, fourth: fourth, d4: d4, cleared: cleared, d5: d5,
           restored: restored, unknown: q.steps[0].cols};
  "))
  expect_true(out$first)
  expect_identical(unlist(out$stored), c("TRT01A", "SEX"))
  expect_identical(out$d1, out$d0 + 1L)
  expect_false(out$again)
  expect_identical(out$d2, out$d1)
  expect_true(out$second)
  expect_identical(unlist(out$withNew), c("TRT01A", "SEX", "NEWCOL"))
  # every other column ticked: no list is stored
  expect_true(out$third)
  expect_false(out$full)
  expect_true(out$fourth)
  expect_true(out$cleared)
  expect_identical(out$d5, out$d4 + 1L)
  expect_identical(unlist(out$restored), "TRT01A")
  expect_identical(unlist(out$unknown), c("z", "y"))
})

test_that("describe shortens a long cols list and puts it before the rule label", {
  out <- run_pipeline_js(paste0(cols_js, "
    const p = mk();
    const id = p.steps[0].id;
    const t = [];
    p.setJoinCols(id, ['TRT01A', 'TRTSDT', 'SEX']); t.push(p.describe(p.steps[0]));
    const r = new P.Pipeline();
    r.addJoinKey('visits', 'labs', 'id', 'id');
    const rid = r.steps[0].id;
    r.setTables({visits: {kinds: {vdate: 'Date'}}, labs: {kinds: {ldate: 'Date'}}});
    r.setJoinRule(rid, {shape: 'window', xCol: 'vdate', yCol: 'ldate', from: -7, to: 7});
    r.setJoinCols(rid, ['lval']);
    out = {t: t, rule: r.describe(r.steps[0])};
    const s = new P.Pipeline();
    s.addJoinKey('a', 'b', 'id', 'id');
    s.setJoinCols(s.steps[0].id, ['A', 'B', 'C', 'D', 'E']);
    out.five = s.describe(s.steps[0]);
  "))
  expect_identical(out$t[[1]], "left join adsl on STUDYID, USUBJID · TRT01A, TRTSDT, SEX")
  expect_true(endsWith(out$five, " · A, B, C + 2 more"))
  expect_true(endsWith(out$rule, "on id · lval · ldate within -7..+7 days of vdate"))
})

test_that("normalize drops a non-array cols", {
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    p.load({steps: [{kind: 'join', table: 'a', right: 'b', by: [{left: 'id', right: 'id'}], cols: 'TRT01A'},
                    {kind: 'join', table: 'a', right: 'c', by: [{left: 'id', right: 'id'}], cols: ['X']}]});
    out = {first: 'cols' in p.steps[0], second: p.steps[1].cols};
  ")
  expect_false(out$first)
  expect_identical(unlist(out$second), "X")
})

test_that("disableMissing names a lost chosen column", {
  out <- run_pipeline_js(paste0(cols_js, "
    const p = mk();
    p.setJoinCols(p.steps[0].id, ['TRT01A', 'SEX']);
    const r = p.disableMissing('adsl', ['STUDYID', 'USUBJID', 'SEX']);
    out = {disabled: r.disabled.length, missing: r.missing, enabled: p.steps[0].enabled};
  "))
  expect_identical(out$disabled, 1L)
  expect_identical(unlist(out$missing), "TRT01A")
  expect_false(out$enabled)
})

test_that("setTables keeps columns and partial", {
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    const a = p.setTables({t: {columns: ['a', 'b'], partial: true}, u: {}});
    const same = p.setTables({t: {columns: ['a', 'b'], partial: true}, u: {}});
    const changed = p.setTables({t: {columns: ['a', 'b', 'c'], partial: true}, u: {}});
    out = {a: a, same: same, changed: changed, t: p.tables.t, u: p.tables.u};
  ")
  expect_true(out$a)
  expect_false(out$same)
  expect_true(out$changed)
  expect_identical(unlist(out$t$columns), c("a", "b", "c"))
  expect_true(out$t$partial)
  expect_null(out$u$columns)
  expect_false(out$u$partial)
})

test_that("a plain join on a lazy chain writes na_matches", {
  join_code <- function(l, r, type) {
    compose_lazy(lazy_meta_json(l, r), sprintf("p.addJoinKey('visits', 'patients', 'k', 'k', '%s');", type))
  }
  for (kind in c("duckdb", "arrow")) {
    for (type in c("inner_join", "left_join", "full_join", "right_join", "semi_join", "anti_join")) {
      code <- join_code(kind, kind, type)
      expect_parses(code)
      expect_match(code, 'by = "k", na_matches = "na"', fixed = TRUE, label = paste(kind, type))
    }
  }
  # after na_matches: copy, for a data frame joined onto a database chain
  expect_match(join_code("duckdb", NULL, "left_join"), 'by = "k", na_matches = "na", copy = TRUE', fixed = TRUE)
  mem <- join_code(NULL, NULL, "left_join")
  expect_parses(mem)
  expect_false(grepl("na_matches", mem, fixed = TRUE))
})

test_that("a join step with na_never writes na_matches = \"never\" on every backend; a rule ignores it", {
  never <- "p.setNaNever(p.steps[0].id, true);"
  join <- function(l, r, extra = never) {
    compose_lazy(lazy_meta_json(l, r), paste(sprintf(join_js, "left_join"), extra))
  }
  for (kind in list(NULL, "duckdb", "arrow")) {
    code <- join(kind, kind)
    expect_match(code, "by = \"id\", na_matches = \"never\"", fixed = TRUE, info = kind %||% "memory")
    expect_no_match(code, "na_matches = \"na\"", fixed = TRUE)
    expect_parses(code)
  }
  ruled <- "p.add({kind: 'join', table: 'visits', right: 'patients', type: 'left_join', by: [{left: 'id', right: 'id'}], na_never: true, rule: {shape: 'before', xCol: 'sbp', yCol: 'age', inclusive: true}});"
  r <- run_pipeline_js(paste(
    "const p = new P.Pipeline(); p.setTables({visits: {columns: ['id','sbp'], kinds: {id: 'integer', sbp: 'numeric'}}, patients: {columns: ['id','age'], kinds: {id: 'integer', age: 'numeric'}}});",
    ruled, "const a = p.joinSig(p.steps[0]); const c = p.compose(); delete p.steps[0].na_never;",
    "out = [a, p.joinSig(p.steps[0]), c, p.compose()];"))
  expect_identical(r[[1]], r[[2]])
  expect_identical(r[[3]], r[[4]])
})

test_that("joinSig() is 0.17's without the flag; setNaNever() is one undo step", {
  r <- run_pipeline_js(paste(
    "const p = new P.Pipeline(); p.addJoinKey('visits', 'patients', 'id', 'id', 'left_join');",
    "const s = p.steps[0]; const before = p.joinSig(s), code = p.compose();",
    "p.setNaNever(s, true); const on = p.joinSig(p.steps[0]), onCode = p.compose(), flag = p.steps[0].na_never;",
    "p.undo(); const undone = [p.joinSig(p.steps[0]), p.compose()];",
    "p.redo(); p.setNaNever(p.steps[0].id, false);",
    "out = {before, code, on, onCode, flag, undone, off: p.joinSig(p.steps[0]), absent: !('na_never' in p.steps[0])};"))
  expect_identical(r$before, "[\"visits\",\"patients\",[[\"id\",\"id\"]],null]")
  expect_false(identical(r$on, r$before))
  expect_true(r$flag)
  expect_match(r$onCode, "na_matches = \"never\"", fixed = TRUE)
  expect_identical(unlist(r$undone), c(r$before, r$code))
  expect_identical(r$off, r$before)
  expect_true(r$absent)
})

test_that("a na_never join is written as a dplyr join, not derive_vars_merged()", {
  r <- run_pipeline_js(paste(
    "const p = new P.Pipeline(); p.addJoinKey('adae', 'adsl', 'id', 'id', 'left_join'); p.setStyle('pharmaverse');",
    "p.setTables({adae: {columns: ['id','a']}, adsl: {columns: ['id','b']}});",
    "p.setNaNever(p.steps[0].id, true);",
    "out = [p.mergedFor(p.steps[0]), p.compose()];"))
  expect_false(r[[1]]$ok)
  expect_identical(r[[1]]$reason, "\"Missing keys never match\" has no derive_vars_merged() form")
  expect_no_match(r[[2]], "derive_vars_merged", fixed = TRUE)
  expect_match(r[[2]], "dplyr::left_join(adsl, by = \"id\", na_matches = \"never\")", fixed = TRUE)
})

test_that("dm orphans under \"never\": a missing child key is not an orphan", {
  out <- run_pipeline_js(paste(
    "const chk = { n_x: 3, matched_x: 1, na_x: 1, na_y: 1 };",
    "out = {n: [P.dmOrphanCount(chk, true, 1, true).n, P.dmOrphanCount(chk, true, 1, false).n]};"))
  expect_equal(as.integer(unlist(out$n)), c(1L, 2L))
})

test_that("is_na and not_na are written for the engine the step runs on", {
  out <- run_pipeline_js("
    const both = {blank: true, inf: true};
    const h = (op, num, kind, type, o) => P.headerCondition('x', op, '', num, kind, type, o);
    out = {
      num: h('is_na', true, null, 'numeric', {inf: true, sentinels: '-99'}),
      numDuck: h('is_na', true, 'duckdb', 'numeric', {inf: true}),
      numArrow: h('is_na', true, 'arrow', 'float64', {inf: true}),
      notDuck: h('not_na', true, 'duckdb', 'numeric', {}),
      chr: h('is_na', false, null, 'character', {blank: true, sentinels: 'NA, Unknown'}),
      chrDuck: h('not_na', false, 'duckdb', 'character', {blank: true}),
      fctArrow: h('is_na', false, 'arrow', 'dictionary', {blank: true, sentinels: 'a'}),
      time: h('is_na', false, 'duckdb', 'POSIXct', {sentinels: 'a'}),
      plain: P.condition('x', 'is_na', '', true, 'duckdb'),
      bad: h('is_na', true, null, 'numeric', {sentinels: '-99, abc'})
    };
  ")
  blank <- "stringr::str_detect(x, \"^[ \\\\t\\\\r\\\\n]*$\")"
  expect_equal(out$num, "is.na(x) | is.infinite(x) | x %in% c(-99)")
  expect_equal(out$numDuck, "is.na(x) | isnan(x) | isinf(x)")
  expect_equal(out$numArrow, "is.na(x) | is.infinite(x)")
  expect_equal(out$notDuck, "!(is.na(x) | isnan(x))")
  expect_equal(out$chr, "is.na(x) | trimws(x) == \"\" | x %in% c(\"NA\", \"Unknown\")")
  expect_equal(out$chrDuck, paste0("!(is.na(x) | ", blank, ")"))
  expect_equal(out$fctArrow, paste0("is.na(x) | ", sub("(x,", "(as.character(x),", blank, fixed = TRUE),
                                    " | as.character(x) %in% c(\"a\")"))
  expect_equal(out$time, "is.na(x)")
  expect_equal(out$plain, "is.na(x) | isnan(x)")
  # a box that cannot be read applies nothing
  expect_equal(out$bad, "TRUE")
})

test_that("the browser reads a sentinel box as sv_filter_sentinels() does", {
  boxes <- list(list(" -99 ,\t999,,-99\r\n", TRUE), list("NA, Unknown,NA", FALSE),
                list("a\"b, c\\d", FALSE), list("", TRUE), list("  ", FALSE),
                list("-99, abc", TRUE), list(" , ,", FALSE), list("1., +.5, 2e3, Inf", TRUE))
  out <- run_pipeline_js(sprintf("out = %s.map(b => P.filterSentinels(b[0], b[1]));",
                                 jsonlite::toJSON(boxes, auto_unbox = TRUE)))
  for (i in seq_along(boxes)) {
    r <- tryCatch(list(values = sv_filter_sentinels(boxes[[i]][[1]], boxes[[i]][[2]]), error = NULL),
                  error = function(e) list(values = character(0), error = conditionMessage(e)))
    expect_identical(as.character(unlist(out[[i]]$values)), r$values, label = boxes[[i]][[1]])
    expect_identical(out[[i]]$error, r$error, label = boxes[[i]][[1]])
  }
  kept <- run_pipeline_js(
    "out = P.filterRows({x: [1, null]}, {x: 'numeric'}, {col: 'x', op: 'is_na', val: '', sentinels: 'abc'});")
  expect_equal(unlist(kept), c(0, 1))
})

test_that("a filter step's is_na is written again from its spec, on the chain's engine", {
  out <- run_pipeline_js("
    const p = new P.Pipeline();
    p.setTables({labs: {lazy: 'duckdb', codeRef: 'labs'}});
    p.add({kind:'filter', table:'labs', conds:['is.na(v)'], condCols:['v'], combine:'and',
      specs:[{col:'v', op:'is_na', val:'', numeric:true, type:'numeric'}]});
    const spec = p.compose();
    const old = new P.Pipeline();
    old.setTables({labs: {lazy: 'duckdb', codeRef: 'labs'}});
    old.add({kind:'filter', table:'labs', conds:['is.na(v)'], condCols:['v'], combine:'and'});
    out = {spec: spec, old: old.compose()};
  ")
  expect_match(out$spec, "dplyr::filter(is.na(v) | isnan(v))", fixed = TRUE)
  expect_match(out$old, "dplyr::filter(is.na(v))", fixed = TRUE)
  expect_parses(out$spec)
})

# ---- row-filter presets (any_na / complete) ---------------------------------------------------
# A table filter has no column. After a join it tests the card's own columns only.

preset_meta <- function(visits = NULL, patients = NULL, readings = NULL) {
  fx <- lazy_fixtures()
  one <- function(kind, name) {
    df <- fx[[name]]
    list(lazy = kind, codeRef = lazy_ref(kind, name), colNames = I(names(df)),
         numericCols = I(names(df)[vapply(df, is.numeric, logical(1))]))
  }
  jsonlite::toJSON(list(visits = one(visits, "visits"), patients = one(patients, "patients"),
                        readings = one(readings, "readings")), auto_unbox = TRUE, null = "null")
}
preset_js <- function(op, table = "visits") {
  sprintf(paste0("p.add({kind:'filter', key:'preset', table:'%2$s', source:'header', condCols:[], ",
                 "conds:[P.rowFilterCondition('%1$s', null, [], null)], specs:[{op:'%1$s', header:true}]});"),
          op, table)
}
preset_keep <- function(df, op) df[sv_rows_order(df, filter = list(op = op)), , drop = FALSE]

test_that("a row-filter preset alone tests every column, with isnan() added on duckdb only", {
  skip_unless_lazy_stack()
  want <- list(
    any_na = "dplyr::if_any(dplyr::everything(), is.na)",
    complete = "dplyr::if_all(dplyr::everything(), ~ !is.na(.x))")
  duck <- list(
    any_na = paste0(want$any_na, " | dplyr::if_any(c(id, sbp, dbp), ~ isnan(.x))"),
    complete = paste0(want$complete, " & dplyr::if_all(c(id, sbp, dbp), ~ !isnan(.x))"))
  for (op in names(want)) {
    for (kind in list(NULL, "arrow", "duckdb")) {
      code <- compose_lazy(preset_meta(kind), preset_js(op))
      cond <- if (identical(kind, "duckdb")) duck[[op]] else want[[op]]
      expect_match(code, paste0("dplyr::filter(", cond, ")"), fixed = TRUE, info = kind)
      expect_parses(code)
      env <- lazy_env(list(visits = kind))
      got <- if (is.null(kind)) eval(parse(text = code), env) else run_code(code, env)
      if (!is.null(kind)) expect_same_rows(got, preset_keep(lazy_fixtures()$visits, op), info = paste(kind, op))
    }
  }
})

test_that("a preset after a join tests the card's own columns under their names there", {
  skip_unless_lazy_stack()
  fx <- lazy_fixtures()
  visits <- fx$visits
  join <- function(x, y) dplyr::left_join(x, y, by = "id", relationship = "many-to-many")
  cases <- list(
    # visit 9 has no patient: the join's NA columns must not count
    "join" = list(
      body = sprintf(join_js, "left_join"), right = "patients", own = "c(id, sbp, dbp, site)",
      want = function(v) join(v, fx$patients)),
    # sbp and dbp clash with the right table and become sbp.x, dbp.x
    "suffix" = list(
      body = "p.addJoinKey('visits', 'readings', 'id', 'id', 'left_join');", right = "readings",
      own = "c(id, sbp.x, dbp.x, site)", want = function(v) join(v, fx$readings)),
    "rename before the join" = list(
      body = paste("p.add({kind:'rename', table:'visits', from:'sbp', to:'systolic'});",
                   "p.addJoinKey('visits', 'readings', 'id', 'id', 'left_join');"),
      right = "readings", own = "c(id, systolic, dbp.x, site)",
      want = function(v) join(dplyr::rename(v, systolic = sbp), fx$readings)),
    "rename between the join and the preset" = list(
      body = paste("p.addJoinKey('visits', 'readings', 'id', 'id', 'left_join');",
                   "p.add({kind:'rename', table:'visits', from:'sbp.x', to:'first'});"),
      right = "readings", own = "c(id, first, dbp.x, site)",
      want = function(v) dplyr::rename(join(v, fx$readings), first = sbp.x)),
    # the right table has a column of its own that the card also has
    "right table with steps" = list(
      body = paste("p.add({kind:'mutate', table:'patients', name:'site', expr:'age %/% 10'});",
                   "p.addJoinKey('visits', 'patients', 'id', 'id', 'left_join');"),
      right = "patients", own = "c(id, sbp, dbp, site.x)",
      want = function(v) join(v, dplyr::mutate(fx$patients, site = age %/% 10))),
    "added column" = list(
      body = "p.add({kind:'mutate', table:'visits', name:'gap', expr:'sbp - dbp'});", right = NULL,
      own = "c(id, sbp, dbp, site)", want = function(v) dplyr::mutate(v, gap = sbp - dbp)),
    # the preset is written before the rename: it names the column as it was there
    "rename after the preset" = list(
      body = "p.addJoinKey('visits', 'readings', 'id', 'id', 'left_join');", right = "readings",
      after = "p.add({kind:'rename', table:'visits', from:'id', to:'who'});", own = "c(id, sbp.x, dbp.x, site)",
      want = function(v) dplyr::rename(join(v, fx$readings), who = id))
  )
  for (nm in names(cases)) {
    cs <- cases[[nm]]
    for (op in c("any_na", "complete")) {
      for (kinds in list(list(), list(visits = "duckdb", patients = "duckdb", readings = "duckdb"),
                         list(visits = "arrow", patients = "arrow", readings = "arrow"),
                         list(visits = "arrow", patients = "duckdb", readings = "duckdb"))) {
        info <- paste(nm, op, paste(unlist(kinds), collapse = "/"))
        code <- compose_lazy(do.call(preset_meta, kinds), paste(cs$body, preset_js(op), cs$after))
        fun <- if (op == "any_na") "if_any" else "if_all"
        expect_match(code, paste0("dplyr::", fun, "(", cs$own, ", "), fixed = TRUE, info = info)
        env <- lazy_env(kinds)
        got <- if (length(kinds)) run_code(code, env) else {
          suppressWarnings(eval(parse(text = code), env))
          get("visits", env)
        }
        # in memory the script's last line is the chain itself
        if (!length(kinds)) got <- suppressWarnings(eval(parse(text = code), lazy_env()))
        expect_same_rows(got, cs$want(preset_keep(visits, op)), info = info)
      }
    }
  }
})

# if_any() / if_all() in filter() cannot see the grouping columns of a grouped data frame or duckdb
# table. The oracle: the chain without the preset, ungrouped, then the card's own columns tested in R.
grouped_fixture <- function() {
  list(d = data.frame(gg = c(1, NA, 2, 3, 3, NaN), h = c("a", "b", "a", NA, "b", "a"),
                      v = c(1, 2, NA, 4, NaN, 6), id = 1:6),
       r = data.frame(gg = c(1, 2, 9), id = c(1L, 3L, 4L), w = c(NA, 5, 6)))
}
# `by`: the grouping of `d`; `rby`: of `r`. The meta is what R sends (sv_card_payload()).
grouped_run <- function(steps, own, op, kind = NULL, by = "gg", rby = character(), group = dplyr::group_by,
                        code_only = FALSE) {
  fx <- grouped_fixture()
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  env <- new.env(parent = globalenv())
  meta <- frames <- list()
  for (nm in names(fx)) {
    tbl <- fx[[nm]]
    if (identical(kind, "duckdb")) {
      DBI::dbWriteTable(con, nm, tbl)
      tbl <- dplyr::tbl(con, nm)
    }
    keys <- if (nm == "d") by else rby
    if (length(keys)) tbl <- group(tbl, dplyr::across(dplyr::all_of(keys)))
    # (group_by() on an Arrow table makes a query, which a card does not keep lazy)
    if (identical(kind, "arrow")) {
      frames[[nm]] <- tbl
      tbl <- arrow::arrow_table(tbl)
    }
    env[[nm]] <- tbl
    card <- sv_card_payload(sv_normalize_cards(stats::setNames(list(tbl), nm))[[1]])
    expect_identical(unlist(card$group_cols), if (length(keys)) keys)
    df <- fx[[nm]]
    meta[[nm]] <- list(lazy = kind, codeRef = nm, colNames = I(names(df)),
                       numericCols = I(names(df)[vapply(df, is.numeric, logical(1))]))
    if (!is.null(card$group_cols)) meta[[nm]]$groupCols <- card$group_cols
  }
  meta <- jsonlite::toJSON(meta, auto_unbox = TRUE, null = "null")
  before <- compose_lazy(meta, steps)
  code <- compose_lazy(meta, paste(steps, preset_js(op, "d")))
  if (code_only) return(code)
  run <- function(text) {
    if (!nzchar(text)) return(as.data.frame(dplyr::collect(env$d)))
    here <- list2env(as.list(env), parent = globalenv())
    # arrow's summarise() and to_duckdb() take the grouping off the Table they are given: a new one each run
    for (nm in names(frames)) here[[nm]] <- arrow::arrow_table(frames[[nm]])
    # the script's value is the chain
    as.data.frame(dplyr::collect(eval(parse(text = text), here)))
  }
  all <- run(before)
  missing <- rowSums(is.na(all[own])) > 0
  list(code = code, want = all[if (op == "any_na") missing else !missing, , drop = FALSE],
       got = tryCatch(run(code), error = function(e) paste("ERROR:", conditionMessage(e))))
}
grouped_steps <- list(
  alone = list(js = "", own = c("gg", "h", "v", "id")),
  "all columns" = list(js = "", own = c("gg", "h", "v", "id"), by = c("gg", "h", "v", "id")),
  "two groups" = list(js = "", own = c("gg", "h", "v", "id"), by = c("gg", "h")),
  rename = list(js = "p.add({kind:'rename', table:'d', from:'gg', to:'k k'});", own = c("k k", "h", "v", "id")),
  overwrite = list(js = "p.add({kind:'mutate', table:'d', name:'gg', expr:'v * 2'});", own = c("gg", "h", "v", "id")),
  "overwrite by text" = list(js = "p.add({kind:'mutate', table:'d', name:'gg', expr:'h'});", own = c("gg", "h", "v", "id")),
  "added column" = list(js = "p.add({kind:'mutate', table:'d', name:'z', expr:'v * 2'});", own = c("gg", "h", "v", "id")),
  recode = list(js = "p.add({kind:'recode', table:'d', col:'gg', map:[{from:'3', to:'7'}], numeric:true});",
                own = c("gg", "h", "v", "id")),
  "join by the group" = list(js = "p.addJoinKey('d', 'r', 'gg', 'gg', 'left_join');", own = c("gg", "h", "v", "id.x")),
  "semi join" = list(js = "p.addJoinKey('d', 'r', 'id', 'id', 'semi_join');", own = c("gg", "h", "v", "id")),
  "right table grouped" = list(js = "p.addJoinKey('d', 'r', 'gg', 'gg', 'left_join');", own = c("gg", "h", "v", "id.x"),
                               by = character(), rby = "w"),
  "both grouped" = list(js = "p.addJoinKey('d', 'r', 'gg', 'gg', 'full_join');", own = c("gg", "h", "v", "id.x"), rby = "w"),
  "own summarise" = list(js = "p.add({kind:'summarise', table:'d', groups:['h'], aggs:[{fn:'n'}]});", own = "h"),
  "summarise by the table's group" = list(js = "p.add({kind:'summarise', table:'d', groups:[], aggs:[{fn:'n'}]});", own = "gg"),
  "summarise by the table's two groups" = list(js = "p.add({kind:'summarise', table:'d', groups:[], aggs:[{fn:'n'}]});",
                                               own = c("gg", "h"), by = c("gg", "h")),
  wider = list(js = "p.add({kind:'reshape', table:'d', type:'pivot_wider', namesFrom:'h', valuesFrom:'v'});",
               own = c("gg", "id")),
  longer = list(js = "p.add({kind:'reshape', table:'d', type:'pivot_longer', cols:['v','id']});", own = c("gg", "h")),
  "longer over the group" = list(js = "p.add({kind:'reshape', table:'d', type:'pivot_longer', cols:['gg','v']});",
                                 own = c("h", "id"), by = c("gg", "h")))

test_that("a preset on a grouped table keeps the rows the card shows, wherever the chain takes the grouping", {
  skip_unless_lazy_stack()
  for (nm in names(grouped_steps)) for (kind in list(NULL, "duckdb", "arrow")) for (op in c("any_na", "complete")) {
    cs <- grouped_steps[[nm]]
    # tidyr on duckdb has its own ways with a grouping column a pivot uses up
    if (identical(kind, "duckdb") && nm %in% c("longer over the group")) next
    res <- suppressWarnings(suppressMessages(
      grouped_run(cs$js, cs$own, op, kind, by = cs$by %||% "gg", rby = cs$rby %||% character())))
    info <- paste(nm, kind %||% "memory", op, res$code, sep = "\n")
    if (is.character(res$got)) fail(paste(info, res$got, sep = "\n")) else expect_same_rows(res$got, res$want, info = info)
  }
})

test_that("a grouping column that a join gives a suffix is no longer one: memory runs, duckdb says so", {
  skip_unless_lazy_stack()
  js <- "p.addJoinKey('d', 'r', 'id', 'id', 'left_join');"
  for (op in c("any_na", "complete")) {
    res <- grouped_run(js, c("gg.x", "h", "v", "id"), op)
    expect_same_rows(res$got, res$want, info = res$code)
    # dbplyr still holds the old name as the group: the first if_any() after it stops, with no rows given
    expect_match(suppressWarnings(grouped_run(js, c("gg.x", "h", "v", "id"), op, "duckdb")$got), "^ERROR")
  }
})

test_that("a rowwise card's preset keeps the rows the card shows", {
  skip_unless_lazy_stack()
  for (op in c("any_na", "complete")) for (by in list("gg", c("gg", "h"))) {
    res <- grouped_run("", c("gg", "h", "v", "id"), op, by = by,
                       group = function(tbl, ...) dplyr::rowwise(tbl, dplyr::all_of(by)))
    expect_same_rows(res$got, res$want, info = res$code)
  }
})

test_that("custom code that groups the table is asked for its groups in memory, and is an error on duckdb", {
  skip_unless_lazy_stack()
  own <- c("gg", "h", "v", "id")
  custom <- "p.add({kind:'custom', code:'d <- dplyr::group_by(d, h)'});"
  for (op in c("any_na", "complete")) {
    for (by in list(character(), "h")) {
      res <- grouped_run(custom, own, op, by = by)
      # the chain alone writes nothing after the custom code: its value is the table
      expect_same_rows(res$got, res$want, info = res$code)
    }
    # grouped by another column than the card: naming the columns stops, with no rows given
    expect_match(grouped_run(custom, own, op, by = "gg")$got, "^ERROR")
    expect_match(suppressWarnings(grouped_run(custom, own, op, "duckdb", by = character())$got), "^ERROR")
    # custom code about something else, the auto-clean code and no custom code leave the preset as it was
    plain <- paste0("dplyr::filter(", if (op == "any_na") "dplyr::if_any(dplyr::everything(), is.na))"
                    else "dplyr::if_all(dplyr::everything(), ~ !is.na(.x)))")
    for (code in c("", "p.add({kind:'custom', code:'x <- 1'});",
                   "p.add({kind:'custom', code:'d <- dplyr::mutate(d, v = v)', label:'auto-clean'});")) {
      expect_match(grouped_run(code, own, op, by = character(), code_only = TRUE), plain, fixed = TRUE)
    }
  }
})

test_that("the grouping goes with a card only when there is one, and the other filters do not need it", {
  skip_if_not_installed("dplyr")
  d <- data.frame(gg = c(1, NA, 2), s = c("", NA, "NA"), id = 1:3)
  wire <- function(x) sv_card_payload(sv_normalize_cards(list(d = x))[[1]])
  tag <- function(x) as.character(render_card_tag(sv_normalize_cards(list(d = x))[[1]]))
  expect_false("group_cols" %in% names(wire(d)))
  expect_no_match(tag(d), "data-group-cols", fixed = TRUE)
  g <- dplyr::group_by(d, gg, s)
  expect_identical(wire(g)$group_cols, list("gg", "s"))
  expect_match(tag(g), "data-group-cols=\"[&quot;gg&quot;,&quot;s&quot;]\"", fixed = TRUE)
  expect_identical(wire(dplyr::rowwise(d))$group_cols, NULL)
  # everything else on the wire is the plain table's
  expect_identical(wire(g)$naCounts, wire(d)$naCounts)
  # a filter that names its column sees a grouping column, with every option
  js <- "p.add({kind:'filter', table:'d', conds:['x'], specs:[{col:'%s', op:'%s', val:'', numeric:%s, type:'%s', header:true%s}]});"
  for (op in c("is_na", "not_na")) {
    for (cs in list(list("gg", "true", "numeric", ", inf:true, sentinels:'2'"),
                    list("s", "false", "character", ", blank:true, sentinels:'NA'"))) {
      code <- compose_lazy("{d: {}}", sprintf(js, cs[[1]], op, cs[[2]], cs[[3]], cs[[4]]))
      expect_identical(eval(parse(text = code), list(d = g))$id, eval(parse(text = code), list(d = d))$id, info = code)
    }
  }
  expect_identical(sv_derive_missing_rows(list(d = g), list(col = "gg"))$id, 2L)
})

test_that("a preset on a table with no columns or no number column gives code that runs", {
  skip_unless_lazy_stack()
  meta <- function(cols, num, kind) {
    jsonlite::toJSON(list(t = list(lazy = kind, codeRef = "t", colNames = I(cols), numericCols = I(num))),
                     auto_unbox = TRUE, null = "null")
  }
  df <- data.frame(s = c("a", NA), stringsAsFactors = FALSE)
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "t", df)
  for (op in c("any_na", "complete")) {
    code <- compose_lazy(meta("s", character(), "duckdb"), preset_js(op, "t"))
    expect_false(grepl("isnan", code, fixed = TRUE))
    env <- new.env(parent = globalenv())
    env$t <- dplyr::tbl(con, "t")
    expect_equal(run_code(code, env)$s, preset_keep(df, op)$s)
    code <- compose_lazy(meta(character(), character(), NULL), preset_js(op, "t"))
    expect_parses(code)
    env$t <- data.frame()
    expect_equal(nrow(eval(parse(text = code), env)), 0L)
  }
})

# ---- "is missing" on a column an earlier step made or overwrote ----

test_that("is_na on a duckdb column a step retyped or computed keeps the rows R keeps", {
  skip_unless_lazy_stack()
  df <- data.frame(id = 1:8, x = c(1, NA, 0, NaN, Inf, -99, 5, -5), y = c(1, 1, 0, 1, 1, 1, 0, 0),
                   s = c("a", NA, "", " \t", "NA", "-99", "5", "Unknown"), stringsAsFactors = FALSE)
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "t", df)
  mem <- list2env(list(t = df), parent = globalenv())
  duck <- list2env(list(t = dplyr::tbl(con, "t")), parent = globalenv())
  num <- list(numeric = TRUE, type = "numeric")
  txt <- list(numeric = FALSE, type = "character")
  mut <- function(name, expr) list(kind = "mutate", table = "t", name = name, expr = expr)
  cases <- list(
    list(what = "a number made text", steps = list(mut("x", "ifelse(id == 2L, NA, 'z')")), col = "x", is = num),
    list(what = "a number made text, inf", steps = list(mut("x", "as.character(id)")), col = "x", is = num, opts = list(inf = TRUE)),
    list(what = "a number made text, sentinels", steps = list(mut("x", "as.character(id)")), col = "x", is = num,
         opts = list(sentinels = "3, 99", inf = TRUE)),
    list(what = "0 / 0", steps = list(mut("r", "x / y")), col = "r", is = list(numeric = TRUE, type = "")),
    list(what = "0 / 0, the builder's first idea of a new column", steps = list(mut("r", "x / y")), col = "r",
         is = list(numeric = FALSE, type = "")),
    list(what = "a number overwritten, with every option", steps = list(mut("x", "x / y")), col = "x", is = num,
         opts = list(inf = TRUE, sentinels = "-99")),
    list(what = "text made a number", steps = list(mut("s", "x")), col = "s", is = txt, opts = list(blank = TRUE, sentinels = "-99, 5, a")),
    list(what = "text overwritten", steps = list(mut("s", "ifelse(id == 1L, '', s)")), col = "s", is = txt,
         opts = list(blank = TRUE, sentinels = "NA, Unknown")),
    list(what = "made TRUE / FALSE", steps = list(mut("x", "x > 0")), col = "x", is = num, opts = list(inf = TRUE, sentinels = "1")))
  body <- unlist(lapply(cases, function(case) {
    lapply(c("is_na", "not_na"), function(op) {
      spec <- c(list(col = case$col, op = op, val = ""), case$is, case$opts)
      lapply(c(TRUE, FALSE), function(header) {
        if (header) spec$header <- TRUE
        steps <- c(case$steps, list(list(kind = "filter", table = "t", combine = "and", conds = list("old"),
                                         condCols = list(case$col), specs = list(spec))))
        lapply(list(NULL, "duckdb"), function(kind) {
          meta <- list(t = list(lazy = kind, codeRef = "t", colNames = I(names(df)), numericCols = I(c("id", "x", "y"))))
          sprintf("{ const p = new P.Pipeline(); p.setTables(%s); %s.forEach(s => p.add(s)); out.push(p.compose()); }",
                  jsonlite::toJSON(meta, auto_unbox = TRUE, null = "null"), jsonlite::toJSON(steps, auto_unbox = TRUE))
        })
      })
    })
  }))
  code <- unlist(run_pipeline_js(paste(c("out = [];", body), collapse = "\n")))
  expect_length(code, 8 * length(cases))
  i <- 0
  for (case in cases) {
    kept <- list()
    for (op in c("is_na", "not_na")) for (from in c("header", "builder")) {
      info <- paste(case$what, op, from)
      want <- eval(parse(text = code[i + 1]), mem)$id
      got <- tryCatch(sort(dplyr::collect(eval(parse(text = code[i + 2]), duck))$id), error = function(e) "error")
      expect_identical(got, want, info = paste(info, code[i + 2]))
      kept[[op]] <- want
      i <- i + 2
    }
    expect_setequal(unlist(kept), df$id)
    expect_true(length(kept$is_na) < 8, info = case$what)
  }
  # the 0 / 0 rows are really there: is.na() alone misses them on duckdb
  expect_true(any(grepl("isnan(r)", code, fixed = TRUE)) || any(grepl('typeof(r) %in% c("DOUBLE", "FLOAT")', code, fixed = TRUE)))
})

test_that("is_na on a column no step touched is written as before", {
  one <- function(steps) {
    run_pipeline_js(sprintf("const p = new P.Pipeline();
      p.setTables({t: {lazy: 'duckdb', codeRef: 't', colNames: ['id', 'x', 's'], numericCols: ['id', 'x']}});
      %s
      p.add({kind:'filter', table:'t', conds:['old'], condCols:['x'], combine:'and',
        specs:[{col:'x', op:'is_na', val:'', numeric:true, type:'numeric', inf:true, sentinels:'-99'}]});
      out = p.compose();", steps))
  }
  want <- "dplyr::filter(is.na(x) | isnan(x) | isinf(x) | x %in% c(-99))"
  expect_match(one(""), want, fixed = TRUE)
  expect_match(one("p.add({kind:'mutate', table:'t', name:'z', expr:'x + 1'}); p.add({kind:'arrange', table:'t', cols:[{col:'x'}]});"),
               want, fixed = TRUE)
})
