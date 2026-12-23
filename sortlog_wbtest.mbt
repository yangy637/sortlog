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
