euc <- function(x) iconv(x, "UTF-8", "EUC-JP", toRaw = TRUE)[[1]]
title <- "\u719f\u5973\u52d5\u753b"

test_that("a charset in the page's own meta tag decodes it when the header names none", {
  page <- euc(paste0('<html><head><meta http-equiv="Content-Type" content="text/html; ',
                     'charset=EUC-JP"><title>', title, "</title></head></html>"))
  expect_match(decode_html(page, "text/html"), title, fixed = TRUE)
  page <- euc(paste0('<html><head><meta charset="euc-jp"><title>', title, "</title>"))
  expect_match(decode_html(page, NA_character_), title, fixed = TRUE)
})

test_that("the header's charset outranks the meta tag", {
  page <- euc(paste0('<meta charset="utf-8"><title>', title, "</title>"))
  expect_match(decode_html(page, "text/html; charset=EUC-JP"), title, fixed = TRUE)
})

test_that("an undeclared page is UTF-8 when it is valid UTF-8, else windows-1252", {
  expect_equal(decode_html(charToRaw(enc2utf8("caf\u00e9")), "text/html"), "caf\u00e9")
  expect_equal(decode_html(as.raw(c(0x63, 0x61, 0x66, 0xe9)), "text/html"), "caf\u00e9")
})

test_that("an unknown charset label falls back instead of failing", {
  out <- decode_html(charToRaw('<meta charset="no-such-charset">hello'), "text/html")
  expect_match(out, "hello", fixed = TRUE)
})

test_that("a page with an undeclared non-UTF-8 charset is collected, not fatal", {
  body <- euc(paste0('<html><head><meta charset="euc-jp"><title>', title,
                     "</title></head><body><p>",
                     paste(rep("word", 40), collapse = " "), "</p></body></html>"))
  local_mocked_bindings(guarded_get = function(...) {
    list(
      response = httr2::response(
        status_code = 200L, url = "https://jp.example/",
        headers = list(`Content-Type` = "text/html"), body = body
      ),
      error_code = NA_character_, stage = "fetch", robots_allowed = TRUE
    )
  })
  row <- collect_content("jp.example", cache_dir = withr::local_tempdir())
  expect_equal(row$status, "ok")
  expect_equal(row$title, title)
})

test_that("a charset inside an HTML comment is not a declaration", {
  page <- "<!-- <meta charset=windows-1252> --><meta charset=utf-8><title>caf\u00e9</title>"
  expect_match(decode_html(charToRaw(enc2utf8(page)), "text/html"), "caf\u00e9", fixed = TRUE)
})

test_that("a header may declare UTF-16", {
  page <- iconv("<title>caf\u00e9</title>", "UTF-8", "UTF-16LE", toRaw = TRUE)[[1]]
  expect_match(decode_html(page, "text/html; charset=utf-16le"), "caf\u00e9", fixed = TRUE)
})
