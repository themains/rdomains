
test_that("a rule for paths starting with // does not block the whole site", {
  # spiderbar 0.2.5 reads `Disallow: //x` as disallowing every path. Real files with
  # such a rule: decathlon.pl (//p/), indeed.com (//applystart), nesine.com, espn.com.
  parsed <- parse_robots("User-agent: *\nDisallow: //cdn.example.com*\nDisallow: /admin/")
  expect_true(robots_path_allowed(parsed$rules, "/"))
  expect_true(robots_path_allowed(parsed$rules, "/news/today"))
  expect_false(robots_path_allowed(parsed$rules, "/admin/"))
  expect_false(robots_path_allowed(parsed$rules, "//cdn.example.com/x"))
})

test_that("a path starting with // is judged normally when no rule was dropped", {
  # geny.com redirects its homepage to https://www.geny.com:443//
  parsed <- parse_robots("User-agent: *\nDisallow: /api/")
  expect_true(robots_path_allowed(parsed$rules, "//"))
  expect_false(robots_path_allowed(parsed$rules, "/api/x"))
})
