#' Extract visible text for collection diagnostics
#'
#' This extractor supplies metadata and page-state heuristics. The piedomains model
#' receives original HTML and applies its own extractor; these texts are not its input.
#' @keywords internal
#' @noRd
NULL

#' Extract text, title, description and language from HTML
#'
#' @param html Raw HTML as a single string.
#'
#' @return A list with `text` (cleaned, lowercased), `title`, `description` and `lang`.
#'   Missing elements are `NA_character_`; `text` is `""` when nothing could be extracted.
#'
#' @export
#' @seealso [page_signals()], which uses this to decide whether a page is classifiable.
#' @examples
#' html <- "<html lang='en'><head><title>Example</title>
#'   <meta name='description' content='A demo page'>
#'   <script>ignored()</script></head>
#'   <body><p>Hello   World</p><style>p{}</style></body></html>"
#' html_text_content(html)
html_text_content <- function(html) {
  assert_character(html, len = 1, any.missing = FALSE)

  empty <- list(
    text = "", title = NA_character_,
    description = NA_character_, lang = NA_character_
  )
  if (!nzchar(str_trim(html))) {
    return(empty)
  }

  # Bytes, not the string: xml2 treats a string without angle brackets as a file path
  # or URL and opens it. A response body is never a path.
  doc <- tryCatch(
    read_html(charToRaw(enc2utf8(html)), encoding = "UTF-8"),
    error = function(e) NULL
  )
  if (is.null(doc)) {
    return(empty)
  }

  # Remove what is not page text. Comments too: they carry build metadata and
  # occasionally whole alternate versions of the page.
  drop <- xml_find_all(
    doc, "//script | //style | //noscript | //template | //svg | //comment()"
  )
  if (length(drop)) {
    xml_remove(drop)
  }

  title <- first_text(doc, "//title")
  description <- first_attr(
    doc,
    "//meta[translate(@name,'DESCRIPTION','description')='description']",
    "content"
  )
  lang <- first_attr(doc, "/html", "lang")

  body <- xml_find_first(doc, "//body")
  node <- if (inherits(body, "xml_missing")) doc else body

  # Collect text nodes individually and join with a space. Calling xml_text() on the body
  # concatenates across element boundaries, so "<h1>Example Domain</h1><p>This domain..."
  # came out as "example domainthis domain" -- two words fused into a token that appears
  # in no vocabulary.
  pieces <- xml_text(xml_find_all(node, ".//text()"))
  raw_text <- paste(pieces[nzchar(str_trim(pieces))], collapse = " ")

  list(
    text = clean_page_text(raw_text),
    title = title,
    description = description,
    lang = lang
  )
}

#' Collapse whitespace, trim, lowercase -- and nothing else
#'
#' @param text raw extracted text
#' @return character(1)
#' @keywords internal
#' @noRd
clean_page_text <- function(text) {
  if (!length(text) || all(is.na(text))) {
    return("")
  }
  tolower(str_trim(str_replace_all(paste(text, collapse = " "), "\\s+", " ")))
}

#' First matching node's text, or NA
#' @keywords internal
#' @noRd
first_text <- function(doc, xpath) {
  node <- xml_find_first(doc, xpath)
  if (inherits(node, "xml_missing")) {
    return(NA_character_)
  }
  value <- str_trim(xml_text(node))
  if (nzchar(value)) value else NA_character_
}

#' First matching node's attribute, or NA
#' @keywords internal
#' @noRd
first_attr <- function(doc, xpath, attr) {
  node <- xml_find_first(doc, xpath)
  if (inherits(node, "xml_missing")) {
    return(NA_character_)
  }
  value <- xml_attr(node, attr)
  if (!is.na(value) && nzchar(str_trim(value))) str_trim(value) else NA_character_
}

#' Decode an HTML body to UTF-8 the way a browser picks its charset
#'
#' The order is the WHATWG encoding rules, in short: the charset the HTTP header
#' names, else one a `<meta>` tag declares in the first 1024 bytes, else UTF-8 when
#' the bytes are valid UTF-8, else windows-1252. httr2 assumes UTF-8 whenever the
#' header names none, which turns an EUC-JP or Shift_JIS page into `NA`, and libxml2
#' does not read the meta tag from raw bytes either. No maintained R package applies
#' these rules (stringi and readr guess from byte statistics), so they are written
#' out here; the full algorithm also covers byte-order marks and labels this skips.
#'
#' @param raw The body as a raw vector.
#' @param content_type The full Content-Type header, or `NA`.
#' @return character(1) in UTF-8; undecodable bytes become U+FFFD.
#' @keywords internal
#' @noRd
decode_html <- function(raw, content_type = NA_character_) {
  if (!length(raw)) {
    return("")
  }
  charset_in <- function(x) {
    pattern <- "(?i)charset\\s*=\\s*[\"']?([A-Za-z0-9_:.+-]+)"
    hit <- regmatches(x, regexec(pattern, x, perl = TRUE, useBytes = TRUE))
    if (length(hit) && length(hit[[1]]) == 2L) toupper(hit[[1]][2]) else NA_character_
  }
  # Matched byte-wise: until the charset is known the bytes are not valid UTF-8.
  first <- raw[seq_len(min(1024L, length(raw)))]
  head <- rawToChar(first[first != 0])
  head <- gsub("(?s)<!--.*?-->", "", head, perl = TRUE, useBytes = TRUE)
  tag <- regexpr("(?i)<meta[^>]+charset[^>]*>", head, perl = TRUE, useBytes = TRUE)
  meta <- regmatches(head, tag)
  in_meta <- if (length(meta)) charset_in(meta) else NA_character_
  # A meta tag cannot declare UTF-16 for bytes it was read from.
  if (in_meta %in% c("UTF-16", "UTF-16LE", "UTF-16BE")) in_meta <- "UTF-8"
  declared <- c(if (!is.na(content_type)) charset_in(content_type), in_meta)
  declared <- declared[!is.na(declared)]
  # WHATWG treats these labels as windows-1252, which is what servers that send them
  # actually serve.
  declared[declared %in% c("ISO-8859-1", "LATIN1", "US-ASCII", "ASCII")] <- "WINDOWS-1252"
  convert <- function(from) {
    out <- tryCatch(iconv(list(raw), from, "UTF-8", sub = "\ufffd")[[1]], error = function(e) NA)
    if (is.na(out)) NA_character_ else out
  }
  for (from in declared) {
    out <- convert(from)
    if (!is.na(out)) {
      return(out)
    }
  }
  utf8 <- rawToChar(raw[raw != 0])
  Encoding(utf8) <- "UTF-8"
  if (validUTF8(utf8)) utf8 else convert("WINDOWS-1252")
}
