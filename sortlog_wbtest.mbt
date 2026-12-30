// Whitebox tests run within the package scope.
// Use them to validate internal helpers or invariants.
// Keep them focused; public behavior belongs in `_test.mbt`.

///|
test "internal formatting helpers" {
  @test.assert_eq(pct(0.123), "12.3%")
  @test.assert_eq(pct(0.0), "0.0%")
  @test.assert_eq(pct(1.0), "100.0%")
  @test.assert_eq(num2(1.234), "1.23")
  @test.assert_eq(num2(-0.5), "-0.50")
  @test.assert_eq(num4(0.1), "0.1000")
}

///|
test "internal hash bucket is deterministic and in range" {
  let a = hash_bucket("6901234567892", 1024)
  @test.assert_eq(a, hash_bucket("6901234567892", 1024))
  assert_true(a >= 0 && a < 1024)
}

///|
test "internal clamp and json escape" {
  assert_true(clamp01(-1.0) == 0.0)
  assert_true(clamp01(2.0) == 1.0)
  @test.assert_eq(json_escape("a\"b\\c"), "a\\\"b\\\\c")
}

///|
test "internal json escape covers all control characters" {
  // Tab / CR / LF / backspace / formfeed get short escapes; other
  // control bytes get \u00XX. Raw control bytes are invalid JSON.
  @test.assert_eq(json_escape("a\tb\rc\nd"), "a\\tb\\rc\\nd")
  @test.assert_eq(json_escape("\u{8}\u{c}\u{1}\u{1f}"), "\\b\\f\\u0001\\u001f")
  @test.assert_eq(json_escape("SCAN-01"), "SCAN-01")
}

///|
test "internal num4 stays valid JSON for large and degenerate values" {
  // windows_to_threshold ~1e6 must not overflow the scaling.
  @test.assert_eq(num4(500000.25), "500000.2500")
  @test.assert_eq(num4(-0.00001), "0.0000")
  @test.assert_eq(num4(0.0 / 0.0), "0.0000")
  @test.assert_eq(num4(1.0 / 0.0), "1000000000.0000")
  @test.assert_eq(num2(-0.001), "0.00")
  @test.assert_eq(pct(-0.01), "-1.0%")
  @test.assert_eq(pct(0.0 / 0.0), "0.0%")
}

///|
test "internal markdown and csv escaping" {
  @test.assert_eq(md_escape("SCAN|01\nX\\"), "SCAN\\|01 X\\\\")
  @test.assert_eq(md_code_escape("PKG`1\n2"), "PKG'1 2")
  @test.assert_eq(csv_escape("PKG\r1"), "\"PKG\r1\"")
  @test.assert_eq(csv_escape("PKG1"), "PKG1")
}

///|
test "internal parse_uint rejects overflow" {
  assert_true(parse_uint("2147483647") == Some(2147483647))
  assert_true(parse_uint("2147483648") == None)
  assert_true(parse_uint("99999999999999999999") == None)
}
