# AI sees no table values unless allowed (0.16.0): design

Status: for approval, 2026-12-08. Size: small change.

## Why

`sv_build_schema_context()` sends real values to the model: up to five values of each text column, factor levels, and
number and date ranges. Names, identifiers and dates of birth can go out. With an OpenAI-compatible endpoint they leave
the machine. CRAN 0.12.0 does the same, and the README's "never raw rows" reads as safer than it is.

**Goal:** by default no table value reaches the model; the user can allow named columns, in R.

**Not goals:** guessing which columns identify a patient; filtering what the user types or the pipeline code; any
on-screen control.

**Anti-goal:** a way to start sending values from the browser or from a saved workspace file.

## Approaches

1. **An R argument naming the allowed columns** (chosen by the user). Small, visible in the script, off by default.
2. The argument plus a switch in the column inspector. Easier mid-session; much more to build, and a click or a reopened
   workspace could start sending values.
3. All or nothing. Smallest, but allowing one safe column would send every column.

## The argument

`ai_values = FALSE` on `sideview()`, `sideview_server()`, `sideviewServer()`, `sideview_addin()` and
`sv_build_schema_context()`.

- `FALSE` or `NULL`: no values (the default).
- `TRUE`: all columns, as today.
- A character vector of `"<card name>.<column>"`, for example `c("dm.SEX", "ae.AESEV")`: values for those only.

An entry is matched against each card's `<name>.<column>` as a whole string (names may contain dots). An entry that
matches nothing warns once, naming it. An entry that matches two different columns allows neither, with a warning.
Anything else (numbers, `NA`, a list) is an error. Matching is exact, including case.

`sideview_widget()` and `save_sideview()` make no model calls and get no argument. There is no global option, so a
start-up file cannot switch values on. In a module the value comes only from the server; no browser input changes it.
Cards added later, and derived cards, are matched by the same names.

## What the model gets

| Column | Not allowed (default) | Allowed |
|---|---|---|
| number | missing count | range, missing count |
| date, date-time | missing count | range, missing count |
| text | number of unique values, missing count | as today |
| factor | number of levels, missing count | as today |
| logical | TRUE / FALSE / NA counts | the same |
| other | class | the same |

Always sent: table and column names, types, column labels, dimensions, the CDISC domain line. For a lazy table the
unique and missing counts come from the preview rows and the line says so; "ranges from the first N rows" is written
only when a range is sent.

**Still sent whatever the setting:** the text the user types, the chat history, and the current pipeline code, which can
hold values from filters and recodes. The model needs the code to edit it. The README, `?sideview` and the Copilot
tab's help text say so.

## Wording and release notes

Correct the README and `?sideview` claim. NEWS says plainly that earlier versions sent sample values and ranges, and
that `ai_values = TRUE` restores that. Version 0.16.0.

## Tests

- Every column kind, default and allowed, on synthetic data with recognisable values: none of them appears in the
  context by default.
- The allow list: exact match, no match (warning), ambiguous dot names, bad types.
- The prompt actually passed to `llm_fn` from both AI inputs, in the gadget and the module, with and without the
  argument; a forged browser input does not change it.
- Lazy cards (duckdb).

## Left to the builder

Helper names, where the argument is validated, the exact warning texts, and how the setting reaches the server.
