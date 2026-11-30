# A real dm over the synthetic CDISC fixtures: a primary key, an explicit unique key, a foreign key
# from each of two children to one parent, two from one child to one parent, and a non-syntactic name.
sv_dm_fixture <- function() {
  testthat::skip_if_not_installed("dm")
  f <- sv_cdisc_fixtures()
  staff <- data.frame(staff_id = 1:3, role = c("PI", "CRA", "DM lead"), stringsAsFactors = FALSE)
  queries <- data.frame(query_id = 1:4, raised_by = c(1L, 2L, 3L, 1L), closed_by = c(2L, 3L, 1L, 2L))
  d <- dm::dm(dm = f$dm, ae = f$ae, `lab results` = f$lb, staff = staff, queries = queries)
  d <- dm::dm_add_pk(d, dm, c(STUDYID, USUBJID))
  d <- dm::dm_add_uk(d, dm, SUBJID)
  d <- dm::dm_add_pk(d, ae, c(STUDYID, USUBJID, AESEQ))
  d <- dm::dm_add_pk(d, staff, staff_id)
  d <- dm::dm_add_fk(d, ae, c(STUDYID, USUBJID), dm)
  d <- dm::dm_add_fk(d, `lab results`, c(STUDYID, USUBJID), dm)
  d <- dm::dm_add_fk(d, queries, raised_by, staff)
  dm::dm_add_fk(d, queries, closed_by, staff)
}

# The keys of a dm as sorted text, for comparing two dms whatever order their keys were added in.
sv_dm_keyset <- function(x) {
  f <- function(df) sort(vapply(seq_len(nrow(df)), function(i) paste(vapply(df, function(col)
    paste(unlist(unclass(col[i])), collapse = "+"), ""), collapse = "|"), ""))
  list(pk = f(dm::dm_get_all_pks(x)[c("table", "pk_col")]),
       uk = f(subset(dm::dm_get_all_uks(x), kind == "explicit UK", c("table", "uk_col"))),
       fk = f(dm::dm_get_all_fks(x)[c("child_table", "child_fk_cols", "parent_table",
                                      "parent_key_cols")]))
}

# What the browser's dmCode() writes for the cards of a dm, with no joins on the canvas: the cards
# go through sv_card_payload() and the pipeline's own table list (dmCards()), as on the canvas.
sv_dm_code_for <- function(x, expr = NULL, pipe = "%>%") {
  meta <- list()
  for (card in sv_dm_cards(x, expr)) {
    p <- sv_card_payload(card)
    meta[[p$name]] <- list(lazy = p$lazy, codeRef = p$codeRef, dm = p$dm, dmKeys = p$dmKeys,
                           source = p$dataSource, derived = FALSE,
                           tabular = is.data.frame(card$data),
                           colNames = as.list(names(card$data)))
  }
  json <- jsonlite::toJSON(meta, auto_unbox = TRUE, null = "null")
  run_pipeline_js(sprintf(
    "const p = new P.Pipeline({ pipe: %s });\np.setTables(%s);\nout = p.dmCode({});",
    jsonlite::toJSON(pipe, auto_unbox = TRUE), json))
}
