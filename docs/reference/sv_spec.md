# Read a dataset specification for a spec check

Reads a spec into a `sideview_spec` that
[`sideview()`](https://lauyeehow1986-hub.github.io/sideview/reference/sideview.md)
and friends can check tables against. The layout is detected from the
file: a `.xml` is a define.xml, a REDCap data dictionary (`.csv`,
`.xlsx`) is spotted by its header, any other `.xlsx`/`.xls` is read as a
Pinnacle 21 spec. A company template needs a map from
[`sv_spec_map()`](https://lauyeehow1986-hub.github.io/sideview/reference/sv_spec_map.md).
A `metacore` object is accepted as is.

## Usage

``` r
sv_spec(
  x,
  layout = c("auto", "p21", "define", "redcap", "map"),
  map = NULL,
  match = NULL,
  values = c("raw", "label"),
  forms = c("single", "separate"),
  dataset = "REDCAP",
  keys = NULL
)
```

## Arguments

- x:

  A path to a spec file, a `metacore` object, or a `sideview_spec`
  (returned as is; a `match` given here replaces its `match`).

- layout:

  `"auto"` (default), `"p21"`, `"define"`, `"redcap"` or `"map"`.

- map:

  A
  [`sv_spec_map()`](https://lauyeehow1986-hub.github.io/sideview/reference/sv_spec_map.md)
  for a company template.

- match:

  Optional named character vector tying cards to spec datasets, for
  example `c(my_card = "ADSL")`.

- values:

  For REDCap: `"raw"` keeps the stored codes (`1`, `2`), `"label"` the
  choice labels.

- forms:

  For REDCap: `"single"` makes one dataset, `"separate"` one per form.

- dataset:

  For REDCap with `forms = "single"`: the dataset name.

- keys:

  For REDCap: variables that identify a row (for example
  `c("record_id", "redcap_event_name")`).

## Value

A `sideview_spec` object.

## Examples

``` r
spec <- sv_spec(metacore::metacore_example("p21_mock.xlsx"))
#> Warning: The following word in value_spec$origin is not allowed:
#> ℹ edt
#> Warning: `core` from the `ds_vars` table only contains missing values.
#> Warning: `supp_flag` from the `ds_vars` table only contains missing values.
#> Warning: The following derivations are never used:
#> ℹ SUPPAE.QVAL SUPPDM.QVAL
#> Warning: The following codelists are never used:
#> ℹ DRUG DICTIONARY MEDICAL HISTORY DICTIONARY
spec$label
#> [1] "p21_mock.xlsx (P21)"
```
