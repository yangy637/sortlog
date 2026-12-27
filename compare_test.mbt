///|
/// Shift-comparison tests: verdict significance discipline, device
/// health-score movement, appeared/disappeared devices, empty
/// shifts, and deterministic text/JSON rendering.
fn cmp_lines(
  device : String,
  total : Int32,
  failures : Int32,
  start_seq : Int32,
) -> Array[String] {
  let lines : Array[String] = []
  for i in 0..<total {
    let ts = i % 360
    if i < failures {
      lines.push("@\{ts} \{device} ERR E03 PKG-C\{start_seq + i}")
    } else {
      lines.push("@\{ts} \{device} OK PKG-C\{start_seq + i}")
    }
  }
  lines
}

///|
fn cmp_diagnose(lines : Array[String]) -> @sortlog.Diagnosis {
  let parsed = @sortlog.parse_events(lines)
  @sortlog.diagnose(parsed.events, @sortlog.default_config())
}

///|
fn cmp_approx(a : Double, b : Double, eps : Double) -> Bool {
  let d = a - b
  (if d < 0.0 { -d } else { d }) < eps
}

///|
test "compare worsened shift is significant and device ranked first" {
  // A: both devices 2% failures. B: SCAN-01 jumps to 20%.
  let a = cmp_diagnose(
    cmp_lines("SCAN-01", 500, 10, 0) + cmp_lines("SCAN-02", 500, 10, 1000),
  )
  let b = cmp_diagnose(
    cmp_lines("SCAN-01", 500, 100, 2000) + cmp_lines("SCAN-02", 500, 10, 3000),
  )
  let c = @sortlog.compare_shifts(a, b)
  @test.assert_eq(c.verdict, "worsened")
  assert_true(c.significant)
  assert_true(c.rate_delta > 0.08)
  @test.assert_eq(c.devices.length(), 2)
  // Worst score movement first: SCAN-01.
  @test.assert_eq(c.devices[0].device, "SCAN-01")
  assert_true(c.devices[0].score_delta < -20.0)
  assert_true(c.devices[0].significant)
  assert_true(!c.devices[1].significant)
  let text = @sortlog.render_shift_comparison(c)
  assert_true(text.contains("恶化"))
  assert_true(text.contains("SCAN-01"))
  let json = @sortlog.render_shift_comparison_json(c)
  assert_true(json.contains("\"verdict\":\"worsened\""))
  assert_true(json.contains("\"device\":\"SCAN-01\""))
}

///|
test "compare improved shift" {
  let a = cmp_diagnose(cmp_lines("SCAN-01", 500, 100, 0))
  let b = cmp_diagnose(cmp_lines("SCAN-01", 500, 10, 1000))
  let c = @sortlog.compare_shifts(a, b)
  @test.assert_eq(c.verdict, "improved")
  assert_true(c.devices[0].score_delta > 20.0)
}

///|
test "compare small wobble is unchanged not a trend" {
  // 2.0% -> 2.5% on 400 scans each: inside noise.
  let a = cmp_diagnose(cmp_lines("SCAN-01", 400, 8, 0))
  let b = cmp_diagnose(cmp_lines("SCAN-01", 400, 10, 1000))
  let c = @sortlog.compare_shifts(a, b)
  @test.assert_eq(c.verdict, "unchanged")
  assert_true(!c.significant)
}

///|
test "compare empty shift is insufficient data" {
  let a = cmp_diagnose([])
  let b = cmp_diagnose(cmp_lines("SCAN-01", 100, 5, 0))
  let c = @sortlog.compare_shifts(a, b)
  @test.assert_eq(c.verdict, "insufficient_data")
  @test.assert_eq(c.total_a, 0)
  // Device only in B is reported as new, not averaged away.
  @test.assert_eq(c.devices.length(), 1)
  assert_true(!c.devices[0].present_a)
  assert_true(c.devices[0].present_b)
  assert_true(@sortlog.render_shift_comparison(c).contains("数据不足"))
  let c2 = @sortlog.compare_shifts(b, a)
  @test.assert_eq(c2.verdict, "insufficient_data")
  assert_true(@sortlog.render_shift_comparison(c2).contains("本班未出现"))
}

///|
test "compare both empty" {
  let c = @sortlog.compare_shifts(cmp_diagnose([]), cmp_diagnose([]))
  @test.assert_eq(c.verdict, "insufficient_data")
  @test.assert_eq(c.devices.length(), 0)
  assert_true(@sortlog.render_shift_comparison(c).contains("无逐台对比"))
  assert_true(
    @sortlog.render_shift_comparison_json(c).contains("\"devices\":[]"),
  )
}

///|
test "device health score formula and clamping" {
  let healthy = cmp_diagnose(cmp_lines("SCAN-01", 500, 10, 0))
  let score = @sortlog.device_health_score(healthy.device_drifts[0])
  // 2% failures, no drift penalty expected: 100 - 4 = 96.
  assert_true(cmp_approx(score, 96.0, 0.001))
  let dead = cmp_diagnose(cmp_lines("SCAN-01", 100, 100, 0))
  let dead_score = @sortlog.device_health_score(dead.device_drifts[0])
  assert_true(cmp_approx(dead_score, 0.0, 0.001))
  let perfect = cmp_diagnose(cmp_lines("SCAN-01", 100, 0, 0))
  assert_true(
    cmp_approx(
      @sortlog.device_health_score(perfect.device_drifts[0]),
      100.0,
      0.001,
    ),
  )
}

///|
test "compare identical shifts unchanged zero deltas" {
  let lines = cmp_lines("SCAN-01", 300, 15, 0) +
    cmp_lines("SCAN-02", 300, 6, 1000)
  let c = @sortlog.compare_shifts(cmp_diagnose(lines), cmp_diagnose(lines))
  @test.assert_eq(c.verdict, "unchanged")
  assert_true(cmp_approx(c.rate_delta, 0.0, 0.000001))
  for d in c.devices {
    assert_true(cmp_approx(d.score_delta, 0.0, 0.000001))
    assert_true(!d.significant)
  }
  assert_true(!c.cause_changed)
}

///|
test "eviction heap keeps repeat parcel under cap pressure" {
  // Cap 100, then 5000 unique one-off barcodes: the parcel failing
  // 3 times first must survive eviction (fewest-failures victims go
  // first), and aggregates stay exact.
  let config = { ..@sortlog.default_config(), max_tracked_barcodes: 100, }
  let stream = @sortlog.new_stream_diagnoser(config)
  for ts in [0, 60, 120] {
    stream.feed_line("@\{ts} SCAN-01 ERR E01 REPEAT-ME") |> ignore
  }
  for i in 0..<5000 {
    stream.feed_line("@\{200 + i % 3000} SCAN-02 OK PKG-U\{i}") |> ignore
  }
  let d = stream.finish()
  @test.assert_eq(d.total, 5003)
  @test.assert_eq(d.failures, 3)
  assert_true(d.tracked_barcodes <= 100)
  @test.assert_eq(d.repeats.length(), 1)
  @test.assert_eq(d.repeats[0].barcode, "REPEAT-ME")
}
