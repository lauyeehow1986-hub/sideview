# The spec object: one metacore plus where it came from, for spec checks.

#' Read a dataset specification for a spec check
#'
#' Reads a spec into a `sideview_spec` that [sideview()] and friends can check
#' tables against. The layout is detected from the file: a `.xml` is a
#' define.xml, a REDCap data dictionary (`.csv`, `.xlsx`) is spotted by its
#' header, any other `.xlsx`/`.xls` is read as a Pinnacle 21 spec. A company
#' template needs a map from [sv_spec_map()]. A `metacore` object is accepted
#' as is.
#'
#' @param x A path to a spec file, a `metacore` object, or a `sideview_spec`
#'   (returned as is; a `match` given here replaces its `match`).
#' @param layout `"auto"` (default), `"p21"`, `"define"`, `"redcap"` or `"map"`.
#' @param map A [sv_spec_map()] for a company template.
#' @param match Optional named character vector tying cards to spec datasets,
#'   for example `c(my_card = "ADSL")`.
#' @param values For REDCap: `"raw"` keeps the stored codes (`1`, `2`),
#'   `"label"` the choice labels.
#' @param forms For REDCap: `"single"` makes one dataset, `"separate"` one per form.
#' @param dataset For REDCap with `forms = "single"`: the dataset name.
#' @param keys For REDCap: variables that identify a row (for example
#'   `c("record_id", "redcap_event_name")`).
#' @return A `sideview_spec` object.
#' @examplesIf requireNamespace("metacore", quietly = TRUE) && requireNamespace("metatools", quietly = TRUE)
#' spec <- sv_spec(metacore::metacore_example("p21_mock.xlsx"))
#' spec$label
#' @export
sv_spec <- function(x, layout = c("auto", "p21", "define", "redcap", "map"),
                    map = NULL, match = NULL, values = c("raw", "label"),
                    forms = c("single", "separate"), dataset = "REDCAP", keys = NULL) {
  layout <- match.arg(layout)
  values <- match.arg(values)
  forms <- match.arg(forms)
  sv_as_spec(x, substitute(x), layout = layout, map = map, match = match,
             values = values, forms = forms, dataset = dataset, keys = keys)
}

sv_spec_available <- function() {
  requireNamespace("metacore", quietly = TRUE) && requireNamespace("metatools", quietly = TRUE)
}

sv_spec_error <- function(msg) {
  stop(structure(class = c("sideview_spec_error", "error", "condition"),
                 list(message = msg, call = NULL)))
}

sv_spec_layout_name <- function(layout) {
  c(p21 = "P21", define = "define.xml", redcap = "REDCap", map = "template")[[layout]]
}

# Header of the first sheet (or the CSV) without reading the body.
sv_spec_header <- function(path) {
  if (grepl("[.]csv$", path, ignore.case = TRUE)) {
    names(utils::read.csv(path, nrows = 0, check.names = FALSE,
                          fileEncoding = "UTF-8-BOM"))
  } else {
    names(readxl::read_excel(path, n_max = 0))
  }
}

sv_spec_detect <- function(path, map) {
  if (!is.null(map)) return("map")
  if (grepl("[.]xml$", path, ignore.case = TRUE)) return("define")
  is_csv <- grepl("[.]csv$", path, ignore.case = TRUE)
  is_xls <- grepl("[.]xlsx?$", path, ignore.case = TRUE)
  if (!is_csv && !is_xls) {
    sv_spec_error("Can't tell this spec's layout. For a company template, use sv_spec(path, map = sv_spec_map(...)).")
  }
  if (!file.exists(path)) return(if (is_csv) "redcap" else "p21")
  hdr <- tryCatch(sv_spec_header(path), error = function(e) character())
  if (sv_redcap_is_dictionary(hdr)) return("redcap")
  if (is_xls) return("p21")
  sv_spec_error("Can't tell this spec's layout. For a company template, use sv_spec(path, map = sv_spec_map(...)).")
}

sv_as_spec <- function(x, expr, layout = "auto", map = NULL, match = NULL, ...) {
  if (!is.null(match) && (!is.character(match) || is.null(names(match)))) {
    stop("`match` must be a named character vector, like c(my_card = \"ADSL\").", call. = FALSE)
  }
  if (inherits(x, "sideview_spec")) {
    if (!is.null(match)) x$match <- match
    return(x)
  }
  if (!sv_spec_available()) {
    sv_spec_error("Spec check needs the metacore and metatools packages.")
  }
  if (inherits(x, "Metacore")) {
    sym <- if (is.symbol(expr)) expr else NULL
    return(structure(list(
      metacore = x, layout = "metacore", source = list(expr = sym), match = match,
      label = if (is.null(sym)) "metacore object" else paste("metacore object", as.character(sym)),
      ignore = character()
    ), class = "sideview_spec"))
  }
  if (!is.character(x) || length(x) != 1L || is.na(x)) {
    stop("`spec` must be a path to a spec file, a metacore object or a sideview_spec.",
         call. = FALSE)
  }
  dots <- list(...)
  if (identical(layout, "auto")) layout <- sv_spec_detect(x, map)
  if (identical(layout, "map") && is.null(map)) {
    stop("layout = \"map\" needs `map = sv_spec_map(...)`.", call. = FALSE)
  }
  name <- sv_spec_layout_name(layout)
  read <- function() {
    if (!file.exists(x)) stop("File not found: ", x, call. = FALSE)
    switch(layout,
      p21 = list(metacore = metacore::spec_to_metacore(x, verbose = "warn"), ignore = character()),
      define = list(metacore = metacore::define_to_metacore(x, verbose = "warn"), ignore = character()),
      map = list(metacore = sv_read_spec_map(x, map), ignore = character()),
      redcap = sv_read_redcap(
        x, values = dots$values %||% "raw", forms = dots$forms %||% "single",
        dataset = dots$dataset %||% "REDCAP", keys = dots$keys)
    )
  }
  res <- tryCatch(read(), error = function(e) {
    sv_spec_error(paste0("Can't read this spec as the ", name, " layout: ", conditionMessage(e)))
  })
  suffix <- c(p21 = "(P21)", define = "(define.xml)", redcap = "(REDCap)", map = "(template)")[[layout]]
  structure(list(
    metacore = res$metacore, layout = layout,
    source = list(path = x, map = map, values = dots$values %||% "raw",
                  forms = dots$forms %||% "single", dataset = dots$dataset %||% "REDCAP",
                  keys = dots$keys),
    match = match, label = paste(basename(x), suffix), ignore = res$ignore
  ), class = "sideview_spec")
}

# Never throws: a read problem becomes a notice and no spec; reader warnings
# become a notice while the spec is kept.
sv_spec_resolve <- function(spec, expr) {
  if (is.null(spec)) return(list(spec = NULL, notice = NULL))
  warns <- character()
  out <- tryCatch(
    withCallingHandlers(
      sv_as_spec(spec, expr),
      warning = function(w) {
        warns <<- c(warns, conditionMessage(w))
        invokeRestart("muffleWarning")
      }
    ),
    error = function(e) e
  )
  if (inherits(out, "error")) {
    return(list(spec = NULL, notice = paste(c(conditionMessage(out), warns), collapse = "; ")))
  }
  list(spec = out, notice = if (length(warns)) paste(unique(warns), collapse = "; ") else NULL)
}
