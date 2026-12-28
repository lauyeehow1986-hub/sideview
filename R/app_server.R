# Null-default helper
`%||%` <- function(x, y) {
  if (is.null(x)) y else x
}

#' Internal Implementation of Sideview Server
#'
#' @param input Shiny input object.
#' @param output Shiny output object.
#' @param session Shiny session object.
#' @param cards Raw cards or normalized `sideview_card` list.
#' @param llm_fn Function to call for AI completions.
#' @param insert_fn Function to call for editor code insertion.
#' @param console_fn Function to call for console execution.
#' @param gadget If `TRUE`, the app runs as a gadget: Done/Cancel and closing
#'   the window or the last browser tab stop the app and return to the console.
#' @param lifecycle Environment shared by all sessions of one app (from
#'   `sv_new_lifecycle()`), so the app stops once and only after the last tab closes.
#' @param module If `TRUE`, the canvas is a Shiny module (`sideviewServer()`): every
#'   message carries `ns`, the code-running inputs are refused, cards are sent on
#'   `sideview_ready`, and snapshots from the browser feed the read-back reactives.
#' @return Invisibly `list(store, send, forget, ctl, derive_build, con_env)`: the card store, the
#'   message sender, a function that drops the caches of a card id, (module only) the control
#'   environment of the proxy, the derived-card builder and the session's lazy connection env.
#' @noRd
sideview_server_impl <- function(input, output, session, cards, llm_fn, insert_fn, console_fn,
                                 gadget = FALSE, lifecycle = NULL, run_env = globalenv(),
                                 module = FALSE, cdisc = "auto", state = NULL, ai_values = FALSE,
                                 report_rows = 0L, report_hide = character()) {
  # Which values the model may see: set by the R caller only, never read from an input.
  ai_warned <- new.env(parent = emptyenv()) # unmatched entries already warned about
  ai_warned$entries <- character()
  # One mutable store is the single source of truth for the cards.
  card_store <- sv_card_store(sv_normalize_cards(cards))
  # The cards as they are now (a module changes them while it runs).
  current_cards <- function() unname(card_store$all())
  ns_prefix <- if (isTRUE(module)) session$ns("") else NULL
  # The Copilot chat belongs to one canvas: modules on a page share `userData`, and a reply
  # can quote values that only its own canvas's `ai_values` allows.
  history_key <- paste0("copilot_history", ns_prefix)
  session$userData[[history_key]] <- NULL

  # Helper to dispatch custom messages and record them for testing/audit
  dispatch_message <- function(type, message) {
    if (isTRUE(module)) message$ns <- ns_prefix
    if (is.null(session$userData$custom_messages)) {
      session$userData$custom_messages <- list()
    }
    session$userData$custom_messages[[length(session$userData$custom_messages) + 1]] <- list(
      type = type,
      message = message
    )
    tryCatch(session$sendCustomMessage(type, message), error = function(e) NULL)
  }

  # Lazy (arrow / duckdb) cards: one private connection per session, closed when the
  # session ends. `lazy_failed` holds the ids of cards whose whole-table request
  # failed; they answer from their preview rows from then on.
  con_env <- sv_session_lazy_env(session)
  lazy_failed <- new.env(parent = emptyenv())

  card_full <- function(card) sv_card_is_lazy(card) && is.null(lazy_failed[[card$id]])

  # `id` keys a toast the browser updates in place; `card` names the card a notice is
  # about, so the browser can mark it preview-only (the lost-link fallback).
  send_toast <- function(text, type = "info", id = NULL, card = NULL) {
    msg <- list(text = text, type = type)
    if (!is.null(id)) msg$id <- id
    if (!is.null(card)) msg$card <- card
    dispatch_message("sideview_toast", msg)
  }

  # The schema text for the model. In the gadget a mistyped `ai_values` entry is also shown
  # on the canvas; a module's user did not write it, so the console is enough there.
  ai_schema <- function() {
    withCallingHandlers(
      sv_ai_schema_context(current_cards(), ai_values, warned = ai_warned),
      warning = function(w) {
        text <- conditionMessage(w)
        if (!isTRUE(module) && startsWith(text, "ai_values")) send_toast(text, "warning")
      })
  }

  # Is the whole table of this card still reachable? A 0-row query is enough.
  card_alive <- function(card) {
    tryCatch({
      dplyr::collect(utils::head(sv_lazy_tbl(card$source, con_env, card$id), 0L))
      TRUE
    }, error = function(e) FALSE)
  }

  # Run `f_lazy()` when `card` (or a list of cards) can be answered from the whole
  # table, else `f_preview()`. When a lazy request fails, each full card is probed:
  # a card that no longer answers is marked preview-only and the user is told once.
  # If every card still answers, the error is about the request itself (a bad
  # filter, a missing column, tables on different connections), so it is passed on
  # for the handler to report and nothing is marked.
  lazy_or_preview <- function(card, f_lazy, f_preview) {
    cards <- if (inherits(card, "sideview_card")) list(card) else card
    full <- Filter(card_full, cards)
    if (!length(full)) return(f_preview())
    tryCatch(f_lazy(), error = function(e) {
      # a refused filter is about the request, not the table
      if (inherits(e, c("sv_lazy_cross_con", "sv_lazy_not_duckdb", "sv_filter_refused"))) stop(e)
      full <- full[!duplicated(vapply(full, function(cd) cd$id, ""))]
      dead <- Filter(function(cd) !card_alive(cd), full)
      if (!length(dead)) stop(e)
      for (cd in dead) {
        lazy_failed[[cd$id]] <- TRUE
        send_toast(
          sprintf("Lost the link to %s; showing the first %d rows.", cd$name, nrow(cd$data)),
          "warning",
          card = cd$id
        )
      }
      # cards that still answer keep the whole table for this request too
      if (length(Filter(card_full, cards))) {
        tryCatch(f_lazy(), error = function(e2) f_preview())
      } else {
        f_preview()
      }
    })
  }

  # Gadget lifecycle. stopApp() must run once per app: a second call (e.g. from
  # onSessionEnded after Done) would replace the returned code with NULL. The
  # state is shared by every session of the app (see sideview_server()).
  if (!is.environment(lifecycle)) lifecycle <- sv_new_lifecycle()
  stop_gadget <- function(value = invisible(NULL)) {
    if (isTRUE(lifecycle$stopped)) return(invisible(NULL))
    lifecycle$stopped <- TRUE
    session$userData$sideview_result <- list(value = value)
    tryCatch(shiny::stopApp(value), error = function(e) NULL)
  }
  if (isTRUE(gadget)) {
    lifecycle$sessions <- lifecycle$sessions + 1L
    shiny::observeEvent(input$sideview_done, {
      code <- input$sideview_done$code
      code <- if (sv_is_no_code(code)) NULL else code
      stop_gadget(invisible(code))
    }, ignoreInit = FALSE)
    # `cancel` is what RStudio sends when the dialog window is closed.
    shiny::observeEvent(input$cancel, stop_gadget(), ignoreInit = FALSE)
    shiny::observeEvent(input$sideview_cancel, stop_gadget(), ignoreInit = FALSE)
    # Closing the last browser tab (viewer = "browser") frees the console. A
    # short grace period lets a page reload, or a second tab, keep the app alive.
    session$onSessionEnded(function() {
      lifecycle$sessions <- max(0L, lifecycle$sessions - 1L)
      if (lifecycle$sessions > 0L) return(invisible(NULL))
      grace <- getOption("sideview.session_grace", 5)
      if (!is.numeric(grace) || grace <= 0) return(stop_gadget())
      later::later(function() {
        if (lifecycle$sessions == 0L) stop_gadget()
      }, delay = grace)
    })
  }

  # 1. Column Mapped -> Join Code Generation
  shiny::observeEvent(input$column_mapped, {
    evt <- input$column_mapped
    if (is.null(evt)) return()

    # Relational chaining: multiple joins passed as a sequence
    joins <- evt$joins
    if (!is.null(joins) && is.list(joins) && length(joins) > 0) {
      code <- tryCatch({
        pieces <- character(length(joins))
        for (i in seq_along(joins)) {
          j <- joins[[i]]
          j_from <- j$from_table %||% j$table1
          j_to <- j$to_table %||% j$table2
          j_col1 <- unlist(j$from_cols %||% j$from_col %||% j$col1 %||% j$cols1, use.names = FALSE)
          j_col2 <- unlist(j$to_cols %||% j$to_col %||% j$col2 %||% j$cols2, use.names = FALSE)
          if (is.null(j_col2)) j_col2 <- j_col1
          j_type <- j$join_type %||% "left_join"
          if (i == 1) {
            pieces[i] <- sv_code_join(j_from, j_to, j_col1, j_col2, join_type = j_type, pipe = TRUE)
          } else {
            pieces[i] <- sv_code_join(NULL, j_to, j_col1, j_col2, join_type = j_type, pipe = TRUE)
          }
        }
        paste(pieces, collapse = " %>%\n  ")
      }, error = function(e) {
        sprintf("# Error generating join code: %s", conditionMessage(e))
      })
      dispatch_message("sideview_code_update", list(code = code, source = "event"))
      return()
    }

    from_tbl <- evt$from_table %||% evt$table1
    from_col <- evt$from_cols %||% evt$from_col %||% evt$col1 %||% evt$cols1
    to_tbl <- evt$to_table %||% evt$table2
    to_col <- evt$to_cols %||% evt$to_col %||% evt$col2 %||% evt$cols2
    join_type <- evt$join_type %||% "left_join"

    if (!is.null(from_col)) from_col <- unlist(from_col, use.names = FALSE)
    if (!is.null(to_col)) to_col <- unlist(to_col, use.names = FALSE)
    if (is.null(to_col)) to_col <- from_col

    code <- tryCatch({
      sv_code_join(
        df1 = from_tbl,
        df2 = to_tbl,
        col1 = from_col,
        col2 = to_col,
        join_type = join_type,
        pipe = TRUE
      )
    }, error = function(e) {
      sprintf("# Error generating join code: %s", conditionMessage(e))
    })

    dispatch_message("sideview_code_update", list(code = code, source = "event"))
  }, ignoreInit = FALSE)

  # 1b. Column Disconnected -> Sync Event
  shiny::observeEvent(input$column_disconnected, {
    evt <- input$column_disconnected
    if (is.null(evt)) return()
    # "" means no code; the client shows its placeholder for that.
    code <- if (sv_is_no_code(evt$code)) "" else evt$code
    dispatch_message("sideview_code_update", list(code = code, source = "event"))
  }, ignoreInit = FALSE)

  # 1bb. Clear Operations -> Reset Event
  shiny::observeEvent(input$clear_operations, {
    evt <- input$clear_operations
    if (is.null(evt)) return()
    dispatch_message("sideview_code_update", list(code = "", source = "event"))
  }, ignoreInit = FALSE)

  # 1c. Column Sorted -> Arrange Code Generation
  shiny::observeEvent(input$column_sorted, {
    evt <- input$column_sorted
    if (is.null(evt)) return()
    tbl <- evt$table %||% 'df'
    col <- evt$column
    dir <- evt$direction %||% 'asc'
    if (is.null(col) || !nzchar(col)) return()
    if (dir == 'none') return()
    code <- tryCatch({
      sv_code_arrange(df_name = tbl, col = col, desc = (dir == 'desc'), pipe = TRUE)
    }, error = function(e) {
      sprintf('# Error generating arrange code: %s', conditionMessage(e))
    })
    dispatch_message('sideview_code_update', list(code = code, source = "event"))
  }, ignoreInit = FALSE)

  # 1d. Column Filtered -> Filter Code Generation
  shiny::observeEvent(input$column_filtered, {
    evt <- input$column_filtered
    if (is.null(evt)) return()
    tbl <- evt$table %||% 'df'
    cond <- evt$condition
    if (is.null(cond) || !nzchar(cond)) return()
    code <- tryCatch({
      sv_code_filter(df_name = tbl, condition = cond, pipe = TRUE)
    }, error = function(e) {
      sprintf('# Error generating filter code: %s', conditionMessage(e))
    })
    dispatch_message('sideview_code_update', list(code = code, source = "event"))
  }, ignoreInit = FALSE)

  # 1e. Row windows for large cards: sort/filter/scroll answered from the full data.
  # The preview and the whole table have different row counts, so each keeps its own cache.
  row_order_caches <- new.env(parent = emptyenv())
  lazy_order_caches <- new.env(parent = emptyenv())
  cache_of <- function(store, id) {
    cache <- store[[id]]
    if (is.null(cache)) {
      cache <- new.env(parent = emptyenv())
      store[[id]] <- cache
    }
    cache
  }
  shiny::observeEvent(input$sideview_rows_request, {
    req <- input$sideview_rows_request
    if (is.null(req) || is.null(req$card_id)) return()
    card <- card_store$get(req$card_id)
    if (is.null(card) || !is.data.frame(card$data)) return()
    win <- tryCatch(
      lazy_or_preview(
        card,
        function() sv_lazy_rows_window(sv_lazy_tbl(card$source, con_env, card$id), req,
                                       order_cache = cache_of(lazy_order_caches, card$id)),
        function() sv_rows_window(card$data, req, order_cache = cache_of(row_order_caches, card$id))
      ),
      error = function(e) list(error = conditionMessage(e))
    )
    win$card_id <- req$card_id
    win$version <- req$version %||% 0L
    dispatch_message("sideview_rows", win)
  }, ignoreInit = FALSE)

  # 1c. Join diagnostics on the full data for a join step (pipeline join keys)
  shiny::observeEvent(input$join_diagnostics_request, {
    req <- input$join_diagnostics_request
    if (is.null(req) || is.null(req$left) || is.null(req$right) || !length(req$by)) return()
    by <- req$by
    if (is.data.frame(by)) by <- lapply(seq_len(nrow(by)), function(i) as.list(by[i, , drop = FALSE]))
    left_cols <- vapply(by, function(p) as.character(p$left), character(1))
    right_cols <- vapply(by, function(p) as.character(p$right), character(1))
    cx <- card_store$get(req$left)
    cy <- card_store$get(req$right)
    rule <- sv_rule_from_shiny(req$rule)
    # the join's "Missing keys never match" (module clients are untrusted: only a single TRUE counts)
    na_never <- isTRUE(req$na_never) && is.null(rule)
    na_matches <- if (na_never) "never" else "na"
    # the rule's columns must exist too, with the same message as a missing key; a malformed
    # rule (no shape, a non-text column) is left for the rule check to word
    if (!is.null(rule) && is.character(rule$shape) && length(rule$shape) == 1L) {
      for (s in sv_rule_slots(rule$shape)) {
        col <- rule[[s]]
        if (!is.character(col) || length(col) != 1L || is.na(col)) next
        if (sv_rule_slot_side(s) == "x") left_cols <- c(left_cols, col)
        else right_cols <- c(right_cols, col)
      }
    }
    result <- tryCatch({
      if (is.null(cx) || !is.data.frame(cx$data) || is.null(cy) || !is.data.frame(cy$data)) {
        stop("Join diagnostics need both tables as data frames.", call. = FALSE)
      }
      # a missing key is the same error for the preview and the whole table
      miss_x <- unique(setdiff(left_cols, names(cx$data)))
      miss_y <- unique(setdiff(right_cols, names(cy$data)))
      if (length(miss_x)) stop(sprintf("Not in %s: %s", req$left, paste(miss_x, collapse = ", ")), call. = FALSE)
      if (length(miss_y)) stop(sprintf("Not in %s: %s", req$right, paste(miss_y, collapse = ", ")), call. = FALSE)
      by_cols <- stats::setNames(right_cols[seq_along(by)], left_cols[seq_along(by)])
      sv_join_diagnostics_json(lazy_or_preview(
        list(cx, cy),
        function() {
          # an Arrow card is joined from its cached tbl on the session connection, unless the
          # other side is the user's own duckdb tbl: then it has to move to that connection
          side <- function(card, other) {
            if (!card_full(card)) return(card$data)
            if (inherits(card$source, "tbl_duckdb_connection")) return(card$source)
            if (card_full(other) && inherits(other$source, "tbl_duckdb_connection")) return(card$source)
            sv_lazy_tbl(card$source, con_env, card$id)
          }
          sv_lazy_join_diagnostics(
            side(cx, cy), side(cy, cx),
            by = by_cols, x_name = req$left, y_name = req$right, con_env = con_env,
            rule = rule, na_matches = na_matches
          )
        },
        function() sv_join_diagnostics(cx$data, cy$data, by = by_cols, x_name = req$left, y_name = req$right,
                                        rule = rule, na_matches = na_matches)
      ))
    }, error = function(e) list(error = conditionMessage(e)))
    if (is.null(result$error) && !isFALSE(cdisc) && !is.null(cx) && !is.null(cy)) {
      # as.list so a single note stays a JSON array
      result$cdisc_notes <- tryCatch(
        as.list(sv_cdisc_key_notes(cx, cy, left_cols[seq_along(by)], right_cols[seq_along(by)], result)),
        error = function(e) list()
      )
    }
    if (is.null(result$error)) {
      # R-only: the lazy tables this check read from their preview rows only (no duckdb, or a lost
      # link). The data model takes no key from such a check, even on a canvas that shows the card
      # as whole (a module's). as.list so a single name stays a JSON array.
      preview <- c(req$left, req$right)[vapply(list(cx, cy), function(cd) {
        isTRUE(cd$is_lazy) && !card_full(cd)
      }, NA)]
      if (length(preview)) result$preview_tables <- as.list(unique(preview))
    }
    if (is.null(result$error)) {
      # R-only: the browser shows a notice when derive_vars_merged() cannot run here
      result$admiral_installed <- requireNamespace("admiral", quietly = TRUE) &&
        utils::packageVersion("admiral") >= "1.1.0"
    }
    if (is.null(result$error)) {
      # as.list so zero or one offers stay a JSON array
      result$derive_offers <- tryCatch(
        as.list(sv_derive_offers_join(result, req$left, req$right, by_cols, rule, na_never)),
        error = function(e) list()
      )
    }
    if (na_never) result$na_never <- TRUE
    result$id <- req$id
    result$left <- req$left
    result$right <- req$right
    dispatch_message("sideview_join_diagnostics", result)
  }, ignoreInit = FALSE)

  # SUPP-- merge check on the full data. The client only names two cards; the SUPP card's
  # `merge_targets` says which RDOMAIN the parent stands for. `plan` is JSON text or a list,
  # parsed and never evaluated.
  shiny::observeEvent(input$supp_check_request, {
    req <- input$supp_check_request
    if (is.null(req) || is.null(req$parent) || is.null(req$supp)) return()
    parent_name <- as.character(req$parent)[1L]
    supp_name <- as.character(req$supp)[1L]
    cp <- card_store$get(parent_name)
    cs <- card_store$get(supp_name)
    result <- tryCatch({
      if (is.null(cp)) stop(sprintf("Not in the canvas: %s", parent_name), call. = FALSE)
      if (is.null(cs)) stop(sprintf("Not in the canvas: %s", supp_name), call. = FALSE)
      if (!is.data.frame(cp$data) || !is.data.frame(cs$data)) {
        stop("The merge check needs both tables as data frames.", call. = FALSE)
      }
      plan <- sv_supp_plan_from_client(req$plan)
      si <- sv_supp_inputs(cp, cs, req$rdomain, card_full, con_env)
      rdomain <- si$rdomain
      chk <- lazy_or_preview(
        list(cp, cs),
        function() {
          s <- si$lazy_sides()
          sv_lazy_supp_check(s$parent, s$supp, parent_name = parent_name,
                             supp_name = supp_name, rdomain = rdomain, plan = plan,
                             con_env = con_env)
        },
        function() sv_supp_check(cp$data, cs$data, parent_name = parent_name,
                                 supp_name = supp_name, rdomain = rdomain, plan = plan)
      )
      reply <- sv_supp_reply(chk)
      # an {error} check has no combine_supp (as in both twins): the reply gets none either
      cs_field <- reply$combine_supp
      if (!is.null(cs_field) && !identical(chk$status, "error") &&
          (isTRUE(cp$is_lazy) || isTRUE(cs$is_lazy))) {
        # rule 2 holds for a lazy card even when a lost link made the check run on the preview
        cs_field$ok <- FALSE
        cs_field$reason <- if (isTRUE(cp$is_lazy)) {
          sv_lazy_combine_reason(parent_name, cp$lazy_source)
        } else {
          sv_lazy_combine_reason(supp_name, cs$lazy_source)
        }
      }
      # whether this machine can run the pharmaverse code; the check itself never knows
      if (!is.null(cs_field)) {
        cs_field$installed <- requireNamespace("metatools", quietly = TRUE) &&
          utils::packageVersion("metatools") >= "0.3.0"
        reply$combine_supp <- cs_field
      }
      if (is.null(reply$error)) {
        reply$derive_offers <- tryCatch(
          as.list(sv_derive_offers_supp(chk, parent_name, supp_name, rdomain)),
          error = function(e) list()
        )
      }
      reply
    }, error = function(e) list(error = conditionMessage(e)))
    result$id <- req$id
    dispatch_message("sideview_supp_check", result)
  }, ignoreInit = FALSE)

  # Stack check: the column check of 2 to 8 cards. The client only names store cards and sends fixes; both go
  # through sv_stack_clean(), the cleaner derive_request uses too, so the plan is R's own. A refusal is
  # `{id, error}` and changes nothing.
  shiny::observeEvent(input$stack_check_request, {
    req <- input$stack_check_request
    if (!is.list(req)) return()
    rid <- sv_derive_scalar(sv_field(req, "id"), 200L)
    # without its id no reply can reach the pane, which would wait on "Checking" for ever: say so instead
    if (is.null(rid)) {
      send_toast("The stack check was refused: its request id is missing or longer than 200 characters.", "warning")
      return()
    }
    result <- tryCatch({
      tabs <- sv_field(req, "tables")
      if (is.list(tabs)) tabs <- unlist(tabs, use.names = FALSE)
      if (!is.character(tabs) || anyNA(tabs) || length(tabs) < 2L || length(tabs) > 8L) {
        stop("A stack needs 2 to 8 tables.", call. = FALSE)
      }
      cards <- Filter(Negate(is.null), lapply(unique(tabs), function(nm) if (card_store$has(nm)) card_store$get(nm)))
      fixes <- sv_field(req, "fixes")
      cl <- lazy_or_preview(
        cards,
        function() sv_stack_clean(tabs, fixes, card_store, NULL, con_env, card_full),
        function() sv_stack_clean(tabs, fixes, card_store, NULL, NULL, card_full)
      )
      plan <- cl$plan
      refs <- vapply(cl$cards, function(cd) cd$code_ref %||% sv_escape_ident(cd$name), "")
      kinds <- vapply(cl$cards, function(cd) {
        if (!card_full(cd)) return(NA_character_)
        tryCatch(sv_lazy_origin(cd$source), error = function(e) NA_character_)
      }, "")
      cols <- lapply(seq_along(plan$columns), function(k) {
        col <- plan$columns[[k]]
        col$table <- vapply(seq_along(plan$inputs), function(i) {
          if (is.na(col$types[i])) return("-")
          lab <- col$labels[i]
          if (is.na(lab)) col$types[i] else paste0(col$types[i], " ", encodeString(lab, quote = "\""))
        }, "")
        col$status <- sv_say_stack_status(col, plan)
        col
      })
      list(columns = cols, n_rows = plan$n_rows, id_col = plan$id_col,
           name = sv_derive_name("stack", cl$inputs, NULL, card_store$names(), NULL),
           open_label = sv_say_stack_open(plan),
           code_preview = sv_stack_code(plan, refs, kinds)$code,
           text = as.list(sv_say_stack_text(plan)))
    }, error = function(e) list(error = conditionMessage(e)))
    result$id <- rid
    dispatch_message("sideview_stack_check", result)
  }, ignoreInit = FALSE)

  # Compare check: two store cards and a key. The client only names store cards; everything goes through
  # sv_compare_clean(), the cleaner derive_request uses too, so the plan is R's own and a refusal is `{id, error}`.
  # Without a key R suggests one from the cards' CDISC tags (a lazy card from its 50-row preview, a suggestion only).
  shiny::observeEvent(input$compare_request, {
    req <- input$compare_request
    if (!is.list(req)) return()
    rid <- sv_derive_scalar(sv_field(req, "id"), 200L)
    if (is.null(rid)) {
      send_toast("The comparison was refused: its request id is missing or longer than 200 characters.", "warning")
      return()
    }
    no_key <- "Pick the key columns."
    result <- tryCatch({
      old <- sv_derive_scalar(sv_field(req, "old"), 200L)
      new <- sv_derive_scalar(sv_field(req, "new"), 200L)
      by <- sv_field(req, "by")
      if (!length(by) && !is.null(old) && !is.null(new) && !identical(old, new) &&
          card_store$has(old) && card_store$has(new)) {
        co <- card_store$get(old); cn <- card_store$get(new)
        if (is.data.frame(co$data) && is.data.frame(cn$data)) by <- sv_compare_key(co$data, cn$data, co$cdisc, cn$cdisc)
      }
      cards <- Filter(Negate(is.null), lapply(unique(c(old, new)), function(nm) if (card_store$has(nm)) card_store$get(nm)))
      compare_run <- function(con) {
        cl <- sv_compare_clean(old, new, by, card_store, con, card_full)
        summary <- if (is.null(con)) {
          sv_compare_rows(cl$cards[[1L]]$data, cl$cards[[2L]]$data, cl$plan)$summary
        } else {
          tabs <- sv_stack_card_tables(cl$cards, cl$inputs, con, card_full)
          sv_lazy_compare(tabs[[1L]], tabs[[2L]], cl$plan, con)
        }
        list(cl = cl, summary = summary)
      }
      got <- lazy_or_preview(cards, function() compare_run(con_env), function() compare_run(NULL))
      cl <- got$cl
      refs <- vapply(cl$cards, function(cd) cd$code_ref %||% sv_escape_ident(cd$name), "")
      kinds <- vapply(cl$cards, function(cd) {
        if (!card_full(cd)) return(NA_character_)
        tryCatch(sv_lazy_origin(cd$source), error = function(e) NA_character_)
      }, "")
      s <- sv_compare_finish(got$summary, cl$inputs[1L], cl$inputs[2L])
      code <- lapply(c(added = "compare_added", removed = "compare_removed", changed = "compare_changed"),
                     function(op) sv_compare_code(cl$plan, refs, kinds, op)$code)
      # the wire: lists stay arrays when they hold one value or none, a named list is an object
      for (f in c("by", "compared", "not_compared", "only_old", "only_new", "text")) s[[f]] <- as.list(s[[f]])
      s$per_column <- structure(as.list(unname(s$per_column)), names = names(s$per_column) %||% character(0))
      s$code_preview <- code
      s
    }, error = function(e) {
      msg <- conditionMessage(e)
      # an empty key is shown empty and editable
      if (identical(msg, no_key)) list(error = msg, by = list()) else list(error = msg)
    })
    result$id <- rid
    dispatch_message("sideview_compare", result)
  }, ignoreInit = FALSE)

  # Column inspector: profile one column on the full data (the browser has a preview only).
  shiny::observeEvent(input$column_profile_request, {
    req <- input$column_profile_request
    if (is.null(req) || is.null(req$table) || is.null(req$column)) return()
    card <- card_store$get(req$table)
    result <- tryCatch({
      if (is.null(card) || !is.data.frame(card$data)) {
        stop("The inspector needs this table as a data frame in memory.", call. = FALSE)
      }
      if (!req$column %in% names(card$data)) {
        stop(sprintf("No column %s in %s.", req$column, req$table), call. = FALSE)
      }
      sv_column_profile_json(lazy_or_preview(
        card,
        function() {
          sv_lazy_column_profile(sv_lazy_tbl(card$source, con_env, card$id), req$column,
                                 con_env = con_env)
        },
        function() sv_column_profile(card$data[[req$column]])
      ))
    }, error = function(e) list(error = conditionMessage(e)))
    result$id <- req$id
    result$table <- req$table
    result$column <- req$column
    dispatch_message("sideview_column_profile", result)
  }, ignoreInit = FALSE)

  # Validation rule check: how many rows of one card fail a rule. The client only names a card of the R
  # store and sends the rule's shape; everything is validated here (the rule is untrusted input), so a bad
  # request is answered `{id, error}`. A lazy card is counted on the whole table; one that is only a preview
  # is not counted at all (a preview's count would read as the table's).
  shiny::observeEvent(input$rule_check_request, {
    req <- input$rule_check_request
    if (!is.list(req)) return()
    # the id is the rule's JSON (ruleId() in the browser): 50 values of 100 characters stay below this.
    # A refused request is still answered, so the browser never waits for a reply that will not come.
    rid <- sv_derive_scalar(sv_field(req, "id"), 50000L)
    if (is.null(rid)) {
      raw <- sv_field(req, "id")
      if (is.character(raw) && length(raw) == 1L && !is.na(raw) && nchar(raw) <= 1000000L) {
        dispatch_message("sideview_rule_check", list(id = raw, error = "The rule check was refused: its request id is too long."))
      }
      return()
    }
    result <- tryCatch({
      card <- if (is.character(req$table) && length(req$table) == 1L) card_store$get(req$table) else NULL
      if (is.null(card) || !is.data.frame(card$data)) {
        stop(sprintf("No table %s on the canvas.", paste(format(req$table), collapse = " ")), call. = FALSE)
      }
      v <- sv_rule_request_clean(req$rule, req$columns, card$data)
      want_seen <- isTRUE(req$seen)
      # a set that mixes strings and numbers meets a numeric column as NA: that is no warning to show
      got <- suppressWarnings(lazy_or_preview(
        card,
        function() {
          sv_lazy_rule_check(sv_lazy_tbl(card$source, con_env, card$id), v$columns, v$rule,
                             seen = want_seen, con_env = con_env)
        },
        function() {
          if (isTRUE(card$is_lazy) || !is.null(card$source)) stop("not checked: preview only", call. = FALSE)
          sv_rule_check(card$data, v$columns, v$rule, seen = want_seen)
        }
      ))
      # seen_asked: the browser marks a cached count as holding the values only from this echo
      out <- list(n = got$n, n_fail = got$n_fail, seen_asked = want_seen)
      if (want_seen && !is.null(got$seen)) out$seen <- as.list(got$seen)
      out
    }, error = function(e) list(error = conditionMessage(e)))
    result$id <- rid
    dispatch_message("sideview_rule_check", result)
  }, ignoreInit = FALSE)

  # Export codebook: one row per column of every data-frame card. A lazy card is
  # profiled in full; one that has lost its source is profiled from its preview
  # rows and reports the table's true size.
  shiny::observeEvent(input$codebook_export, {
    tables <- Filter(function(c) is.data.frame(c$data), card_store$all())
    result <- tryCatch({
      if (!length(tables)) stop("No tables to describe.", call. = FALSE)
      path <- if (isTRUE(module)) tempfile(fileext = ".csv") else sv_choose_codebook_path()
      if (is.null(path)) {
        list(cancelled = TRUE)
      } else {
        # progress toasts, at most one per 250 ms and none for a quick codebook
        last_toast <- proc.time()[["elapsed"]]
        progress <- function(table, j, n_cols) {
          now <- proc.time()[["elapsed"]]
          if (now - last_toast < 0.25) return(invisible(NULL))
          last_toast <<- now
          send_toast(sprintf("Profiling %s: column %d of %d", table, j, n_cols), "info", "codebook-progress")
        }
        inputs <- function() {
          lapply(tables, function(card) {
            if (card_full(card)) {
              sv_lazy_tbl(card$source, con_env, card$id)
            } else if (isTRUE(card$is_lazy) && length(card$dims) && !is.na(card$dims[1])) {
              sv_preview_table(card$data, card$dims[1])
            } else {
              card$data
            }
          })
        }
        run <- function() sv_codebook(inputs(), progress = progress, cdisc = sv_cdisc_domains(tables, cdisc))
        cb <- lazy_or_preview(unname(tables), run, run)
        sv_write_codebook(cb, path)
        if (isTRUE(module)) {
          # a deployed app has no file dialog: the browser saves the text
          csv <- readChar(path, file.size(path), useBytes = TRUE)
          Encoding(csv) <- "UTF-8"
          unlink(path)
          list(csv = csv,
               filename = "codebook.csv", n_tables = length(tables))
        } else {
          list(path = normalizePath(path, winslash = "/", mustWork = FALSE), n_tables = length(tables))
        }
      }
    }, error = function(e) list(error = conditionMessage(e)))
    dispatch_message("sideview_codebook_saved", result)
  }, ignoreInit = FALSE)

  # Export report: the steps, code and joins come from the browser as text, the tables only from
  # the card store. It writes a file and runs nothing. A module's browser saves the text itself.
  shiny::observeEvent(input$report_export, {
    req <- input$report_export
    tables <- Filter(function(c) is.data.frame(c$data), card_store$all())
    result <- tryCatch({
      if (!length(tables)) stop("No tables to describe.", call. = FALSE)
      steps <- as.character(unlist(req$steps))
      code <- if (is.character(req$code) && length(req$code) == 1L) req$code else ""
      if (length(steps) > 500L) {
        stop(sprintf("The report was refused: %d steps is more than 500.", length(steps)), call. = FALSE)
      }
      if (nchar(code, type = "bytes") > 1e6) stop("The report was refused: the code is longer than 1 MB.", call. = FALSE)
      if (length(req$joins) > 50L) {
        stop(sprintf("The report was refused: %d joins is more than 50.", length(req$joins)), call. = FALSE)
      }
      if (any(vapply(req$joins, function(j) length(j$by) > 20L, NA))) {
        stop("The report was refused: a join has more than 20 keys.", call. = FALSE)
      }
      path <- if (isTRUE(module)) tempfile(fileext = ".qmd") else sv_choose_report_path()
      if (is.null(path)) {
        list(cancelled = TRUE)
      } else {
        inputs <- function() {
          out <- lapply(tables, function(card) {
            if (card_full(card)) {
              sv_lazy_tbl(card$source, con_env, card$id)
            } else if (isTRUE(card$is_lazy) && length(card$dims) && !is.na(card$dims[1])) {
              sv_preview_table(card$data, card$dims[1])
            } else {
              card$data
            }
          })
          out <- stats::setNames(unname(out), vapply(tables, function(card) card$name, ""))
          # derived cards inherit the hidden columns of the cards they come from
          attr(out, "derived") <- vapply(tables, function(card) card$name, "")[vapply(tables, function(card) !is.null(card$derived), NA)]
          out
        }
        run <- function() {
          withCallingHandlers(
            sv_report(inputs(), steps = steps, code = code, joins = req$joins %||% list(), file = path,
                      render = FALSE,
                      report_rows = report_rows, report_hide = report_hide,
                      cdisc = sv_cdisc_domains(tables, cdisc)),
            warning = function(w) {
              # a module's browser is untrusted and the arguments are the developer's: tell the R console
              if (isTRUE(module)) warning(conditionMessage(w), call. = FALSE) else send_toast(conditionMessage(w), "warning")
              invokeRestart("muffleWarning")
            })
        }
        res <- lazy_or_preview(unname(tables), run, run)
        if (report_rows > 0L) {
          send_toast(sprintf("The report file contains data rows: the first %d of each table.", report_rows),
                     "warning")
        }
        base <- list(rows_shown = as.integer(report_rows), n_tables = length(tables))
        if (isTRUE(module)) {
          qmd <- readChar(path, file.size(path), useBytes = TRUE)
          Encoding(qmd) <- "UTF-8"
          unlink(path)
          c(list(qmd = qmd, filename = "report.qmd"), base)
        } else if (isTRUE(req$render)) {
          # Quarto can take a minute: say so now, send the result when it ends
          qmd_path <- normalizePath(path, winslash = "/", mustWork = FALSE)
          send_toast("Report saved. Making the HTML copy, this can take a minute.", "info", id = "report-render")
          sv_report_render_async(qmd_path, function(r) {
            dispatch_message("sideview_report_saved", c(Filter(Negate(is.null), list(
              path = qmd_path, html = r$html, note = r$note)), base))
          })
          NULL
        } else {
          c(list(path = normalizePath(path, winslash = "/", mustWork = FALSE)), base)
        }
      }
    }, error = function(e) list(error = conditionMessage(e)))
    if (!is.null(result)) dispatch_message("sideview_report_saved", result)
  }, ignoreInit = FALSE)

  # Workspace Save/Open go through R's file dialog in the gadget only; a module's
  # browser saves and opens files itself.
  if (!isTRUE(module)) {
  # Load spec: R's file dialog, then the findings (and the check script) go to the canvas.
  # The spec never comes from the browser: R reads the file its own dialog picks.
  shiny::observeEvent(input$spec_load_request, {
    if (is.null(input$spec_load_request)) return()
    path <- tryCatch(sv_choose_spec_path(), error = function(e) NULL)
    if (is.null(path)) return()
    res <- sv_spec_resolve(path, path)
    unavailable <- !is.null(res$notice) &&
      grepl("Spec check needs the metacore and metatools packages.", res$notice, fixed = TRUE)
    if (is.null(res$spec) && !unavailable) {
      # the reason names the file by its basename only (sv_spec_resolve())
      send_toast(sv_spec_fail_text(res$notice), "error")
      return()
    }
    payload <- tryCatch(
      sv_spec_payload(current_cards(), res$spec, notice = res$notice, code = TRUE,
                      con_env = con_env, label = basename(path)),
      error = function(e) list(spec = NULL, cards = stats::setNames(list(), character()),
                               notice = conditionMessage(e)))
    dispatch_message("sideview_spec_update", payload)
  }, ignoreInit = FALSE)

  # Workspace Save: the canvas sends its state as JSON text; R writes the file.
  shiny::observeEvent(input$state_save, {
    evt <- input$state_save
    if (is.null(evt)) return()
    result <- tryCatch({
      state <- sv_state_from_json(evt$json)
      path <- sv_choose_state_path(existing = FALSE)
      if (is.null(path)) {
        list(cancelled = TRUE)
      } else {
        sv_save_state(state, path)
        list(path = normalizePath(path, winslash = "/", mustWork = FALSE), n_cards = length(state$cards))
      }
    }, error = function(e) list(error = conditionMessage(e)))
    dispatch_message("sideview_state_saved", result)
  }, ignoreInit = FALSE)

  # Workspace Open: RStudio's file dialog, then the state goes back as JSON text.
  shiny::observeEvent(input$state_open_request, {
    if (is.null(input$state_open_request)) return()
    result <- tryCatch({
      path <- sv_choose_state_path(existing = TRUE)
      if (is.null(path)) {
        list(cancelled = TRUE)
      } else {
        list(json = sv_state_json(sv_load_state(path)),
             path = normalizePath(path, winslash = "/", mustWork = FALSE))
      }
    }, error = function(e) list(error = conditionMessage(e)))
    dispatch_message("sideview_state_loaded", result)
  }, ignoreInit = FALSE)
  }

  # 2. Column Renamed -> Rename Code Generation
  shiny::observeEvent(input$column_renamed, {
    evt <- input$column_renamed
    if (is.null(evt)) return()

    tbl <- evt$table %||% evt$table_name %||% "df"
    old_c <- evt$old_col
    new_c <- evt$new_col

    code <- tryCatch({
      sv_code_rename(
        df_name = tbl,
        old_col = old_c,
        new_col = new_c,
        pipe = TRUE
      )
    }, error = function(e) {
      sprintf("# Error generating rename code: %s", conditionMessage(e))
    })

    dispatch_message("sideview_code_update", list(code = code, source = "event"))
  }, ignoreInit = FALSE)

  # 3. Discrepancy Check -> Discrepancy Analysis
  shiny::observeEvent(input$discrepancy_check, {
    evt <- input$discrepancy_check
    if (is.null(evt)) return()

    tbl1 <- evt$table1 %||% evt$from_table
    col1 <- evt$col1 %||% evt$from_col
    tbl2 <- evt$table2 %||% evt$to_table
    col2 <- evt$col2 %||% evt$to_col

    if (is.null(tbl1) || is.null(tbl2) || is.null(col1) || is.null(col2) ||
        !nzchar(tbl1) || !nzchar(tbl2) || !nzchar(col1) || !nzchar(col2)) return()

    tryCatch({
      # Resolve card data
      c1 <- card_store$get(tbl1)
      c2 <- card_store$get(tbl2)

      x_vec <- if (!is.null(c1) && !is.null(c1$data) && col1 %in% colnames(c1$data)) {
        c1$data[[col1]]
      } else {
        NULL
      }
      y_vec <- if (!is.null(c2) && !is.null(c2$data) && col2 %in% colnames(c2$data)) {
        c2$data[[col2]]
      } else {
        NULL
      }

      disc <- unclass(sv_detect_discrepancies(x_vec, y_vec))

      dispatch_message("sideview_discrepancies", list(
        from_table = tbl1,
        to_table = tbl2,
        from_col = col1,
        to_col = col2,
        exact_matches = disc$exact_matches,
        fuzzy_matches = disc$fuzzy_matches,
        only_in_x = disc$only_in_x,
        only_in_y = disc$only_in_y,
        stats = disc$stats
      ))
    }, error = function(e) {
      message("sideview discrepancy analysis warning: ", conditionMessage(e))
    })
  }, ignoreInit = FALSE)

  # 3b. Request Suggested Mappings -> Heuristic FK detection & dispatch
  shiny::observeEvent(input$request_suggested_mappings, {
    evt <- input$request_suggested_mappings
    min_conf <- if (is.list(evt) && !is.null(evt$min_confidence)) {
      as.numeric(evt$min_confidence)
    } else {
      0.70
    }

    tryCatch({
      suggestions <- as.data.frame(
        sv_suggest_mappings(current_cards(), min_confidence = min_conf, cdisc = cdisc))
      candidates <- if (is.data.frame(suggestions) && nrow(suggestions) > 0) {
        lapply(seq_len(nrow(suggestions)), function(i) {
          as.list(suggestions[i, , drop = FALSE])
        })
      } else {
        list()
      }

      dispatch_message("sideview_suggested_mappings", list(
        candidates = candidates,
        count = length(candidates)
      ))
    }, error = function(e) {
      message("sideview suggested mappings warning: ", conditionMessage(e))
    })
  }, ignoreInit = FALSE)

  # 3c. Apply Auto Clean -> Discrepancy Auto-Resolution Codegen
  shiny::observeEvent(input$apply_auto_clean, {
    evt <- input$apply_auto_clean
    if (is.null(evt)) return()

    tryCatch({
      payload <- evt$discrepancy %||% evt
      tbl <- evt$table %||% evt$from_table %||% evt$table1 %||% payload$from_table %||% "df"
      col <- evt$col %||% evt$from_col %||% evt$col1 %||% payload$from_col %||% payload$col %||% "status"
      pipe <- isTRUE(evt$pipe)

      # A lazy (arrow / duckdb) table is named by its code_ref and the code ends in collect().
      # A table pulled from a dm is named by its code_ref too.
      card <- card_store$get(tbl)
      lazy <- !is.null(card) && isTRUE(card$is_lazy)
      # code_ref is the card's name unless the card is written as an expression (a duckdb tbl(),
      # or dm::pull_tbl()).
      is_code <- (lazy || !is.null(card[["dm"]])) && !identical(card$code_ref, tbl)
      code <- sv_auto_clean_rules(payload, df_name = if (is_code) card$code_ref else tbl,
                                  col = col, pipe = pipe, lazy = lazy, df_is_code = is_code)
      if (!is.null(code) && nzchar(code)) {
        dispatch_message("sideview_code_update", list(code = code, source = "auto_clean"))
      }
    }, error = function(e) {
      message("sideview auto-clean warning: ", conditionMessage(e))
    })
  }, ignoreInit = FALSE)

  # 4. Run AI Prompt -> LLM Generation
  shiny::observeEvent(input$run_ai_prompt, {
    evt <- input$run_ai_prompt
    if (is.null(evt) || is.null(evt$prompt) || !nzchar(evt$prompt)) return()

    schema <- ai_schema()
    prompt_obj <- sv_build_prompt(evt$prompt, schema_context = schema)
    # In a module the browser is untrusted: backend, model, endpoint and key come only
    # from the options / environment, never from the input.
    from_evt <- if (isTRUE(module)) list() else evt
    backend <- from_evt$backend %||% getOption("sideview.llm_backend", Sys.getenv("SIDEVIEW_LLM_BACKEND", "ollama"))
    model <- from_evt$model %||% getOption("sideview.llm_model", NULL)
    endpoint <- from_evt$endpoint %||% getOption("sideview.llm_endpoint", NULL)
    api_key <- from_evt$api_key %||% getOption("sideview.llm_api_key", NULL)

    ai_err <- NULL
    ai_code <- tryCatch({
      raw_resp <- llm_fn(
        prompt = prompt_obj,
        backend = backend,
        model = model,
        endpoint = endpoint,
        api_key = api_key
      )
      extracted <- sv_extract_code(raw_resp)
      if (nzchar(extracted)) extracted else raw_resp
    }, error = function(e) {
      ai_err <<- conditionMessage(e)
      NULL
    })

    if (is.null(ai_err)) {
      dispatch_message("sideview_code_update", list(code = ai_code, source = "ai"))
      parses <- tryCatch({ parse(text = ai_code); TRUE }, error = function(e) FALSE)
      dispatch_message("sideview_ai_status", list(
        success = parses,
        message = if (parses) "AI code ready. Review it before running." else
          "The AI reply is not valid R code. Review and edit it, or try a larger model."
      ))
    } else {
      # Keep the user's current code; explain the failure and how to fix it.
      dispatch_message("sideview_ai_status", list(
        success = FALSE,
        message = sv_llm_error_message(ai_err, backend = backend, model = model)
      ))
    }
  }, ignoreInit = FALSE)

  # 4b. Send Copilot Chat -> Conversational Multi-Turn LLM Generation
  shiny::observeEvent(input$send_copilot_chat, {
    evt <- input$send_copilot_chat
    if (is.null(evt)) return()

    user_msg <- if (is.list(evt)) {
      evt$message %||% evt$prompt %||% evt$text %||% ""
    } else {
      as.character(evt)
    }

    if (!nzchar(trimws(user_msg))) return()

    if (is.null(session$userData[[history_key]])) {
      session$userData[[history_key]] <- list()
    }
    history <- session$userData[[history_key]]
    if (length(history) > 20L) {
      history <- utils::tail(history, 20L)
      session$userData[[history_key]] <- history
    }

    current_code <- if (is.list(evt)) evt$current_code %||% evt$code %||% NULL else NULL
    if (is.null(current_code) || !nzchar(trimws(current_code))) {
      current_code <- NULL
    }

    schema <- ai_schema()
    prompt_obj <- sv_build_chat_prompt(
      user_message = user_msg,
      history = history,
      current_code = current_code,
      schema_context = schema
    )

    cfg <- if (isTRUE(module) || !is.list(evt)) list() else evt
    backend <- cfg$backend %||% getOption("sideview.llm_backend", Sys.getenv("SIDEVIEW_LLM_BACKEND", "ollama"))
    model <- cfg$model %||% getOption("sideview.llm_model", NULL)
    endpoint <- cfg$endpoint %||% getOption("sideview.llm_endpoint", NULL)
    api_key <- cfg$api_key %||% getOption("sideview.llm_api_key", NULL)

    chat_err <- NULL
    reply_text <- tryCatch({
      llm_fn(
        prompt = prompt_obj,
        backend = backend,
        model = model,
        endpoint = endpoint,
        api_key = api_key
      )
    }, error = function(e) {
      chat_err <<- conditionMessage(e)
      paste0("# Copilot request failed: ", conditionMessage(e))
    })
    if (!is.null(chat_err)) {
      dispatch_message("sideview_ai_status", list(
        success = FALSE,
        message = sv_llm_error_message(chat_err, backend = backend, model = model)
      ))
    }

    has_code_fence <- grepl("```", reply_text, fixed = TRUE)
    extracted_code <- if (has_code_fence) sv_extract_code(reply_text) else ""

    # Append turns to session history
    session$userData[[history_key]][[length(session$userData[[history_key]]) + 1L]] <- list(
      role = "user",
      content = user_msg
    )
    session$userData[[history_key]][[length(session$userData[[history_key]]) + 1L]] <- list(
      role = "assistant",
      content = reply_text
    )

    if (length(session$userData[[history_key]]) > 20L) {
      session$userData[[history_key]] <- utils::tail(session$userData[[history_key]], 20L)
    }

    # Dispatch custom messages
    dispatch_message("sideview_copilot_reply", list(
      text = reply_text,
      code = extracted_code,
      user_message = user_msg
    ))

    if (has_code_fence && !is.null(extracted_code) && nzchar(trimws(extracted_code))) {
      dispatch_message("sideview_code_update", list(code = extracted_code, source = "copilot"))
    }
  }, ignoreInit = FALSE)

  # Code the browser sends is run only in the gadget: in a deployed module any
  # visitor could forge it, so these inputs get no handler.
  if (!isTRUE(module)) {
  # 5. Inject Script -> rstudioapi insertion
  shiny::observeEvent(input$inject_script, {
    evt <- input$inject_script
    if (is.null(evt)) return()
    code <- if (is.list(evt)) evt$code else evt
    res <- insert_fn(code)
    dispatch_message("sideview_inject_result", res)
  }, ignoreInit = FALSE)

  # 6. Send Console -> rstudioapi console execution (queued)
  shiny::observeEvent(input$send_console, {
    evt <- input$send_console
    if (is.null(evt)) return()
    code <- if (is.list(evt)) evt$code else evt
    res <- console_fn(code)
    if (isTRUE(res$success)) {
      res$message <- "Code queued to RStudio console (will execute as soon as the gadget closes, or use 'Run & Exit')!"
    }
    dispatch_message("sideview_console_result", res)
  }, ignoreInit = FALSE)

  # 6b. Send Console & Exit -> stops gadget so RStudio console executes immediately
  shiny::observeEvent(input$send_console_and_exit, {
    evt <- input$send_console_and_exit
    if (is.null(evt)) return()
    code <- if (is.list(evt)) evt$code else evt
    res <- console_fn(code)
    dispatch_message("sideview_console_result", res)
    stop_gadget()
  }, ignoreInit = FALSE)

  # 6c. Run in R: evaluate in `run_env` (the caller's environment by default)
  shiny::observeEvent(input$eval_env, {
    evt <- input$eval_env
    if (is.null(evt)) return()
    code <- if (is.list(evt)) evt$code else evt
    # The value of the last expression is kept in `run_env` under a name
    # (default `sv_result`) instead of being thrown away.
    target <- if (is.list(evt)) evt$assign_to %||% "sv_result" else "sv_result"
    if (!is.character(target) || length(target) != 1L || !identical(make.names(target), target)) {
      target <- "sv_result"
    }
    eval_res <- tryCatch({
      expr <- parse(text = code)
      out <- eval(expr, envir = run_env)
      if (!is.null(out)) assign(target, out, envir = run_env)
      msg <- if (is.data.frame(out)) {
        sprintf("Executed in R environment: %d rows x %d cols, saved as `%s`.", nrow(out), ncol(out), target)
      } else if (!is.null(out)) {
        sprintf("Executed successfully in R environment; result saved as `%s`.", target)
      } else {
        "Executed successfully in R environment."
      }
      list(success = TRUE, destination = "environment", message = msg,
           assigned = if (is.null(out)) NULL else target)
    }, error = function(e) {
      list(success = FALSE, destination = "environment", message = paste0("Execution error: ", conditionMessage(e)))
    })
    dispatch_message("sideview_eval_result", eval_res)
  }, ignoreInit = FALSE)
  }

  # 7. Highlight Changes
  shiny::observeEvent(input$sideview_highlight_changed, {
    # Highlight events can be captured or relayed if needed
  }, ignoreInit = FALSE)

  # Caches that belong to a card id: row order, the converted lazy table, the lost-link flag.
  forget <- function(id) {
    for (e in list(row_order_caches, lazy_order_caches, lazy_failed)) {
      if (!is.null(e[[id]])) rm(list = id, envir = e)
    }
    if (!is.null(con_env$tbls[[id]])) {
      sv_lazy_release(con_env$tbls[[id]], con_env)
      con_env$tbls[[id]] <- NULL
    }
    invisible(NULL)
  }

  # Derived cards: the rows behind a join-check or SUPP-check count, as a card. Registered in the gadget
  # and in the module (nothing here runs code). The client names an op, two store cards and columns;
  # sv_derive_validate() checks them all and sv_derive_card() drops what is not on the allowlist, so a
  # refused request changes nothing. A reply carries the request id; success is the card itself
  # (`request_id` set). In a module the CDISC tags are resolved again over the new canvas, as the
  # proxy verbs do, and any tag that moved is sent.
  shiny::observeEvent(input$derive_request, {
    req <- input$derive_request
    if (!is.list(req)) return()
    rid <- sv_derive_scalar(sv_field(req, "id"), 200L)
    fail <- function(msg) dispatch_message("sideview_derive_result", list(id = rid, error = msg))
    # card_full as the stack check has it: a card whose link was lost is read from its preview, not refused
    # (a link lost since the check is found here, marked and told once, and the request is checked on the preview)
    check_once <- function() sv_derive_check(req, card_store, con_env, card_full)
    ins <- sv_field(req, "inputs")
    ins <- if (is.list(ins) || is.character(ins)) unlist(ins, use.names = FALSE) else character()
    ins <- Filter(Negate(is.null), lapply(unique(as.character(ins)), function(nm) {
      if (is.character(nm) && !is.na(nm) && card_store$has(nm)) card_store$get(nm)
    }))
    chk <- tryCatch(lazy_or_preview(ins, function() {
      r <- check_once()
      if (!is.null(r$problem)) stop(r$problem, call. = FALSE)
      r
    }, check_once), error = function(e) list(problem = conditionMessage(e), clean = NULL))
    if (!is.null(chk$problem)) return(fail(chk$problem))
    prep <- tryCatch({
      card <- sv_derive_card(req, card_store, con_env, lazy_or_preview = lazy_or_preview,
                             card_full = card_full, cdisc = cdisc, clean = chk$clean)
      # the payload first: if it cannot be built, nothing has been added
      list(card = card, payload = sv_card_payload(card, if (isTRUE(module)) sv_preview_rows else NULL, con_env = con_env))
    }, error = function(e) {
      fail(conditionMessage(e))
      NULL
    })
    if (is.null(prep)) return()
    card <- prep$card
    payload <- prep$payload
    card_store$add(card)
    tags <- list()
    if (isTRUE(module) && !is.null(ctl)) {
      tags <- sv_module_refinalize(ctl, except = card$id)
      ctl$cards_rv(card_store$names())
      payload <- tryCatch(sv_card_payload(card_store$get(card$name), sv_preview_rows, con_env = con_env), error = function(e) payload)
    }
    dispatch_message("sideview_card_add", list(card = payload, request_id = rid))
    if (isTRUE(module) && !is.null(ctl)) sv_emit_cdisc(ctl, tags)
  }, ignoreInit = FALSE)

  # The browser dropped a derived card (undo, a removed input): forget what R holds for it. Only a card
  # that has `derived` goes; any other name is ignored quietly. Tags that pointed at it are resolved again.
  shiny::observeEvent(input$derive_forget, {
    req <- input$derive_forget
    if (!is.list(req)) return()
    nm <- sv_derive_scalar(sv_field(req, "name"), 500L)
    if (is.null(nm) || !card_store$has(nm)) return()
    card <- card_store$get(nm)
    if (is.null(card$derived)) return()
    forget(card$id)
    card_store$remove(nm)
    if (isTRUE(module) && !is.null(ctl)) {
      tags <- sv_module_refinalize(ctl)
      ctl$cards_rv(card_store$names())
      sv_emit_cdisc(ctl, tags)
    }
  }, ignoreInit = FALSE)

  ctl <- NULL
  if (isTRUE(module)) {
    ctl <- sv_module_wire(input, session, card_store, dispatch_message)
  }
  # builds a derived card on this session (whole lazy tables on its connection), for state and rebuilds
  derive_build <- function(req, store) {
    sv_derive_card(req, store, con_env, lazy_or_preview = lazy_or_preview, card_full = card_full, cdisc = cdisc)
  }
  # Gadget: the derived cards of a restored state that read lazy tables are built here, on whole tables,
  # and added once the page is up (sideview() left them out: its card list has only previews).
  if (!isTRUE(module) && !is.null(state)) {
    have <- current_cards()
    built <- sv_derive_from_state(have, state, derive_build)
    built <- built[seq_along(built) > length(have)]
    for (card in built) card_store$add(card)
    if (length(built)) {
      payloads <- lapply(built, function(cd) sv_card_payload(cd, NULL, con_env = con_env))
      session$onFlushed(function() {
        for (p in payloads) dispatch_message("sideview_card_add", list(card = p))
      }, once = TRUE)
    }
  }
  # Gadget: a dm's keys are drawn when the canvas opens (a module has no canvas yet at this point).
  # Registered after the derived cards above, so their tables are on the canvas first.
  if (!isTRUE(module)) {
    dm_rows <- sv_dm_mapping_rows(current_cards())
    if (!is.null(dm_rows)) {
      # one list per row, as in the Auto Map reply: Shiny would send a data frame column by column
      candidates <- sv_dm_wire_rows(dm_rows)
      session$onFlushed(function() {
        dispatch_message("sideview_suggested_mappings",
                         list(candidates = candidates, count = length(candidates), open = TRUE))
      }, once = TRUE)
    }
  }
  invisible(list(store = card_store, send = dispatch_message, forget = forget, ctl = ctl,
                 derive_build = derive_build, con_env = con_env))
}

#' Sideview Server Logic
#'
#' Orchestrates bi-directional Shiny reactivity between the infinite 2D canvas
#' and the R session. Handles field mapping (`column_mapped`), column renaming
#' (`column_renamed`), discrepancy calculations (`discrepancy_check`), natural
#' language AI prompts (`run_ai_prompt`), RStudio script injection (`inject_script`),
#' and RStudio console execution (`send_console`).
#'
#' @param cards A `sideview_card` object, a list of `sideview_card` objects,
#'   or tabular objects to be normalized.
#' @param ... Additional arguments.
#' @param llm_fn Function used to execute LLM queries (default `sv_call_llm`).
#' @param insert_fn Function used to insert code into active RStudio document (default `sv_insert_code`).
#' @param console_fn Function used to send code to RStudio console (default `sv_send_to_console`).
#' @param gadget If `TRUE`, run as a gadget: the Done and Cancel buttons, closing the
#'   RStudio dialog, and closing the last browser tab all stop the app. After the last
#'   tab closes the app waits `getOption("sideview.session_grace", 5)` seconds so a
#'   page reload does not end it. Leave `FALSE`
#'   when embedding the server in your own multi-user Shiny app.
#' @param cdisc CDISC setting the canvas was started with (`"auto"`, `FALSE` or a named
#'   vector of domain codes). Here it only controls the `domain` column of the
#'   codebook export. The badges on the canvas come from the cards given to
#'   [sideview_ui()], so pass the same `cdisc` there (or build the page with
#'   [sideview()] or [sideviewUI()], which keep the two in step).
#' @param run_env Environment where **Run in R** evaluates the pipeline and
#'   stores its result (as `sv_result` unless another name is given). Defaults
#'   to the environment `sideview_server()` is called from.
#' @param state Optional workspace state (a `sideview_state` list, as [sideview()] passes it). The gadget uses it
#'   to build, on whole tables, the derived cards that read lazy inputs; `sideview()` embeds the state itself.
#'
#' @param ai_values As for [sideview()].
#' @param report_rows How many rows of each table the report may show, 0 (the default) to 20. Zero writes
#'   names, types and counts only. Set in R only: the browser cannot change it.
#' @param report_hide `"<card name>.<column>"` names shown as `[hidden]` in the report's sample rows.
#'   Set in R only.
#'
#' @return A Shiny server function `function(input, output, session)`.
#' @export
sideview_server <- function(cards = list(),
                            ...,
                            llm_fn = sv_call_llm,
                            insert_fn = sv_insert_code,
                            console_fn = sv_send_to_console,
                            gadget = FALSE,
                            run_env = parent.frame(),
                            cdisc = "auto",
                            state = NULL,
                            ai_values = FALSE,
                            report_rows = 0, report_hide = character()) {
  force(run_env) # parent.frame() is lazy: resolve it while the caller is on the stack
  ai_values <- sv_ai_values_arg(ai_values)
  rep_args <- sv_report_args(report_rows, report_hide)
  cdisc <- sv_cdisc_check_arg(cdisc)
  dots <- list(...)
  # If invoked directly as sideview_server(input, output, session, ...)
  if (length(dots) >= 2 && inherits(dots[[2]], c("ShinySession", "MockShinySession"))) {
    input <- cards
    output <- dots[[1]]
    session <- dots[[2]]
    extra_cards <- if (length(dots) >= 3) dots[[3]] else list()
    return(sideview_server_impl(input, output, session, extra_cards, llm_fn, insert_fn, console_fn,
                                gadget = gadget, run_env = run_env, cdisc = cdisc,
                                ai_values = ai_values, report_rows = rep_args$rows,
                                report_hide = rep_args$hide))
  }

  lifecycle <- sv_new_lifecycle()
  function(input, output, session) {
    sideview_server_impl(input, output, session, cards, llm_fn, insert_fn, console_fn,
                         gadget = gadget, lifecycle = lifecycle, run_env = run_env, cdisc = cdisc,
                         state = state, ai_values = ai_values, report_rows = rep_args$rows,
                         report_hide = rep_args$hide)
  }
}

# Per-app gadget state: open session count and whether stopApp() has run.
sv_new_lifecycle <- function() {
  env <- new.env(parent = emptyenv())
  env$sessions <- 0L
  env$stopped <- FALSE
  env
}

# TRUE when `code` holds nothing to run: NULL, blank, or the code panel's
# placeholder comment.
sv_is_no_code <- function(code) {
  if (!is.character(code) || length(code) != 1L || is.na(code)) return(TRUE)
  code <- trimws(code)
  !nzchar(code) || identical(code, "# Connect two columns to generate pipeline code")
}

# Domains of the tagged cards by table name for the codebook, so the codebook agrees with
# the badges on the canvas. FALSE when the canvas has no tags (cdisc = FALSE, or none
# recognised or every tag cleared). The vector is "closed": a table it does not name has
# no domain, so a cleared or untagged card is never detected again.
sv_cdisc_domains <- function(cards, cdisc = "auto") {
  if (identical(cdisc, FALSE)) return(FALSE)
  out <- character()
  for (card in cards) {
    d <- card$cdisc$domain
    if (!is.null(d) && length(card$name) == 1L && nzchar(card$name)) out[[card$name]] <- as.character(d)
  }
  if (!length(out)) return(FALSE)
  attr(out, "closed") <- TRUE
  out
}

# The `plan` of a supp_check_request: JSON text or a list from the browser; NULL when absent or
# unreadable. Only parsed, never evaluated.
sv_supp_plan_from_client <- function(plan) {
  if (is.null(plan)) return(NULL)
  if (is.character(plan)) {
    if (length(plan) != 1L || is.na(plan) || !nzchar(plan)) return(NULL)
    plan <- tryCatch(jsonlite::fromJSON(plan, simplifyVector = FALSE), error = function(e) NULL)
  }
  if (!is.list(plan) || is.null(names(plan))) return(NULL)
  plan
}

# The RDOMAIN a supp_check_request names (the step's own), or NULL. It is a hint only: taken when it
# is one of the SUPP card's tag `rdomains`, or when the card has no tags at all (cdisc = FALSE), so a
# re-check of a loaded step does not fall back to the card name. Anything else is ignored and the
# caller derives the RDOMAIN from the tags.
sv_supp_rdomain_hint <- function(card, hint) {
  if (is.null(hint) || !is.character(hint) || length(hint) != 1L || is.na(hint)) return(NULL)
  hint <- toupper(trimws(hint))
  if (!grepl("^[A-Z][A-Z0-9]{0,7}$", hint)) return(NULL)
  tag <- card$cdisc
  if (is.null(tag)) return(hint)
  if (hint %in% toupper(as.character(unlist(tag$rdomains)))) hint else NULL
}

# A check as a list for the wire: through the JSON form (arrays stay arrays), with JSON nulls
# turned back into NA so they are sent as null and not as {}.
sv_supp_reply <- function(chk) {
  out <- jsonlite::fromJSON(sv_supp_check_json(chk), simplifyVector = FALSE)
  fill <- function(x) {
    if (is.list(x)) {
      for (i in seq_along(x)) if (is.null(x[[i]])) x[i] <- list(NA) else x[[i]] <- fill(x[[i]])
    }
    x
  }
  fill(out)
}
