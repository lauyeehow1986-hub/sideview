# Suggest Foreign Key Mappings Across Canvas Cards

Evaluates pairwise heuristic column relationships across loaded
`sideview_card` objects or tabular data structures, computing a 3-part
composite confidence score based on name similarity (40%), data type
compatibility (20%), and Jaccard value overlap (40%).

## Usage

``` r
sv_suggest_mappings(cards, ..., min_confidence = 0.6, cdisc = "auto")
```

## Arguments

- cards:

  A list of `sideview_card` objects or tabular data frames, or a `dm`
  object (the dm package). Alternatively, individual cards, tables or
  `dm` objects can be passed via `...`. A `dm` is read as one table per
  table it holds, and its foreign keys are suggested: one row per key
  column pair, with the child table on the left, confidence 1. These
  rows come first, are never filtered by `min_confidence` or turned off
  by `cdisc`, and are kept when a table has no rows. Two tables with
  such a key get no CDISC or heuristic row. A foreign key from a table
  to itself, to a table that was not passed, or with a column its tables
  do not have, gives no row and leaves the other suggestions for those
  tables. When a `dm` is passed, table names must be unique across all
  the tables. The reason names a `dm` passed as `cards` by the
  expression given (such as its name); otherwise it says "in the dm".

- ...:

  Additional cards or tables passed as positional arguments.

- min_confidence:

  Minimum confidence threshold (numeric between 0 and 1) for returned
  suggestions (default `0.6`).

- cdisc:

  `"auto"` (default) or anything but `FALSE` to suggest the CDISC join
  keys (see
  [`sv_cdisc_join_keys()`](https://lauyeehow1986-hub.github.io/sideview/reference/sv_cdisc_join_keys.md))
  for pairs of tagged tables; `FALSE` keeps the heuristic suggestions
  only. Rule rows have confidence 1, come first and are never filtered
  by `min_confidence`. A pair of CDISC tables that can take part
  (tagged, with `USUBJID`) but has no rule gets no heuristic rows
  either.

## Value

A `data.frame` with columns:

- `from_table`:

  Source table or card name.

- `from_col`:

  Source column name.

- `to_table`:

  Destination table or card name.

- `to_col`:

  Destination column name.

- `confidence`:

  Composite confidence score in `[0, 1]`.

- `reason`:

  Human-readable justification describing similarity components.

- `group`:

  `NA` for heuristic rows; `"cdisc:<from>~<to>"` for the rows of one
  CDISC key (the columns of one join); `"dm:<child>~<parent>#<k>"` for
  the rows of one foreign key of a `dm`, where `k` numbers the foreign
  keys between the same two tables, in either direction.

- `kind`:

  `NA` for heuristic rows; `"trace"`, `"subject"` or `"visit"`; `"supp"`
  for a SUPP– merge; `"dm"` for a foreign key of a `dm`.

## Examples

``` r
df1 <- data.frame(patient_id = 1:5, age = c(20, 30, 40, 50, 60))
df2 <- data.frame(patient_id = 3:7, score = c(10, 20, 30, 40, 50))
sv_suggest_mappings(list(patients = df1, visits = df2))
#> 1 suggested join.
#> patients.patient_id to visits.patient_id, confidence 0.77: Exact name match with ID suffix; identical types; 43% value overlap.
```
