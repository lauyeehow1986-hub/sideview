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
