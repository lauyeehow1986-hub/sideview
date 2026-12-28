# Quarto report export. `sv_report_qmd()` is the one writer for the report text; the browser twin
# is SideviewPipeline.reportQmd() in sv-pipeline.js (byte-equal, held by test-report.R).
# Change both together.

# Text that is not code, made safe to write into a .qmd that someone else will render: no inline
# R (a backtick), no shortcode or Pandoc attribute (a brace), no raw HTML, no table break (a pipe),
# no link or image (a square bracket: ![x](file) would be read into the HTML on render).
sv_report_text <- function(x) {
  x <- as.character(x)
  x[is.na(x)] <- ""
  x <- gsub("[\r\n]+", " ", x)
  x <- gsub("&", "&amp;", x, fixed = TRUE)
  x <- gsub("<", "&lt;", x, fixed = TRUE)
  x <- gsub(">", "&gt;", x, fixed = TRUE)
  x <- gsub("`", "&#96;", x, fixed = TRUE)
  x <- gsub("{", "&#123;", x, fixed = TRUE)
  x <- gsub("[", "&#91;", x, fixed = TRUE)
  x <- gsub("]", "&#93;", x, fixed = TRUE)
  gsub("|", "&#124;", x, fixed = TRUE)
}

# One backtick run longer than any inside `code`, so the code cannot close its own fence.
sv_report_fence <- function(code) {
  m <- gregexpr("`+", code)[[1]]
  longest <- if (m[1] == -1L) 0L else max(attr(m, "match.length"))
  strrep("`", max(3L, longest + 1L))
}

# A count as digits, never 1e+05 (the JS twin writes String(n)).
sv_report_num <- function(x) {
  x <- as.numeric(x)
  ifelse(is.na(x), "", format(x, scientific = FALSE, trim = TRUE, digits = 15))
}

sv_report_table <- function(header, rows) {
  cells <- function(x) paste0("| ", paste(sv_report_text(x), collapse = " | "), " |")
  c(cells(header), paste0("|", paste(rep("---", length(header)), collapse = "|"), "|"),
    vapply(rows, cells, character(1)))
}

#' The text of a report
#' @param model A list, see sv_report_model() for what the caller builds.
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
           else paste("It shows column names, types and counts only, no values from the tables.",
                     "Steps and code are written as typed and can contain values."), "")

  out <- c(out, "## Steps", "")
  steps <- as.character(model$steps)
  out <- c(out, if (length(steps)) paste0(seq_along(steps), ". ", sv_report_text(steps))
           else "No steps were added.", "")

  code <- as.character(model$code %||% "")
  out <- c(out, "## Code", "")
  if (nzchar(code)) {
    fence <- sv_report_fence(code)
    # a plain highlighted block, not a {r} chunk: Quarto then starts no R, and a line of the code
    # that begins `#|` is only text
    out <- c(out, paste0(fence, "r"), code, fence, "")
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
             paste0(sv_report_num(tb$rows), " rows, ", sv_report_num(tb$cols), " columns."), "")
    # a table profiled from a preview: its Missing and Distinct counts cover only those rows
    if (length(tb$rows_profiled) && !is.na(tb$rows_profiled) && tb$rows_profiled < tb$rows) {
      out <- c(out, paste0("Missing and distinct counts come from the first ", sv_report_num(tb$rows_profiled),
                           " rows."), "")
    }
    if (length(tb$domain) && !is.na(tb$domain) && nzchar(tb$domain)) {
      out <- c(out, paste0("CDISC domain: ", sv_report_text(tb$domain), "."), "")
    }
    if (tb$cols > 0 && tb$rows == 0) out <- c(out, "No rows.", "")
    if (length(tb$columns)) {
      out <- c(out, sv_report_table(c("Column", "Type", "Missing", "Distinct"),
        lapply(tb$columns, function(cl) c(cl$name, cl$type, sv_report_num(cl$n_missing), sv_report_num(cl$n_distinct)))), "")
    } else {
      out <- c(out, "No columns.", "")
    }
    if (length(tb$all_missing)) {
      out <- c(out, paste0("All values are missing in: ", paste(sv_report_text(tb$all_missing), collapse = ", "), "."), "")
    }
  }

  if (n_rows > 0L && length(model$samples)) {
    out <- c(out, "## Sample rows", "")
    for (s in model$samples) {
      out <- c(out, paste0("### ", sv_report_text(s$name)), "")
      out <- c(out, if (!length(s$header)) "No columns."
                    else if (length(s$rows)) sv_report_table(s$header, s$rows) else "No rows.", "")
    }
  }
  paste0(paste(out, collapse = "\n"), "\n")
}

# ---- the model ------------------------------------------------------------------------------

# Checks the two R-only options. Rows: a whole number 0-20 (more is cut to 20); hide: "card.column" names.
sv_report_args <- function(report_rows = 0, report_hide = character()) {
  if (is.null(report_rows)) report_rows <- 0
  if (!is.numeric(report_rows) || length(report_rows) != 1L || is.na(report_rows) || report_rows < 0) {
    stop("`report_rows` must be one number, 0 or more (at most 20 rows are shown).", call. = FALSE)
  }
  if (is.null(report_hide)) report_hide <- character()
  if (!is.character(report_hide) || anyNA(report_hide)) {
    stop("`report_hide` must be a character vector of \"card.column\" names.", call. = FALSE)
  }
  list(rows = as.integer(min(floor(report_rows), 20)), hide = unique(report_hide))
}

# The one-line join summary: twin of describeDiagnostics() in sv-pipeline.js.
sv_join_summary <- function(d, type = "left_join", x_name = "x") {
  if (!is.null(d$error)) return(as.character(d$error))
  rows <- d$rows[[type %||% "left_join"]]
  rel <- c("one-to-one" = "1:1", "one-to-many" = "1:m", "many-to-one" = "m:1",
           "many-to-many" = "m:m")[d$relationship]
  if (is.na(rel)) rel <- d$relationship
  paste0(unname(rel), " \u00b7 ", floor(100 * d$match_rate_x + 0.5), "% of ", x_name, " matched \u00b7 ",
         if (is.null(rows)) "" else paste0(format(rows, big.mark = ",", scientific = FALSE, trim = TRUE), " rows"))
}

sv_report_in_memory <- function(tb) is.data.frame(tb)

# The first `n` rows of one table as text cells (a matrix). A lazy table brings back only these rows.
sv_report_cells <- function(tb, n) {
  df <- if (inherits(tb, "sv_preview_table")) tb$data
        else if (is.data.frame(tb)) tb
        else dplyr::collect(utils::head(tb, n))
  df <- utils::head(as.data.frame(df), n)
  cols <- lapply(df, function(col) {
    v <- if (is.list(col)) vapply(col, function(z) paste(format(z), collapse = ", "), character(1))
         else as.character(col)
    v[is.na(v)] <- ""
    v
  })
  list(header = names(df), cols = cols, n = nrow(df))
}

sv_report_model <- function(tables, steps, code, joins, rows, hide, title, date, cdisc = FALSE, derived = character()) {
  nms <- names(tables) %||% rep("", length(tables))
  nms[!nzchar(nms)] <- paste0("table_", seq_along(tables))[!nzchar(nms)]
  # one key per position, so two tables with one name never share a codebook
  keys <- if (anyDuplicated(nms)) paste0("t", seq_along(tables)) else nms
  cb <- sv_codebook(stats::setNames(tables, keys), cdisc = cdisc)
  dups <- unique(nms[duplicated(nms)])
  if (length(dups)) {
    warning("More than one table is named ", paste0("'", dups, "'", collapse = ", "),
            ": no sample rows are shown for ", if (length(dups) == 1L) "it." else "them.", call. = FALSE)
  }
  all_cols <- character()
  tbl_out <- list()
  samples <- list()
  for (i in seq_along(tables)) {
    tb <- tables[[i]]
    nm <- nms[i]
    cbi <- cb[cb$table == keys[i], , drop = FALSE]
    cbi <- cbi[order(cbi$position), , drop = FALSE]
    n_rows <- if (is.data.frame(tb)) nrow(tb) else if (nrow(cbi)) as.numeric(cbi$n[1]) else 0
    cols <- lapply(seq_len(nrow(cbi)), function(j) {
      list(name = cbi$column[j], type = cbi$class[j], n_missing = cbi$n_missing[j],
           n_distinct = cbi$n_distinct[j])
    })
    all_cols <- c(all_cols, paste0(nm, ".", cbi$column))
    allna <- cbi$column[n_rows > 0 & cbi$n_missing >= cbi$n]
    tbl_out[[i]] <- list(name = nm, rows = n_rows, cols = nrow(cbi), columns = cols,
                         rows_profiled = if (nrow(cbi)) as.numeric(cbi$rows_profiled[1]) else n_rows,
                         all_missing = as.character(allna),
                         domain = if (nrow(cbi)) as.character(cbi$domain[1]) else NA_character_)
    if (rows > 0L && !nm %in% dups) {
      cl <- sv_report_cells(tb, rows)
      for (j in seq_along(cl$header)) {
        hit <- paste0(nm, ".", cl$header[j]) %in% hide ||
          (nm %in% derived && any(endsWith(hide, paste0(".", cl$header[j]))))
        if (hit) cl$cols[[j]][] <- "[hidden]"
      }
      body <- lapply(seq_len(cl$n), function(r) vapply(cl$cols, function(v) v[r], character(1)))
      samples[[length(samples) + 1L]] <- list(name = nm, header = cl$header, rows = body)
    }
  }
  if (rows > 0L) {
    miss <- setdiff(hide, all_cols)
    if (length(miss)) {
      warning("report_hide names no column: ", paste(miss, collapse = ", "), call. = FALSE)
    }
  }
  jl <- lapply(joins, function(j) {
    by <- j$by
    if (is.data.frame(by)) by <- lapply(seq_len(nrow(by)), function(i) as.list(by[i, , drop = FALSE]))
    lc <- vapply(by, function(p) as.character(p$left), character(1))
    rc <- vapply(by, function(p) as.character(p$right), character(1))
    type <- j$type %||% "left_join"
    summary <- tryCatch({
      xi <- match(j$left, nms)
      yi <- match(j$right, nms)
      if (is.na(xi) || is.na(yi)) stop("Not checked: a table is not on the canvas.", call. = FALSE)
      if (!sv_report_in_memory(tables[[xi]]) || !sv_report_in_memory(tables[[yi]])) {
        stop("Not checked: a table is not held in memory.", call. = FALSE)
      }
      d <- sv_join_diagnostics(tables[[xi]], tables[[yi]], by = stats::setNames(rc, lc),
                               x_name = j$left, y_name = j$right,
                               rule = sv_rule_from_shiny(j$rule),
                               na_matches = if (isTRUE(j$na_never)) "never" else "na")
      sv_join_summary(d, type, j$left)
    }, error = function(e) conditionMessage(e))
    list(label = paste0(j$left, " to ", j$right), summary = summary)
  })
  list(title = title, date = date, steps = as.character(unlist(steps)), code = code, joins = jl,
       tables = tbl_out, rows_shown = rows, hidden = hide, samples = samples)
}

# ---- Quarto ---------------------------------------------------------------------------------

# Where Quarto is: the `sideview.quarto` option, the PATH, then the copy RStudio carries.
# Never installed or downloaded by the package. "" when none is found.
sv_quarto_path <- function() {
  opt <- getOption("sideview.quarto")
  if (is.character(opt) && length(opt) == 1L && nzchar(opt) && file.exists(opt)) return(opt)
  p <- unname(Sys.which("quarto"))
  if (nzchar(p)) return(p)
  exe <- if (.Platform$OS.type == "windows") "quarto.exe" else "quarto"
  cands <- c(
    file.path(dirname(Sys.getenv("RSTUDIO_PANDOC", unset = "")), "quarto", "bin", exe),
    file.path(Sys.getenv("RSTUDIO_PANDOC", unset = ""), "..", "quarto", "bin", exe),
    file.path("C:/Program Files/RStudio/resources/app/bin/quarto/bin", exe),
    file.path("/usr/lib/rstudio/resources/app/bin/quarto/bin", exe),
    file.path("/Applications/RStudio.app/Contents/Resources/app/quarto/bin", exe)
  )
  cands <- cands[file.exists(cands)]
  if (length(cands)) normalizePath(cands[1], winslash = "/") else ""
}

# Where the gadget's "Export report" writes: an RStudio save dialog when there is one, else a new
# file in the working directory. NULL when the user cancels.
sv_choose_report_path <- function() {
  if (rstudioapi::isAvailable() && rstudioapi::hasFun("selectFile")) {
    path <- rstudioapi::selectFile(
      caption = "Save report", label = "Save", path = file.path(getwd(), "sideview-report.qmd"),
      filter = "Quarto report (*.qmd)", existing = FALSE
    )
    if (is.null(path) || !nzchar(path)) return(NULL)
    if (!grepl("\\.qmd$", path, ignore.case = TRUE)) path <- paste0(path, ".qmd")
    return(path)
  }
  path <- file.path(getwd(), "sideview-report.qmd")
  i <- 1L
  while (file.exists(path)) {
    i <- i + 1L
    path <- file.path(getwd(), sprintf("sideview-report_%d.qmd", i))
  }
  path
}

# The render itself. It uses nothing from the package, so a background R process can run it.
# The .qmd is copied to a folder of its own first: inside a Quarto project (a _quarto.yml above it)
# Quarto would send the HTML to the project's output-dir and add folders there. The HTML is copied
# back next to the .qmd. Returns list(html, note); never an error.
sv_report_render_job <- function(q, qmd) {
  work <- tempfile("svrep")
  dir.create(work)
  on.exit(unlink(work, recursive = TRUE), add = TRUE)
  src <- file.path(work, "report.qmd")
  file.copy(qmd, src)
  old <- setwd(work)
  on.exit(setwd(old), add = TRUE, after = FALSE)
  out <- suppressWarnings(tryCatch(
    system2(q, c("render", "report.qmd", "--to", "html"), stdout = TRUE, stderr = TRUE),
    error = function(e) structure(conditionMessage(e), status = 1L)))
  status <- attr(out, "status")
  if (!is.null(status) && !identical(as.integer(status), 0L)) {
    first <- utils::head(trimws(out[nzchar(trimws(out))]), 1L)
    return(list(html = NULL, note = paste0("Quarto could not make the HTML copy: ",
                                           if (length(first)) first else "it stopped with an error.")))
  }
  made <- file.path(work, "report.html")
  if (!file.exists(made)) return(list(html = NULL, note = "Quarto ran but wrote no HTML copy."))
  html <- sub("\\.qmd$", ".html", qmd, ignore.case = TRUE)
  if (identical(html, qmd)) html <- paste0(qmd, ".html")
  if (!isTRUE(file.copy(made, html, overwrite = TRUE))) {
    return(list(html = NULL, note = "Quarto made the HTML copy but it could not be saved next to the .qmd."))
  }
  list(html = html, note = NULL)
}

# Renders `qmd` to HTML next to it. Never an error: the .qmd stays, and `note` says why no HTML.
sv_report_render <- function(qmd) {
  q <- sv_quarto_path()
  if (!nzchar(q)) {
    return(list(html = NULL, note = paste("Quarto was not found, so only the .qmd was written.",
                                          "Install Quarto or render the .qmd in RStudio.")))
  }
  sv_report_render_job(q, qmd)
}

# The same render, but the R session stays free: in a background process when callr is there
# (the gadget keeps answering while Quarto runs), else on the next turn of the event loop.
# `done(res)` gets list(html, note).
sv_report_render_async <- function(qmd, done) {
  q <- sv_quarto_path()
  if (nzchar(q) && requireNamespace("callr", quietly = TRUE)) {
    p <- tryCatch(callr::r_bg(sv_report_render_job, list(q = q, qmd = qmd), supervise = TRUE),
                  error = function(e) NULL)
    if (!is.null(p)) {
      poll <- function() {
        if (p$is_alive()) return(later::later(poll, 0.3))
        done(tryCatch(p$get_result(),
                      error = function(e) list(html = NULL, note = paste("Quarto could not make the HTML copy:",
                                                                         conditionMessage(e)))))
      }
      later::later(poll, 0.3)
      return(invisible(NULL))
    }
  }
  later::later(function() done(sv_report_render(qmd)), 0)
  invisible(NULL)
}

#' Write a Quarto report of how tables were joined
#'
#' Writes a `.qmd` that explains the steps taken, shows the code, the join checks and what each
#' table holds, so a colleague who has never used sideview can read it. When Quarto is found
#' (on the `PATH`, or the copy bundled with RStudio) an HTML copy is rendered too. The report
#' never runs the code in it, and Quarto is not installed or downloaded.
#'
#' By default only names, types and counts are written, no table values. Set `report_rows` to
#' show the first rows of each table, and `report_hide` to blank some columns.
#'
#' @param tables A named list of data frames (or lazy tables).
#' @param steps A character vector, one sentence per step.
#' @param code The R code of the pipeline, as one string (`""` for none).
#' @param joins A list of joins, each `list(left, right, by = list(list(left, right)), type)`.
#' @param file Where to write the `.qmd`.
#' @param render Also render HTML when Quarto is found.
#' @param report_rows How many rows of each table to show, 0 (the default) to 20.
#' @param report_hide `"card.column"` names shown as `[hidden]` in the sample rows.
#' @param cdisc As for [sv_codebook()].
#' @return Invisibly, `list(qmd, html, note)`: the paths (`html` is `NULL` when not rendered) and
#'   why there is no HTML.
#' @examples
#' f <- tempfile(fileext = ".qmd")
#' sv_report(list(mtcars = mtcars), steps = "Look at mtcars", file = f, render = FALSE)
#' @export
sv_report <- function(tables, steps = character(), code = "", joins = list(),
                      file = "sideview-report.qmd", render = TRUE, report_rows = 0,
                      report_hide = character(), cdisc = "auto") {
  # one table, not a list of tables: a data frame, or a lazy table (which is a list underneath)
  if (!is.list(tables) || is.data.frame(tables) || inherits(tables, c("tbl_lazy", "arrow_dplyr_query"))) {
    tables <- list(table = tables)
  }
  code <- if (is.character(code)) paste(code[!is.na(code)], collapse = "\n") else ""
  args <- sv_report_args(report_rows, report_hide)
  cdisc <- sv_cdisc_check_arg(cdisc)
  derived <- attr(tables, "derived")
  model <- sv_report_model(tables, steps, code, joins, args$rows, args$hide, derived = derived,
                           title = "Sideview report", date = format(Sys.Date()), cdisc = cdisc)
  qmd <- sv_report_qmd(model)
  dir.create(dirname(file), recursive = TRUE, showWarnings = FALSE)
  writeBin(charToRaw(enc2utf8(qmd)), file)
  res <- if (isTRUE(render)) sv_report_render(normalizePath(file, winslash = "/"))
         else list(html = NULL, note = NULL)
  invisible(list(qmd = file, html = res$html, note = res$note))
}
