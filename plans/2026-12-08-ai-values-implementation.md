# AI sees no table values unless allowed (0.16.0): implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** by default no table value reaches the AI model; the user allows named columns in R with `ai_values`. Also fix the doubled "Can't read this spec" toast.

**Architecture:** one internal function in `R/llm.R` builds the schema text from cards and a resolved allow list; the exported `sv_build_schema_context()` and the two AI handlers in `R/app_server.R` both go through it. `ai_values` is validated once at each entry point and passed down as an R value; nothing in the browser can set it. The spec fix is one small helper in `R/spec.R` used by the two toast sites.

**Tech Stack:** R 4.5.2, Shiny `testServer`, testthat 3, duckdb/dbplyr for the lazy test.

**Spec:** `plans/2026-12-08-ai-values-design.md` (approved 2026-12-08). Read it before starting a task.

## Global Constraints

- Default `ai_values = FALSE`: no table value in the schema text. `NULL` and `character(0)` mean the same as `FALSE`.
- `ai_values = TRUE` gives exactly the 0.15.0 schema text (byte for byte), so NEWS can say it restores the old behaviour.
- A character entry is `"<card name>.<column>"`, matched as a whole string against every card's `paste0(name, ".", column)`; exact, case-sensitive. No match: warning naming the entry. Matches two different columns: allows neither, warning naming the entry. Anything else (numbers, `NA`, `""`, a list, `TRUE`/`FALSE` of length > 1) is an error.
- Always sent: table and column names, types, column labels, dimensions, the CDISC line.
- `ai_values` is an argument of `sideview()`, `sideview_addin()`, `sideview_server()`, `sideviewServer()` and `sv_build_schema_context()` only. No global option, not in workspace state, never read from any Shiny input. `sideview_widget()` and `save_sideview()` get no argument.
- The text the user types, the chat history and the pipeline code are still sent; the docs say so.
- Version 0.16.0. NEWS says earlier versions sent sample values and ranges and that `ai_values = TRUE` restores that.
- Line endings: every file keeps its working-tree ending (`git ls-files --eol <file>`); R, md, NEWS, DESCRIPTION, CLAUDE.md, MEMORY.md and `man/` are CRLF in the working tree. After editing, `node -e 'const b=require("fs").readFileSync(process.argv[1],"latin1");console.log((b.match(/(?<!\r)\n/g)||[]).length)' <file>` must print 0.
- Never stage `man/sv_set_spec.Rd`, `man/sv_spec.Rd`, `man/sv_spec_map.Rd` (eol noise), `tests/testthat/_problems/` or `_snaps` eol noise (`git checkout -- tests/testthat/_snaps`).
- Tests: `sh /c/src/chk-0120/t.sh '<filter>'` (sets `NOT_CRAN=true`, runs `devtools::test(filter = ...)`). Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>` (use the current model's name). Branch `f/ai-values`; do not push.
- Synthetic data only. The recognisable test values below are invented.

## Review Focus

1. A card added after the server starts (`sv_add_card()` in a module, a derived card) is matched by name at the time of each AI request, and an entry that matched nothing earlier now allows that column. Test in Task 2.
2. The warning for an unmatched or ambiguous entry appears once per Shiny session, not on every AI request. Test in Task 2.
3. Duplicate entries (`c("dm.AGE", "dm.AGE")`) allow the column with no warning; `character(0)` and `NULL` behave as `FALSE`. Test in Task 1.
4. A column with zero rows or all `NA` gives a count line, never an error or `NA` text, allowed or not. Test in Task 1.
5. A lazy card that is allowed still says its ranges come from the preview rows, and a lazy card that is not allowed never says "ranges". Test in Task 1.

---

### Task 1: Schema text without values, and the allow list

**Files:**
- Modify: `R/llm.R:32-175` (`sv_schema_dimensions()`, `sv_build_schema_context()` and its roxygen)
- Test: `tests/testthat/test-llm.R` (update the tests at lines 9-61 and 486-499; add new ones)

**Interfaces:**
- Produces (all in `R/llm.R`):
  - `sv_ai_values_arg(x)` -> `FALSE`, `TRUE` or a unique character vector. Errors (`call. = FALSE`) on anything else with: `` `ai_values` must be TRUE, FALSE, NULL or a character vector of "<card name>.<column>" names. ``
  - `sv_ai_values_match(cards, ai_values)` -> `list(allow = <named list: card id -> character vector of allowed column names>, unmatched = character(), ambiguous = character())`. `cards` is a list of `sideview_card`s; `ai_values` is already checked.
  - `sv_ai_schema_context(cards, ai_values, max_categories = 5L, warned = NULL)` -> one string. Normalises `cards` like the current function, matches, warns, builds the text. `warned` is `NULL` (warn every call) or an environment whose `$entries` character vector records entries already warned about (warn each entry once).
  - `sv_build_schema_context(cards, max_categories = 5L, ai_values = FALSE)` (exported) -> `sv_ai_schema_context(cards, sv_ai_values_arg(ai_values), max_categories)`.
  - `sv_schema_dimensions(card, nr, nc, ranges = TRUE)`: when the lazy total exceeds `nr`, `ranges = TRUE` gives the current text `(ranges from the first N rows)`, `ranges = FALSE` gives `(counts from the first N rows)`.

Column detail text when the column is **not** allowed (logical and other classes are unchanged):

| Column | Text |
|---|---|
| numeric, Date, POSIXt, all `NA` or zero rows | `[all NA]` (as today) |
| numeric, Date, POSIXt | `[values not shared; <n> NA]` |
| character | `[<u> unique values; <n> NA; values not shared]` |
| factor | `[<k> levels; <n> NA; values not shared]` |

When allowed, the detail is exactly today's text. Warning texts:
- unmatched: `ai_values names no column on the canvas: "<entry>". Use "<card name>.<column>", e.g. "dm.SEX".` (one warning per call listing every unmatched entry, comma-separated, each quoted)
- ambiguous: `ai_values entry "<entry>" matches more than one column, so it allows none.` (one warning per entry)

The dimensions line uses `ranges = TRUE` when at least one column of that card is allowed.

- [ ] **Step 1: Write the failing tests** in `tests/testthat/test-llm.R`

Fixture used by several tests (define once at the top of the new block):

```r
ai_fixture <- function() {
  dm <- data.frame(
    NAME = c("Zed Quorra", "Ilsa Vantor", NA),
    ARM = factor(c("Placebo-Q7", "Drug-Q7", "Drug-Q7")),
    AGE = c(71, 34, NA),
    BRTHDT = as.Date(c("1950-03-04", "1991-07-08", NA)),
    VISITDTM = as.POSIXct(c("2024-02-03 10:11:12", NA, NA), tz = "UTC"),
    SAFFL = c(TRUE, FALSE, NA),
    stringsAsFactors = FALSE
  )
  list(sv_normalize(dm, name = "dm"), sv_normalize(data.frame(AESEV = c("MILD-Q7", "SEVERE-Q7")), name = "ae"))
}
secret_values <- c("Zed Quorra", "Ilsa Vantor", "Placebo-Q7", "Drug-Q7", "71", "34",
                   "1950-03-04", "1991-07-08", "2024-02-03", "MILD-Q7", "SEVERE-Q7")
```

Tests (names and assertions):
- `"no table value reaches the schema text by default"`: `ctx <- sv_build_schema_context(ai_fixture())`; for every `v` in `secret_values`, `expect_false(grepl(v, ctx, fixed = TRUE))`; `expect_match(ctx, "NAME (character): [2 unique values; 1 NA; values not shared]", fixed = TRUE)`; `ARM (factor): [2 levels; 0 NA; values not shared]`; `AGE (numeric): [values not shared; 1 NA]`; `BRTHDT (Date): [values not shared; 1 NA]`; `SAFFL (logical): [logical: 1 TRUE, 1 FALSE, 1 NA]`; table and column names, `Dimensions: 3 rows x 6 columns` present.
- `"FALSE, NULL and character(0) are the same"`: the three contexts are identical.
- `"TRUE gives the 0.15.0 text"`: `expect_identical(sv_build_schema_context(ai_fixture(), ai_values = TRUE), <expected>)` where `<expected>` is the literal string produced by the 0.15.0 function on `ai_fixture()`. Capture it once **before** changing `R/llm.R` (run `sv_build_schema_context(ai_fixture())` on the current code, paste with `dput()`), and keep it as a literal in the test.
- `"named columns are allowed and only those"`: `ctx <- sv_build_schema_context(ai_fixture(), ai_values = c("dm.AGE", "ae.AESEV"))`: `expect_match(ctx, "[range: 34 to 71] (1 NAs)", fixed = TRUE)`, `expect_match(ctx, "MILD-Q7", fixed = TRUE)`, `"Zed Quorra"` and `"1950-03-04"` absent.
- `"duplicate entries allow the column without a warning"`: `expect_no_warning(sv_build_schema_context(ai_fixture(), ai_values = c("dm.AGE", "dm.AGE")))`, range present.
- `"an entry that matches nothing warns, naming it"`: `expect_warning(sv_build_schema_context(ai_fixture(), ai_values = c("dm.SEXX", "DM.AGE")), 'ai_values names no column on the canvas: "dm.SEXX", "DM.AGE"', fixed = TRUE)` (case matters: `DM.AGE` does not match `dm.AGE`).
- `"an entry matching two columns allows neither"`: cards `sv_normalize(data.frame(c.d = c("P-Q7", "Q-Q7")), name = "a.b")` and `sv_normalize(data.frame(d = c("R-Q7", "S-Q7")), name = "a.b.c")`; `ai_values = "a.b.c.d"` warns `'ai_values entry "a.b.c.d" matches more than one column, so it allows none.'` and none of `P-Q7`, `R-Q7` is in the text. A third card `sv_normalize(data.frame(x.y = c("T-Q7", "U-Q7")), name = "w")` with `ai_values = "w.x.y"` allows `T-Q7` (a dot inside a column name is fine).
- `"bad ai_values are errors"`: each of `1`, `NA`, `NA_character_`, `""`, `list("dm.AGE")`, `c(TRUE, FALSE)`, `c("dm.AGE", NA)` gives `expect_error(sv_build_schema_context(ai_fixture(), ai_values = x), "must be TRUE, FALSE, NULL or a character vector", fixed = TRUE)`.
- `"empty and all-NA columns give counts"`: `data.frame(n = numeric(0), s = character(0))` -> `[all NA]` and `[0 unique values; 0 NA; values not shared]`; `data.frame(n = c(NA_real_, NA_real_))` -> `[all NA]` both with and without `ai_values = "t.n"` (card name `"t"`); no `NA` text other than these counts (`expect_false(grepl("NA to NA", ctx, fixed = TRUE))`).
- `"warned environment warns each entry once"`: `w <- new.env(); w$entries <- character()`; first `sv_ai_schema_context(ai_fixture(), "dm.SEXX", warned = w)` warns, second call `expect_no_warning`.
- Update the existing tests: lines 9-24 and 26-42 pass `ai_values = TRUE` (they check ranges and sample values); lines 44-61 keep the default and still pass.
- Update `"schema context states the true row count of a lazy card"` (line 486): default gives `(counts from the first 50 rows)`, no `"ranges"` and no `"[range:"`; `ai_values = "v.x"` gives `(ranges from the first 50 rows)` and `[range: 0.5 to`.

- [ ] **Step 2: Run the tests to see them fail**

Run: `sh /c/src/chk-0120/t.sh 'llm'`
Expected: the new tests fail (unused argument `ai_values`, values present by default); `TRUE gives the 0.15.0 text` errors on the argument.

- [ ] **Step 3: Implement** the four functions and the `ranges` argument in `R/llm.R`

Normalise the cards first (the existing loop's `sv_normalize()` fallback), then `sv_ai_values_match()`, then warnings, then the text. Keep the allowed branch's code path the current code, so `TRUE` is byte-equal. Update the roxygen of `sv_build_schema_context()`: title stays; description says that by default only names, types, labels, dimensions, counts and the CDISC line are sent; `@param ai_values` describes `FALSE`/`NULL`, `TRUE` and `"<card name>.<column>"`, exact match, the two warnings.

- [ ] **Step 4: Run the tests to see them pass**

Run: `sh /c/src/chk-0120/t.sh 'llm'` then `sh /c/src/chk-0120/t.sh 'e2e|features-verification|lifecycle|cdisc'`
Expected: 0 failures. (`test-e2e.R:245` expects `20 unique values`, which the default text keeps.)

- [ ] **Step 5: Commit**

```bash
cd /c/src/sv-a11y && git add R/llm.R tests/testthat/test-llm.R && git commit -m "feat: the AI schema text has no table values unless ai_values allows them"
```

---

### Task 2: `ai_values` on the entry points and in the AI handlers

**Files:**
- Modify: `R/sideview.R:187-198` (`sideview()` signature, validation, the `sideview_server()` call near line 275, roxygen), `R/sideview.R:307-323` (`sideview_addin()`), `R/app_server.R:26-28` (`sideview_server_impl()`), `R/app_server.R:839` and `:909` (the two schema calls), `R/app_server.R:1191-1219` (`sideview_server()`, both branches, roxygen), `R/module.R:91-116` (`sideviewServer()`, roxygen)
- Test: `tests/testthat/test-app.R`, `tests/testthat/test-module.R`

**Interfaces:**
- Consumes: `sv_ai_values_arg()`, `sv_ai_schema_context(cards, ai_values, max_categories, warned)` from Task 1.
- Produces: `ai_values = FALSE` as the last named argument of `sideview()` (before `env`), `sideview_addin(env, viewer, run, ai_values = FALSE)`, `sideview_server(..., state = NULL, ai_values = FALSE)`, `sideview_server_impl(..., state = NULL, ai_values = FALSE)`, `sideviewServer(..., spec = NULL, ai_values = FALSE)`. Each public entry calls `sv_ai_values_arg()` before anything else, so a bad value errors at once.

Inside `sideview_server_impl()`, create `ai_warned <- new.env(parent = emptyenv()); ai_warned$entries <- character()` once per session and replace both `sv_build_schema_context(current_cards())` calls with `sv_ai_schema_context(current_cards(), ai_values, warned = ai_warned)`. Never read `ai_values` from `evt` or any input.

- [ ] **Step 1: Write the failing tests**

A shared capture helper in each file (or `tests/testthat/helper-ai.R`):

```r
ai_capture <- function() {
  env <- new.env(); env$prompts <- list()
  env$fn <- function(prompt, ...) { env$prompts[[length(env$prompts) + 1L]] <- paste(unlist(prompt), collapse = "\n"); "x <- 1" }
  env
}
ai_dm <- function() data.frame(NAME = c("Zed Quorra", "Ilsa Vantor"), AGE = c(71, 34), stringsAsFactors = FALSE)
```

In `test-app.R`:
- `"the gadget sends no table values to the model by default"`: `cap <- ai_capture()`; `shiny::testServer(sideview_server(list(dm = ai_dm()), llm_fn = cap$fn), { session$setInputs(run_ai_prompt = list(prompt = "count rows", ai_values = TRUE)); session$setInputs(send_copilot_chat = list(message = "hi", ai_values = TRUE)) })`; `expect_length(cap$prompts, 2L)`; in both, `"Zed Quorra"` and `"34 to 71"` absent, `"NAME"` and `"AGE"` present. (The forged `ai_values` field in the inputs is ignored.)
- `"the gadget sends the allowed columns"`: same with `sideview_server(..., ai_values = "dm.AGE")`: both prompts contain `"[range: 34 to 71]"`, neither contains `"Zed Quorra"`.
- `"an unmatched entry warns once per session"`: `ai_values = "dm.SEXX"`; two `run_ai_prompt` events; capture with `warns <- character(); withCallingHandlers(<testServer block>, warning = function(w) { warns <<- c(warns, conditionMessage(w)); invokeRestart("muffleWarning") })`; `expect_identical(sum(grepl("dm.SEXX", warns, fixed = TRUE)), 1L)`.
- `"sideview() and sideview_addin() check and pass ai_values on"`: `expect_error(sideview(dm = ai_dm(), ai_values = 1, run = FALSE), "must be TRUE, FALSE, NULL")`; `expect_error(sideview_addin(env = e, ai_values = 1, run = FALSE), "must be TRUE, FALSE, NULL")` with `e <- new.env(); e$dm <- ai_dm()`. Then `testthat::local_mocked_bindings(sv_call_llm = cap$fn)`, `app <- sideview_addin(env = e, ai_values = "dm.AGE", run = FALSE)`, `shiny::testServer(app, { session$setInputs(run_ai_prompt = list(prompt = "x")) })` (if `testServer` refuses the app object, pass `app$serverFuncSource()` instead); the prompt contains `"[range: 34 to 71]"`. Do not add an attribute to the app only for tests.
- `"the direct sideview_server(input, output, session) form takes ai_values"`: `shiny::testServer(function(input, output, session) sideview_server(input, output, session, list(dm = ai_dm()), llm_fn = cap$fn, ai_values = "dm.AGE"), { session$setInputs(run_ai_prompt = list(prompt = "x")) })`; the prompt contains `"[range: 34 to 71]"`.

In `test-module.R`:
- `"a module sends no table values by default, forged input or not"`: `shiny::testServer(sideviewServer, args = list(id = "cv", cards = list(dm = ai_dm()), llm_fn = cap$fn), { session$setInputs(sideview_ready = list(nonce = 1)); session$setInputs(run_ai_prompt = list(prompt = "x", ai_values = TRUE)); session$setInputs(send_copilot_chat = list(message = "hi", ai_values = TRUE)) })`: two prompts, no `"Zed Quorra"`, no `"34 to 71"`.
- `"a module sends the allowed columns, including a card added later"`: `args = list(..., ai_values = c("dm.AGE", "ae.AESEV"))`; first prompt has `"[range: 34 to 71]"` and no `"MILD-Q7"`; then `sv_add_card(session$getReturned(), data.frame(AESEV = c("MILD-Q7", "SEVERE-Q7")), name = "ae")`; next prompt contains `"MILD-Q7"`.
- `"sideviewServer rejects a bad ai_values"`: `expect_error(shiny::testServer(sideviewServer, args = list(id = "cv", ai_values = NA), {}), "must be TRUE, FALSE, NULL")`.

- [ ] **Step 2: Run the tests to see them fail**

Run: `sh /c/src/chk-0120/t.sh 'app|module'`
Expected: the new tests fail (unused argument `ai_values`; values present in the prompts).

- [ ] **Step 3: Implement** the arguments and the two handler calls as in the Interfaces block

`sideview()` passes `ai_values = ai_values` to `sideview_server()`; `sideview_addin()` passes it to `sideview()`; both `sideview_server()` branches pass it to `sideview_server_impl()`; `sideviewServer()` passes it to `sideview_server_impl()`. Roxygen `@param ai_values` on `sideview()`: what is sent by default, `TRUE`, `"<card name>.<column>"` with an example `c("dm.SEX", "ae.AESEV")`, and that the typed text, the chat and the pipeline code are always sent. The other three entry points use `@inheritParams sideview` or `@param ai_values As for [sideview()].`

- [ ] **Step 4: Run the tests to see them pass**

Run: `sh /c/src/chk-0120/t.sh 'app|module|lifecycle|features-verification'`
Expected: 0 failures, including the existing `"forged LLM settings in module inputs are ignored"`.

- [ ] **Step 5: Commit**

```bash
cd /c/src/sv-a11y && git add R/sideview.R R/app_server.R R/module.R tests/testthat/test-app.R tests/testthat/test-module.R && git commit -m "feat: ai_values on sideview(), the addin, sideview_server() and sideviewServer()"
```

(Add `tests/testthat/helper-ai.R` to the `git add` if the helper went there.)

---

### Task 3: Docs, release notes and version

**Files:**
- Modify: `README.md:67`, `R/sideview.R:180-181`, `R/app_ui.R:555` (Copilot greeting), `NEWS.md` (new top section), `DESCRIPTION` (Version), `CLAUDE.md:271` and `:419`, `MEMORY.md`
- Regenerate: `man/` via `devtools::document()`
- Test: `tests/testthat/test-app.R`

**Interfaces:**
- Consumes: the argument names from Task 2.

Exact copy:
- README line 67 becomes: `- **AI Copilot**: Ask a local **Ollama** model or any **OpenAI-compatible** endpoint for tidyverse code. The model gets table and column names, types, labels and counts, **no table values** unless you allow columns with ai_values. What you type and the pipeline code are sent as they are.` (no inline code spans with `::` in root `.md` files; plain `ai_values` is fine.)
- `R/sideview.R` lines 180-181 become: "By default the model gets table and column names, types, labels, dimensions and counts, but no table values; `ai_values` allows the values of named columns. What you type, the chat and the current pipeline code are always sent, and the code can hold values from filters and recodes."
- Copilot greeting (`R/app_ui.R:555`): `"Hello! I am your AI Copilot. Ask me questions about your tables, request tidyverse code, or refine an existing pipeline. I see table and column names and types, not table values (unless allowed in R with ai_values). What you type and the pipeline code are sent to the model."` The widget's greeting in `inst/www/sideview.js:2588` is left alone: the widget has no model.
- NEWS, new top section `# sideview 0.16.0`: one paragraph: the AI bar and Copilot no longer send table values; earlier versions (including 0.12.0 on CRAN) sent up to five values of each text column, factor levels, and number and date ranges; `ai_values = TRUE` restores that, or name columns, e.g. `ai_values = c("dm.SEX", "ae.AESEV")`; what you type, the chat and the pipeline code are still sent. A second paragraph: a spec that can't be read says "Can't read this spec" once.
- DESCRIPTION: `Version: 0.16.0`.
- CLAUDE.md line 419: `- Privacy: only schema summaries go to the LLM, never raw rows, and no table values unless the user allows columns with ai_values (R/llm.R, sv_ai_schema_context()).` Line 271: append `Values only for columns allowed by ai_values.`
- MEMORY.md: a dated entry (2026-12-08 or the day of the work) for 0.16.0: what changed, tests run, and "pending: RStudio check of the gadget Copilot greeting and an AI call with and without ai_values (user, late December)".

- [ ] **Step 1: Write the failing test** in `tests/testthat/test-app.R`

`"the Copilot greeting says values are not sent"`: `expect_match(as.character(sideview_ui(list(a = mtcars))), "not table values (unless allowed in R with ai_values)", fixed = TRUE)`.

- [ ] **Step 2: Run it to see it fail**

Run: `sh /c/src/chk-0120/t.sh 'app'`
Expected: that test fails.

- [ ] **Step 3: Make the edits above**, then `"/c/Program Files/R/R-4.5.2/bin/Rscript.exe" -e "devtools::document()"` and `"/c/Program Files/R/R-4.5.2/bin/Rscript.exe" -e "pkgdown::check_pkgdown()"` (no new exports, so it must be clean).

- [ ] **Step 4: Verify**

Run: `sh /c/src/chk-0120/t.sh 'app|llm|module'`, expected 0 failures. Then open the gadget in a real browser (`sv_start_app("sideview(patients, visits, labs, run = FALSE)")` from `helper-browser.R`, or `devtools::load_all(); sideview(mtcars, viewer = "browser")`), open the Copilot tab, and confirm the greeting wraps inside the drawer at 1400 px and at 700 px (narrow) with no overflow. Record this in MEMORY.md. Check every edited file for 0 bare LF.

- [ ] **Step 5: Commit**

```bash
cd /c/src/sv-a11y && git add README.md R/sideview.R R/app_ui.R NEWS.md DESCRIPTION CLAUDE.md MEMORY.md man/ tests/testthat/test-app.R && git reset -q man/sv_set_spec.Rd man/sv_spec.Rd man/sv_spec_map.Rd && git commit -m "docs: say what the AI model gets; 0.16.0"
```

---

### Task 4: "Can't read this spec" said once

Today a missing or unreadable file gives the toast `Can't read this spec: Can't read this spec as the P21 layout: File not found: gone.xlsx`, because both toast sites add the prefix to a notice that already has it.

**Files:**
- Modify: `R/spec.R` (new helper after `sv_spec_resolve()`, ~line 179), `R/app_server.R:663`, `R/module.R:325`
- Test: `tests/testthat/test-spec.R:475-484`, `tests/testthat/test-module.R:1498`

**Interfaces:**
- Produces: `sv_spec_fail_text(notice)` -> one string: `notice` unchanged when it starts with `"Can't read this spec"` or `"Can't tell this spec's layout"`; `"Can't read this spec."` when `notice` is `NULL` or `""`; otherwise `paste0("Can't read this spec: ", notice)`.

The widget path (`R/widget.R:164-170`) adds no prefix and stays as it is.

- [ ] **Step 1: Write the failing tests**

- New in `test-spec.R`, `"sv_spec_fail_text says it once"`: `expect_identical(sv_spec_fail_text("Can't read this spec as the P21 layout: File not found: a.xlsx"), "Can't read this spec as the P21 layout: File not found: a.xlsx")`; `expect_identical(sv_spec_fail_text("Can't tell this spec's layout. X"), "Can't tell this spec's layout. X")`; `expect_identical(sv_spec_fail_text(NULL), "Can't read this spec.")`; `expect_identical(sv_spec_fail_text("Spec check needs y"), "Can't read this spec: Spec check needs y")`.
- `test-spec.R:474-476` expects `"Can't tell this spec's layout. For a company template, use sv_spec(path, map = sv_spec_map(...))."` exactly.
- `test-spec.R:484` expects `"^Can't read this spec as the P21 layout: File not found: gone[.]xlsx"` and adds `expect_false(grepl("Can't read this spec: Can't", last$message$text, fixed = TRUE))`.
- `test-module.R:1498` expects `"^Can't read this spec as the P21 layout: "` and the same `expect_false(...)`.

- [ ] **Step 2: Run them to see them fail**

Run: `sh /c/src/chk-0120/t.sh 'spec'` then `sh /c/src/chk-0120/t.sh 'module'`
Expected: the helper test errors (no function); the three updated expectations fail on the doubled text.

- [ ] **Step 3: Implement** `sv_spec_fail_text()` and use it at the two sites: `send_toast(sv_spec_fail_text(res$notice), "error")` and `list(text = sv_spec_fail_text(res$notice), type = "error")`.

- [ ] **Step 4: Run them to see them pass**

Run: `sh /c/src/chk-0120/t.sh 'spec'` and `sh /c/src/chk-0120/t.sh 'module'`
Expected: 0 failures (the browser test `test-spec-browser.R:197` still matches `Can't read this spec`).

- [ ] **Step 5: Commit**

```bash
cd /c/src/sv-a11y && git add R/spec.R R/app_server.R R/module.R tests/testthat/test-spec.R tests/testthat/test-module.R && git commit -m "fix: say \"Can't read this spec\" once"
```

---

### Finish

- [ ] Full suite: `sh /c/src/chk-0120/t.sh ''` (NOT_CRAN=true, browser tests included); 0 failures. Then `"/c/Program Files/R/R-4.5.2/bin/Rscript.exe" -e "devtools::check()"`: 0 errors, 0 warnings, notes as before.
- [ ] `git status`: only the eol-noise `man/` files unstaged; no `_problems/`, no `_snaps` changes.
- [ ] Do not push. Report to the user; the RStudio check (gadget Copilot greeting, one AI call with and without `ai_values`) is theirs, late December.
