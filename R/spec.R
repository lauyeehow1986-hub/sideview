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
  auto <- identical(layout, "auto")
  if (auto) layout <- sv_spec_detect(x, map)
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
    # auto takes any other .xlsx for P21, so a company template ends up here
    hint <- if (auto && layout == "p21" && file.exists(x)) {
      " For a company template, use sv_spec(path, map = sv_spec_map(...)) in R."
    }
    why <- conditionMessage(e)
    if (!is.null(hint) && !grepl("[.!?][[:space:]]*$", why)) why <- paste0(why, ".")
    sv_spec_error(paste0("Can't read this spec as the ", name, " layout: ", why, hint))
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

# A notice for the browser names the spec file only: every spelling of its path
# (as given, expanded, normalised with either slash) becomes its basename.
sv_spec_scrub <- function(msg, path) {
  if (is.null(msg) || is.null(path) || !is.character(path) || length(path) != 1L ||
      is.na(path) || !nzchar(path)) {
    return(msg)
  }
  forms <- unique(c(
    path, path.expand(path),
    normalizePath(path, winslash = "/", mustWork = FALSE),
    normalizePath(path, winslash = "\\", mustWork = FALSE),
    chartr("\\", "/", path), chartr("/", "\\", path)
  ))
  forms <- forms[nzchar(forms) & forms != basename(path)]
  forms <- forms[order(-nchar(forms))]
  for (f in forms) msg <- gsub(f, basename(path), msg, fixed = TRUE)
  msg
}

# Never throws: a read problem becomes a notice and no spec; reader warnings
# become a notice while the spec is kept. `notice` is for the browser (the spec
# file by its basename, see sv_spec_scrub()); `notice_full` is the same text
# with the full path, for an R warning().
sv_spec_resolve <- function(spec, expr) {
  if (is.null(spec)) return(list(spec = NULL, notice = NULL, notice_full = NULL))
  path <- if (inherits(spec, "sideview_spec")) spec$source$path else if (is.character(spec)) spec
  warns <- character()
  out <- tryCatch(
    withCallingHandlers(
      sv_as_spec(spec, expr),
      warning = function(w) {
        warns <<- c(warns, sv_spec_plain(conditionMessage(w)))
        invokeRestart("muffleWarning")
      }
    ),
    error = function(e) e
  )
  full <- if (inherits(out, "error")) {
    paste(c(sv_spec_plain(conditionMessage(out)), warns), collapse = "; ")
  } else if (length(warns)) {
    paste(unique(warns), collapse = "; ")
  }
  list(spec = if (!inherits(out, "error")) out, notice = sv_spec_scrub(full, path),
       notice_full = full)
}

# The message for a spec that could not be read. The readers' own errors already
# start by saying so: don't say it twice.
sv_spec_fail_text <- function(notice) {
  if (is.null(notice) || !nzchar(notice)) return("Can't read this spec.")
  if (startsWith(notice, "Can't read this spec") || startsWith(notice, "Can't tell this spec's layout")) {
    return(notice)
  }
  paste0("Can't read this spec: ", notice)
}

# Message text without the colour codes RStudio adds.
sv_spec_plain <- function(x) gsub("\033[[][0-9;]*m", "", x)

# ---- matching cards to spec datasets -------------------------------------

# Card id -> spec dataset name (NA: no match), for grid cards that are not
# derived. Order: `spec$match[card$name]`, then the card's CDISC tag domain,
# then the card name; the last two are case-insensitive and return the spec's
# spelling.
sv_spec_match <- function(cards, spec) {
  spec <- sv_as_spec(spec, NULL)
  ds_names <- unique(as.character(spec$metacore$ds_spec$dataset))
  find <- function(x) {
    if (is.null(x) || length(x) != 1L || is.na(x) || !nzchar(x)) return(NA_character_)
    hit <- ds_names[match(toupper(x), toupper(ds_names))]
    hit
  }
  cards <- Filter(function(c) identical(c$type, "grid") && is.null(c$derived), cards)
  ids <- vapply(cards, function(c) as.character(c$id), character(1))
  nms <- vapply(cards, function(c) as.character(c$name), character(1))
  map <- spec$match
  if (length(map) && !is.null(names(map))) {
    unknown <- names(map)[!(names(map) %in% nms)]
    if (length(unknown)) {
      warning("match names no card: ", paste(unknown, collapse = ", "), call. = FALSE)
    }
  }
  not_in <- character()
  out <- vapply(seq_along(cards), function(i) {
    card <- cards[[i]]
    if (length(map) && nms[i] %in% names(map)) {
      want <- unname(map[[nms[i]]])
      hit <- ds_names[match(want, ds_names)]
      if (is.na(hit)) not_in <<- c(not_in, want)
      return(hit)
    }
    hit <- find(card$cdisc$domain)
    if (is.na(hit)) hit <- find(nms[i])
    hit
  }, character(1))
  if (length(not_in)) {
    warning("Not in the spec: ", paste(unique(not_in), collapse = ", "), call. = FALSE)
  }
  stats::setNames(out, ids)
}

# ---- the checks ------------------------------------------------------------

# Mirrors metatools 0.3.0. `check_ct_data()` picks the columns: value_spec rows
# of the dataset whose `code_id` is in a codelist that is not
# `external_library`, for columns that are in the data. `check_ct_col()` then
# calls `get_control_term()`, which stops when a variable has more than one
# distinct `code_id` (NA counts): those are `not_checked` here. Allowed values
# are the codes plus, unless the variable's `core` in ds_vars is exactly
# "Required", NA; and "" only when the codes are character (`is.character(check)`),
# so a numeric code column allows NA only. The test is `%in%`, so a numeric
# column against character codes (or the reverse) compares as text. This
# function is that rule on distinct values with their row counts, so the
# in-memory and lazy checks share it.
sv_spec_ct_eval <- function(values, counts, codes, na_ok, empty_ok) {
  ok <- values %in% codes
  if (isTRUE(na_ok)) ok <- ok | is.na(values)
  if (isTRUE(empty_ok)) ok <- ok | (!is.na(values) & as.character(values) == "")
  bad <- values[!ok]
  n_bad_rows <- as.integer(sum(counts[!ok]))
  chr <- unique(as.character(bad))
  chr <- chr[order(chr, method = "radix", na.last = TRUE)]
  n_bad_values <- length(chr)
  chr <- substr(utils::head(chr, 20L), 1L, 100L)
  list(bad_values = chr, n_bad_values = n_bad_values, n_bad_rows = n_bad_rows)
}

# One `ct` entry of a check result, shared by sv_spec_check() and sv_lazy_spec_check().
sv_spec_ct_entry <- function(p, r) {
  list(variable = p$variable, codelist = p$codelist, bad_values = r$bad_values,
       n_bad_values = r$n_bad_values, n_bad_rows = r$n_bad_rows)
}

# The CT plan for a dataset, shared by the in-memory and lazy checks: one entry
# per checkable variable (value_spec order) and the variables with several codelists.
sv_spec_ct_plan <- function(mc, dataset, columns) {
  vs <- mc$value_spec[mc$value_spec$dataset == dataset, , drop = FALSE]
  vs <- vs[vs$variable %in% columns, , drop = FALSE]
  cl <- mc$codelist
  checkable <- cl$code_id[!(cl$type %in% "external_library")]
  vars <- unique(vs$variable[!is.na(vs$code_id) & vs$code_id %in% checkable])
  dv <- mc$ds_vars[mc$ds_vars$dataset == dataset, , drop = FALSE]
  plan <- list()
  not_checked <- character()
  for (v in vars) {
    ids <- unique(vs$code_id[vs$variable == v])
    if (length(ids) > 1L) {
      not_checked <- c(not_checked, v)
      next
    }
    ct <- cl$codes[cl$code_id == ids][[1]]
    codes <- if (is.vector(ct)) ct else if ("code" %in% names(ct)) ct[["code"]] else NULL
    if (is.null(codes)) next
    core <- dv$core[dv$variable == v]
    attr(core, "label") <- NULL
    na_ok <- !identical(core, "Required")
    plan[[v]] <- list(variable = v, codelist = ids, codes = codes, na_ok = na_ok,
                      empty_ok = na_ok && all(is.character(codes)))
  }
  list(plan = plan, not_checked = not_checked)
}

sv_spec_keys_of <- function(mc, dataset) {
  dv <- mc$ds_vars[mc$ds_vars$dataset == dataset, , drop = FALSE]
  dv <- dv[!is.na(dv$key_seq), , drop = FALSE]
  if (!nrow(dv)) return(NULL)
  as.character(dv$variable[order(dv$key_seq)])
}

sv_spec_new_result <- function(dataset, missing, extra, ct, not_checked, keys) {
  list(dataset = dataset, missing = missing, extra = extra, ct = ct,
       not_checked = not_checked, keys = keys,
       n_issues = length(missing) + length(extra) + length(ct) +
         (!is.null(keys) && (length(keys$missing) > 0L || keys$n_dup_rows > 0L)))
}

#' Check a table against a dataset specification
#'
#' Compares a data frame with one dataset of a spec, the way the `metatools`
#' checks do: spec variables the data lacks (`missing`), data columns the spec
#' lacks (`extra`), values outside a column's codelist (`ct`), and whether the
#' spec's keys identify rows (`keys`). Columns with more than one codelist
#' (value-level codelists) are listed in `not_checked`.
#'
#' @param data A data frame.
#' @param spec A [sv_spec()], a `metacore` object or a path to a spec file.
#' @param dataset The name of a dataset in the spec.
#' @return A list: `dataset`, `missing`, `extra`, `ct` (one entry per column
#'   with bad values: `variable`, `codelist`, `bad_values` (the first 20
#'   distinct ones, sorted, each cut to 100 characters), `n_bad_values` (how many
#'   distinct bad values there are) and `n_bad_rows`),
#'   `not_checked`, `keys` (`NULL` when the spec has none, else `variables`,
#'   `missing`, `n_dup_rows`) and `n_issues`.
#' @examplesIf requireNamespace("metacore", quietly = TRUE) && requireNamespace("metatools", quietly = TRUE)
#' spec <- suppressWarnings(sv_spec(metacore::metacore_example("p21_mock.xlsx")))
#' sv_spec_check(data.frame(STUDYID = "A", EXTRA = 1), spec, "DM")$extra
#' @export
sv_spec_check <- function(data, spec, dataset) {
  spec <- sv_as_spec(spec, substitute(spec))
  mc <- spec$metacore
  if (!is.data.frame(data)) stop("`data` must be a data frame.", call. = FALSE)
  if (!is.character(dataset) || length(dataset) != 1L ||
      !(dataset %in% mc$ds_spec$dataset)) {
    stop("`dataset` must be one dataset in the spec.", call. = FALSE)
  }
  cols <- names(data)
  dv <- mc$ds_vars[mc$ds_vars$dataset == dataset, , drop = FALSE]
  spec_vars <- unique(as.character(dv$variable[is.na(dv$supp_flag) | !dv$supp_flag]))
  seen <- setdiff(cols, spec$ignore)
  missing <- spec_vars[!(spec_vars %in% seen)]
  extra <- seen[!(seen %in% spec_vars)]

  planned <- sv_spec_ct_plan(mc, dataset, cols)
  ct <- list()
  for (v in cols) {
    p <- planned$plan[[v]]
    if (is.null(p)) next
    col <- data[[v]]
    values <- unique(col)
    counts <- tabulate(match(col, values), nbins = length(values))
    r <- sv_spec_ct_eval(values, counts, p$codes, p$na_ok, p$empty_ok)
    if (r$n_bad_rows > 0L) ct[[length(ct) + 1L]] <- sv_spec_ct_entry(p, r)
  }
  not_checked <- cols[cols %in% planned$not_checked]

  key_vars <- sv_spec_keys_of(mc, dataset)
  keys <- NULL
  if (!is.null(key_vars)) {
    kmiss <- key_vars[!(key_vars %in% cols)]
    n_dup <- 0L
    if (!length(kmiss) && nrow(data)) {
      kd <- data[key_vars]
      n_dup <- as.integer(sum(duplicated(kd) | duplicated(kd, fromLast = TRUE)))
    }
    keys <- list(variables = key_vars, missing = kmiss, n_dup_rows = n_dup)
  }
  sv_spec_new_result(dataset, missing, extra, ct, not_checked, keys)
}

# Card id -> check result, list(state = "no_match") or list(state = "error", message).
sv_spec_findings <- function(cards, spec, con_env = NULL) {
  spec <- sv_as_spec(spec, NULL)
  m <- sv_spec_match(cards, spec)
  by_id <- stats::setNames(cards, vapply(cards, function(c) as.character(c$id), character(1)))
  out <- list()
  for (id in names(m)) {
    ds <- m[[id]]
    if (is.na(ds)) {
      out[[id]] <- list(state = "no_match")
      next
    }
    card <- by_id[[id]]
    out[[id]] <- tryCatch({
      if (isTRUE(card$is_lazy)) {
        if (is.null(con_env)) sv_lazy_spec_check(card$source, spec, ds)
        else sv_lazy_spec_check(card$source, spec, ds, con_env = con_env)
      } else {
        sv_spec_check(if (!is.null(card$source)) card$source else card$data, spec, ds)
      }
    }, error = function(e) list(state = "error", message = sv_spec_plain(conditionMessage(e))))
  }
  out
}

# ---- the payload for the browser -------------------------------------------

# One finding in its wire form: every vector field becomes a list, so
# jsonlite::toJSON(auto_unbox = TRUE) keeps one-element vectors as arrays.
sv_spec_wire <- function(finding) {
  if (!is.null(finding$state)) return(finding)
  arr <- function(x) as.list(as.character(x))
  for (f in c("missing", "extra", "not_checked")) finding[[f]] <- arr(finding[[f]])
  finding$ct <- unname(lapply(finding$ct, function(x) {
    x$bad_values <- as.list(x$bad_values)
    x
  }))
  if (!is.null(finding$keys)) {
    finding$keys$variables <- arr(finding$keys$variables)
    finding$keys$missing <- arr(finding$keys$missing)
  }
  finding
}

# What the inspector needs to name a matched card's columns: the spec variables of
# the dataset (as in sv_spec_check()) and, for each one with exactly one codelist,
# that codelist (variable -> code_id). Both are JSON containers even when empty.
sv_spec_columns_wire <- function(mc, dataset) {
  dv <- mc$ds_vars[mc$ds_vars$dataset == dataset, , drop = FALSE]
  vars <- unique(as.character(dv$variable[is.na(dv$supp_flag) | !dv$supp_flag]))
  vs <- mc$value_spec[mc$value_spec$dataset == dataset, , drop = FALSE]
  codelists <- stats::setNames(list(), character())
  for (v in vars) {
    ids <- unique(vs$code_id[vs$variable == v])
    if (length(ids) == 1L && !is.na(ids)) codelists[[v]] <- as.character(ids)
  }
  list(vars = as.list(vars), codelists = codelists)
}

# The label of a spec the user gave but that could not be read.
sv_spec_given_label <- function(spec) {
  if (inherits(spec, "sideview_spec")) return(spec$label)
  if (is.character(spec) && length(spec) == 1L && !is.na(spec)) return(basename(spec))
  "spec"
}

# The body of `sideview_spec_update` (and the gadget's embedded spec, the
# widget's `options$spec`): list(spec = list(label, layout) | NULL,
# cards = card id -> wire finding (a matched card adds `vars` and `codelists`),
# code?, notice?). Match warnings are collected into `notice` so a recompute does
# not warn again. `label` names a spec that could not be used (the packages are
# missing).
sv_spec_payload <- function(cards, spec, notice = NULL, code = FALSE, con_env = NULL,
                            label = NULL) {
  unavailable <- "Spec check needs the metacore and metatools packages."
  if (is.null(spec)) {
    out <- list(spec = NULL, cards = stats::setNames(list(), character()))
    if (any(grepl(unavailable, notice, fixed = TRUE))) {
      out$spec <- list(label = label %||% "spec", layout = NULL, unavailable = TRUE)
    }
    if (length(notice)) out$notice <- paste(notice, collapse = "; ")
    return(out)
  }
  spec <- sv_as_spec(spec, NULL)
  warns <- character()
  findings <- withCallingHandlers(
    sv_spec_findings(cards, spec, con_env = con_env),
    warning = function(w) {
      warns <<- c(warns, sv_spec_plain(conditionMessage(w)))
      invokeRestart("muffleWarning")
    }
  )
  wire <- lapply(findings, function(f) {
    w <- sv_spec_wire(f)
    if (is.null(f$state)) w <- c(w, sv_spec_columns_wire(spec$metacore, f$dataset))
    w
  })
  out <- list(spec = list(label = spec$label, layout = spec$layout),
              cards = stats::setNames(wire, names(findings)))
  # a JSON object even when no card is checked
  if (!length(out$cards)) out$cards <- stats::setNames(list(), character())
  if (isTRUE(code)) out$code <- suppressWarnings(sv_spec_code(cards, spec, findings = findings))
  notice <- c(notice, unique(warns))
  if (length(notice)) out$notice <- paste(notice, collapse = "; ")
  out
}

# Which spec file to load in the gadget: RStudio's file dialog, NULL when it was
# cancelled or there is no dialog. The spec never comes from the browser.
sv_choose_spec_path <- function() {
  if (!sv_has_file_dialog()) return(NULL)
  path <- rstudioapi::selectFile(caption = "Load spec",
                                 filter = "Spec files (*.xlsx *.xls *.csv *.xml)")
  if (is.null(path) || !nzchar(path)) return(NULL)
  path
}
