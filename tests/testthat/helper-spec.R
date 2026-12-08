# Synthetic company-style spec template for the spec tests (no real data).
sv_spec_template <- function(dir) {
  vars <- data.frame(
    Domain = "ADSL",
    `Var Name` = c("USUBJID", "SEX", "AGE"),
    Description = c("Unique Subject Identifier", "Sex", "Age"),
    `Data Type` = c("Text", "Text", "Integer"),
    CT = c(NA, "SEX", NA),
    `Key Order` = c("1", NA, NA),
    Mandatory = c("Required", "Required", NA),
    check.names = FALSE, stringsAsFactors = FALSE
  )
  terms <- data.frame(List = "SEX", Value = c("M", "F"),
                      Meaning = c("Male", "Female"), stringsAsFactors = FALSE)
  xlsx <- file.path(dir, "template.xlsx")
  csv <- file.path(dir, "template.csv")
  writexl::write_xlsx(list(Vars = vars, Terms = terms), xlsx)
  utils::write.csv(vars, csv, row.names = FALSE, na = "")
  c(xlsx = xlsx, csv = csv)
}

# Synthetic REDCap data dictionary in the CSV-export and API spellings.
sv_spec_redcap <- function(dir) {
  rows <- list(
    c("record_id", "enrolment", "text", "Record ID", "", ""),
    c("sex", "enrolment", "radio", "Sex", "1, Male | 2, Female", ""),
    c("consent", "enrolment", "yesno", "Consent given", "", ""),
    c("race", "enrolment", "checkbox", "Race", "1, White |  2 ,  Asian  | 3, Other, specify", ""),
    c("intro", "enrolment", "descriptive", "Welcome", "", ""),
    c("age", "enrolment", "text", "Age", "", "integer"),
    c("visit_date", "followup", "text", "Visit date", "", "date_ymd"),
    c("ae_any", "followup", "truefalse", "Any adverse event", "", "")
  )
  m <- do.call(rbind, rows)
  mk <- function(h) {
    d <- as.data.frame(m, stringsAsFactors = FALSE)
    names(d) <- c(h[1], h[2], h[3], h[4], h[5], h[6])
    d
  }
  csv <- file.path(dir, "dict.csv")
  api <- file.path(dir, "dict_api.csv")
  utils::write.csv(mk(c("Variable / Field Name", "Form Name", "Field Type", "Field Label",
                        "Choices, Calculations, OR Slider Labels",
                        "Text Validation Type OR Show Slider Number")),
                   csv, row.names = FALSE)
  utils::write.csv(mk(c("field_name", "form_name", "field_type", "field_label",
                        "select_choices_or_calculations",
                        "text_validation_type_or_show_slider_number")),
                   api, row.names = FALSE)
  c(csv = csv, api = api)
}

sv_spec_redcap_data <- function() {
  data.frame(
    record_id = c("1", "2", "3"), redcap_event_name = "baseline_arm_1",
    sex = c("1", "2", "3"), consent = c("1", "0", "1"),
    race___1 = c("1", "0", "0"), race___2 = c("0", "1", "0"), race___3 = c("0", "0", "1"),
    age = c("30", "41", "52"), visit_date = c("2026-01-01", "2026-02-01", "2026-03-01"),
    ae_any = c("0", "1", "0"),
    enrolment_complete = "2", followup_complete = "0",
    stringsAsFactors = FALSE
  )
}

# A table that satisfies one dataset of a spec: every variable, the first code in coded columns.
sv_spec_table <- function(mc, ds, n = 4L) {
  vs <- mc$value_spec[mc$value_spec$dataset == ds, ]
  dv <- mc$ds_vars[mc$ds_vars$dataset == ds, ]
  cols <- lapply(dv$variable, function(v) {
    cid <- vs$code_id[vs$variable == v][1]
    ty <- vs$type[vs$variable == v][1]
    if (!is.na(cid) && length(unique(vs$code_id[vs$variable == v])) == 1L) {
      return(rep(mc$codelist$codes[mc$codelist$code_id == cid][[1]][["code"]][1], n))
    }
    if (v == "USUBJID") return(paste0("S-", 1:n))
    if (ty %in% c("integer", "float", "double")) return(as.numeric(1:n))
    rep("x", n)
  })
  stats::setNames(as.data.frame(cols, stringsAsFactors = FALSE, check.names = FALSE), dv$variable)
}

# A DM table that satisfies p21_mock.xlsx: every DM variable, the first code in coded columns.
sv_spec_dm <- function(mc) sv_spec_table(mc, "DM")
