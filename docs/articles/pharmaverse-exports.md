# Exports: dm, pointblank, metacore and Quarto

Besides the `dplyr` pipeline, sideview writes four other kinds of output
from what is on the canvas. Each is plain R code or a document you can
keep, review and run again on the next data cut. The screenshots use the
small synthetic study from the [CDISC
article](https://lauyeehow1986-hub.github.io/sideview/articles/cdisc.md)
(no real patients). The code below is not run when this page is built,
because `dm`, `pointblank`, `metacore` and Quarto are optional.

[`library`](https://rdrr.io/r/base/library.html)`(`[`sideview`](https://lauyeehow1986-hub.github.io/sideview/)`)`` ``spec`` ``<-`` `[`sv_spec`](https://lauyeehow1986-hub.github.io/sideview/reference/sv_spec.md)`(``metacore``::`[`metacore_example`](https://atorus-research.github.io/metacore/reference/metacore_example.html)`(``"p21_mock.xlsx"``)``)`` `[`sideview`](https://lauyeehow1986-hub.github.io/sideview/reference/sideview.md)`(``dm``, ``ae``, ``suppae``, ``adsl``, spec ``=`` ``spec``, code_style ``=`` ``"pharmaverse"``)`

## A data model with `dm`

Every join you draw says which table holds a key and which tables point
to it. The **Data model (dm package)** button in the pipeline bar turns
those joins into `dm` code: a `dm()` call with one table per card, a
primary key for each table that others point to, and a foreign key for
each join. When a key does not hold on the data, for example an AE row
whose subject is not in DM, a comment above the code says so, and the
`dm` package’s `dm_examine_constraints()` will report it too.

![Data model view after joining ae and adsl to dm on USUBJID: the code
adds a primary key to dm and foreign keys from ae and adsl, with a
comment that some ae keys have no row in dm](pharmaverse/datamodel.png)

Data model view after joining ae and adsl to dm on USUBJID: the code
adds a primary key to dm and foreign keys from ae and adsl, with a
comment that some ae keys have no row in dm

It also works the other way: pass a `dm` object to
[`sideview()`](https://lauyeehow1986-hub.github.io/sideview/reference/sideview.md)
and it opens as one card per table, with its keys drawn as dashed lines
you can accept as joins.

## Validation rules with `pointblank`

In the **Inspect** tab, under **Rules**, add a range, an allowed set of
values, a no-missing rule or a unique rule to a column. Each rule shows
at once how many rows fail it now. Here `adsl$AGE` has one value of 999,
so “between 18 and 90” fails on 1 row.

![Inspect tab for adsl AGE: a histogram from 34 to 999, an outlier
check, and two rules, between 18 and 90 (fails now: 1 row) and no
missing values (fails now: 0 rows)](pharmaverse/rules.png)

Inspect tab for adsl AGE: a histogram from 34 to 999, an outlier check,
and two rules, between 18 and 90 (fails now: 1 row) and no missing
values (fails now: 0 rows)

The **Validation rules (pointblank)** button writes the rules, plus the
keys and foreign keys of the canvas, as a `pointblank` script: one agent
per table, every report printed, and one
[`stop()`](https://rdrr.io/r/base/stop.html) at the end if any rule
failed. Run it on each new data cut.

![Validation rules view: a pointblank script with an agent for adsl that
checks AGE between 18 and 90 and AGE not null, then prints each report
and stops if one failed](pharmaverse/pointblank.png)

Validation rules view: a pointblank script with an agent for adsl that
checks AGE between 18 and 90 and AGE not null, then prints each report
and stops if one failed

## A spec check with `metacore`

Pass `spec =` to
[`sideview()`](https://lauyeehow1986-hub.github.io/sideview/reference/sideview.md)
with a Pinnacle 21 or pilot Excel file, a define.xml, a REDCap data
dictionary or a `metacore` object
([`sv_spec()`](https://lauyeehow1986-hub.github.io/sideview/reference/sv_spec.md)
reads all of them;
[`sv_spec_map()`](https://lauyeehow1986-hub.github.io/sideview/reference/sv_spec_map.md)
reads a company template). Each card that matches a dataset in the spec
gets a badge with its number of issues.

![The canvas with a spec: dm shows Spec: 20 issues, ae 29 issues, suppae
3 issues, and adsl Spec: no match because the spec has no
ADSL](pharmaverse/specbadges.png)

The canvas with a spec: dm shows Spec: 20 issues, ae 29 issues, suppae 3
issues, and adsl Spec: no match because the spec has no ADSL

The **Spec check (metacore)** view lists the issues per table: variables
the spec expects but the table lacks, values outside a codelist (here a
`SEX` of `"Mlae"`) and keys that do not identify a row. Below the list
it writes a `metacore` and `metatools` script that repeats the check and
stops once at the end if a check fails.
[`sv_spec_check()`](https://lauyeehow1986-hub.github.io/sideview/reference/sv_spec_check.md)
gives the same result in the console.

![Spec check view: for dm, missing variables and SEX value “Mlae” not in
the codelist; for ae, missing variables; for suppae, QNAM “AESOSP” not
in the codelist; adsl has no dataset in the spec](pharmaverse/spec.png)

Spec check view: for dm, missing variables and SEX value “Mlae” not in
the codelist; for ae, missing variables; for suppae, QNAM “AESOSP” not
in the codelist; adsl has no dataset in the spec

[`sv_spec_check`](https://lauyeehow1986-hub.github.io/sideview/reference/sv_spec_check.md)`(``dm``, ``spec``, dataset ``=`` ``"DM"``)`

In a Shiny module the script stays in R (the proxy’s `spec_code()`) and
is never sent to the browser; a widget shows it only with
`spec_code = TRUE`.

## A Quarto report

**Export report** in the Inspect tab, or
[`sv_report()`](https://lauyeehow1986-hub.github.io/sideview/reference/sv_report.md)
in the console, writes a `.qmd` file that a reviewer can read without
sideview: the steps in plain words, the R code, a line for each join
check and a description of each table. It renders to HTML when Quarto is
found (the `sideview.quarto` option, the `PATH`, or the copy RStudio
carries). No table values are included unless you set `report_rows`, and
`report_hide` hides columns in those rows.

[`sv_report`](https://lauyeehow1986-hub.github.io/sideview/reference/sv_report.md)`(`[`list`](https://rdrr.io/r/base/list.html)`(``ae ``=`` ``ae``, dm ``=`` ``dm``)``,`` `` steps ``=`` ``"ae left join dm on USUBJID"``,`` `` code ``=`` ``'ae %>%\n dplyr::left_join(dm, by = "USUBJID")'``,`` `` joins ``=`` `[`list`](https://rdrr.io/r/base/list.html)`(`[`list`](https://rdrr.io/r/base/list.html)`(``left ``=`` ``"ae"``, right ``=`` ``"dm"``,`` `` by ``=`` `[`list`](https://rdrr.io/r/base/list.html)`(`[`list`](https://rdrr.io/r/base/list.html)`(``left ``=`` ``"USUBJID"``, right ``=`` ``"USUBJID"``)``)``,`` `` type ``=`` ``"left_join"``)``)``,`` `` report_rows ``=`` ``5``, report_hide ``=`` ``"dm.SUBJID"``)`

![The rendered report: a short explanation, the steps, the code, the
join check “ae to dm: m:1, 89% of ae matched, 9 rows” and a table of the
columns of ae with their type, missing and distinct
counts](pharmaverse/report.png)

The rendered report: a short explanation, the steps, the code, the join
check “ae to dm: m:1, 89% of ae matched, 9 rows” and a table of the
columns of ae with their type, missing and distinct counts
