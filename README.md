# rdomains: Classify website content and look up domain categories

[![CRAN version](https://www.r-pkg.org/badges/version/rdomains)](https://cran.r-project.org/package=rdomains)
[![Total CRAN downloads](https://cranlogs.r-pkg.org/badges/grand-total/rdomains)](https://cran.r-project.org/package=rdomains)
[![R-CMD-check](https://github.com/themains/rdomains/actions/workflows/R-CMD-check.yml/badge.svg)](https://github.com/themains/rdomains/actions/workflows/R-CMD-check.yml)

`rdomains` collects website content and classifies it with
[piedomains](https://github.com/themains/piedomains). It also provides domain-list
lookups, VirusTotal vendor reports, and domain-name inference through OpenAI,
Anthropic, or any LLM provider supported by ellmer. Results retain the original
input, source, labels, and failure reason.

Choose the source by the question you need answered:

| Question | Function | Evidence |
| --- | --- | --- |
| What does this page contain now? | `collect_content()` then `pie_cat()` | Fetched static HTML |
| What did this page contain by a date? | `collect_content(archive_date = ...)` then `pie_cat()` | An archived capture of the requested URL |
| Which lists contain this domain? | `ut1_cat()`, `stevenblack_cat()`, `shalla_cat()`, `dmoz_cat()` | Source-specific memberships |
| Is this a listed university domain? | `uni_cat()` | University directory records |
| What do security vendors report? | `virustotal_cat()` | Vendor labels |
| What category does a name suggest? | `llm_cat()`, `openai_cat()`, `claude_cat()` | Name-only inference; no page fetch |

## Install

The GitHub version requires R 4.5 or newer. See the [release notes](https://github.com/themains/rdomains/releases) for changes since the CRAN version.

```r
install.packages("rdomains")
```

For the GitHub version with automatic Python setup, run

```r
install.packages("remotes")
remotes::install_github("themains/rdomains")
```

List lookups and API adapters do not require Python. For content classification,
install `reticulate`.

```r
install.packages("reticulate")
```

The first classifier call requests Python 3.13 or later and piedomains through
reticulate. To use an existing environment, set
`RETICULATE_PYTHON` before loading Python; that environment must contain
`piedomains>=0.18.1`. Model weights download from Hugging Face on first use. After
one successful model load, `HF_HUB_OFFLINE=1` permits inference from cached weights.
Offline operation also requires saved HTML: collecting a live page needs a network.

If reticulate selects an obsolete virtual environment, run this once in a
fresh R session before using Python. It applies only to that session.

```r
Sys.setenv(RETICULATE_USE_MANAGED_VENV = "yes")
```

## Classify current content

```r
library(rdomains)
results <- pie_cat(c("https://example.com/news", "wikipedia.org"))
results[c("input_id", "input", "category", "confidence", "status", "error_code")]
fetch_report(results)
```

Given domains, `pie_cat()` runs piedomains' own pipeline. It renders each page in
headless Chromium, so JavaScript-built pages have text. It answers cookie and consent
pop-ups, obeys robots.txt, and falls back to an archive.org capture when the live
page is blocked or unusable. Install the browser once in the Python environment:

```r
system2(reticulate::py_exe(), c("-m", "playwright", "install", "chromium"))
```

Captures from archive.org or Common Crawl have `evidence_type = "archived_content"`
and the capture date in `source_last_published`. piedomains settings can be set for one call
by name, for example `pie_cat(domains, archive_fallback = FALSE, crawl_delay = 2)`.
A page that robots.txt forbids is not read unless you pass `obey_robots = FALSE`.
`archive_date = "20200101"` classifies each domain as captured on or before that day.

### Without a browser

```r
pages <- collect_content(c("https://example.com/news", "wikipedia.org"))
results <- pie_cat(pages = pages)
saveRDS(results, "classifications.rds")
```

`collect_content()` fetches static HTML with no browser and no Python. It preserves
URL paths and query strings, follows robots rules, limits response size, and returns
failures as rows. JavaScript-only pages may have too little content. It also checks
every redirect hop against private addresses before following it, which a browser
cannot do, so it is the safer route for a domain list you did not write.

Its archive fallback is off by default. Set `archive_fallback = TRUE` to allow
recovery from a bot block, or `archive_date` to request a capture by date. The
realized timestamp and collection details are retained in each result's `details`
entry. An archive outage is different from a missing capture.

The default model is the pinned 44-label
[`gojiberries/piedomains-text`](https://huggingface.co/gojiberries/piedomains-text)
checkpoint, based on `jhu-clsp/mmBERT-base`. Its model card documents drugs/retail
confusion. Check labels against independent evidence before using them as research
outcomes.

`threshold` controls which alternative probabilities appear in `labels`; it is not
an abstention threshold and always retains the predicted category. Pass `model` to
select another checkpoint explicitly. Results record model identity and revision;
`details` retains extraction settings and the separate fetch outcome.

## Compare sources without losing their meaning

```r
path <- get_ut1_data(outdir = tempdir())
lookup <- ut1_cat(c("example.com", "wikipedia.org"), use_file = path)
lookup$labels
```

Every classifier returns the same 18-column result structure. `status` is `ok`,
`no_match`, or `failed`. `labels` is a list of tibbles containing `category`, `score`,
and `vendor`. Sources may report several labels; `category` stays missing when no
single category was selected. A list membership has no probability, so its score
is missing. `details` retains provider-specific records such as UT1 usage and
university names. Source taxonomies are preserved rather than silently mapped.

Steven Black reports `blocked` for listed hosts and `no_match` otherwise. It does
not infer malware, advertising, or tracking from fragments of the hostname.
Shallalist and DMOZ are historical snapshots from January 2022 and 2015.
Downloaders return the written path and save checksum-bound metadata. Publication
and retrieval dates are separate; an unverified file has unknown dates.

## Use name-only APIs

```r
web_categories()
openai_cat(domains)                                   # batch job, resumable
openai_cat(domains, state_file = "job.json", wait = FALSE)
claude_cat(domains, mode = "parallel", max_active = 5) # answers in seconds
openai_cat("example.com", categories = c("news", "shopping", "other"))

# any provider ellmer supports
llm_cat(domains, ellmer::chat_google_gemini(model = "gemini-2.5-flash"))
llm_cat(domains, ellmer::chat_ollama(model = "llama3.2"), mode = "parallel")
```

The LLM functions run on [ellmer](https://ellmer.tidyverse.org): the reply is
constrained to your category vocabulary through the provider's structured-output API,
transient failures are retried, and repeated hosts are sent once. Set `OPENAI_API_KEY`
or `ANTHROPIC_API_KEY`, or pass `api_key`. Explicit credentials win over environment
variables. Defaults are `gpt-6-luna` and `claude-haiku-5-5`.

The default `mode = "batch"` submits the job to the provider's batch API (OpenAI,
Anthropic, Gemini, Groq): about half the price, results within 24 hours and usually
sooner, and a `state_file` that lets you interrupt and resume. Leave `state_file`
unset and it is derived from the provider, model and prompts under
`rdomains_cache_dir()`, so repeating the call collects the finished job instead of
paying again. Providers without a batch API are refused; use `mode = "parallel"`,
which keeps `max_active` requests in flight under `rpm` requests per minute and
answers in seconds. `"sequential"` sends one request at a time. Failed or
out-of-vocabulary responses retain a structured reason and no category. These
functions infer from the domain name; they do not inspect current content.

## Resume a batch

```r
results <- readRDS("classifications.rds")
pending <- which(results$retryable)
retried <- pie_cat(results$input[pending])
retried$input_id <- results$input_id[pending]
results[pending, ] <- retried
saveRDS(results, "classifications.rds")
```

Reuse the same collection options when retrying. The example uses default live
collection. Empty inputs return typed empty results without downloads or API calls.
For an inference-only retry, pass the saved piedomains results as `pages`; their
`details` retain the original HTML and fetch metadata. For API batches, apply the
same pattern with the original provider, vocabulary, and model, or rely on the
default batch mode: re-running the same call collects a finished batch without paying
twice. Input identifiers are positions within a call; retain
your original identifiers when combining chunks.

Page caching lasts for the session by default. Pass
`cache_dir = rdomains_cache_dir()` to persist pages. Cache hits retain the original
retrieval time. Lookup downloads for Steven Black and universities are cached for
the session; pass `use_file` to reproduce a run from a saved source.

## URL heuristics

`news_url_signals()` returns independent `soft_news` and `hard_news` keyword flags;
it is not a general news detector. It is separate from the classification-result
contract.

## Development

```r
devtools::test()
lintr::lint_package()
devtools::check()
```

Paid API tests require `RDOMAINS_LIVE_API_TESTS=true` and credentials.
`RDOMAINS_TEST_PYTHON` selects an installed piedomains environment for bridge tests.
`RDOMAINS_REAL_MODEL_TESTS=true` enables the pinned-weight parity test. CI tests
R 4.5 with Python 3.13, verifies real-model parity, and repeats it offline.
Documentation is generated from R source; pkgdown uses this README as its homepage.

## License

[MIT](https://opensource.org/license/mit).
