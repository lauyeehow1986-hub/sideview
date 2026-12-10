#' Find Tabular Data Objects in an Environment
#'
#' Scans an environment for tabular objects, including `data.frame`, `tibble`,
#' `matrix`, `table`, `gt`, `flextable`, and `sideview_card` objects.
#'
#' @param env Environment to scan (defaults to `parent.frame()`).
#'
#' @return A named list of tabular objects found in the environment.
#' @export
sv_find_tables <- function(env = parent.frame()) {
  if (is.null(env) || !is.environment(env)) {
    return(list())
  }
  
  obj_names <- ls(envir = env, all.names = FALSE)
  tables <- list()
  
  for (nm in obj_names) {
    val <- tryCatch(get(nm, envir = env), error = function(e) NULL)
    if (is.null(val)) next
    
    is_tabular <- is.data.frame(val) ||
      inherits(val, c("tbl_df", "gt_tbl", "flextable", "table", "matrix", "sideview_card"))
    
    if (is_tabular) {
      tables[[nm]] <- val
    }
  }
  
  tables
}

#' Multi-Table 2D Infinite Canvas Interactive Gadget
#'
#' Launches an interactive Shiny gadget containing an infinite 2D canvas with
#' mouse-wheel zoom, pan, draggable table cards, interactive column mapping,
#' discrepancy recoding, and LLM-assisted tidyverse code generation.
#'
#' @param ... Arbitrary table objects (`data.frame`, `tibble`, `matrix`,
#'   `table`, `gt`, `flextable`, `htmlwidgets`), named or unnamed. A `dm`
#'   object (the dm package) becomes one card per table it holds (its argument
#'   name is not used); its foreign keys are drawn as suggested joins, and table
#'   names must then be unique across all the tables.
#' @param title Title for the gadget viewer.
#' @param viewer Shiny viewer gadget display mode (e.g. `shiny::paneViewer()`,
#'   `shiny::dialogViewer()`, `shiny::browserViewer()`), or a character shorthand
#'   (`"browser"`, `"dialog"`, or `"pane"`). Default is `shiny::dialogViewer()`
#'   (width 1400, height 900) in RStudio, `shiny::browserViewer()` in Positron
#'   (it has no dialog viewer; `"dialog"` there also opens the browser, with one
#'   message) and `shiny::paneViewer()` elsewhere.
#' @param theme Canvas theme: `"auto"` (default; follows the RStudio editor
#'   theme), `"light"`, `"dark"`, an [sv_theme()] or a `bslib::bs_theme()`.
#' @param state A saved workspace to restore: a `sideview_state` (see
#'   [new_sideview_state()]) or the path to a file written by the toolbar's
#'   **Save** button or [sv_save_state()]. Card positions and sizes, zoom and
#'   pan, sorts, filters, joins and the pipeline come back; cards are matched
#'   to tables by name.
#' @param code_style Style of the generated code: `"dplyr"` (default) or `"pharmaverse"`,
#'   which writes `metatools::combine_supp()` for a SUPP-- merge. A workspace state, with or without a recorded style, sets the style, and one without a style loads as `"dplyr"`: `code_style` is only the starting style when no `state` is applied.
#' @param cdisc CDISC awareness: `"auto"` (default) tags tables that look like
#'   SDTM, SEND or ADaM datasets; `FALSE` turns it off; a named character vector
#'   such as `c(my_ae = "AE")` sets a table's domain by name (other tables are
#'   still detected).
#' @param spec A dataset specification to check the tables against: a path to a
#'   spec file (Pinnacle 21 workbook, define.xml, REDCap data dictionary), a
#'   `metacore` object or an [sv_spec()]. Tables are matched to spec datasets by
#'   [sv_spec()]'s `match`, then their CDISC domain, then their name. The checks
#'   run in R on the whole tables; a spec that can't be read is reported on the
#'   canvas and the canvas opens without it. Needs the metacore and metatools
#'   packages.
#' @param access `TRUE` starts with the Accessible canvas switch on. The default is
#'   `getOption("sideview.access", FALSE)`; the switch in the `?` list is remembered in
#'   the browser and wins.
#' @param view Starting view: `"canvas"` (default, the pan/zoom canvas) or `"list"`
#'   (a text-first list of the tables, for keyboard and screen-reader use). The
#'   default is `getOption("sideview.view", "canvas")`. A saved workspace
#'   (`state`) that records a view wins over this argument; a state without
#'   one leaves it as it is.
#' @param ai_values Which table values the AI bar and the Copilot may send to the
#'   model. By default (`FALSE`) it gets table and column names, types, labels, the
#'   CDISC domain and counts (rows, columns, missing values, unique values, factor
#'   levels), and no values from the tables. `TRUE` also sends ranges, factor levels
#'   and examples of every column. A character vector of `"<card name>.<column>"`
#'   names, such as `c("dm.SEX", "ae.AESEV")`, sends them for those columns only.
#'   What you type, the chat so far and the pipeline code are always sent.
#' @param report_rows How many rows of each table the report may show, 0 (the default) to 20. Zero writes
#'   names, types and counts only. Set in R only: the browser cannot change it.
#' @param report_hide `"<card name>.<column>"` names shown as `[hidden]` in the report's sample rows.
#'   Set in R only.
#' @param env Environment where **Run in R** evaluates the generated code and
#'   stores its result (as `sv_result` unless you name it). Defaults to the
#'   environment `sideview()` is called from, which is your workspace when you
#'   call it from the console.
#' @param run Logical; if `TRUE`, launches the interactive gadget via
#'   `shiny::runGadget()`. If `FALSE`, returns the `shiny.appobj` definition
#'   without launching (useful for testing or embedding). Defaults to `interactive()`.
#'
#' @return If `run = TRUE`, the generated code (invisibly) when you click
#'   **Done**, or `NULL` after **Cancel** or closing the window.
#'   If `run = FALSE`, returns a `shiny.appobj` with the normalized cards attached.
#'
#' @section Big tables (arrow and duckdb):
#' Arrow tables, datasets and queries and duckdb tables (`dplyr::tbl()`) go on
#' the canvas as cards that show a 50-row preview. When the duckdb, dbplyr and
#' DBI packages are installed, sorting, filtering, scrolling, the join check,
#' the column inspector and the codebook use the whole table: duckdb runs them
#' and only summaries and row windows come back into R. The table is never
#' collected. Without duckdb, or when the link to a table is lost, the card
#' says "First 50 of N rows" and the checks use the preview.
#'
#' Generated code stays lazy and ends in one `collect()`. Known differences
#' from an in-memory card:
#' \itemize{
#'   \item "Contains" on a number matches its text. The grid filter drops a
#'     trailing `.0`, but in generated code duckdb writes a double as
#'     `"130.0"` where R writes `"130"`, and float noise or scientific
#'     notation can differ. The generated filter is a literal match,
#'     `stringr::str_detect(col, "<escaped literal>")`.
#'   \item POSIXct values at exactly midnight, and `-0`, can print differently.
#'   \item Join keys of different types compare as text, and double keys
#'     compare exactly.
#'   \item Arrow time-zone offsets are computed for 1900 to 2100; local times
#'     outside that range may be off. duckdb `TIMESTAMPTZ` columns show in UTC.
#'   \item Joining arrow with duckdb copies the arrow side into a duckdb
#'     temporary table (`arrow::to_duckdb()` then `dplyr::compute()`), which
#'     costs memory; a data frame joined into duckdb is copied as
#'     `sideview_<table>`.
#'   \item duckdb 1.4.3 can crash when it scans an arrow factor column that
#'     contains `NA`. sideview decodes such columns itself, but generated code
#'     that calls `arrow::to_duckdb()` on one may hit it: convert the factor to
#'     character first.
#' }
#' If **Run in R** fails on a lazy pipeline, the message suggests moving
#' `collect()` above the step that needs R.
#'
#' @section Known differences:
#' Date rules on joins (the calendar button on a join step) give the same rows
#' in R, in the saved widget and on duckdb/arrow cards, with these exceptions:
#' \itemize{
#'   \item The saved widget drops fractions of a second from date-times, so a
#'     boundary that falls inside a second can differ from R.
#'   \item The generated duckdb code for a date-time window uses the session
#'     time zone when the ICU extension is loaded. With a non-UTC `TimeZone`
#'     setting, a boundary can move.
#'   \item Running the code in R on a mixed arrow/data-frame and duckdb chain
#'     may leave temporary `dbplyr_*` tables on your connection until it closes.
#'   \item sideview writes `na_matches = "never"` on every rule join (dplyr's
#'     default would match `NA` to `NA`).
#' }
#'
#' @section Keyboard and navigation:
#' Single-key shortcuts work when the canvas has the keyboard and you are not
#' typing: `F` fit all cards, `0` reset zoom, `+`/`-` zoom, `M` show or hide
#' the minimap, `D` the drawer, `T` light/dark, `/` the AI prompt and `?` the
#' full list (the list also has a switch that turns the single keys off). `Ctrl+K` finds a card or column, `Ctrl+Z`/`Ctrl+Y` undo and
#' redo a pipeline step, and `Esc` cancels a connection or closes a popover.
#' Double-click a card title, a minimap rectangle or a search result to zoom
#' to that card.
#'
#' @section Options:
#' \describe{
#'   \item{`sideview.access`}{`TRUE` starts with the Accessible canvas switch on
#'     (default `FALSE`). It is the default only: the switch in the `?` list is remembered
#'     in the browser and wins.}
#'   \item{`sideview.shortcuts`}{`FALSE` starts the canvas with the single-key
#'     shortcuts off (default `TRUE`). It is the default only: the "Keyboard
#'     shortcuts" switch in the `?` list is remembered in the browser and wins.
#'     `Ctrl+K` and `Ctrl+Enter` always work. [sideview_widget()] reads it too.}
#'   \item{`sideview.view`}{`"list"` starts the text-first list view in [sideview()],
#'     [sideview_ui()], [sideviewUI()], [sideview_widget()] and [save_sideview()]
#'     (default `"canvas"`). The `view` argument wins, and so does
#'     `options = list(view = )` in [sideview_widget()]. A restored workspace
#'     state that records a view (`view.mode`) wins over both.}
#'   \item{`sideview.session_grace`}{Seconds the gadget waits after its last
#'     browser session closes before stopping (default `5`), so reloading the
#'     page does not end the app.}
#'   \item{`sideview.llm_backend`}{`"ollama"` (default, or the
#'     `SIDEVIEW_LLM_BACKEND` variable) or `"openai"` for any
#'     OpenAI-compatible server.}
#'   \item{`sideview.llm_model`}{Model name. Defaults to `SIDEVIEW_OLLAMA_MODEL`
#'     or `"llama3.2"` for Ollama, and `SIDEVIEW_OPENAI_MODEL` or
#'     `"gpt-4o-mini"` otherwise. [sv_llm_models()] lists what is available.}
#'   \item{`sideview.llm_endpoint`}{Base URL. Defaults to `OLLAMA_HOST` or
#'     `http://localhost:11434`, and `OPENAI_BASE_URL` or
#'     `https://api.openai.com/v1`.}
#'   \item{`sideview.llm_api_key`}{API key for OpenAI-compatible servers
#'     (default: the `OPENAI_API_KEY` variable).}
#'   \item{`sideview.llm_think`}{`TRUE` lets Ollama reasoning models "think"
#'     before answering. Default `FALSE`, so they answer promptly.}
#' }
#' By default the model gets table and column names, types, labels, dimensions and
#' counts, but no table values; `ai_values` allows the values of named columns.
#' What you type, the chat and the current pipeline code are always sent, and the
#' code can hold values from filters and recodes.
#' @export
#' @examples
#' if (interactive()) {
#'   sideview(mtcars, iris)
#' }
sideview <- function(...,
                     title = "Sideview Canvas",
                     viewer = sv_default_viewer(),
                     theme = "auto",
                     state = NULL,
                     cdisc = "auto",
                     spec = NULL,
                     code_style = c("dplyr", "pharmaverse"),
                     view = getOption("sideview.view", "canvas"),
                     access = getOption("sideview.access", FALSE),
                     ai_values = FALSE,
                     report_rows = 0, report_hide = character(),
                     env = parent.frame(),
                     run = interactive()) {
  force(env) # parent.frame() is lazy: resolve it before sideview() returns
  ai_values <- sv_ai_values_arg(ai_values)
  rep_args <- sv_report_args(report_rows, report_hide)
  view <- sv_check_view(view)
  access <- sv_check_access(access)
  state <- sv_as_state(state)
  cdisc <- sv_cdisc_check_arg(cdisc)
  code_style <- match.arg(code_style)
  viewer <- sv_resolve_viewer(viewer, title)
  spec_res <- sv_spec_resolve(spec, substitute(spec))

  # Capture expressions and evaluate items
  dots_exprs <- as.list(substitute(list(...))[-1])
  dots_vals <- list(...)
  
  # Flatten if a single list was passed
  if (length(dots_vals) == 1 && sv_is_table_list(dots_vals[[1]])) {
    dots_vals <- dots_vals[[1]]
    dots_exprs <- as.list(names(dots_vals))
  }
  
  card_list <- list()
  for (i in seq_along(dots_vals)) {
    val <- dots_vals[[i]]
    if (is.null(val)) next
    # a dm is one card per table, named as the dm names them; its argument name is not used
    if (sv_is_dm(val)) {
      expr <- if (i <= length(dots_exprs)) sv_dm_expr(dots_exprs[[i]])
      card_list <- c(card_list, sv_dm_cards(val, expr))
      next
    }
    
    # Determine table name
    nm <- names(dots_vals)[i]
    if (is.null(nm) || !nzchar(nm)) {
      if (i <= length(dots_exprs)) {
        dep <- deparse(dots_exprs[[i]])[1]
        # Clean expression to a simple identifier if possible
        dep <- sub("^.*\\$", "", dep)
        dep <- make.names(dep)
        nm <- dep
      } else {
        nm <- paste0("Table_", i)
      }
    }
    
    card <- if (inherits(val, "sideview_card")) {
      val
    } else {
      tryCatch(sv_normalize_arg(val, nm, sv_expr_string(if (i <= length(dots_exprs)) dots_exprs[[i]])),
               error = function(e) NULL)
    }
    
    if (!is.null(card)) {
      card_list[[length(card_list) + 1]] <- card
    }
  }
  sv_dm_check_names(dots_vals, card_list)
  
  card_list <- sv_cdisc_finalize(card_list, cdisc)
  # the derived tables of a restored state: built from the cards above, tagged like any other
  if (!is.null(state)) {
    n_cards <- length(card_list)
    card_list <- sv_derive_from_state(card_list, state, sv_derive_preview_builder(cdisc), skip_lazy = TRUE)
    if (length(card_list) > n_cards) card_list <- sv_cdisc_finalize(card_list, cdisc)
    state <- sv_derive_state_refresh(state, card_list)
  }

  # spec check results on the whole tables (lazy ones too), with the check script
  spec_payload <- if (!is.null(spec)) {
    sv_spec_payload(card_list, spec_res$spec, notice = spec_res$notice, code = TRUE,
                    label = sv_spec_given_label(spec))
  }

  # Build Shiny application object
  ui <- sideview_ui(card_list, title = title, gadget = TRUE,
                    theme = sv_resolve_theme(theme, rstudio = TRUE), state = state, view = view,
                    access = access, code_style = code_style, spec_payload = spec_payload)
  server <- sideview_server(card_list, gadget = TRUE, run_env = env, cdisc = cdisc, state = state,
                            ai_values = ai_values, report_rows = rep_args$rows,
                            report_hide = rep_args$hide)
  app <- shiny::shinyApp(ui = ui, server = server)
  
  # Attach cards metadata
  attr(app, "cards") <- card_list
  app$cards <- card_list
  
  if (isTRUE(run)) {
    # Cancel and window close are handled by the server (they return NULL
    # quietly instead of raising Shiny's "User cancel" error).
    shiny::runGadget(app, viewer = viewer, stopOnCancel = FALSE)
  } else {
    app
  }
}

#' RStudio Addin for Sideview
#'
#' Automatically discovers tabular datasets in the user's active environment
#' and launches the Sideview interactive multi-table canvas gadget.
#'
#' @param env Environment to search for tables, and where **Run in R** stores
#'   its result (defaults to `.GlobalEnv`, where RStudio addins run).
#' @param viewer Shiny viewer gadget display mode, or character shorthand
#'   (`"browser"`, `"dialog"`, or `"pane"`). Default is `shiny::dialogViewer()`
#'   (width 1400, height 900) in RStudio, `shiny::browserViewer()` in Positron
#'   (it has no dialog viewer; `"dialog"` there also opens the browser, with one
#'   message) and `shiny::paneViewer()` elsewhere.
#' @param run Logical indicating whether to execute the gadget. Default `interactive()`.
#' @param ai_values As for [sideview()].
#' @param report_rows How many rows of each table the report may show, 0 (the default) to 20. Zero writes
#'   names, types and counts only. Set in R only: the browser cannot change it.
#' @param report_hide `"<card name>.<column>"` names shown as `[hidden]` in the report's sample rows.
#'   Set in R only.
#'
#' @return Result of `sideview(...)`, invisibly when the gadget was run.
#' @export
sideview_addin <- function(env = .GlobalEnv,
                           viewer = sv_default_viewer(),
                           run = interactive(),
                           ai_values = FALSE,
                           report_rows = 0, report_hide = character()) {
  ai_values <- sv_ai_values_arg(ai_values)
  rep_args <- sv_report_args(report_rows, report_hide)
  viewer <- sv_resolve_viewer(viewer, "Sideview Canvas")

  tables <- sv_find_tables(env)
  
  if (length(tables) == 0) {
    # If no tables found in environment, provide sample datasets
    message("Sideview Addin: No tabular objects found in environment; loading sample data (mtcars, iris).")
    tables <- list(
      mtcars = datasets::mtcars,
      iris = datasets::iris
    )
  }
  
  res <- sideview(tables, title = "Sideview Canvas", viewer = viewer, env = env, run = run,
                  ai_values = ai_values, report_rows = rep_args$rows, report_hide = rep_args$hide)
  # RStudio calls the addin at top level: don't print NULL (Cancel) or the code
  # it already inserted. Without `run` the Shiny app object is returned visibly.
  if (isTRUE(run)) invisible(res) else res
}

#' Is the session running in Positron?
#' @noRd
sv_is_positron <- function() {
  nzchar(Sys.getenv("POSITRON")) || nzchar(Sys.getenv("POSITRON_VERSION"))
}

#' The viewer used when `viewer =` is not given
#' @noRd
sv_default_viewer <- function() {
  if (sv_is_positron()) {
    shiny::browserViewer()
  } else if (requireNamespace("rstudioapi", quietly = TRUE) && rstudioapi::isAvailable()) {
    shiny::dialogViewer("Sideview Canvas", width = 1400, height = 900)
  } else {
    shiny::paneViewer(minHeight = 500)
  }
}

#' Turn a character viewer shorthand into a viewer function
#'
#' Positron has no dialog viewer, so `"dialog"` opens the browser there, with one message.
#' @noRd
sv_resolve_viewer <- function(viewer, title) {
  if (!(is.character(viewer) && length(viewer) == 1L)) return(viewer)
  v_type <- match.arg(tolower(viewer), c("browser", "dialog", "pane"))
  if (v_type == "dialog" && sv_is_positron()) {
    message("sideview: Positron has no dialog viewer; opening in the browser.")
    v_type <- "browser"
  }
  switch(
    v_type,
    "browser" = shiny::browserViewer(),
    "dialog"  = shiny::dialogViewer(title, width = 1400, height = 900),
    "pane"    = shiny::paneViewer(minHeight = 500)
  )
}
