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
