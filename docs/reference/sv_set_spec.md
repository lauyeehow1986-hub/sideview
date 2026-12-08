# Set or clear the spec of a module canvas

Checks the cards of a canvas started with
[`sideviewServer()`](https://lauyeehow1986-hub.github.io/sideview/reference/sideviewUI.md)
against a new spec, as `sideviewServer(spec =)` does: the findings go to
the canvas and the check script to `proxy$spec_code()`. The spec is read
in R, never taken from the browser.

## Usage

``` r
sv_set_spec(proxy, spec)
```

## Arguments

- proxy:

  A `sideview_proxy` from
  [`sideviewServer()`](https://lauyeehow1986-hub.github.io/sideview/reference/sideviewUI.md)
  or
  [`sideviewProxy()`](https://lauyeehow1986-hub.github.io/sideview/reference/sideviewProxy.md).

- spec:

  A path to a spec file, a `metacore` object or an
  [`sv_spec()`](https://lauyeehow1986-hub.github.io/sideview/reference/sv_spec.md);
  `NULL` clears the spec (the badges go and `spec_code()` becomes `""`).
  A spec that can't be read is shown as an error toast on the canvas,
  and the spec it had stays.

## Value

`proxy`, invisibly.

## See also

[`sideviewServer()`](https://lauyeehow1986-hub.github.io/sideview/reference/sideviewUI.md),
[`sv_spec()`](https://lauyeehow1986-hub.github.io/sideview/reference/sv_spec.md)

## Examples

``` r
if (interactive()) {
  # px <- sideviewProxy("review")
  # sv_set_spec(px, sv_spec("define.xml")); sv_set_spec(px, NULL)
}
```
