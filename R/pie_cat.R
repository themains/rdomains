#' Classify domains with piedomains
#'
#' Given `domains`, runs piedomains' own pipeline: it fetches each homepage in headless
#' Chromium, answers cookie and consent pop-ups, obeys robots.txt, falls back to an
#' archive.org capture when the live page is blocked or unusable, and classifies the
#' page's title, description and text. Given `pages` from [collect_content()], it
#' classifies their saved HTML instead, so no browser is needed. The Python package must
#' be version 0.18.1 or newer. This uses its text classifier, not its image or fusion models.
#'
#' The two routes fetch differently. piedomains renders JavaScript and falls back to the
#' archive by default (captures up to `archive_max_age_days` old, 365 by default), so
#' it labels pages [collect_content()] reports as blocked or thin; every archived row
#' has `evidence_type = "archived_content"` and the capture date in `source_last_published`.
#' This includes Common Crawl captures returned by versions of piedomains that support them.
#'
#' @section Untrusted domain lists:
#' piedomains refuses a domain that resolves to a private, loopback or link-local
#' address, and checks every request the page makes. It cannot check a server-side
#' redirect: Chromium follows those internally, so a redirect to an internal address
#' still sends one request there, though nothing from it is read. [collect_content()]
#' re-checks every redirect hop before following it, so for a list you did not write,
#' fetch with it and classify with `pie_cat(pages = ...)`.
#'
#' A current fetch does not guarantee a correct current label. The shipped checkpoint
#' has known retail/drugs confusion; see its model card. Archive and cached content retain
#' their collection dates. `details` preserves the page and its `fetch_*` collection outcomes
#' separately from
#' the terminal classification `status`, `stage`, `error_code` and `retryable` columns.
#'
#' @section Setup:
#' Install `reticulate` to use the text model. The first call that needs Python
#' requests Python 3.13 or later and `piedomains` 0.18.1 or later.
#' Set `RETICULATE_PYTHON` to select an existing Python environment. The `domains` route
#' also needs piedomains' browser, installed once per Playwright version with
#' `python -m playwright install chromium` in that environment; without it rows fail with
#' `browser_missing`.
#' Model weights download from Hugging Face on first use. The Python package pins its
#' default checkpoint; `PIEDOMAINS_TEXT_MODEL` can select another checkpoint or local path.
#' Results report the resolved model, revision when available, Python package version,
#' extractor, cleaning mode and calibration temperature.
#'
#' @param domains Character vector of domains or URLs, fetched and classified by
#'   piedomains. Supply either `domains` or `pages`.
#' @param pages Data frame from [collect_content()], including its retained `html` column, or
#' previous piedomains results.
#'   Previously extracted text alone is insufficient to reproduce model preprocessing.
#'   Failed fetches are retained. Failed inference can be retried on the same pages.
#' @param threshold Finite probability in `[0,1]`. Include every category at or above this
#'   value from the full model distribution, always retaining the predicted category.
#' @param model Optional Hugging Face model ID or local checkpoint directory. Overrides
#'   `PIEDOMAINS_TEXT_MODEL` for this call. The pinned default model is reused within a session.
#' @param archive_date With `domains`, classify each domain as archive.org captured it on
#'   or before this date (`"YYYYMMDD"`) instead of live.
#' @param cache_dir With `domains`, where piedomains caches fetched pages. Defaults to a
#'   directory under [tempdir()].
#' @param ... With `domains`, piedomains settings for this call only, by name, for
#'   example an archive fallback switched off or a two-second crawl delay; see piedomains'
#'   `config.py` for all of them. Pages that robots.txt forbids are not read unless
#'   `obey_robots = FALSE`. Each is restored afterwards. Not allowed with `pages`.
#' @return A tibble following [classification_results]. Source-specific data are
#'   retained in `details`; all source labels are retained in `labels`.
#'
#' @export
#' @examples \dontrun{
#' pie_cat(c("cnn.com", "wikipedia.org"))
#' pie_cat(c("cnn.com"), archive_fallback = FALSE)
#'
#' # Without a browser: classify pages fetched by rdomains itself
#' pages <- collect_content(c("cnn.com", "wikipedia.org"))
#' pie_cat(pages = pages)
#' }
pie_cat <- function(domains = NULL, pages = NULL, threshold = 0.10, model = NULL,
                    archive_date = NULL, cache_dir = NULL, ...) {
  validate_number(threshold, "threshold", upper = 1)
  if (!is.null(model)) {
    validate_model(model)
  }
  if (is.null(pages)) {
    validate_domains(domains)
    if (!is.null(archive_date)) {
      validate_archive_date(archive_date)
      today <- max(Sys.Date(), as.Date(Sys.time(), tz = "UTC"))
      if (archive_date < "20000101" || archive_date > format(today, "%Y%m%d")) {
        cli_abort("{.arg archive_date} must be between 20000101 and today.")
      }
    }
    if (!is.null(cache_dir)) {
      assert_character(cache_dir, len = 1, any.missing = FALSE, min.chars = 1)
    }
    rows <- pie_run(domains, threshold, model, archive_date, cache_dir, list(...))
  } else {
    if (!is.null(domains)) cli_abort("Supply either {.arg domains} or {.arg pages}, not both.")
    if (!is.null(archive_date) || !is.null(cache_dir) || ...length()) {
      cli_abort(
        "{.arg archive_date}, {.arg cache_dir} and settings apply only with {.arg domains}."
      )
    }
    if (is.data.frame(pages) && "provider" %in% names(pages)) {
      if (!all(pages$provider == "piedomains")) {
        cli_abort("Only piedomains results can be retried as pages.")
      }
      has_html <- vapply(pages$details, function(d) "html" %in% names(d), logical(1))
      if (nrow(pages) && !all(has_html)) {
        cli_abort(
          "Results from {.code pie_cat(domains)} have no saved HTML; pass the domains again."
        )
      }
      input_id <- pages$input_id
      pages <- if (nrow(pages)) bind_rows(pages$details) else fetch_row("", "", Sys.time())[FALSE, ]
      pages$input_id <- input_id
    }
    rows <- infer_pages(pages, threshold, model = model)
  }
  input <- rows$input %||% rows$domain_name
  result <- classification_result(input, "piedomains", "page_content")
  for (i in seq_len(nrow(rows))) {
    scores <- rows$pie_categories[[i]]
    result <- set_result_labels(result, i, label_table(scores$category, scores$probability))
    if (identical(rows$label_source[i], "heuristic")) {
      result <- set_result_labels(result, i, label_table(rows$pie_category[i]))
      result$evidence_type[i] <- "page_state"
    } else if (rows$source[i] %in% pie_archive_sources) {
      result$evidence_type[i] <- "archived_content"
    }
  }
  result$category <- rows$pie_category
  result$confidence <- rows$pie_confidence
  outcome_columns <- c(
    "status", "stage", "error_code", "retryable", "http_status", "source_last_published"
  )
  for (name in outcome_columns) {
    if (name %in% names(rows)) result[[name]] <- rows[[name]]
  }
  result$model_id <- rows$model_repo
  result$model_revision <- rows$model_revision
  if ("input_id" %in% names(rows)) result$input_id <- rows$input_id
  if ("fetched_at" %in% names(rows)) {
    result$source_fetched_at <- format(rows$fetched_at, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
  }
  result$details <- lapply(seq_len(nrow(rows)), function(i) rows[i, , drop = FALSE])
  result
}

#' Classify and retain acquired-page metadata
#' @keywords internal
#' @noRd
infer_pages <- function(pages, threshold = 0.10, model = NULL) {
  needed <- c("domain_name", "html", "page_state", "status", "stage", "error_code", "retryable")
  if (!is.data.frame(pages) || !all(needed %in% names(pages))) {
    cli_abort("{.arg pages} must contain the HTML and outcome columns from {.fn collect_content}.")
  }
  for (name in setdiff(needed, "retryable")) {
    assert_character(pages[[name]],
      any.missing = name %in% c("html", "page_state", "error_code"),
      .var.name = paste0("pages$", name)
    )
  }
  assert_logical(pages$retryable, any.missing = FALSE)
  if (any(!pages$status %in% c("ok", "failed"))) cli_abort("Unknown {.arg pages$status}.")
  for (name in c("status", "stage", "error_code", "retryable")) {
    saved <- paste0("fetch_", name)
    if (!saved %in% names(pages)) pages[[saved]] <- pages[[name]]
    pages[[name]] <- pages[[saved]]
  }
  n <- nrow(pages)
  for (name in c(
    "pie_category", "label_source", "model_repo", "model_revision",
    "piedomains_version", "model_extractor", "model_cleaning", "inference_error"
  )) {
    pages[[name]] <- rep(NA_character_, n)
  }
  pages$pie_confidence <- pages$model_temperature <- rep(NA_real_, n)
  pages$pie_categories <- replicate(n, tibble(category = character(), probability = numeric()),
    simplify = FALSE
  )
  eligible <- pages$fetch_status == "ok"
  heuristic <- eligible & pages$page_state %in% c("parked", "unavailable")
  pages$pie_category[heuristic] <- pages$page_state[heuristic]
  pages$label_source[heuristic] <- "heuristic"
  pages$stage[heuristic] <- "infer"
  send <- which(eligible & !heuristic)
  if (!length(send)) {
    return(pages)
  }
  missing <- send[is.na(pages$html[send]) | !nzchar(pages$html[send])]
  if (length(missing)) {
    pages$status[missing] <- "failed"
    pages$stage[missing] <- "process"
    pages$error_code[missing] <- "missing_input_path"
    pages$retryable[missing] <- FALSE
    pages$inference_error[missing] <- "Raw HTML is missing; fetch the page again."
    send <- setdiff(send, missing)
  }
  if (!length(send)) {
    return(pages)
  }
  classifier <- tryCatch(pie_backend(model = model), error = function(e) e)
  load_failed <- inherits(classifier, "condition")
  scored <- if (load_failed) {
    classifier
  } else {
    tryCatch(classifier(pages$domain_name[send], pages$html[send], threshold),
      error = function(e) e
    )
  }
  if (inherits(scored, "condition")) {
    cli_warn(c("piedomains classification failed.", "x" = conditionMessage(scored)))
    pages$status[send] <- "failed"
    pages$stage[send] <- "infer"
    pages$error_code[send] <- if (load_failed) "model_load_error" else "model_error"
    pages$retryable[send] <- FALSE
    pages$inference_error[send] <- conditionMessage(scored)
    return(pages)
  }
  if (length(scored$category) != length(send)) {
    cli_abort("piedomains returned a different number of rows than requested.")
  }
  pages$pie_category[send] <- scored$category
  pages$pie_confidence[send] <- scored$confidence
  pages$pie_categories[send] <- scored$categories
  pages$status[send] <- ifelse(is.na(scored$category), "failed", "ok")
  pages$stage[send] <- scored$stage
  pages$error_code[send] <- scored$error_code
  pages$retryable[send] <- vapply(scored$error_code, is_retryable, logical(1))
  pages$inference_error[send] <- scored$error
  pages$label_source[send[!is.na(scored$category)]] <- "model"
  for (name in names(scored$metadata)) pages[[name]][send] <- scored$metadata[[name]]
  pages
}

#' Construct the Python bridge in the selected environment
#' @keywords internal
#' @noRd
pie_backend <- function(model = NULL) {
  py <- pie_python()
  version <- py$version
  text_mod <- py$text
  config <- py$config$get_config()
  restore <- pie_configure(py$config, list(), model)
  on.exit(restore(), add = TRUE)
  resolved <- text_mod$resolve_text_model()
  source <- resolved[[1]]
  pinned <- resolved[[2]]
  key <- hash(list(
    version, source, pinned, config$text_max_length, config$extractor, config$text_cleaning
  ))
  cached <- .rdomains_env$pie_model
  classifier <- if (identical(source, text_mod$DEFAULT_TEXT_MODEL) &&
                      identical(cached$key, key)) {
    cached$classifier
  } else {
    NULL
  }
  if (is.null(classifier)) {
    model_dir <- tempfile("rdomains-model-")
    dir.create(model_dir)
    classifier <- text_mod$TextClassifier(cache_dir = model_dir)
    classifier$load_models()
    if (identical(source, text_mod$DEFAULT_TEXT_MODEL)) {
      .rdomains_env$pie_model <- list(key = key, classifier = classifier)
    }
  }
  function(domains, html, threshold) {
    dir <- tempfile("rdomains-pie-")
    dir.create(dir)
    on.exit(unlink(dir, recursive = TRUE), add = TRUE)
    paths <- lapply(seq_along(domains), function(i) {
      path <- file.path(dir, paste0(i, ".html"))
      writeLines(enc2utf8(html[i]), path, useBytes = TRUE)
      list(domain = domains[i], text_path = path)
    })
    out <- classifier$classify_from_paths(paths)
    model_config <- classifier$`_model`$config
    # The revision piedomains pinned (the published model's tested commit), else the
    # one the loaded checkpoint reports.
    revision <- pinned %||% if (reticulate::py_has_attr(model_config, "_commit_hash")) {
      model_config$`_commit_hash` %||% NA_character_
    } else {
      NA_character_
    }
    pie_tidy(out, threshold, list(
      model_repo = source, model_revision = revision, piedomains_version = version,
      model_extractor = config$extractor, model_cleaning = config$text_cleaning,
      model_temperature = classifier$`_temperature`
    ))
  }
}

#' Keep predictions and errors aligned with their original rows
#' @keywords internal
#' @noRd
pie_tidy <- function(out, threshold, metadata) {
  rows <- if (!is.null(out$results)) out$results else out
  parsed <- lapply(rows, function(row) {
    category <- row$category %||% NA_character_
    confidence <- row$confidence %||% NA_real_
    scores <- unlist(row$raw_predictions, use.names = TRUE)
    valid <- length(category) == 1L && !is.na(category) && nzchar(category) &&
      length(confidence) == 1L && is.finite(confidence) && confidence >= 0 && confidence <= 1 &&
      is.numeric(scores) && length(scores) > 0 && all(is.finite(scores)) &&
      all(scores >= 0 & scores <= 1) && category %in% names(scores)
    if (!valid) {
      code <- row$error_code %||% "model_error"
      if (!code %in% RD_ERROR_CODES$code) code <- "model_error"
      return(list(
        category = NA_character_, confidence = NA_real_,
        categories = tibble(category = character(), probability = numeric()),
        error_code = code, stage = row$stage %||% "infer",
        error = row$error %||% "The model returned no valid classification."
      ))
    }
    scores <- sort(scores, decreasing = TRUE)
    keep <- scores >= threshold | names(scores) == category
    list(
      category = category, confidence = confidence,
      categories = tibble(category = names(scores)[keep], probability = unname(scores[keep])),
      error_code = NA_character_, stage = "infer", error = NA_character_
    )
  })
  list(
    category = vapply(parsed, `[[`, character(1), "category"),
    confidence = vapply(parsed, `[[`, numeric(1), "confidence"),
    categories = lapply(parsed, `[[`, "categories"),
    error_code = vapply(parsed, `[[`, character(1), "error_code"),
    stage = vapply(parsed, `[[`, character(1), "stage"),
    error = vapply(parsed, `[[`, character(1), "error"), metadata = metadata
  )
}

#' The selected Python environment's piedomains modules
#' @keywords internal
#' @noRd
pie_python <- function() {
  if (!requireNamespace("reticulate", quietly = TRUE)) {
    cli_abort("Install {.pkg reticulate} to use the piedomains classifier.")
  }
  # Other rdomains lookups should never provision the Python model stack.
  packages <- reticulate::py_require()$packages
  pinned <- any(grepl("^piedomains($|[^[:alnum:]_.-])", packages, ignore.case = TRUE))
  reticulate::py_require(
    packages = if (pinned) NULL else "piedomains>=0.18.1",
    python_version = ">=3.13"
  )
  if (!reticulate::py_module_available("piedomains")) {
    cli_abort(c(
      "Python could not import {.pkg piedomains}.",
      "i" = "Install piedomains >= 0.18.1 in the selected environment or restart R
             and let reticulate manage Python."
    ))
  }
  version <- reticulate::import("importlib.metadata")$version("piedomains")
  if (utils::compareVersion(version, "0.18.1") < 0) {
    cli_abort("piedomains >= 0.18.1 is required; the selected environment has {version}.")
  }
  list(
    version = version,
    text = reticulate::import("piedomains.classify.text"),
    config = reticulate::import("piedomains.config"),
    api = reticulate::import("piedomains.api")
  )
}

#' Apply piedomains settings and a model choice for one call
#'
#' piedomains reads its environment variables once, when its settings are first
#' created, so a choice made from R goes through `configure()`. The returned function
#' puts every changed setting back.
#' @keywords internal
#' @noRd
pie_configure <- function(config_mod, settings, model = NULL) {
  if (length(settings) && (is.null(names(settings)) || any(!nzchar(names(settings))))) {
    cli_abort("piedomains settings must be named, for example {.code crawl_delay = 2}.")
  }
  known <- names(reticulate::py_to_r(config_mod$Config$model_fields))
  unknown <- setdiff(names(settings), known)
  if (length(unknown)) cli_abort("Not a piedomains setting: {.val {unknown}}.")
  if ("text_model" %in% names(settings)) cli_abort("Use {.arg model} to choose the text model.")
  selected <- model %||% Sys.getenv("PIEDOMAINS_TEXT_MODEL", unset = NA_character_)
  settings$text_model <- if (is.na(selected)) "" else selected
  config <- config_mod$get_config()
  # Kept as Python objects: through R, a one-element list comes back as a string, and
  # configure() would then refuse to restore anything.
  previous <- lapply(names(settings), function(name) reticulate::py_get_attr(config, name))
  names(previous) <- names(settings)
  do.call(config_mod$configure, settings)
  function() do.call(config_mod$configure, previous)
}

pie_archive_sources <- c("archive", "commoncrawl")

#' Fetch and classify domains with piedomains' own pipeline
#' @keywords internal
#' @noRd
pie_run <- function(domains, threshold, model, as_of, cache_dir, settings) {
  if (!length(domains)) {
    return(infer_pages(fetch_row("", "", Sys.time())[FALSE, ], threshold))
  }
  py <- pie_python()
  restore <- pie_configure(py$config, settings, model)
  on.exit(restore(), add = TRUE)
  config <- py$config$get_config()
  resolved <- py$text$resolve_text_model()
  metadata <- list(
    model_repo = resolved[[1]], model_revision = resolved[[2]] %||% NA_character_,
    piedomains_version = py$version, model_extractor = config$extractor,
    model_cleaning = config$text_cleaning, model_temperature = NA_real_
  )
  cache_dir <- cache_dir %||% file.path(tempdir(), "rdomains-piedomains")
  out <- tryCatch(
    py$api$DomainClassifier(cache_dir = cache_dir)$classify_by_text(
      as.list(unname(domains)), archive_date = as_of
    ),
    error = function(e) e
  )
  n <- length(domains)
  if (inherits(out, "condition")) {
    cli_warn(c("piedomains classification failed.", "x" = conditionMessage(out)))
    failed <- list(error_code = "model_error", stage = "infer", error = conditionMessage(out))
    py_rows <- replicate(n, failed, simplify = FALSE)
  } else {
    py_rows <- out$results
  }
  if (length(py_rows) != n) {
    cli_abort("piedomains returned a different number of rows than requested.")
  }
  scored <- pie_tidy(py_rows, threshold, metadata)
  field <- function(name, missing) {
    vapply(py_rows, function(row) {
      value <- row[[name]]
      if (is.null(value) || length(value) != 1L) missing else value
    }, missing)
  }
  collected <- field("date_time_collected", NA_character_)
  source <- field("source", NA_character_)
  snapshot <- field("snapshot_timestamp", NA_character_)
  rows <- tibble(
    input_id = seq_len(n), input = unname(domains), domain_name = clean_domains(domains),
    status = ifelse(is.na(scored$category), "failed", "ok"),
    stage = scored$stage, error_code = scored$error_code,
    retryable = !is.na(scored$error_code) & field("retryable", FALSE),
    http_status = NA_integer_,
    source = source, snapshot_timestamp = snapshot,
    source_last_published = ifelse(
      source %in% pie_archive_sources, vapply(snapshot, archive_date, character(1)), NA_character_
    ),
    fetched_at = as.POSIXct(substr(collected, 1, 19), format = "%Y-%m-%dT%H:%M:%S", tz = "UTC"),
    pie_category = scored$category, pie_confidence = scored$confidence,
    pie_categories = scored$categories,
    label_source = ifelse(is.na(scored$category), NA_character_, "model"),
    inference_error = scored$error
  )
  for (name in names(metadata)) rows[[name]] <- rep(metadata[[name]], n)
  rows
}
