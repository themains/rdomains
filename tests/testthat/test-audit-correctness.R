test_that("lookups parse URL hosts independently of ports queries and fragments", {
  values <- c(
    "https://WWW.Example.COM:443/a?x=1#part", "example.com?x=1",
    "https://example.com#part", "example.com:443/", "example.com."
  )
  expect_equal(clean_domains(values), rep("example.com", length(values)))
  expect_equal(
    request_url("example.com/News?X=A"),
    "https://example.com/News?X=A"
  )
})

test_that("cache keys preserve resource case and query values", {
  expect_false(identical(cache_key("https://a.com/News"), cache_key("https://a.com/news")))
  expect_false(identical(cache_key("https://a.com/?q=A"), cache_key("https://a.com/?q=a")))
  expect_identical(cache_key("https://A.COM/News"), cache_key("https://a.com/News"))
})

test_that("local lookup files do not invent source publication dates", {
  path <- withr::local_tempfile(fileext = ".csv")
  utils::write.csv(data.frame(domain = "example.com", category = "news", usage = "black"),
    path,
    row.names = FALSE
  )
  expect_true(is.na(ut1_cat("example.com", path)$source_last_published))
  hosts <- withr::local_tempfile()
  writeLines("0.0.0.0 example.com", hosts)
  expect_true(is.na(stevenblack_cat("example.com", hosts)$source_last_published))
  expect_equal(stevenblack_cat("notlisted.com", hosts)$status, "no_match")
})

test_that("CDX headers alone are not captures and historical selection looks backward", {
  queries <- list()
  local_mocked_bindings(req_perform = function(req) {
    queries[[length(queries) + 1L]] <<- httr2::url_parse(req$url)$query
    httr2::response(status_code = 200, body = charToRaw('[["timestamp","original"]]'))
  })
  expect_true(archive_snapshot("example.com")$error_code %in%
                c("no_archive_snapshot", "archive_invalid_response"))
  expect_equal(
    archive_snapshot("example.com", target = "20200102")$error_code, "no_archive_snapshot"
  )
  expect_equal(queries[[2]]$to, "20200102")
  expect_equal(queries[[2]]$limit, "-1")
  expect_null(queries[[2]]$from)
})

test_that("explicit VirusTotal credentials override and restore session credentials", {
  withr::local_envvar(c(VirustotalToken = "old-key", VIRUSTOTAL_API_KEY = "old-key"))
  used <- NULL
  local_mocked_bindings(domain_report = function(domain) {
    used <<- Sys.getenv("VirustotalToken")
    list(data = list(attributes = list(categories = list(vendor = "news"))))
  })
  res <- virustotal_cat("example.com", api_key = "new-key")
  expect_equal(res$labels[[1]]$category, "news")
  expect_equal(used, "new-key")
  expect_equal(Sys.getenv("VirustotalToken"), "old-key")
  expect_equal(Sys.getenv("VIRUSTOTAL_API_KEY"), "old-key")
})

test_that("CDX returns only valid captures no later than the requested day", {
  reply <- '[["timestamp","original"],["20200101120000","https://example.com/"]]'
  local_mocked_bindings(req_perform = function(req) {
    httr2::response(status_code = 200, body = charToRaw(reply))
  })
  capture <- archive_snapshot("example.com", target = "20200102")
  expect_equal(capture$timestamp, "20200101120000")
  expect_match(capture$url, "20200101120000id_/https://example.com/", fixed = TRUE)
  expect_equal(
    archive_snapshot("example.com", target = "20190101")$error_code, "archive_invalid_response"
  )
  reply <- '[["timestamp","original"],["invalid","https://example.com/"]]'
  expect_true(archive_snapshot("example.com")$error_code %in%
                c("no_archive_snapshot", "archive_invalid_response"))
})

test_that("malformed URLs remain failed rows rather than aborting the batch", {
  inputs <- c("%", "https://%", "[", "https://[")
  result <- collect_content(inputs,
    obey_robots = FALSE, archive_fallback = FALSE,
    cache_dir = withr::local_tempdir()
  )
  expect_equal(result$input, inputs)
  expect_equal(result$status, rep("failed", length(inputs)))
  expect_equal(result$stage, rep("validate", length(inputs)))
  expect_equal(result$error_code, rep("invalid_domain", length(inputs)))
})

test_that("boundary validation rejects invalid explicit arguments even on empty input", {
  expect_error(ut1_cat(character(), use_file = 123))
  expect_error(shalla_cat(character(), use_file = "   "), "use_file")
  expect_error(dmoz_cat(character(), use_file = NA_character_))
  expect_error(stevenblack_cat(character(), use_file = c("a", "b")))
  expect_error(uni_cat(character(), use_file = ""))
  expect_error(virustotal_cat(character(), api_key = 123))
  expect_error(virustotal_cat(character(), api_key = "   "), "api_key")

  expect_error(pie_cat(pages = list(provider = "piedomains")), "pages")
  expect_error(pie_cat(domains = character(), model = "   "), "model")

  expect_error(collect_content(character(), cache_dir = "   "), "cache_dir")
  expect_error(collect_content(character(), allow_hosts = "   "), "allow_hosts")
  expect_error(collect_content(character(), user_agent = "   "), "user_agent")
  expect_error(rdomains:::source_destination("   ", "x.csv", FALSE), "outdir")

  expect_error(page_signals("<html></html>", status = NA_character_), "status")
})

test_that("get_ut1_data keeps real lists when Sys.readlink returns NA", {
  src <- withr::local_tempdir()
  dir.create(file.path(src, "blacklists", "news"), recursive = TRUE)
  writeLines("example.com", file.path(src, "blacklists", "news", "domains"))
  writeLines("black", file.path(src, "blacklists", "news", "usage"))
  archive <- withr::local_tempfile(fileext = ".tar.gz")
  withr::with_dir(src, utils::tar(archive, "blacklists", compression = "gzip"))

  out_dir <- withr::local_tempdir()
  local_mocked_bindings(
    download_source = function(url, path) {
      file.copy(archive, path, overwrite = TRUE)
      list(
        source_url = url,
        source_last_published = "2026-12-01",
        source_fetched_at = "2026-12-06T00:00:00Z"
      )
    },
    read_symlink = function(paths) rep(NA_character_, length(paths))
  )
  out <- suppressMessages(get_ut1_data(outdir = out_dir, overwrite = TRUE))
  rows <- utils::read.csv(out, stringsAsFactors = FALSE)
  expect_equal(rows$domain, "example.com")
  expect_equal(rows$category, "news")
})
