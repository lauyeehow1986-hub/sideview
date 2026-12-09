# Quarto report export. `sv_report_qmd()` is the one writer for the report text; the browser twin
# is SideviewPipeline.reportQmd() in sv-pipeline.js (byte-equal, held by test-report.R).
# Change both together.

# Text that is not code, made safe to write into a .qmd that someone else will render: no inline
# R (a backtick), no shortcode or Pandoc attribute (a brace), no raw HTML, no table break (a pipe).
sv_report_text <- function(x) {
  x <- as.character(x)
  x[is.na(x)] <- ""
  x <- gsub("[\r\n]+", " ", x)
  x <- gsub("&", "&amp;", x, fixed = TRUE)
  x <- gsub("<", "&lt;", x, fixed = TRUE)
  x <- gsub(">", "&gt;", x, fixed = TRUE)
  x <- gsub("`", "&#96;", x, fixed = TRUE)
  x <- gsub("{", "&#123;", x, fixed = TRUE)
  gsub("|", "&#124;", x, fixed = TRUE)
}

# One backtick run longer than any inside `code`, so the code cannot close its own fence.
sv_report_fence <- function(code) {
  m <- gregexpr("`+", code)[[1]]
  longest <- if (m[1] == -1L) 0L else max(attr(m, "match.length"))
  strrep("`", max(3L, longest + 1L))
}

sv_report_table <- function(header, rows) {
  cells <- function(x) paste0("| ", paste(sv_report_text(x), collapse = " | "), " |")
  c(cells(header), paste0("|", paste(rep("---", length(header)), collapse = "|"), "|"),
    vapply(rows, cells, character(1)))
}

#' The text of a report
#' @param model A list, see [sv_report_model()] for what the caller builds.
#' @return One string with LF line endings.
#' @noRd
sv_report_qmd <- function(model) {
  json <- function(x) as.character(jsonlite::toJSON(x, auto_unbox = TRUE))
  out <- c("---", paste0("title: ", json(model$title)), paste0("date: ", json(model$date)),
           "format:", "  html:", "    embed-resources: true", "    toc: true", "---", "")

  n_rows <- as.integer(model$rows_shown %||% 0L)
  out <- c(out, "## What this report shows", "",
           paste("This is a record of how tables were put together in sideview, a tool for viewing and",
                 "joining tables side by side. You do not need sideview to read it."),
           "It lists the steps taken, the R code that does them, how well each join matched, and what each table holds.",
           if (n_rows > 0L) paste0("Shows the first ", n_rows, " rows of each table."
             , if (length(model$hidden)) paste0(" Hidden columns: ",
                paste(sv_report_text(model$hidden), collapse = ", "), ".") else "")
           else "It shows column names, types and counts only, no table values.", "")

  out <- c(out, "## Steps", "")
  steps <- as.character(model$steps)
  out <- c(out, if (length(steps)) paste0(seq_along(steps), ". ", sv_report_text(steps))
           else "No steps were added.", "")

  code <- as.character(model$code %||% "")
  out <- c(out, "## Code", "")
  if (nzchar(code)) {
    fence <- sv_report_fence(code)
    out <- c(out, paste0(fence, "{r}"), "#| eval: false", code, fence, "")
  } else {
    out <- c(out, "No code yet.", "")
  }

  out <- c(out, "## Join checks", "")
  joins <- model$joins
  out <- c(out, if (length(joins)) {
    vapply(joins, function(j) paste0("- **", sv_report_text(j$label), "**: ", sv_report_text(j$summary)),
           character(1))
  } else "No joins were made.", "")

  out <- c(out, "## Tables", "")
  for (tb in model$tables) {
    out <- c(out, paste0("### ", sv_report_text(tb$name)), "",
             paste0(tb$rows, " rows, ", tb$cols, " columns."), "")
    if (length(tb$columns)) {
      out <- c(out, sv_report_table(c("Column", "Type", "Missing", "Distinct"),
        lapply(tb$columns, function(cl) c(cl$name, cl$type, cl$n_missing, cl$n_distinct))), "")
    } else {
      out <- c(out, "No columns.", "")
    }
  }

  if (n_rows > 0L && length(model$samples)) {
    out <- c(out, "## Sample rows", "")
    for (s in model$samples) {
      out <- c(out, paste0("### ", sv_report_text(s$name)), "")
      out <- c(out, if (length(s$rows)) sv_report_table(s$header, s$rows) else "No rows.", "")
    }
  }
  paste0(paste(out, collapse = "\n"), "\n")
}
