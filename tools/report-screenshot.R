# Render a synthetic sideview report with Quarto and screenshot it for the Pharmaverse exports article.
# Needs Quarto (RStudio bundles one; set options(sideview.quarto =) or QUARTO_PATH), chromote and magick.
# Usage: Rscript tools/report-screenshot.R . <out dir>
args <- commandArgs(TRUE); root <- normalizePath(args[1], winslash = "/"); out <- args[2]
dir.create(out, showWarnings = FALSE, recursive = TRUE)
suppressMessages(pkgload::load_all(root, quiet = TRUE))
if (is.null(getOption("sideview.quarto")) && file.exists(q <- "C:/Program Files/RStudio/resources/app/bin/quarto/bin/quarto.exe")) options(sideview.quarto = q)
src <- readLines(file.path(root, "tools/feature-screenshots.R"))
s <- grep("^cdisc = '", src); e <- grep("^',$", src)[1]
eval(parse(text = src[(s + 1):(e - 1)]))  # the same synthetic study as the feature screenshots
tmp <- tempfile("svreport"); dir.create(tmp)
res <- sv_report(list(ae = ae, dm = dm), steps = "ae left join dm on USUBJID",
                 code = "ae %>%\n  dplyr::left_join(dm, by = \"USUBJID\")",
                 joins = list(list(left = "ae", right = "dm", by = list(list(left = "USUBJID", right = "USUBJID")), type = "left_join")),
                 file = file.path(tmp, "sideview-report.qmd"), report_rows = 5, report_hide = "dm.SUBJID")
if (is.null(res$html)) stop("Quarto did not render the report: ", res$note)
b <- chromote::ChromoteSession$new(width = 1100, height = 1300)
b$Emulation$setDeviceMetricsOverride(width = 1100, height = 1300, deviceScaleFactor = 1.5, mobile = FALSE)
b$Page$navigate(paste0("file:///", normalizePath(res$html, winslash = "/")), wait_ = FALSE); b$Page$loadEventFired(); Sys.sleep(1.5)
img <- magick::image_read(jsonlite::base64_dec(b$Page$captureScreenshot(format = "png")$data))
magick::image_write(magick::image_quantize(img, max = 256, dither = FALSE), file.path(out, "report.png"), format = "png")
cat("saved report\n")
