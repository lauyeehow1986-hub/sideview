# Spec readers: build a metacore object from a company spec template.
#
# Self-contained rule: sv_read_spec_map(), sv_metacore_build() and the helpers
# below use only base R, utils::, readxl::, tibble:: and metacore:: (fully
# namespaced) and call no other sideview function except those named in
# sv_spec_script_fns(). The generated spec script copies these functions, so
# keep this list in step with the file:
#   sv_spec_trim, sv_spec_blank_na, sv_spec_read_sheet, sv_spec_type,
#   sv_spec_split_keys, sv_metacore_build, sv_read_spec_map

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
                          stringsAsFactors = FALSE)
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
      if (grepl(benign, conditionMessage(w))) invokeRestart("muffleWarning")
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
