# Spec readers: build a metacore object from a company spec template.
#
# Self-contained rule: sv_read_spec_map(), sv_read_redcap(), sv_metacore_build() and the helpers
# below use only base R, utils::, readxl::, tibble:: and metacore:: (fully
# namespaced) and call no other sideview function except those named in
# sv_spec_script_fns(). The generated spec script copies these functions, so
# keep this list in step with the file:
#   sv_spec_trim, sv_spec_blank_na, sv_spec_read_sheet, sv_spec_type,
#   sv_spec_split_keys, sv_metacore_build, sv_read_spec_map,
#   sv_redcap_col, sv_redcap_is_dictionary, sv_redcap_choices, sv_redcap_type,
#   sv_read_redcap

#' Describe where a spec template keeps its variables, codelists and datasets
#'
#' A company spec is an Excel or CSV template with its own column names. A map
#' names the columns, so `sv_spec_check()` can read the template without a
#' fixed layout. Every value is a column name in the template; `sheet` is a
#' sheet name or number (ignored for a `.csv`).
#'
#' @param variables A list with `sheet`, `dataset`, `variable` (required) and
#'   optionally `label`, `type`, `codelist`, `key` (key order, a number), and
#'   `core` (`"Required"` makes a missing value a codelist failure).
#' @param codelists Optional list with `sheet`, `codelist`, `code` (required)
#'   and optionally `decode`.
#' @param datasets Optional list with `sheet`, `dataset` and optionally `keys`
#'   (for example `"STUDYID, USUBJID"`) and `label`.
#' @return A `sideview_spec_map` object.
#' @examples
#' sv_spec_map(
#'   variables = list(sheet = "Vars", dataset = "Domain", variable = "Var Name",
#'                    label = "Description", codelist = "CT", key = "Key Order"),
#'   codelists = list(sheet = "Terms", codelist = "List", code = "Value",
#'                    decode = "Meaning")
#' )
#' @export
sv_spec_map <- function(variables, codelists = NULL, datasets = NULL) {
  need <- function(x, what, fields) {
    if (is.null(x)) return(invisible())
    if (!is.list(x)) stop("`", what, "` must be a list.", call. = FALSE)
    miss <- setdiff(fields, names(x)[!vapply(x, is.null, logical(1))])
    if (length(miss)) {
      stop("`", what, "` needs: ", paste(miss, collapse = ", "), call. = FALSE)
    }
  }
  need(if (is.null(variables)) list() else variables, "variables", c("sheet", "dataset", "variable"))
  need(codelists, "codelists", c("sheet", "codelist", "code"))
  need(datasets, "datasets", c("sheet", "dataset"))
  structure(list(variables = variables, codelists = codelists, datasets = datasets),
            class = "sideview_spec_map")
}

sv_spec_trim <- function(x) {
  trimws(as.character(x), whitespace = "[ \t\r\n]")
}

sv_spec_blank_na <- function(x) {
  x <- sv_spec_trim(x)
  x[!is.na(x) & !nzchar(x)] <- NA_character_
  x
}

sv_spec_read_sheet <- function(path, sheet, cols) {
  cols <- unlist(cols[!vapply(cols, is.null, logical(1))], use.names = TRUE)
  if (grepl("\\.csv$", path, ignore.case = TRUE)) {
    df <- utils::read.csv(path, colClasses = "character", check.names = FALSE,
                          stringsAsFactors = FALSE, fileEncoding = "UTF-8-BOM")
  } else {
    df <- as.data.frame(readxl::read_excel(path, sheet = sheet, col_types = "text"),
                        stringsAsFactors = FALSE)
  }
  for (col in cols) {
    if (!col %in% names(df)) {
      stop('Not in sheet "', sheet, '": ', col, call. = FALSE)
    }
  }
  out <- lapply(cols, function(col) sv_spec_blank_na(df[[col]]))
  as.data.frame(out, stringsAsFactors = FALSE, optional = TRUE)
}

# Company data types to the metacore vocabulary; anything else is kept as is.
sv_spec_type <- function(x) {
  x <- sv_spec_blank_na(x)
  low <- tolower(x)
  out <- ifelse(low %in% c("char", "character", "text", "string", "c"), "text",
         ifelse(low %in% c("num", "numeric", "float", "double", "number", "n"), "float",
         ifelse(low %in% c("int", "integer"), "integer", low)))
  out[is.na(out)] <- "text"
  out
}

sv_spec_split_keys <- function(x) {
  parts <- strsplit(x, "[,;]")[[1]]
  parts <- sv_spec_blank_na(parts)
  parts[!is.na(parts)]
}

#' Assemble a metacore object from the five spec tables
#'
#' Fills the empty `derivations` and `supp` tables and calls
#' `metacore::metacore()`.
#' @noRd
sv_metacore_build <- function(ds_spec, ds_vars, var_spec, value_spec, codelist) {
  derivations <- tibble::tibble(derivation_id = character(), derivation = character())
  supp <- tibble::tibble(dataset = character(), variable = character(),
                         idvar = character(), qeval = character())
  # An all-empty optional column (length, format, ...) and the old `keep`
  # name are normal in a spec; every other metacore warning still comes through.
  benign <- paste0("^`[a-z_]+` from the `[a-z_]+` table only contains missing values|",
                   "^The column `ds_vars[$]keep` in the `ds_vars` table was deprecated")
  withCallingHandlers(
    metacore::metacore(ds_spec = ds_spec, ds_vars = ds_vars, var_spec = var_spec,
                       value_spec = value_spec, derivations = derivations,
                       codelist = codelist, supp = supp, verbose = "warn"),
    warning = function(w) {
      # RStudio colours the message: drop the codes before matching.
      msg <- gsub("\033[[][0-9;]*m", "", conditionMessage(w))
      if (grepl(benign, msg)) invokeRestart("muffleWarning")
    }
  )
}

#' Read a company spec template through a map
#' @noRd
sv_read_spec_map <- function(path, map) {
  v <- map$variables
  vcols <- v[setdiff(names(v), "sheet")]
  vd <- sv_spec_read_sheet(path, v$sheet, vcols)
  vd <- vd[!is.na(vd$variable), , drop = FALSE]
  n <- nrow(vd)
  col <- function(name, default = NA_character_) {
    if (is.null(vd[[name]])) rep(default, n) else vd[[name]]
  }
  ds <- col("dataset")
  ds[is.na(ds)] <- ""
  label <- col("label", "")
  label[is.na(label)] <- ""
  type <- sv_spec_type(col("type", "text"))
  core <- col("core")
  cl_name <- col("codelist")

  # Key order: the variables sheet wins, else datasets$keys.
  key_seq <- rep(NA_integer_, n)
  if (!is.null(vd$key)) {
    kn <- suppressWarnings(as.numeric(vd$key))
    key_seq <- as.integer(kn)
  }
  dd <- NULL
  if (!is.null(map$datasets)) {
    d <- map$datasets
    dd <- sv_spec_read_sheet(path, d$sheet, d[setdiff(names(d), "sheet")])
    dd <- dd[!is.na(dd$dataset), , drop = FALSE]
    dd <- dd[!duplicated(dd$dataset), , drop = FALSE]
  }
  for (dn in unique(ds)) {
    rows <- which(ds == dn)
    if (all(is.na(key_seq[rows])) && !is.null(dd) && !is.null(dd$keys)) {
      ks <- dd$keys[match(dn, dd$dataset)]
      if (!is.na(ks)) {
        ks <- sv_spec_split_keys(ks)
        pos <- match(vd$variable[rows], ks)
        key_seq[rows] <- as.integer(pos)
      }
    }
  }

  # Codelists.
  cl_tab <- tibble::tibble(code_id = character(), name = character(),
                           type = character(), codes = list())
  if (!is.null(map$codelists)) {
    cm <- map$codelists
    cd <- sv_spec_read_sheet(path, cm$sheet, cm[setdiff(names(cm), "sheet")])
    cd <- cd[!is.na(cd$codelist) & !is.na(cd$code), , drop = FALSE]
    if (is.null(cd$decode)) cd$decode <- cd$code
    cd$decode[is.na(cd$decode)] <- cd$code[is.na(cd$decode)]
    cd <- cd[!duplicated(cd[c("codelist", "code")]), , drop = FALSE]
    nms <- unique(cd$codelist)
    cl_tab <- tibble::tibble(
      code_id = nms, name = nms, type = "code_decode",
      codes = lapply(nms, function(nm) {
        r <- cd[cd$codelist == nm, , drop = FALSE]
        tibble::tibble(code = r$code, decode = r$decode)
      })
    )
  }
  code_id <- ifelse(cl_name %in% cl_tab$code_id, cl_name, NA_character_)

  dsets <- unique(ds)
  ds_label <- rep("", length(dsets))
  if (!is.null(dd) && !is.null(dd$label)) {
    m <- dd$label[match(dsets, dd$dataset)]
    ds_label <- ifelse(is.na(m), "", m)
  }
  ds_spec <- tibble::tibble(dataset = dsets, structure = "", label = ds_label)
  ds_order <- integer(n)
  for (dn in unique(ds)) ds_order[ds == dn] <- seq_len(sum(ds == dn))
  ds_vars <- tibble::tibble(
    dataset = ds, variable = vd$variable, key_seq = key_seq,
    order = ds_order,
    keep = TRUE, core = core, supp_flag = FALSE
  )
  first <- !duplicated(vd$variable)
  var_spec <- tibble::tibble(
    variable = vd$variable[first], type = type[first], length = NA_integer_,
    label = label[first], format = NA_character_, common = NA
  )
  value_spec <- tibble::tibble(
    dataset = ds, variable = vd$variable, where = NA_character_, type = type,
    sig_dig = NA_integer_, code_id = code_id, origin = NA_character_,
    derivation_id = NA_character_
  )
  sv_metacore_build(ds_spec, ds_vars, var_spec, value_spec, cl_tab)
}

# ---- REDCap data dictionaries -------------------------------------------------

# The first header that matches one of the spellings (CSV export, then API).
sv_redcap_col <- function(nms, spellings) {
  nms <- sv_spec_trim(nms)
  hit <- match(spellings, nms)
  hit <- hit[!is.na(hit)]
  if (length(hit)) hit[[1]] else NA_integer_
}

sv_redcap_is_dictionary <- function(names) {
  !is.na(sv_redcap_col(names, c("Variable / Field Name", "field_name"))) &&
    !is.na(sv_redcap_col(names, c("Form Name", "form_name")))
}

# "1, Male | 2, Female": split on "|", then at the first comma only.
sv_redcap_choices <- function(x) {
  if (is.na(x)) return(list(code = character(), decode = character()))
  parts <- sv_spec_blank_na(strsplit(x, "|", fixed = TRUE)[[1]])
  parts <- parts[!is.na(parts)]
  pos <- regexpr(",", parts, fixed = TRUE)
  code <- ifelse(pos > 0, substr(parts, 1, pos - 1), parts)
  decode <- ifelse(pos > 0, substr(parts, pos + 1, nchar(parts)), parts)
  list(code = sv_spec_trim(code), decode = sv_spec_trim(decode))
}

sv_redcap_type <- function(validation) {
  low <- tolower(sv_spec_trim(validation))
  ifelse(is.na(low), "text",
  ifelse(low == "integer", "integer",
  ifelse(startsWith(low, "number"), "float",
  ifelse(startsWith(low, "datetime"), "datetime",
  ifelse(startsWith(low, "date_"), "date", "text")))))
}

#' Read a REDCap data dictionary (CSV export or API spelling, .csv or .xlsx)
#'
#' Returns `list(metacore, ignore)`: `ignore` names REDCap bookkeeping columns
#' that a data check drops before the variables check.
#' @noRd
sv_read_redcap <- function(path, values = c("raw", "label"),
                           forms = c("single", "separate"),
                           dataset = "REDCAP", keys = NULL) {
  values <- match.arg(values)
  forms <- match.arg(forms)
  if (grepl("\\.csv$", path, ignore.case = TRUE)) {
    df <- utils::read.csv(path, colClasses = "character", check.names = FALSE,
                          stringsAsFactors = FALSE, fileEncoding = "UTF-8-BOM")
  } else {
    df <- as.data.frame(readxl::read_excel(path, col_types = "text"),
                        stringsAsFactors = FALSE)
  }
  if (!sv_redcap_is_dictionary(names(df))) {
    stop("Not a REDCap data dictionary: ", path, call. = FALSE)
  }
  pick <- function(spellings) {
    i <- sv_redcap_col(names(df), spellings)
    if (is.na(i)) rep(NA_character_, nrow(df)) else sv_spec_blank_na(df[[i]])
  }
  f_name <- pick(c("Variable / Field Name", "field_name"))
  f_form <- pick(c("Form Name", "form_name"))
  f_type <- tolower(pick(c("Field Type", "field_type")))
  f_label <- pick(c("Field Label", "field_label"))
  f_choice <- pick(c("Choices, Calculations, OR Slider Labels",
                     "select_choices_or_calculations"))
  f_valid <- pick(c("Text Validation Type OR Show Slider Number",
                    "text_validation_type_or_show_slider_number"))
  keep <- !is.na(f_name)
  f_name <- f_name[keep]; f_form <- f_form[keep]; f_type <- f_type[keep]
  f_label <- f_label[keep]; f_choice <- f_choice[keep]; f_valid <- f_valid[keep]
  f_type[is.na(f_type)] <- "text"
  f_label[is.na(f_label)] <- ""
  f_form[is.na(f_form)] <- ""
  if (!length(f_name)) stop("The REDCap dictionary has no fields.", call. = FALSE)
  record_id <- f_name[[1]]
  form_names <- unique(f_form)
  dsets <- if (forms == "single") dataset else form_names
  ds_of <- function(form) if (forms == "single") dataset else form

  lab <- function(raw, label) if (values == "label") label else raw
  cl_fixed <- list(
    redcap_checkbox = list(code = lab(c("0", "1"), c("Unchecked", "Checked")),
                           decode = c("Unchecked", "Checked")),
    redcap_yesno = list(code = lab(c("0", "1"), c("No", "Yes")), decode = c("No", "Yes")),
    redcap_truefalse = list(code = lab(c("0", "1"), c("False", "True")),
                            decode = c("False", "True")),
    redcap_complete = list(code = lab(c("0", "1", "2"), c("Incomplete", "Unverified", "Complete")),
                           decode = c("Incomplete", "Unverified", "Complete"))
  )
  codelists <- list()  # code_id -> list(code, decode)
  vars <- list()       # one entry per data variable
  add_var <- function(variable, form, label, type, code_id) {
    vars[[length(vars) + 1]] <<- list(variable = variable, form = form,
                                      label = label, type = type, code_id = code_id)
  }
  for (i in seq_along(f_name)) {
    ft <- f_type[[i]]
    if (ft == "descriptive") next
    type <- sv_redcap_type(f_valid[[i]])
    ch <- sv_redcap_choices(f_choice[[i]])
    if (ft == "checkbox") {
      codelists$redcap_checkbox <- cl_fixed$redcap_checkbox
      for (code in ch$code) {
        add_var(paste0(f_name[[i]], "___", tolower(code)), f_form[[i]], f_label[[i]],
                "text", "redcap_checkbox")
      }
      next
    }
    cid <- NA_character_
    if (ft %in% c("radio", "dropdown") && length(ch$code)) {
      cid <- f_name[[i]]
      codelists[[cid]] <- list(code = lab(ch$code, ch$decode), decode = ch$decode)
    } else if (ft == "yesno") {
      cid <- "redcap_yesno"; codelists[[cid]] <- cl_fixed[[cid]]
    } else if (ft == "truefalse") {
      cid <- "redcap_truefalse"; codelists[[cid]] <- cl_fixed[[cid]]
    }
    add_var(f_name[[i]], f_form[[i]], f_label[[i]], type, cid)
  }
  codelists$redcap_complete <- cl_fixed$redcap_complete

  # Keys: the record id unless the caller names others (in that order).
  key_vars <- if (is.null(keys)) record_id else as.character(keys)
  v_name <- vapply(vars, function(v) v$variable, character(1))
  v_form <- vapply(vars, function(v) v$form, character(1))
  extra <- setdiff(key_vars, c(v_name, record_id))
  rid_pos <- match(record_id, v_name)
  rid <- if (is.na(rid_pos)) {
    list(variable = record_id, form = f_form[[1]], label = "", type = "text",
         code_id = NA_character_)
  } else vars[[rid_pos]]

  dv <- list()  # ds_vars rows
  for (dn in dsets) {
    in_ds <- which(vapply(vars, function(v) ds_of(v$form) == dn, logical(1)))
    rows <- vars[in_ds]
    if (!record_id %in% vapply(rows, function(v) v$variable, character(1))) {
      rows <- c(list(rid), rows)
    }
    for (x in extra) {
      rows[[length(rows) + 1]] <- list(variable = x, form = "", label = x,
                                       type = "text", code_id = NA_character_)
    }
    for (j in seq_along(rows)) {
      r <- rows[[j]]
      dv[[length(dv) + 1]] <- list(dataset = dn, variable = r$variable, order = j,
                                   key_seq = match(r$variable, key_vars),
                                   label = r$label, type = r$type, code_id = r$code_id)
    }
  }
  col <- function(l, k) vapply(l, function(r) r[[k]], character(1))
  dv_ds <- col(dv, "dataset"); dv_var <- col(dv, "variable")
  dv_label <- col(dv, "label"); dv_type <- col(dv, "type"); dv_cid <- col(dv, "code_id")
  dv_key <- vapply(dv, function(r) as.integer(r$key_seq), integer(1))
  dv_order <- vapply(dv, function(r) as.integer(r$order), integer(1))

  # <form>_complete: checked by value_spec, not required by ds_vars.
  comp_var <- paste0(form_names, "_complete")
  comp_ds <- vapply(form_names, ds_of, character(1))
  first <- !duplicated(dv_var)
  var_spec <- tibble::tibble(
    variable = c(dv_var[first], comp_var),
    type = c(dv_type[first], rep("text", length(comp_var))),
    length = NA_integer_,
    label = c(dv_label[first], rep("Form complete", length(comp_var))),
    format = NA_character_, common = NA
  )
  value_spec <- tibble::tibble(
    dataset = c(dv_ds, unname(comp_ds)), variable = c(dv_var, comp_var),
    where = NA_character_, type = c(dv_type, rep("text", length(comp_var))),
    sig_dig = NA_integer_,
    code_id = c(dv_cid, rep("redcap_complete", length(comp_var))),
    origin = NA_character_, derivation_id = NA_character_
  )
  ds_vars <- tibble::tibble(
    dataset = dv_ds, variable = dv_var, key_seq = dv_key, order = dv_order,
    keep = TRUE, core = NA_character_, supp_flag = FALSE
  )
  ds_spec <- tibble::tibble(dataset = dsets, structure = "", label = "")
  ids <- names(codelists)
  cl_tab <- tibble::tibble(
    code_id = ids, name = ids, type = "code_decode",
    codes = lapply(ids, function(id) {
      tibble::tibble(code = codelists[[id]]$code, decode = codelists[[id]]$decode)
    })
  )
  # <form>_complete has a value spec but no ds_vars row on purpose.
  mc <- withCallingHandlers(
    sv_metacore_build(ds_spec, ds_vars, var_spec, value_spec, cl_tab),
    warning = function(w) {
      msg <- gsub("\033[[][0-9;]*m", "", conditionMessage(w))
      if (grepl("have value specifications, but aren.t in the ds_vars table", msg)) {
        invokeRestart("muffleWarning")
      }
    }
  )
  ignore <- c("redcap_event_name", "redcap_repeat_instrument", "redcap_repeat_instance",
              "redcap_data_access_group", "redcap_survey_identifier",
              paste0(form_names, "_timestamp"), comp_var)
  list(metacore = mc, ignore = setdiff(ignore, extra))
}
