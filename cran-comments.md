## Test environments

* local macOS arm64, R 4.6.0: `devtools::check(cran = TRUE, remote = TRUE, manual = TRUE)`
  with `R_DEFAULT_INTERNET_TIMEOUT=600`
* win-builder (R-devel)
* GitHub Actions: Ubuntu release/devel/oldrel-1, macOS release, Windows release,
  plus R 4.5 + Python 3.12 integration and cached offline model inference

## R CMD check results

0 errors | 0 warnings | 0 notes

`urlchecker::url_check()` passed (18 URLs OK). `lintr::lint_package()` reported 0 lints.
Paid-provider LLM tests use local webfakes mocks (skipped on CRAN) or ellmer mocks;
live API calls require `RDOMAINS_LIVE_API_TESTS=true`.

## Changes

This release moves LLM domain classification (`openai_cat()`, `claude_cat()`, and new
`llm_cat()`) onto `ellmer (>= 0.5.0)` with structured outputs and provider batch mode
as the default, removes the uncalibrated 2017 `adult_name_probability()` keyword model
and bundled `glm_shalla` data, adds registrable-domain fallback for list lookups, skips
UT1 archive symlink aliases in `get_ut1_data()`, hardens HTML byte parsing, multi-answer
DNS private-address checks, page caching, and boundary input validation. See `NEWS.md`
for full details.

## Reverse dependencies

`tools::package_dependencies("rdomains", db = tools::CRAN_package_db(), which = "all", reverse = TRUE)`
returned `character(0)` (no reverse dependencies on CRAN).

## Other notes

Network examples use `\dontrun{}`; network and local HTTP server (`webfakes`) tests call
`skip_on_cran()`. File writes stay inside `tempdir()` unless the caller opts into a
persistent path or invokes `llm_cat()` in default batch mode (which stores small JSON
state files under `tools::R_user_dir("rdomains", "cache")`; tests isolate
`R_USER_CACHE_DIR` to a temporary directory).
