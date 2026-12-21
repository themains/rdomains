#' Honour robots.txt
#'
#' Parsing is `spiderbar`'s job, not ours. It is the engine underneath the `robotstxt`
#' package -- a Rust binding to Google's reference implementation -- and it parses a
#' string, leaving the fetch to us. That distinction is the whole point: `robotstxt`
#' itself fetches with its own HTTP stack, which would bypass the timeouts, byte caps and
#' address guards this package is built around.
#'
#' This file previously carried ~120 lines of hand-written RFC 9309 parsing. It was
#' written on the mistaken belief that R had no parse-only equivalent of Python's
#' `protego`; `spiderbar` is exactly that, and two of the bugs the hand-written version
#' shipped -- a substring agent match that let a group for "main" capture "rdomains", and
#' first-in-file-order precedence instead of most-specific -- are bugs a maintained parser
#' does not have.
#'
#' @keywords internal
#' @noRd
NULL

#' RFC 9309 says 500 KiB; anything larger is not a robots file.
#' @keywords internal
#' @noRd
RD_ROBOTS_MAX_BYTES <- 512000L

#' Parse a robots.txt body
#'
#' @param txt Contents of robots.txt.
#' @param agent Our product token.
#'
#' @return A list with `rules` (a spiderbar object, or NULL when there is nothing to
#'   obey) and `crawl_delay`.
#' @keywords internal
#' @noRd
parse_robots <- function(txt, agent = "rdomains") {
  if (!nzchar(str_trim(txt))) {
    return(list(rules = NULL, crawl_delay = NA_real_))
  }
  # spiderbar 0.2.5 (unmaintained since 2023) reads a rule whose path starts with "//"
  # as matching every path, so `Disallow: //applystart` blocked all of indeed.com. Such
  # a rule can only match a request path that itself starts with "//", and
  # robots_path_allowed() refuses such a path when rules were dropped, so dropping them
  # is exact for every path it allows. Measured on the robots.txt of 1,194 domains in
  # piedomains' UT1 evaluation set: 3 homepages were wrongly blocked, all by this rule,
  # against protego.
  rule <- "(?im)^[ \t]*(dis)?allow[ \t]*:[ \t]*//[^\n]*$"
  dropped <- grepl(rule, txt, perl = TRUE)
  txt <- gsub(rule, "", txt, perl = TRUE)
  parsed <- tryCatch(spiderbar::robxp(txt), error = function(e) NULL)
  if (is.null(parsed)) {
    # An unparseable body is not permission.
    return(list(rules = FALSE, crawl_delay = NA_real_))
  }

  delays <- tryCatch(spiderbar::crawl_delays(parsed), error = function(e) NULL)
  delay <- NA_real_
  if (!is.null(delays) && nrow(delays)) {
    mine <- delays$crawl_delay[delays$agent == agent]
    star <- delays$crawl_delay[delays$agent == "*"]
    chosen <- if (length(mine) && mine[1] >= 0) mine[1] else if (length(star)) star[1] else -1
    if (!is.na(chosen) && chosen >= 0) delay <- as.numeric(chosen)
  }
  attr(parsed, "dropped_double_slash") <- dropped
  list(rules = parsed, crawl_delay = delay)
}

#' Is a path allowed by parsed rules?
#'
#' @param rules The `rules` element returned by `parse_robots()`.
#' @param path Request path, beginning with "/".
#' @param agent Our product token.
#'
#' @return logical
#' @keywords internal
#' @noRd
robots_path_allowed <- function(rules, path, agent = "rdomains") {
  if (is.null(rules)) {
    return(TRUE)
  }
  if (isFALSE(rules)) {
    return(FALSE)
  }
  # parse_robots() dropped the rules that could match such a path; refuse it rather
  # than allow it by default. Sites do redirect a homepage to one (geny.com to "//").
  if (startsWith(path, "//") && isTRUE(attr(rules, "dropped_double_slash"))) {
    return(FALSE)
  }
  isTRUE(tryCatch(spiderbar::can_fetch(rules, path, agent), error = function(e) FALSE))
}

#' Fetch, parse and cache robots.txt for one origin
#'
#' Fail-closed where we cannot know: a 5xx, a timeout or an unparseable body disallows. A
#' 4xx allows, which is what RFC 9309 specifies and is by far the common case.
#'
#' @param scheme_host Origin, e.g. `https://example.com`.
#' @param agent Our product token.
#' @param timeout Seconds.
#' @param ttl Cache lifetime in seconds.
#'
#' @return list(rules, crawl_delay, status, fetched_at)
#' @keywords internal
#' @noRd
robots_for_origin <- function(scheme_host, agent = "rdomains", timeout = 10,
                              ttl = 86400, allow_hosts = character(),
                              user_agent = rdomains_user_agent()) {
  key <- paste("robots", scheme_host, agent, user_agent, paste(sort(allow_hosts), collapse = ","),
    sep = ":"
  )
  hit <- .rdomains_env[[key]]
  age <- if (is.null(hit)) Inf else as.numeric(difftime(Sys.time(), hit$fetched_at, units = "secs"))
  if (!is.null(hit) && age < min(ttl, hit$ttl %||% ttl)) {
    return(hit)
  }

  result <- tryCatch(
    {
      fetched <- guarded_get(
        paste0(scheme_host, "/robots.txt"), timeout,
        RD_ROBOTS_MAX_BYTES, user_agent, allow_hosts
      )
      resp <- fetched$response
      if (is.null(resp) && identical(fetched$stage, "fetch") &&
            fetched$error_code %in% c("dns_error", "tls_error", "connection_error", "timeout")) {
        # The host never answered. Fail open, as piedomains does, so the page fetch
        # reports the real reason: failing closed would call a domain that does not
        # resolve, or serves a bad certificate, a robots failure. A host that answered
        # badly (5xx, an oversized or unreadable file) still fails closed below.
        list(rules = NULL, crawl_delay = NA_real_, status = NA_integer_)
      } else if (is.null(resp)) {
        list(
          rules = FALSE, crawl_delay = NA_real_, status = NA_integer_,
          error_code = "robots_unavailable"
        )
      } else {
        status <- resp_status(resp)
        if (status >= 500) {
          list(
            rules = FALSE, crawl_delay = NA_real_, status = status,
            error_code = "robots_unavailable"
          )
        } else if (status >= 400) {
          list(rules = NULL, crawl_delay = NA_real_, status = status)
        } else {
          body <- resp_body_string(resp)
          if (nchar(body, type = "bytes") > RD_ROBOTS_MAX_BYTES) {
            list(
              rules = FALSE, crawl_delay = NA_real_, status = status,
              error_code = "robots_unavailable"
            )
          } else {
            parsed <- parse_robots(body, agent)
            list(rules = parsed$rules, crawl_delay = parsed$crawl_delay, status = status)
          }
        }
      }
    },
    error = function(e) {
      list(
        rules = FALSE, crawl_delay = NA_real_, status = NA_integer_,
        error_code = "robots_unavailable"
      )
    }
  )

  # Only an answer is kept for the full time; a host that did not answer is asked again.
  answered <- is.null(result$error_code) && !is.na(result$status)
  result$ttl <- if (answered) ttl else min(ttl, 60)
  result$fetched_at <- Sys.time()
  .rdomains_env[[key]] <- result
  result
}
