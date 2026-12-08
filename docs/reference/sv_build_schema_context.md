# Build a Privacy-Safe Schema Context from Sideview Cards

Summarizes sideview cards for a language model: table and column names,
types, column labels, dimensions, the CDISC domain line and, per column,
counts of missing and distinct values (and TRUE/FALSE counts for logical
columns). No table value is included unless `ai_values` allows its
column: then numbers and dates give their range, and text and factors
give sample values. Non-tabular widget cards and NULL data are handled
safely.

## Usage

``` r
sv_build_schema_context(cards, max_categories = 5L, ai_values = FALSE)
```

## Arguments

- cards:

  A `sideview_card`, a list of `sideview_card`s, or tabular data.

- max_categories:

  Maximum sample unique categories to report for an allowed categorical
  column. Default is 5.

- ai_values:

  Which columns may send values: `FALSE` or `NULL` (default) none,
  `TRUE` all, or a character vector of `"<card name>.<column>"`, e.g.
  `c("dm.SEX", "ae.AESEV")`. Matching is exact, including case. An entry
  that matches no column, or more than one, allows nothing and warns.

## Value

A character string containing the schema summary.
