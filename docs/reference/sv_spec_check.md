# Check a table against a dataset specification

Compares a data frame with one dataset of a spec, the way the
`metatools` checks do: spec variables the data lacks (`missing`), data
columns the spec lacks (`extra`), values outside a column's codelist
(`ct`), and whether the spec's keys identify rows (`keys`). Columns with
more than one codelist (value-level codelists) are listed in
`not_checked`.

## Usage

``` r
sv_spec_check(data, spec, dataset)
```

## Arguments

- data:

  A data frame.

- spec:

  A
  [`sv_spec()`](https://lauyeehow1986-hub.github.io/sideview/reference/sv_spec.md),
  a `metacore` object or a path to a spec file.

- dataset:

  The name of a dataset in the spec.

## Value

A list: `dataset`, `missing`, `extra`, `ct` (one entry per column with
bad values: `variable`, `codelist`, `bad_values` (the first 20 distinct
ones, sorted, each cut to 100 characters), `n_bad_values` (how many
distinct bad values there are) and `n_bad_rows`), `not_checked`, `keys`
(`NULL` when the spec has none, else `variables`, `missing`,
`n_dup_rows`) and `n_issues`.

## Examples

``` r
spec <- suppressWarnings(sv_spec(metacore::metacore_example("p21_mock.xlsx")))
sv_spec_check(data.frame(STUDYID = "A", EXTRA = 1), spec, "DM")$extra
#> [1] "EXTRA"
```
