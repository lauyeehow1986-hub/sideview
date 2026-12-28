## R CMD check results

0 errors | 0 warnings | 2 notes

* This is an update from 0.12.0 to 0.18.0.
* It fixes the "noLD" additional issue of 0.12.0. The fault was in a test, not
  in the package: R without long double reads the literal 2.9999999999999996 as
  3, so the test's input was not the number it was meant to be. The tests that
  need such numbers now compute them or write them in hexadecimal.

Both notes appear on the local Windows check only:

* A directory `'NULL'` in the check directory. R CMD check sets
  `R_LIBS_USER='NULL'` (with the quotes), and R 4.5 on Windows creates a missing
  `R_LIBS_USER` folder at startup, so `Rscript --vanilla -e 1` makes the same
  folder with that setting. The package does not create it.
* "unable to verify current time": the check machine could not reach the time
  server.

## Test environments

* local Windows 11, R 4.5.2: `R CMD check --as-cran`
* win-builder, both `Status: OK`: R 4.6.2 and R-devel (2026-12-27 r91164)
* GitHub Actions, `R CMD check --no-manual --as-cran`, all `Status: OK`:
    * Ubuntu: R-devel (2026-12-27 r91164), R 4.6.2, R 4.5.3 (oldrel-1)
    * macOS: R 4.6.2
    * Windows: R 4.6.2
    * R-devel without long double (r-hub's `nold` container, 2026-12-26 r91163)

## Notes for the reviewer

* The package is interactive by design (a 'shiny' gadget and an 'htmlwidgets'
  widget). Examples that would open a viewer are wrapped in `if (interactive())`;
  the rest run, and any files they write go to `tempfile()`.
* Files are written only when the user asks for it: the toolbar's Save and
  Export buttons, or the `file` argument of `sv_save_state()`,
  `sv_codebook()` and `sv_report()`. `sv_report(render = TRUE)` calls
  'Quarto' only when it is installed; otherwise it writes the `.qmd` and says so.
* The optional LLM assistant makes network calls only when the user sends a
  prompt, and by default it sends column names and types but no table values
  (`ai_values`). Tests mock every request, and tests that need a browser,
  'Node.js', 'Quarto' or network access are skipped on CRAN.
* To keep the check short, the slowest tests (most 'arrow' and 'duckdb'
  comparisons and ten whole files) are skipped on CRAN. The package's CI runs
  them on Linux, macOS and Windows and fails if any of them is skipped.
