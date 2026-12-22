///|
test "classify known codes" {
  @test.assert_eq(@sortlog.classify("E01"), @sortlog.Reason::BarcodeDamaged)
  @test.assert_eq(@sortlog.classify("E02"), @sortlog.Reason::BadOrientation)
  @test.assert_eq(@sortlog.classify("E03"), @sortlog.Reason::ScannerDirty)
  @test.assert_eq(@sortlog.classify("E04"), @sortlog.Reason::NoRead)
}

///|
test "classify unknown code" {
  @test.assert_eq(@sortlog.classify("E99"), @sortlog.Reason::Unknown)
  @test.assert_eq(@sortlog.classify(""), @sortlog.Reason::Unknown)
}

///|
test "analyze counts" {
  let report = @sortlog.analyze([
    "OK 6901234567890", "OK 6901234567891", "ERR E01 6901234567892", "ERR E02 6901234567893",
    "ERR E02 6901234567894", "ERR E03 6901234567895", "ERR E04 6901234567896", "ERR E99 6901234567897",
  ])
  @test.assert_eq(report.total, 8)
  @test.assert_eq(report.ok, 2)
  @test.assert_eq(report.barcode_damaged, 1)
  @test.assert_eq(report.bad_orientation, 2)
  @test.assert_eq(report.scanner_dirty, 1)
  @test.assert_eq(report.no_read, 1)
  @test.assert_eq(report.unknown, 1)
  @test.assert_eq(report.malformed, 0)
  @test.assert_eq(@sortlog.failures(report), 6)
}

///|
test "blank and malformed lines" {
  let report = @sortlog.analyze(["", "   ", "OK 123", "GARBAGE", "ERR"])
  @test.assert_eq(report.total, 3)
  @test.assert_eq(report.ok, 1)
  @test.assert_eq(report.malformed, 2)
}

///|
test "extra whitespace is tolerated" {
  let report = @sortlog.analyze(["  OK   123  ", "ERR   E01   456"])
  @test.assert_eq(report.ok, 1)
  @test.assert_eq(report.barcode_damaged, 1)
}

///|
test "success rate" {
  let report = @sortlog.analyze([
    "OK 1", "OK 2", "OK 3", "OK 4", "OK 5", "OK 6", "OK 7", "OK 8", "OK 9", "ERR E04 10",
  ])
  @test.assert_eq(@sortlog.success_rate(report), "90.0%")
  @test.assert_eq(@sortlog.success_rate(@sortlog.empty_report()), "n/a")
}

///|
test "top reason" {
  let report = @sortlog.analyze(["ERR E01 1", "ERR E03 2", "ERR E03 3", "OK 4"])
  @test.assert_eq(
    @sortlog.top_reason(report),
    Some(@sortlog.Reason::ScannerDirty),
  )
  @test.assert_eq(@sortlog.top_reason(@sortlog.analyze(["OK 1"])), None)
}

///|
test "render report" {
  let report = @sortlog.analyze(["OK 1", "ERR E01 2"])
  let text = @sortlog.render(report)
  assert_true(text.contains("成功率: 50.0%"))
  assert_true(text.contains("主要失败原因: 条码破损"))
}

///|
test "failure rate and attention threshold" {
  let report = @sortlog.analyze(["OK 1", "OK 2", "OK 3", "ERR E02 4"])
  @test.assert_eq(@sortlog.failure_rate(report), "25.0%")
  @test.assert_eq(@sortlog.failure_rate(@sortlog.empty_report()), "n/a")
  // 25.0% failure exceeds a 5.0% threshold but not a 25.0% one.
  assert_true(@sortlog.needs_attention(report, 50))
  assert_true(!@sortlog.needs_attention(report, 250))
  assert_true(!@sortlog.needs_attention(@sortlog.empty_report(), 0))
}
