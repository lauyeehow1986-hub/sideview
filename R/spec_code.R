# The spec check script: metacore + metatools calls that redo the spec check
# without sideview. Composed in R (design 5.5).

# The reader functions the script defines; keep in step with the header of
# R/spec_read.R. Order: helpers first, so the script reads top-down.
sv_spec_script_fns <- function() {
  c("sv_spec_trim", "sv_spec_blank_na", "sv_spec_read_sheet", "sv_spec_type",
    "sv_spec_split_keys", "sv_metacore_build", "sv_read_spec_map",
    "sv_redcap_col", "sv_redcap_is_dictionary", "sv_redcap_choices", "sv_redcap_type",
    "sv_read_redcap")
}

sv_spec_code_str <- function(x) encodeString(x, quote = '"')

sv_spec_code_value <- function(x) paste(deparse(x, width.cutoff = 500L), collapse = "\n")

# Text for a comment: one line.
sv_spec_code_comment <- function(x) gsub("[\r\n]+", " ", as.character(x))

sv_spec_code_fn <- function(name) {
  fn <- get(name, envir = asNamespace("sideview"), inherits = FALSE)
  paste0(name, " <- ", paste(deparse(fn, width.cutoff = 500L), collapse = "\n"))
}

sv_spec_code_read <- function(spec) {
  src <- spec$source
  path <- if (!is.null(src$path)) sv_spec_code_str(src$path) else NULL
  switch(spec$layout,
    p21 = paste0("spec <- metacore::spec_to_metacore(", path, ", verbose = \"warn\")"),
    define = paste0("spec <- metacore::define_to_metacore(", path, ", verbose = \"warn\")"),
    metacore = if (is.symbol(src$expr)) {
      paste0("spec <- ", deparse(src$expr, backtick = TRUE))
    } else {
      "spec <- NULL # replace NULL with your metacore object"
    },
    map = c(
      vapply(sv_spec_script_fns(), sv_spec_code_fn, character(1), USE.NAMES = FALSE),
      paste0("map <- ", sv_spec_code_value(unclass(src$map))),
      paste0("spec <- sv_read_spec_map(", path, ", map)")
    ),
    redcap = c(
      vapply(sv_spec_script_fns(), sv_spec_code_fn, character(1), USE.NAMES = FALSE),
      paste0("spec <- sv_read_redcap(", path,
             ", values = ", sv_spec_code_value(src$values),
             ", forms = ", sv_spec_code_value(src$forms),
             ", dataset = ", sv_spec_code_value(src$dataset),
             ", keys = ", sv_spec_code_value(src$keys), ")$metacore")
    )
  )
}

sv_spec_code_check_fn <- function() {
  c(
    "problems <- character()",
    "spec_check <- function(what, expr) {",
    "  msgs <- character()",
    "  withCallingHandlers(",
    "    tryCatch(expr, error = function(e) msgs <<- c(msgs, conditionMessage(e))),",
    "    warning = function(w) {",
    "      msgs <<- c(msgs, conditionMessage(w))",
    "      invokeRestart(\"muffleWarning\")",
    "    },",
    "    message = function(m) invokeRestart(\"muffleMessage\")",
    "  )",
    "  msgs <- gsub(\"\\033[[][0-9;]*m\", \"\", msgs)  # drop colour codes",
    "  if (length(msgs)) {",
    "    problems <<- c(problems, paste0(what, \": \", paste(msgs, collapse = \"\\n\")))",
    "    cat(what, \": FAILED\\n\", paste0(\"  \", msgs, \"\\n\"), sep = \"\")",
    "  } else {",
    "    cat(what, \": ok\\n\", sep = \"\")",
    "  }",
    "  invisible(NULL)",
    "}"
  )
}

sv_spec_code_fails <- function(short) {
  if (is.null(short)) character() else paste0("# fails on this cut: ", short)
}

# Lines for one matched, checked card.
sv_spec_code_card <- function(card, ds, f, x, has_ignore) {
  name <- as.character(card$name)
  out <- paste0("# ", sv_spec_code_comment(name), " -> ", sv_spec_code_comment(ds))
  out <- c(out, paste0(x, "_spec <- metacore::select_dataset(spec, ",
                       sv_spec_code_str(ds), ", verbose = \"silent\")"))
  tbl <- as.character(card$code_ref)
  if (isTRUE(card$is_lazy)) {
    out <- c(out, "# reads the whole table into memory",
             paste0(x, "_data <- dplyr::collect(", tbl, ")"))
    tbl <- paste0(x, "_data")
  }
  spec_x <- paste0(x, "_spec")
  what <- function(k) sv_spec_code_str(paste0(name, ": ", k))

  # variables
  short <- if (length(f$missing) + length(f$extra)) {
    paste0(length(f$missing), " missing, ", length(f$extra), " extra")
  }
  vt <- if (has_ignore) paste0("dplyr::select(", tbl, ", -dplyr::any_of(ignore))") else tbl
  out <- c(out, sv_spec_code_fails(short),
           paste0("spec_check(", what("variables"), ", metatools::check_variables(",
                  vt, ", ", spec_x, "))"))

  # codelists
  omit <- as.character(f$not_checked)
  short <- if (length(f$ct)) {
    paste(vapply(f$ct, function(e) {
      paste0(e$variable, ": ", e$n_bad_values %||% length(e$bad_values), " value(s) not allowed")
    }, character(1)), collapse = "; ")
  }
  omit_arg <- if (length(omit)) {
    paste0(", omit_vars = c(", paste(sv_spec_code_str(omit), collapse = ", "), ")")
  } else ""
  out <- c(out,
           if (length(omit)) paste0("# ", sv_spec_code_comment(omit),
                                    ": several codelists (value-level), not checked"),
           sv_spec_code_fails(short),
           paste0("spec_check(", what("codelists"), ", metatools::check_ct_data(",
                  tbl, ", ", spec_x, omit_arg, "))"))

  # keys
  if (is.null(f$keys)) {
    out <- c(out, paste0("# ", sv_spec_code_comment(ds), ": no keys in the spec, key check skipped"))
  } else {
    short <- if (length(f$keys$missing)) {
      paste0("keys missing: ", paste(f$keys$missing, collapse = ", "))
    } else if (f$keys$n_dup_rows > 0L) {
      paste0(f$keys$n_dup_rows, " rows share a key")
    }
    out <- c(out, sv_spec_code_fails(short),
             paste0("spec_check(", what("keys"), ", metatools::check_unique_keys(",
                    tbl, ", ", spec_x, "))"))
  }
  out
}

# A variable stem for one card: `base`, else `base_1`, `base_2`, ..., the first that
# is not taken and whose `_spec` / `_data` forms are not reserved names.
sv_spec_code_var <- function(base, used, reserved) {
  taken <- function(x) x %in% used || any(paste0(x, c("_spec", "_data")) %in% reserved)
  x <- base
  i <- 0L
  while (taken(x)) {
    i <- i + 1L
    x <- paste0(base, "_", i)
  }
  x
}

# The spec check script for the cards: "" when there is no spec.
sv_spec_code <- function(cards, spec, findings = sv_spec_findings(cards, spec)) {
  if (is.null(spec)) return("")
  spec <- sv_as_spec(spec, NULL)
  path <- spec$source$path
  xlsx <- spec$layout %in% c("map", "redcap") && !is.null(path) &&
    grepl("[.]xlsx?$", path, ignore.case = TRUE)
  needs <- if (xlsx) "metacore, metatools and readxl" else "metacore and metatools"
  has_ignore <- length(spec$ignore) > 0L
  out <- c(
    paste0("# Spec check: ", sv_spec_code_comment(spec$label)),
    paste0("# Needs ", needs),
    "",
    sv_spec_code_read(spec),
    if (has_ignore) paste0("ignore <- ", sv_spec_code_value(as.character(spec$ignore))),
    "",
    sv_spec_code_check_fn()
  )

  m <- suppressWarnings(sv_spec_match(cards, spec))
  by_id <- stats::setNames(cards, vapply(cards, function(c) as.character(c$id), character(1)))
  # the script assigns `<x>_spec` and `<x>_data`: neither may be a card's object or a
  # name the script uses itself
  refs <- unlist(lapply(cards, function(c) as.character(c$code_ref %||% c$name)))
  # every name in a code_ref expression (e.g. `con` in dplyr::tbl(con, "dm"))
  refs <- unique(c(refs, unlist(lapply(refs, function(r) {
    tryCatch(all.names(str2lang(r)), error = function(e) character())
  }))))
  reserved <- c("spec", "map", "ignore", "problems", "spec_check", sv_spec_script_fns(), refs)
  used <- character()
  for (id in names(m)) {
    card <- by_id[[id]]
    name <- sv_spec_code_comment(card$name)
    ds <- m[[id]]
    f <- findings[[id]]
    out <- c(out, "")
    if (is.na(ds) || identical(f$state, "no_match")) {
      out <- c(out, paste0("# ", name, ": no dataset in the spec"))
      next
    }
    if (is.null(f) || identical(f$state, "error")) {
      msg <- if (is.null(f)) "no findings" else sv_spec_code_comment(f$message)
      out <- c(out, paste0("# ", name, ": not checked (", msg, ")"))
      next
    }
    x <- sv_spec_code_var(tolower(make.names(card$name)), used, reserved)
    used <- c(used, x)
    out <- c(out, sv_spec_code_card(card, ds, f, x, has_ignore))
  }

  out <- c(out, "",
           paste0("if (length(problems)) stop(length(problems), \" spec check(s) failed:\\n\", ",
                  "paste(problems, collapse = \"\\n\"), call. = FALSE)"))
  paste(out, collapse = "\n")
}
