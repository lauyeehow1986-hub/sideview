## R CMD check results

0 errors | 0 warnings | 1 note

* This is an update from 0.3.0 to 0.12.0.

The note appears on the local Windows check only: it lists a directory `'NULL'`
in the check directory. R CMD check sets `R_LIBS_USER='NULL'` (with the quotes),
and R 4.5 on Windows creates a missing `R_LIBS_USER` folder at startup, so
`Rscript --vanilla -e 1` makes the same folder with that setting. The package
does not create it.

## Test environments

* local Windows 11, R 4.5.2: `R CMD check --as-cran`
* win-builder, both `Status: OK`: R 4.6.2 and R-devel (2026-11-17 r90926)
* GitHub Actions, `R CMD check --no-manual --as-cran`, all `Status: OK`:
    * Ubuntu: R-devel (2026-11-28 r91005), R 4.6.2, R 4.5.3
    * macOS: R 4.6.2
    * Windows: R 4.6.2

## Notes for the reviewer

* The package now declares `R (>= 4.1.0)` because it uses the native pipe.
* The package is interactive by design (a 'shiny' gadget and an 'htmlwidgets'
  widget). Examples that would open a viewer are wrapped in `if (interactive())`;
  the rest run, and any files they write go to `tempfile()`.
* Files are written only when the user asks for it: the toolbar's Save and
  Export buttons, or the `file` argument of `sv_save_state()` and
  `sv_codebook()`.
* The optional LLM assistant makes network calls only when the user sends a
  prompt. Tests mock every request, and tests that need a browser, 'Node.js'
  or network access are skipped on CRAN.
* To keep the check short, the slower tests that compare 'arrow' and 'duckdb'
  results with data frame results are also skipped on CRAN. The package's CI
  runs them.
