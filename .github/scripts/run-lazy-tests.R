# Runs every test in test-lazy.R and in the other slow files (they call skip_on_cran()) and fails
# the job when part of it did not run.
# testthat reports a skip as green, so a skip for CRAN mode (NOT_CRAN not true) or for
# a missing package or Node.js fails the job here.
# Every file with a test skipped on CRAN for being slow belongs in this list; the files skipped whole come first.
slow <- c("spec", "app", "spec-code", "module", "diagnostics", "dm", "stack", "pipeline", "derive-code", "join-rules",
          "lazy", "filter-contract", "missing", "supp", "dm-code", "describe", "derive", "cdisc", "cdisc-keys", "codebook",
          "report-model")
res <- testthat::test_local(filter = sprintf("^(%s)$", paste(slow, collapse = "|")), reporter = "silent", stop_on_failure = FALSE)
df <- as.data.frame(res)
skips <- unlist(lapply(res, function(t) {
  vapply(t$results, function(e) if (inherits(e, "expectation_skip")) conditionMessage(e) else NA_character_, "")
}))
skips <- skips[!is.na(skips)]
message(sprintf("lazy: %d passed, %d failed, %d skipped, %d errors",
                sum(df$passed), sum(df$failed), sum(df$skipped), sum(df$error)))
if (length(skips)) message(paste("SKIPPED", unique(skips), collapse = "\n"))
for (t in res) for (e in t$results) if (inherits(e, "expectation_failure") || inherits(e, "expectation_error"))
  message("FAILED [", t$test, "]: ", substr(gsub("\n", " | ", conditionMessage(e)), 1, 700))
bad <- character()
if (sum(df$failed) > 0 || any(df$error)) bad <- c(bad, "failed expectations or errors")
if (sum(df$passed) == 0) bad <- c(bad, "0 passed expectations")
if (any(grepl("On CRAN|not installed|cannot be loaded|Node.js", skips))) bad <- c(bad, "tests skipped for CRAN mode, a missing package or Node.js")
if (length(bad)) {
  message(paste0("FAIL ", bad, collapse = "\n"))
  quit(status = 1)
}
