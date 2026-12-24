# Shiny module: sideviewUI() + sideviewServer(), and a proxy to drive a canvas from R.

#' Sideview canvas as a Shiny module
#'
#' `sideviewUI()` and `sideviewServer()` put an R-backed sideview canvas into your
#' own Shiny app (several per page). Row sorting and filtering, lazy arrow/duckdb
#' cards, the join check and the column inspector all run in R, as in [sideview()].
#' Tables are added, replaced and removed from the server with the verbs
#' [sv_add_card()], [sv_replace_card()] and [sv_remove_card()]; the user's work is
#' read back with the reactives of the returned proxy.
#'
#' Code execution is off in a module (Insert Script, Run & Exit, Run in R and Run
#' Console are not rendered, and their inputs are ignored by the server). The
#' composed `$code()` is built in the browser: treat it as untrusted text to show,
#' save or review, never `eval()` it unattended.
#'
#' @param id Module id.
#' @param height CSS height of the canvas, e.g. `"600px"`.
#' @param title Text shown in the toolbar; `NULL` (the default) shows none.
#' @param theme `"auto"`, `"light"`, `"dark"`, an [sv_theme()] or a `bslib::bs_theme()`.
#' @param view Starting view: `"canvas"` (default, the pan/zoom canvas) or
#'   `"list"` (a text-first list of the tables, for keyboard and screen-reader
#'   use). The default is `getOption("sideview.view", "canvas")`. A workspace
#'   restored later (Open) that records a view switches to it.
#' @param access `TRUE` starts with the Accessible canvas switch on (default
#'   `getOption("sideview.access", FALSE)`); the switch in the `?` list is remembered in
#'   the browser and wins.
#' @param cards Tables for the canvas: a (named) list as [sideview()] takes, or a
#'   **reactive** returning one. A reactive is compared with the canvas by name each
#'   time it fires: new names are added, names that are gone are removed, and names
#'   still there are replaced unless the table is `identical()` to the one on the canvas.
#'   A `dm` object (package `dm`), given on its own or returned by the reactive,
#'   makes one card per table, and its foreign keys are drawn as suggested joins; to
#'   add other tables use [sv_add_card()]. When a reactive gives a value that cannot
#'   be read as a whole, the canvas keeps its cards and warns once.
#' @param state A saved workspace applied once after the first cards arrive: a state
#'   object, or its JSON text (a string whose first non-blank character is an opening curly brace).
#' @param llm_fn Function used for the AI bar and the copilot (as for [sideview()]).
#'   With none, the server tells the canvas to hide the AI bar and the Copilot tab.
#'   `sideviewUI()` always renders them, so they show for a moment before the first
#'   message arrives.
#' @param cdisc CDISC tagging, as for [sideview()]: `"auto"`, `FALSE`, or a named
#'   character vector of domain codes. Tags are kept current as cards come and go.
#' @param code_style `"dplyr"` (default) or `"pharmaverse"`: the starting style of the
#'   generated code, sent to the canvas before `state`.
#'   A workspace state, with or without a recorded style, sets the style, and one without a style loads as `"dplyr"`: `code_style` is only the starting style when no `state` is applied.
#'   It changes the code the browser composes, nothing R evaluates.
#' @param spec Optional spec for the spec check, as for [sideview()]: a path to a spec
#'   file, a `metacore` object or an [sv_spec()]. It is read once, in R (never taken
#'   from the browser); the cards are checked again as they come and go, and
#'   [sv_set_spec()] changes or clears it. A spec that can't be read gives a warning
#'   and no spec. Loading a spec from the canvas is a gadget feature: a module has none.
#' @param ai_values As for [sideview()]. Set in R only: the browser cannot change it.
#' @param report_rows How many rows of each table the report may show, 0 (the default) to 20. Zero writes
#'   names, types and counts only. Set in R only: the browser cannot change it.
#' @param report_hide `"<card name>.<column>"` names shown as `[hidden]` in the report's sample rows.
#'   Set in R only.
#'
#' @return `sideviewUI()` returns a `shiny.tag.list`. `sideviewServer()` returns a
#'   `sideview_proxy`: a list with the reactives `code()` (the composed code, `""`
#'   for none), `pipeline()` (the typed steps as a list), `state()` (a state object,
#'   or `NULL` before the first change), `cards()` (the card names), `dm_code()`
#'   (the R code of the Data model view, `""` before the first change) and
#'   `pointblank_code()` (the R code of the Validation rules view, `""` before the
#'   first change) and `spec_code()` (the spec check script, written in R from the
#'   spec and the cards; `""` with no spec), plus `id`, `ns` and `session`. The
#'   browser's values update after the user's changes settle (300 ms). Like `code()`,
#'   `dm_code()` and `pointblank_code()` are text from the browser: show, save or review them, never `eval()` them unattended.
#' @examples
#' if (interactive()) {
#'   library(shiny)
#'   ui <- fluidPage(sideviewUI("cv"), verbatimTextOutput("code"))
#'   server <- function(input, output, session) {
#'     px <- sideviewServer("cv", cards = list(cars = mtcars, flowers = iris))
#'     output$code <- renderText(px$code())
#'   }
#'   shinyApp(ui, server)
#' }
#' @section One server per id:
#' Calling `sideviewServer()` twice with the same `id` in one session replaces the
#' first canvas's entry in the proxy registry: [sideviewProxy()] then reaches the
#' second. Give each canvas its own id.
#' @seealso [sideviewProxy()], [sv_add_card()]
#' @export
sideviewUI <- function(id, height = "600px", title = NULL, theme = "auto",
                       view = getOption("sideview.view", "canvas"),
                       access = getOption("sideview.access", FALSE)) {
  view <- sv_check_view(view)
  access <- sv_check_access(access)
  ns <- shiny::NS(id)("")
  sv_ui_build(title = title, theme = theme, ns = ns, height = height, view = view, access = access)
}

#' @rdname sideviewUI
#' @export
sideviewServer <- function(id, cards = list(), state = NULL, llm_fn = NULL, cdisc = "auto",
                          code_style = c("dplyr", "pharmaverse"), spec = NULL, ai_values = FALSE,
                          report_rows = 0, report_hide = character()) {
  ai_values <- sv_ai_values_arg(ai_values)
  rep_args <- sv_report_args(report_rows, report_hide)
  force(cards)
  cdisc <- sv_cdisc_check_arg(cdisc)
  code_style <- match.arg(code_style)
  force(state)
  force(llm_fn)
  # read once, here (substitute() needs this frame); a spec that can't be read is a warning and a notice
  spec_given <- !is.null(spec)
  spec_label <- if (spec_given) sv_spec_given_label(spec)
  spec_res <- sv_spec_resolve(spec, substitute(spec))
  if (!is.null(spec_res$notice) && is.null(spec_res$spec)) warning(spec_res$notice_full, call. = FALSE)
  shiny::moduleServer(id, function(input, output, session) {
    initial <- if (is.function(cards)) sv_initial_cards(cards, id) else sv_module_cards(cards)
    llm <- llm_fn %||% function(...) stop("No llm_fn was given to sideviewServer().", call. = FALSE)
    # why a reactive `cards` could not be read at start: the observer does not warn about it again
    start_error <- attr(initial, "sv_error")
    attr(initial, "sv_error") <- NULL
    # an override may name a card that arrives later: warn only when the cards are all here
    initial <- if (is.function(cards) || !length(initial)) {
      suppressWarnings(sv_cdisc_finalize(initial, cdisc))
    } else {
      sv_cdisc_finalize(initial, cdisc)
    }
    impl <- sideview_server_impl(input, output, session, initial, llm, NULL, NULL, module = TRUE,
                                cdisc = cdisc, ai_values = ai_values, report_rows = rep_args$rows,
                                report_hide = rep_args$hide)
    ctl <- impl$ctl
    ctl$forget <- impl$forget
    ctl$cdisc <- cdisc
    ctl$derive_build <- impl$derive_build
    ctl$con_env <- impl$con_env
    ctl$warned_reads <- start_error
    ctl$spec <- spec_res$spec
    ctl$spec_on <- spec_given
    ctl$spec_label <- spec_label
    ctl$spec_notice <- spec_res$notice

    ns <- session$ns("")
    proxy <- structure(
      list(
        id = id, ns = ns, session = session, ctl = ctl,
        code = ctl$code_rv, pipeline = ctl$pipeline_rv,
        state = ctl$state_rv, cards = ctl$cards_rv, dm_code = ctl$dm_code_rv,
        pointblank_code = ctl$pointblank_code_rv, spec_code = ctl$spec_code_rv
      ),
      class = "sideview_proxy"
    )
    sv_register_proxy(session, ns, proxy)
    if (is.null(llm_fn)) ctl$emit("sideview_llm", list(enabled = FALSE))

    # always said, dplyr included, and before the state (whose own style wins)
    ctl$emit("sideview_code_style", list(style = code_style))

    if (!is.null(state)) {
      state <- sv_module_state(state)
      state <- sv_module_add_derived(proxy, state)
      ctl$emit("sideview_state_set", list(state = sv_state_json(state)))
    }
    # sets spec_code() now; the canvas gets its own update after its cards (sideview_ready)
    sv_module_spec_emit(ctl)
    if (is.function(cards)) {
      shiny::observe({
        raw <- cards()
        failed <- character()
        new_cards <- tryCatch(
          sv_module_cards(raw, on_drop = function(nm) failed <<- c(failed, nm)),
          error = function(e) e
        )
        shiny::isolate({
          # a value that cannot be read as a whole changes nothing: one warning for each reason
          if (inherits(new_cards, "error")) {
            why <- conditionMessage(new_cards)
            if (!why %in% ctl$warned_reads) {
              ctl$warned_reads <- c(ctl$warned_reads, why)
              warning(sprintf("sideviewServer(\"%s\"): could not read `cards` (%s); keeping the cards it had",
                              id, why), call. = FALSE)
            }
            return()
          }
          # an element that no longer normalises keeps its old card, with one warning
          kept <- intersect(failed, proxy$ctl$store$names())
          fresh <- setdiff(kept, ctl$warned_cards)
          if (length(fresh)) {
            ctl$warned_cards <- c(ctl$warned_cards, fresh)
            warning(sprintf("sideviewServer(\"%s\"): could not read card \"%s\" from `cards`; keeping the card it had",
                            id, paste(fresh, collapse = "\", \"")), call. = FALSE)
          }
          sv_sync_cards(proxy, new_cards, keep = kept)
        })
      })
    }
    proxy
  })
}

#' Reach the proxy of a canvas from elsewhere in the session
#'
#' Returns the same proxy `sideviewServer(id)` returned, so a canvas started in one
#' module can be driven from another. Inside a nested module, `id` is relative to
#' the calling module, as for `moduleServer()`.
#'
#' @param id The id given to [sideviewServer()].
#' @param session The Shiny session (default: the current one).
#' @return A `sideview_proxy`.
#' @examples
#' if (interactive()) {
#'   # inside a server function:
#'   # sv_replace_card(sideviewProxy("review"), "labs", labs_now())
#' }
#' @export
sideviewProxy <- function(id, session = shiny::getDefaultReactiveDomain()) {
  if (is.null(session)) {
    stop("sideviewProxy() needs a Shiny session: call it inside a server function", call. = FALSE)
  }
  key <- paste0(session$ns(id), "-")
  proxy <- sv_proxy_registry(session)[[key]]
  if (is.null(proxy)) {
    stop(sprintf("sideviewServer(\"%s\") has not been started in this session", id), call. = FALSE)
  }
  proxy
}

#' Add, replace or remove a card, set the workspace or highlight columns
#'
#' Verbs for a canvas started with [sideviewServer()]. Each updates the R side first
#' and then tells the browser, and returns the proxy invisibly so they pipe.
#'
#' * `sv_add_card()` adds an auto-placed card; a name already on the canvas is an error.
#' * `sv_replace_card()` keeps the card's place and size and swaps its data. Pipeline
#'   steps that name a column the new table lacks are **disabled, not deleted**, and
#'   one toast says so.
#' * `sv_remove_card()` removes a card and disables the steps that used it.
#' * `sv_set_state()` replaces layout, joins and pipeline, as the Open button does.
#' * `sv_highlight()` highlights columns of a card, as a header click would.
#'
#' @param proxy A `sideview_proxy` from [sideviewServer()] or [sideviewProxy()].
#' @param x A table: anything [sideview()] accepts, except a `dm` object (add its
#'   tables one at a time, or pass it to [sideviewServer()]).
#' @param name Card name (a single string).
#' @param state A state object or its JSON text (e.g. `proxy$state()`); text is recognised
#'   by its leading curly brace.
#' @param cols Column names (a character vector); columns not on the card are ignored.
#' @return `proxy`, invisibly.
#' @examples
#' if (interactive()) {
#'   # px <- sideviewProxy("review")
#'   # sv_replace_card(px, "labs", labs_now()); sv_highlight(px, "labs", "lab_date")
#' }
#' @seealso [sideviewServer()]
#' @export
sv_add_card <- function(proxy, x, name) {
  sv_check_proxy(proxy)
  sv_check_name(name)
  if (proxy$ctl$store$has(name)) {
    stop(sprintf("Card '%s' already exists; use sv_replace_card()", name), call. = FALSE)
  }
  card <- sv_make_card(x, name)
  sv_follow_dm_keys(proxy$ctl, sv_proxy_add(proxy, card))
  sv_module_spec_emit(proxy$ctl)
  invisible(proxy)
}

#' @rdname sv_add_card
#' @export
sv_replace_card <- function(proxy, name, x) {
  sv_check_proxy(proxy)
  sv_check_name(name)
  sv_check_known(proxy, name)
  card <- sv_make_card(x, name, id = proxy$ctl$store$get(name)$id)
  sv_follow_dm_keys(proxy$ctl, sv_proxy_replace(proxy, card))
  sv_module_spec_emit(proxy$ctl)
  invisible(proxy)
}

#' @rdname sv_add_card
#' @export
sv_remove_card <- function(proxy, name) {
  sv_check_proxy(proxy)
  sv_check_name(name)
  sv_check_known(proxy, name)
  sv_follow_dm_keys(proxy$ctl, sv_proxy_remove(proxy, name))
  sv_module_spec_emit(proxy$ctl)
  invisible(proxy)
}

#' @rdname sv_add_card
#' @export
sv_set_state <- function(proxy, state) {
  sv_check_proxy(proxy)
  state <- sv_module_state(state)
  state <- sv_module_add_derived(proxy, state)
  json <- sv_state_json(state)
  proxy$ctl$emit("sideview_state_set", list(state = json))
  invisible(proxy)
}

#' @rdname sv_add_card
#' @export
sv_highlight <- function(proxy, name, cols) {
  sv_check_proxy(proxy)
  sv_check_name(name)
  if (!is.character(cols)) stop("'cols' must be a character vector", call. = FALSE)
  proxy$ctl$emit("sideview_highlight", list(name = name, cols = as.list(unname(cols))))
  invisible(proxy)
}

#' Set or clear the spec of a module canvas
#'
#' Checks the cards of a canvas started with [sideviewServer()] against a new spec,
#' as `sideviewServer(spec =)` does: the findings go to the canvas and the check
#' script to `proxy$spec_code()`. The spec is read in R, never taken from the browser.
#'
#' @param proxy A `sideview_proxy` from [sideviewServer()] or [sideviewProxy()].
#' @param spec A path to a spec file, a `metacore` object or an [sv_spec()]; `NULL`
#'   clears the spec (the badges go and `spec_code()` becomes `""`). A spec that
#'   can't be read is shown as an error toast on the canvas, and the spec it had stays.
#' @return `proxy`, invisibly.
#' @examples
#' if (interactive()) {
#'   # px <- sideviewProxy("review")
#'   # sv_set_spec(px, sv_spec("define.xml")); sv_set_spec(px, NULL)
#' }
#' @seealso [sideviewServer()], [sv_spec()]
#' @export
sv_set_spec <- function(proxy, spec) {
  sv_check_proxy(proxy)
  ctl <- proxy$ctl
  if (is.null(spec)) {
    ctl$spec <- NULL
    ctl$spec_notice <- NULL
    ctl$spec_label <- NULL
  } else {
    res <- sv_spec_resolve(spec, substitute(spec))
    if (is.null(res$spec)) {
      ctl$emit("sideview_toast", list(text = sv_spec_fail_text(res$notice),
                                      type = "error"))
      return(invisible(proxy))
    }
    ctl$spec <- res$spec
    ctl$spec_notice <- res$notice
    ctl$spec_label <- sv_spec_given_label(spec)
  }
  # a new spec (or none): its notices are new to the canvas, even if the text is the same
  ctl$spec_notices_sent <- character()
  ctl$spec_on <- TRUE
  sv_module_spec_emit(ctl)
  invisible(proxy)
}

#' @export
print.sideview_proxy <- function(x, ...) {
  cat("<sideview_proxy> ", x$ns, " (", length(x$ctl$store$names()), " cards)\n", sep = "")
  invisible(x)
}

# ---- internals ---------------------------------------------------------------

sv_check_proxy <- function(proxy) {
  if (!inherits(proxy, "sideview_proxy")) {
    stop("'proxy' must come from sideviewServer() or sideviewProxy()", call. = FALSE)
  }
  invisible(proxy)
}

sv_check_name <- function(name) {
  if (!is.character(name) || length(name) != 1L || is.na(name) || !nzchar(name)) {
    stop("'name' must be a single string", call. = FALSE)
  }
  invisible(name)
}

sv_check_known <- function(proxy, name) {
  store <- proxy$ctl$store
  if (!store$has(name)) {
    stop(sprintf("No card '%s'. Cards: %s", name, paste(store$names(), collapse = ", ")), call. = FALSE)
  }
  invisible(name)
}

# Registry of the canvases of a session, keyed by the full input prefix ("outer-review-").
# It lives in the root session's userData, which scoped (module) sessions share.
sv_proxy_registry <- function(session) {
  reg <- session$userData$sideview
  if (is.null(reg)) {
    reg <- new.env(parent = emptyenv())
    session$userData$sideview <- reg
  }
  reg
}

sv_register_proxy <- function(session, ns, proxy) {
  reg <- sv_proxy_registry(session)
  reg[[ns]] <- proxy
  invisible(proxy)
}

# A card from whatever the user passed; `id` keeps the id of the card it replaces,
# because the browser asks R about a card by the id it first received.
sv_make_card <- function(x, name, id = NULL) {
  if (sv_is_dm(x)) stop("Add the tables one at a time, or pass the dm to sideviewServer().", call. = FALSE)
  card <- if (inherits(x, "sideview_card")) sv_ready_card(x) else sv_normalize_arg(x, name)
  card$name <- name
  if (is.null(card$code_ref) || !nzchar(card$code_ref)) card$code_ref <- name
  if (!is.null(id)) card$id <- id
  sv_prepare_card(card)
}

# An htmlwidget card is sent as its HTML; every card entering a module goes through this.
sv_prepare_card <- function(card) {
  if (identical(card$type, "widget") && !is.null(card$widget) && is.null(card$html_content)) {
    card$html_content <- as.character(htmltools::as.tags(card$widget))
    card$widget <- NULL
  }
  card
}

sv_module_cards <- function(cards, on_drop = NULL) {
  lapply(sv_normalize_cards(cards, on_drop = on_drop), sv_prepare_card)
}

# The cards a reactive `cards =` gives when the module starts. `req()` (a silent error)
# means "no cards yet"; the observer fills the store when the reactive becomes valid.
# Any other error, in the reactive or in reading its value, is reported as a warning and the
# module starts empty (the message is kept in the `sv_error` attribute).
sv_initial_cards <- function(cards, id) {
  tryCatch(
    sv_module_cards(shiny::isolate(cards())),
    shiny.silent.error = function(e) list(),
    error = function(e) {
      warning(sprintf("sideviewServer(\"%s\"): `cards` failed at start (%s); starting without cards",
                      id, conditionMessage(e)), call. = FALSE)
      structure(list(), sv_error = conditionMessage(e))
    }
  )
}

# The derived cards of a state, built before the state reaches the canvas (a derive step needs its table to exist).
# Cards already on the canvas under that name are left alone. Returns the state with its stack plans refreshed.
sv_module_add_derived <- function(proxy, state) {
  ctl <- proxy$ctl
  cards <- unname(ctl$store$all())
  all <- sv_derive_from_state(cards, state, ctl$derive_build)
  for (card in all[-seq_along(cards)]) sv_proxy_add(proxy, card)
  sv_derive_state_refresh(state, all)
}

sv_module_state <- function(state) {
  if (is.character(state) && length(state) == 1L && grepl("^\\s*\\{", state)) {
    return(sv_state_from_json(state))
  }
  sv_as_state(state)
}

sv_proxy_add <- function(proxy, card) {
  ctl <- proxy$ctl
  ctl$store$add(card)
  tags <- sv_module_refinalize(ctl, except = card$id)
  card <- ctl$store$get(card$name)
  ctl$cards_rv(ctl$store$names())
  if (isTRUE(ctl$ready)) {
    ctl$send("sideview_card_add", list(card = sv_card_payload(card, sv_preview_rows, con_env = ctl$con_env)))
  }
  sv_emit_cdisc(ctl, tags)
  invisible(proxy)
}

sv_proxy_replace <- function(proxy, card) {
  ctl <- proxy$ctl
  old <- ctl$store$get(card$name)
  # derived cards that read this one are rebuilt in place (same name) once the new data is in
  dep_names <- sv_derive_dependants(ctl$store, card$name)
  dep_old <- lapply(dep_names, function(nm) ctl$store$get(nm))
  # the cached rows, order and converted table of the old data must not answer for the new; the derived
  # tables' lazy views read the input's, so they go first, last-built first
  for (dc in rev(dep_old)) ctl$forget(dc$id)
  if (!is.null(old)) ctl$forget(old$id)
  ctl$forget(card$id)
  ctl$store$replace(card$name, card)
  build <- ctl$derive_build %||% sv_derive_preview_builder(ctl$cdisc %||% "auto")
  rebuilt <- character()
  dead <- character()
  for (dc in dep_old) {
    new <- if (any(as.character(unlist(dc$derived$inputs)) %in% dead)) {
      NULL
    } else {
      tryCatch(sv_derive_rebuild(dc, ctl$store, build), error = function(e) NULL)
    }
    if (is.null(new)) {
      dead <- c(dead, dc$name)
    } else {
      ctl$store$replace(dc$name, new)
      rebuilt <- c(rebuilt, dc$name)
    }
  }
  for (nm in rev(dead)) {
    ctl$store$remove(nm)
    if (isTRUE(ctl$ready)) ctl$send("sideview_card_remove", list(name = nm))
  }
  tags <- sv_module_refinalize(ctl, except = ctl$store$get(card$name)$id)
  ctl$cards_rv(ctl$store$names())
  if (isTRUE(ctl$ready)) {
    for (nm in c(card$name, rebuilt)) {
      ctl$send("sideview_card_replace",
               list(card = sv_card_payload(ctl$store$get(nm), sv_preview_rows, con_env = ctl$con_env)))
    }
  }
  if (length(dead)) {
    ctl$emit("sideview_toast", list(
      text = sprintf("Removed %s: could not rebuild %s from the new data of %s.",
                     paste(dead, collapse = ", "), if (length(dead) == 1L) "it" else "them", card$name),
      type = "warning"))
  }
  sv_emit_cdisc(ctl, tags)
  invisible(proxy)
}

sv_proxy_remove <- function(proxy, name) {
  ctl <- proxy$ctl
  # derived cards that read this one go first, last-built first (a card's lazy tables read its inputs')
  for (nm in c(rev(sv_derive_dependants(ctl$store, name)), name)) {
    old <- ctl$store$get(nm)
    if (!is.null(old)) ctl$forget(old$id)
    ctl$store$remove(nm)
    if (isTRUE(ctl$ready)) ctl$send("sideview_card_remove", list(name = nm))
  }
  tags <- sv_module_refinalize(ctl)
  ctl$cards_rv(ctl$store$names())
  sv_emit_cdisc(ctl, tags)
  invisible(proxy)
}

# Re-run the CDISC resolution over the store after it changed. Cards whose tag moved are
# updated in place; the tags that changed on cards other than `except` (the card that
# was just added or replaced carries its own tag in its payload) are returned.
sv_module_refinalize <- function(ctl, except = NULL) {
  old <- unname(ctl$store$all())
  if (!length(old)) return(list())
  new <- suppressWarnings(sv_cdisc_finalize(old, ctl$cdisc %||% "auto"))
  diff <- sv_cdisc_tag_diff(old, new)
  for (card in new) {
    if (card$id %in% names(diff)) ctl$store$replace(card$name, card)
  }
  diff <- diff[setdiff(names(diff), except)]
  lapply(diff, sv_cdisc_wire_tag)
}

sv_emit_cdisc <- function(ctl, tags) {
  if (length(tags)) ctl$emit("sideview_cdisc_update", list(tags = tags))
  invisible(NULL)
}

# Recompute the spec findings for the cards in the store: `spec_code()` gets the check script,
# the canvas a `sideview_spec_update` without it (a module's browser never gets code). Nothing
# happens while no spec was ever given. A notice (the spec's own, or match warnings, which the
# payload collects) reaches the canvas once; an update queued before ready is replaced there.
sv_module_spec_emit <- function(ctl) {
  if (!isTRUE(ctl$spec_on)) return(invisible(NULL))
  spec <- ctl$spec
  payload <- tryCatch(
    sv_spec_payload(unname(ctl$store$all()), spec, notice = if (is.null(spec)) ctl$spec_notice,
                    code = TRUE, con_env = ctl$con_env, label = ctl$spec_label),
    error = function(e) list(spec = NULL, cards = stats::setNames(list(), character()),
                             notice = conditionMessage(e)))
  # the script is sv_spec_code() on the same findings; it stays in R
  ctl$spec_code_rv(payload$code %||% "")
  payload$code <- NULL
  notice <- c(if (!is.null(spec)) ctl$spec_notice, payload$notice)
  notice <- setdiff(notice, ctl$spec_notices_sent)
  payload$notice <- NULL
  if (length(notice)) payload$notice <- paste(notice, collapse = "; ")
  if (isTRUE(ctl$ready)) ctl$spec_notices_sent <- c(ctl$spec_notices_sent, notice)
  ctl$emit("sideview_spec_update", payload)
}

# Tags are resolved across the canvas, so a re-firing reactive is compared without them.
sv_without_cdisc <- function(card) {
  card$cdisc <- NULL
  card
}

# A reactive `cards =`: replace what changed, add what is new, remove what is gone.
sv_sync_cards <- function(proxy, new_cards, keep = character()) {
  store <- proxy$ctl$store
  new_names <- vapply(new_cards, function(cd) cd$name, "")
  # the keys are compared once, when the whole canvas has followed `cards`
  changed <- FALSE
  sv_follow_dm_keys(proxy$ctl, {
    for (card in new_cards) {
      if (!store$has(card$name)) next
      old <- store$get(card$name)
      card$id <- old$id
      if (!identical(sv_without_cdisc(card), sv_without_cdisc(old))) {
        sv_proxy_replace(proxy, card)
        changed <- TRUE
      }
    }
    for (card in new_cards) {
      if (!store$has(card$name)) {
        sv_proxy_add(proxy, card)
        changed <- TRUE
      }
    }
    for (nm in setdiff(store$names(), c(new_names, keep))) {
      # a derived card follows its inputs (removed with them), so `cards` does not name it
      if (store$has(nm) && is.null(store$get(nm)$derived)) {
        sv_proxy_remove(proxy, nm)
        changed <- TRUE
      }
    }
  })
  # once, when the whole canvas has followed `cards`; a no-op sync re-checks nothing
  if (changed) sv_module_spec_emit(proxy$ctl)
  invisible(proxy)
}

# Evaluate `change`, which adds, replaces or removes cards, then tell the canvas if the keys
# of its dm tables are no longer the same.
sv_follow_dm_keys <- function(ctl, change) {
  before <- sv_dm_mapping_rows(ctl$store$all())
  force(change)
  ctl$dm_changed(before)
}

# The control environment of one canvas: queue, ready flag, read-back reactives, and the
# observers for `sideview_ready` and `sideview_snapshot`. Called by sideview_server_impl().
sv_module_wire <- function(input, session, store, send) {
  ctl <- new.env(parent = emptyenv())
  ctl$store <- store
  ctl$send <- send
  ctl$ready <- FALSE
  ctl$queue <- list()
  ctl$warned <- FALSE
  ctl$warned_cards <- character()
  ctl$forget <- function(id) invisible(NULL)
  ctl$code_rv <- shiny::reactiveVal("")
  ctl$pipeline_rv <- shiny::reactiveVal(list())
  ctl$state_rv <- shiny::reactiveVal(NULL)
  ctl$cards_rv <- shiny::reactiveVal(store$names())
  ctl$dm_code_rv <- shiny::reactiveVal("")
  ctl$pointblank_code_rv <- shiny::reactiveVal("")
  # the spec check: set by sideviewServer(spec =) and sv_set_spec(), never by the browser
  ctl$spec_code_rv <- shiny::reactiveVal("")
  ctl$spec_on <- FALSE
  ctl$spec_notices_sent <- character()
  ctl$warned_reads <- NULL
  # TRUE once the canvas that is on the page has had a table of a dm
  ctl$dm_opened <- FALSE

  # The foreign keys of the dm tables, drawn by the browser as suggested joins. `open = TRUE`
  # draws them and says so; `open = FALSE` replaces the browser's list, which it redraws only
  # if keys are drawn. Nothing is queued: a canvas gets the keys of that moment when it is ready.
  ctl$send_dm_keys <- function(rows = sv_dm_mapping_rows(store$all())) {
    if (!isTRUE(ctl$ready)) return(invisible(NULL))
    candidates <- sv_dm_wire_rows(rows)
    send("sideview_suggested_mappings",
         list(candidates = candidates, count = length(candidates), open = !ctl$dm_opened))
    invisible(NULL)
  }
  # after the cards changed: `before` is what sv_dm_mapping_rows() gave until then
  ctl$dm_changed <- function(before) {
    if (!isTRUE(ctl$ready)) return(invisible(NULL))
    rows <- sv_dm_mapping_rows(store$all())
    if (!identical(before, rows)) ctl$send_dm_keys(rows)
    if (any(vapply(store$all(), function(cd) !is.null(cd[["dm_keys"]]), NA))) ctl$dm_opened <- TRUE
    invisible(NULL)
  }

  # Messages that do not carry a card wait for the canvas to say it is there.
  ctl$emit <- function(type, message) {
    if (isTRUE(ctl$ready)) {
      send(type, message)
    } else {
      ctl$queue[[length(ctl$queue) + 1L]] <- list(type = type, message = message)
    }
    invisible(NULL)
  }

  shiny::observeEvent(input$sideview_ready, {
    for (card in store$all()) {
      # `initial`: the first population of the canvas, which the list view does not announce
      send("sideview_card_add",
           list(card = sv_card_payload(card, sv_preview_rows, con_env = ctl$con_env), initial = TRUE))
    }
    queued <- ctl$queue
    ctl$queue <- list()
    # The cards above already carry their current tags; a tag update queued before
    # ready is older than that payload and could only overwrite it with a stale one.
    # A spec update queued before ready is as old: one fresh update follows the queue.
    queued <- Filter(function(q) !q$type %in% c("sideview_cdisc_update", "sideview_spec_update"), queued)
    ctl$ready <- TRUE
    for (q in queued) send(q$type, q$message)
    sv_module_spec_emit(ctl)
    # last, so every table a key names is on the canvas
    ctl$dm_opened <- FALSE
    ctl$dm_changed(NULL)
  }, ignoreInit = FALSE)

  # Snapshots only set the reactives: nothing is sent back, so there is no echo.
  shiny::observeEvent(input$sideview_snapshot, {
    snap <- if (ctl$warned) {
      suppressWarnings(sv_parse_snapshot(input$sideview_snapshot))
    } else {
      withCallingHandlers(
        sv_parse_snapshot(input$sideview_snapshot),
        warning = function(w) ctl$warned <- TRUE
      )
    }
    if (is.null(snap)) return()
    ctl$code_rv(snap$code)
    ctl$pipeline_rv(snap$pipeline)
    ctl$state_rv(snap$state)
    ctl$dm_code_rv(snap$dm_code)
    ctl$pointblank_code_rv(snap$pointblank_code)
  }, ignoreInit = FALSE)

  ctl
}

#' Parse and validate the snapshot the canvas sends
#'
#' Returns `list(code, pipeline, state, dm_code, pointblank_code)` or `NULL` (with a warning)
#' when the snapshot is over 1e6 bytes or its JSON does not parse. A `code`, `dm_code` or
#' `pointblank_code` that is not one string becomes `""`. All three are the browser's text: R
#' never parses or runs them.
#' @noRd
sv_parse_snapshot <- function(x) {
  drop <- function(why) {
    warning("sideview: a canvas snapshot was dropped (", why, ")", call. = FALSE)
    NULL
  }
  if (!is.list(x)) return(drop("not an object"))
  bytes <- 0
  for (f in c("code", "pipeline", "state", "dm_code", "pointblank_code")) {
    v <- x[[f]]
    if (is.character(v)) bytes <- bytes + sum(nchar(v, type = "bytes"), na.rm = TRUE)
  }
  if (bytes > 1e6) return(drop("over 1 MB"))

  text <- function(v) if (is.character(v) && length(v) == 1L && !is.na(v)) v else ""
  code <- text(x[["code"]])
  if (sv_is_no_code(code)) code <- ""

  pipeline <- list()
  if (!is.null(x$pipeline)) {
    pipeline <- tryCatch({
      if (!is.character(x$pipeline) || length(x$pipeline) != 1L) stop("not text")
      out <- jsonlite::fromJSON(x$pipeline, simplifyVector = FALSE)
      if (!is.list(out)) stop("not a list")
      out
    }, error = function(e) NULL)
    if (is.null(pipeline)) return(drop("the pipeline is not valid JSON"))
  }

  state <- NULL
  if (!is.null(x$state)) {
    state <- tryCatch(sv_state_from_json(x$state), error = function(e) NULL)
    if (is.null(state)) return(drop("the state is not valid JSON"))
  }
  list(code = code, pipeline = pipeline, state = state, dm_code = text(x[["dm_code"]]),
       pointblank_code = text(x[["pointblank_code"]]))
}
