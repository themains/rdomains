## Test environments

* local macOS arm64, R 4.6.0: `devtools::check(cran = TRUE, remote = TRUE, manual = TRUE)`
  with `R_DEFAULT_INTERNET_TIMEOUT=600`
* win-builder (R-devel, 2026-12-18 r91115 ucrt): Status OK
* GitHub Actions: Ubuntu release/devel/oldrel-1, macOS release, Windows release,
  plus R 4.5 + Python 3.13 integration and cached offline model inference

## R CMD check results

0 errors | 0 warnings | 0 notes

`urlchecker::url_check()` passed (19 URLs OK). `lintr::lint_package()` reported 0 lints.
Paid-provider LLM tests use local webfakes mocks (skipped on CRAN) or ellmer mocks;
live API calls require `RDOMAINS_LIVE_API_TESTS=true`.

## Changes

0.7.0 was published on 2026-12-06. This update follows soon after because `pie_cat()`
in 0.7.0 fails with every current release of the Python package it calls, and because
one page in an undeclared non-UTF-8 charset stopped a whole `collect_content()` batch.
It also corrects how robots.txt is read, so that pages it forbids are not fetched and
pages it allows are not refused. See `NEWS.md` for full details.

## Reverse dependencies

`tools::package_dependencies("rdomains", db = tools::CRAN_package_db(), which = "all", reverse = TRUE)`
returned `character(0)` (no reverse dependencies on CRAN).

## Other notes

Network examples use `\dontrun{}`; network and local HTTP server (`webfakes`) tests call
`skip_on_cran()`. File writes stay inside `tempdir()` unless the caller opts into a
persistent path or invokes `llm_cat()` in default batch mode (which stores small JSON
state files under `tools::R_user_dir("rdomains", "cache")`; tests isolate
`R_USER_CACHE_DIR` to a temporary directory).
