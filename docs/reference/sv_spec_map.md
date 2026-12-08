# Describe where a spec template keeps its variables, codelists and datasets

A company spec is an Excel or CSV template with its own column names. A
map names the columns, so
[`sv_spec_check()`](https://lauyeehow1986-hub.github.io/sideview/reference/sv_spec_check.md)
can read the template without a fixed layout. Every value is a column
name in the template; `sheet` is a sheet name or number (ignored for a
`.csv`).

## Usage

``` r
sv_spec_map(variables, codelists = NULL, datasets = NULL)
```

## Arguments

- variables:

  A list with `sheet`, `dataset`, `variable` (required) and optionally
  `label`, `type`, `codelist`, `key` (key order, a number), and `core`
  (`"Required"` makes a missing value a codelist failure).

- codelists:

  Optional list with `sheet`, `codelist`, `code` (required) and
  optionally `decode`.

- datasets:

  Optional list with `sheet`, `dataset` and optionally `keys` (for
  example `"STUDYID, USUBJID"`) and `label`.

## Value

A `sideview_spec_map` object.

## Examples

``` r
sv_spec_map(
  variables = list(sheet = "Vars", dataset = "Domain", variable = "Var Name",
                   label = "Description", codelist = "CT", key = "Key Order"),
  codelists = list(sheet = "Terms", codelist = "List", code = "Value",
                   decode = "Meaning")
)
#> $variables
#> $variables$sheet
#> [1] "Vars"
#> 
#> $variables$dataset
#> [1] "Domain"
#> 
#> $variables$variable
#> [1] "Var Name"
#> 
#> $variables$label
#> [1] "Description"
#> 
#> $variables$codelist
#> [1] "CT"
#> 
#> $variables$key
#> [1] "Key Order"
#> 
#> 
#> $codelists
#> $codelists$sheet
#> [1] "Terms"
#> 
#> $codelists$codelist
#> [1] "List"
#> 
#> $codelists$code
#> [1] "Value"
#> 
#> $codelists$decode
#> [1] "Meaning"
#> 
#> 
#> $datasets
#> NULL
#> 
#> attr(,"class")
#> [1] "sideview_spec_map"
```
