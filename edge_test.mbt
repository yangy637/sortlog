///|
/// Boundary / degenerate-input tests: the cases a reviewer probes
/// first (empty logs, uniform failures, exact thresholds, malformed
/// variants of every format, streaming vs batch agreement).
/// Kept separate from `diagnose_test.mbt` so the happy-path suite
/// stays readable; helper names are prefixed to avoid collisions
/// with the other blackbox test files in this package.
fn edge_approx(a : Double, b : Double, eps : Double) -> Bool {
  let d = a - b
  (if d < 0.0 { -d } else { d }) < eps
}

///|
fn edge_window(
  index : Int32,
  total : Int32,
  failures : Int32,
) -> @sortlog.WindowStat {
  {
    index,
    start_ts: index * 60,
    total,
    failures,
    rate: if total == 0 {
      0.0
    } else {
      failures.to_double() / total.to_double()
    },
  }
}

///|
test "edge empty log end to end" {
  let parsed = @sortlog.parse_events([])
  @test.assert_eq(parsed.events.length(), 0)
  @test.assert_eq(parsed.total_lines, 0)
  @test.assert_eq(parsed.malformed, 0)
  @test.assert_eq(parsed.out_of_order, 0)
  @test.assert_eq(parsed.duplicate_lines, 0)
  let q = @sortlog.data_quality(parsed)
  assert_true(edge_approx(q.malformed_rate, 0.0, 0.0001))
  assert_true(edge_approx(q.out_of_order_rate, 0.0, 0.0001))
  assert_true(edge_approx(q.duplicate_rate, 0.0, 0.0001))
  let d = @sortlog.diagnose(parsed.events, @sortlog.default_config())
  @test.assert_eq(d.total, 0)
  @test.assert_eq(d.failures, 0)
  assert_true(edge_approx(d.failure_rate, 0.0, 0.0001))
  assert_true(edge_approx(d.ci.low, 0.0, 0.0001))
  assert_true(edge_approx(d.ci.high, 1.0, 0.0001))
  @test.assert_eq(d.windows.length(), 0)
  @test.assert_eq(d.repeats.length(), 0)
  @test.assert_eq(d.hypotheses.length(), 0)
  @test.assert_eq(d.device_drifts.length(), 0)
  assert_true(!d.drift.triggered)
  @test.assert_eq(d.load.device_count, 0)
  @test.assert_eq(d.load.max_device, "")
  assert_true(!d.load.overloaded)
  assert_true(@sortlog.render_diagnosis(d).contains("总计: 0"))
  assert_true(@sortlog.render_diagnosis(d).contains("无需处置"))
  let json = @sortlog.render_diagnosis_json(d)
  assert_true(json.contains("\"total\":0"))
  assert_true(json.contains("\"hypotheses\":[]"))
  assert_true(json.contains("\"quarantine\":[]"))
  assert_true(json.contains("\"windows_to_threshold\":null"))
  assert_true(json.contains("\"max_device\":\"\""))
  // Legacy report API on empty input: no rate, no alarm, no top reason.
  let report = @sortlog.analyze([])
  @test.assert_eq(@sortlog.success_rate(report), "n/a")
  @test.assert_eq(@sortlog.failure_rate(report), "n/a")
  @test.assert_eq(@sortlog.top_reason(report), None)
  assert_true(!@sortlog.needs_attention(report, 0))
}

///|
test "edge all blank and whitespace lines are ignored" {
  let parsed = @sortlog.parse_events(["", " ", "   ", "\t", " \t "])
  @test.assert_eq(parsed.events.length(), 0)
  @test.assert_eq(parsed.total_lines, 0)
  @test.assert_eq(parsed.malformed, 0)
  @test.assert_eq(@sortlog.parse_event(""), None)
  @test.assert_eq(@sortlog.parse_event("   "), None)
  let stream = @sortlog.new_stream_diagnoser(@sortlog.default_config())
  assert_true(stream.feed_line(""))
  assert_true(stream.feed_line("   "))
  let d = stream.finish()
  @test.assert_eq(d.total, 0)
  @test.assert_eq(d.malformed, 0)
  @test.assert_eq(@sortlog.analyze(["", "  "]).total, 0)
}

///|
test "edge all malformed lines are counted not dropped" {
  let lines = [
    "GARBAGE", "@x SCAN-01 OK A", "@1 SCAN-01 MAYBE A", "ERR", "OK", "@1 SCAN-01 ERR A",
    "err e03 lowercase",
  ]
  for line in lines {
    @test.assert_eq(@sortlog.parse_event(line), None)
  }
  let parsed = @sortlog.parse_events(lines)
  @test.assert_eq(parsed.events.length(), 0)
  @test.assert_eq(parsed.total_lines, 7)
  @test.assert_eq(parsed.malformed, 7)
  assert_true(
    edge_approx(@sortlog.data_quality(parsed).malformed_rate, 1.0, 0.0001),
  )
  let stream = @sortlog.new_stream_diagnoser(@sortlog.default_config())
  for line in lines {
    assert_true(!stream.feed_line(line))
  }
  let d = stream.finish()
  @test.assert_eq(d.total, 0)
  @test.assert_eq(d.malformed, 7)
  @test.assert_eq(d.hypotheses.length(), 0)
}

///|
test "edge single device all failures" {
  let lines : Array[String] = []
  for i in 0..<50 {
    lines.push("@\{i} SCAN-ONLY ERR E03 PKG-\{i}")
  }
  let d = @sortlog.diagnose(
    @sortlog.parse_events(lines).events,
    @sortlog.default_config(),
  )
  @test.assert_eq(d.total, 50)
  @test.assert_eq(d.failures, 50)
  assert_true(edge_approx(d.failure_rate, 1.0, 0.0001))
  assert_true(d.ci.low > 0.9)
  assert_true(d.ci.high <= 1.0)
  assert_true(d.drift.triggered)
  @test.assert_eq(d.drift.window_index, 0)
  @test.assert_eq(d.drift.level, @sortlog.AlertLevel::Critical)
  // Only one device exists, so concentration stays neutral (0.5):
  // the engine neither exonerates nor fully blames it, but scanner
  // codes still rank single-device first with a moderate score.
  @test.assert_eq(d.hypotheses[0].cause, @sortlog.RootCause::SingleDeviceFault)
  assert_true(edge_approx(d.hypotheses[0].score, 0.5, 0.001))
  assert_true(d.hypotheses[0].evidence.contains("SCAN-ONLY"))
  assert_true(d.hypotheses[0].action.contains("SCAN-ONLY"))
  @test.assert_eq(d.load.device_count, 1)
  assert_true(edge_approx(d.load.max_share, 1.0, 0.0001))
  assert_true(!d.load.overloaded)
  assert_true(d.load.advice.contains("只有一个设备"))
  @test.assert_eq(d.device_drifts.length(), 1)
  assert_true(edge_approx(d.device_drifts[0].rate, 1.0, 0.0001))
}

///|
test "edge single device all success" {
  let lines : Array[String] = []
  for i in 0..<100 {
    lines.push("@\{i} SCAN-ONLY OK PKG-\{i}")
  }
  let d = @sortlog.diagnose(
    @sortlog.parse_events(lines).events,
    @sortlog.default_config(),
  )
  @test.assert_eq(d.total, 100)
  @test.assert_eq(d.failures, 0)
  assert_true(edge_approx(d.failure_rate, 0.0, 0.0001))
  assert_true(edge_approx(d.ci.low, 0.0, 0.001))
  assert_true(d.ci.high < 0.05)
  @test.assert_eq(d.hypotheses.length(), 0)
  @test.assert_eq(d.repeats.length(), 0)
  assert_true(!d.drift.triggered)
  @test.assert_eq(d.drift.level, @sortlog.AlertLevel::Normal)
  assert_true(edge_approx(d.drift.cusum, 0.0, 0.0001))
  assert_true(!d.trend.will_cross)
  @test.assert_eq(d.trend.windows_to_threshold, None)
  assert_true(@sortlog.render_diagnosis(d).contains("无需处置"))
  @test.assert_eq(
    @sortlog.diagnose_root_causes(@sortlog.parse_events(lines).events).length(),
    0,
  )
}

///|
test "edge three devices uniform scanner failures not single-device" {
  let lines : Array[String] = []
  for dev in 1..<=3 {
    for i in 0..<40 {
      lines.push("@\{i} SCAN-0\{dev} OK PKG-\{dev}-\{i}")
    }
    for i in 0..<10 {
      lines.push("@\{i} SCAN-0\{dev} ERR E03 PKG-F\{dev}-\{i}")
    }
  }
  let events = @sortlog.parse_events(lines).events
  let hyps = @sortlog.diagnose_root_causes(events)
  @test.assert_eq(hyps[0].cause, @sortlog.RootCause::SystemicProblem)
  for h in hyps {
    if h.cause == @sortlog.RootCause::SingleDeviceFault {
      assert_true(edge_approx(h.score, 0.0, 0.001))
      assert_true(h.action.contains("不建议只检修某一台"))
    }
  }
  let devs = @sortlog.device_drifts(events, @sortlog.default_config())
  @test.assert_eq(devs.length(), 3)
  for dev in devs {
    @test.assert_eq(dev.total, 50)
    @test.assert_eq(dev.failures, 10)
    assert_true(edge_approx(dev.rate, 0.2, 0.0001))
  }
}

///|
test "edge three devices near-uniform failures not single-device" {
  // Failure split 12/10/8 over three devices is near-uniform:
  // normalised concentration is ~0.01, so no single-device blame.
  let lines : Array[String] = []
  let fails = [12, 10, 8]
  for dev in 1..<=3 {
    for i in 0..<40 {
      lines.push("@\{i} SCAN-0\{dev} OK PKG-\{dev}-\{i}")
    }
    for i in 0..<fails[dev - 1] {
      lines.push("@\{i} SCAN-0\{dev} ERR E04 PKG-F\{dev}-\{i}")
    }
  }
  let hyps = @sortlog.diagnose_root_causes(@sortlog.parse_events(lines).events)
  assert_true(hyps[0].cause != @sortlog.RootCause::SingleDeviceFault)
  @test.assert_eq(hyps[0].cause, @sortlog.RootCause::SystemicProblem)
  for h in hyps {
    if h.cause == @sortlog.RootCause::SingleDeviceFault {
      assert_true(h.score < 0.05)
    }
  }
}

///|
test "edge extreme failure skew 99 to 1 blames the device" {
  // Equal load (100 scans each) but failures split 99/1: root cause
  // must blame SCAN-01 while load balance stays perfectly even.
  let lines : Array[String] = []
  for i in 0..<99 {
    lines.push("@\{i} SCAN-01 ERR E03 PKG-A\{i}")
  }
  lines.push("@99 SCAN-01 OK PKG-A99")
  lines.push("@0 SCAN-02 ERR E03 PKG-B0")
  for i in 1..<100 {
    lines.push("@\{i} SCAN-02 OK PKG-B\{i}")
  }
  let d = @sortlog.diagnose(
    @sortlog.parse_events(lines).events,
    @sortlog.default_config(),
  )
  @test.assert_eq(d.hypotheses[0].cause, @sortlog.RootCause::SingleDeviceFault)
  assert_true(d.hypotheses[0].score > 0.9)
  assert_true(d.hypotheses[0].evidence.contains("SCAN-01"))
  assert_true(d.hypotheses[0].evidence.contains("99.0%"))
  assert_true(d.hypotheses[0].action.contains("SCAN-01"))
  assert_true(!d.load.overloaded)
  assert_true(d.load.normalized_entropy > 0.99)
  assert_true(d.load.gini < 0.01)
}

///|
test "edge extreme load skew 99 to 1 is overloaded" {
  let lines : Array[String] = []
  for i in 0..<99 {
    lines.push("@\{i} SCAN-01 OK PKG-A\{i}")
  }
  lines.push("@0 SCAN-02 OK PKG-B0")
  let load = @sortlog.analyze_load(@sortlog.parse_events(lines).events)
  @test.assert_eq(load.device_count, 2)
  @test.assert_eq(load.max_device, "SCAN-01")
  assert_true(edge_approx(load.max_share, 0.99, 0.0001))
  assert_true(load.overloaded)
  assert_true(edge_approx(load.gini, 0.49, 0.001))
  assert_true(edge_approx(load.entropy, 0.056, 0.001))
  assert_true(edge_approx(load.normalized_entropy, 0.0808, 0.001))
  assert_true(load.advice.contains("SCAN-01"))
}

///|
test "edge repeat parcel exactly two far apart not quarantined" {
  let parsed = @sortlog.parse_events([
    "@0 SCAN-01 ERR E01 TWICE", "@10000 SCAN-01 ERR E01 TWICE", "@0 SCAN-01 ERR E01 THRICE",
    "@10000 SCAN-02 ERR E01 THRICE", "@20000 SCAN-01 ERR E01 THRICE", "@5 SCAN-01 OK FINE",
  ])
  let repeats = @sortlog.find_repeat_parcels(parsed.events, 3, 300)
  @test.assert_eq(repeats.length(), 1)
  @test.assert_eq(repeats[0].barcode, "THRICE")
  @test.assert_eq(repeats[0].failures, 3)
  @test.assert_eq(repeats[0].scans, 3)
  @test.assert_eq(repeats[0].first_failure_ts, 0)
  @test.assert_eq(repeats[0].last_failure_ts, 20000)
  // Lowering the count threshold to 2 quarantines TWICE as well.
  let repeats2 = @sortlog.find_repeat_parcels(parsed.events, 2, 300)
  @test.assert_eq(repeats2.length(), 2)
  @test.assert_eq(repeats2[0].barcode, "THRICE")
  @test.assert_eq(repeats2[1].barcode, "TWICE")
}

///|
test "edge repeat short-loop gap boundary 300 vs 301 seconds" {
  let parsed = @sortlog.parse_events([
    "@0 SCAN-01 ERR E02 AT-LIMIT", "@300 SCAN-01 ERR E02 AT-LIMIT", "@0 SCAN-01 ERR E02 OVER-LIMIT",
    "@301 SCAN-01 ERR E02 OVER-LIMIT",
  ])
  let repeats = @sortlog.find_repeat_parcels(parsed.events, 3, 300)
  @test.assert_eq(repeats.length(), 1)
  @test.assert_eq(repeats[0].barcode, "AT-LIMIT")
  @test.assert_eq(repeats[0].failures, 2)
}

///|
test "edge repeat parcel mostly ok scans not quarantined" {
  let lines : Array[String] = []
  for i in 0..<10 {
    lines.push("@\{i * 1000} SCAN-01 OK MOSTLY-OK")
  }
  lines.push("@500 SCAN-01 ERR E01 MOSTLY-OK")
  lines.push("@10500 SCAN-01 ERR E01 MOSTLY-OK")
  let repeats = @sortlog.find_repeat_parcels(
    @sortlog.parse_events(lines).events,
    3,
    300,
  )
  @test.assert_eq(repeats.length(), 0)
}

///|
test "edge ean13 boundaries" {
  // Not 13 chars at all: no judgement, whatever the content.
  @test.assert_eq(@sortlog.check_ean13(""), @sortlog.BarcodeStatus::NotEan13)
  @test.assert_eq(
    @sortlog.check_ean13("690123456789"),
    @sortlog.BarcodeStatus::NotEan13,
  )
  @test.assert_eq(
    @sortlog.check_ean13("69012345678922"),
    @sortlog.BarcodeStatus::NotEan13,
  )
  // 13 chars but not all digits: bad format, not a check-digit issue.
  @test.assert_eq(
    @sortlog.check_ean13("690123456789A"),
    @sortlog.BarcodeStatus::BadFormat,
  )
  @test.assert_eq(
    @sortlog.check_ean13("ABCDEFGHIJKLM"),
    @sortlog.BarcodeStatus::BadFormat,
  )
  @test.assert_eq(
    @sortlog.check_ean13("69012345678 2"),
    @sortlog.BarcodeStatus::BadFormat,
  )
  // All-zero code is a valid EAN-13 (check digit 0).
  @test.assert_eq(@sortlog.ean13_check_digit("000000000000"), Some(0))
  @test.assert_eq(
    @sortlog.check_ean13("0000000000000"),
    @sortlog.BarcodeStatus::ValidEan13,
  )
  @test.assert_eq(
    @sortlog.check_ean13("0000000000001"),
    @sortlog.BarcodeStatus::BadCheckDigit,
  )
  // A second hand-computed vector: 123456789012 -> check digit 8.
  @test.assert_eq(@sortlog.ean13_check_digit("123456789012"), Some(8))
  @test.assert_eq(
    @sortlog.check_ean13("1234567890128"),
    @sortlog.BarcodeStatus::ValidEan13,
  )
  @test.assert_eq(
    @sortlog.check_ean13("1234567890129"),
    @sortlog.BarcodeStatus::BadCheckDigit,
  )
  // Check-digit helper refuses anything but exactly 12 digits.
  @test.assert_eq(@sortlog.ean13_check_digit(""), None)
  @test.assert_eq(@sortlog.ean13_check_digit("69012345678"), None)
  @test.assert_eq(@sortlog.ean13_check_digit("6901234567892"), None)
  @test.assert_eq(@sortlog.ean13_check_digit("69012345678A"), None)
}

///|
test "edge invalid barcode failures counted only for bad check digit" {
  let d = @sortlog.diagnose(
    @sortlog.parse_events([
      "@0 SCAN-01 ERR E01 6901234567893", // bad check digit: counts
       "@1 SCAN-01 ERR E01 6901234567892", // valid EAN-13: no
       "@2 SCAN-01 ERR E01 PKG-1", // internal id: no
       "@3 SCAN-01 ERR E01 69012345678AB", // bad format: no
       "@4 SCAN-01 OK 6901234567893", // success: never counts
    ]).events,
    @sortlog.default_config(),
  )
  @test.assert_eq(d.total, 5)
  @test.assert_eq(d.failures, 4)
  @test.assert_eq(d.invalid_barcode_failures, 1)
}

///|
test "edge timestamps heavily out of order sort stably" {
  let parsed = @sortlog.parse_events([
    "@300 SCAN-01 OK A", "@200 SCAN-01 OK B", "@100 SCAN-01 OK C", "@100 SCAN-01 OK D",
    "@50 SCAN-01 OK E",
  ])
  @test.assert_eq(parsed.out_of_order, 3)
  assert_true(
    edge_approx(@sortlog.data_quality(parsed).out_of_order_rate, 0.6, 0.0001),
  )
  // Sorted by ts; equal timestamps keep input order (C before D).
  let order = ["E", "C", "D", "B", "A"]
  for i, barcode in order {
    @test.assert_eq(parsed.events[i].barcode, barcode)
  }
  let windows = @sortlog.window_rates(parsed.events, 60)
  @test.assert_eq(windows.length(), 5)
  @test.assert_eq(windows[0].start_ts, 50)
  @test.assert_eq(windows[0].total, 3)
  @test.assert_eq(windows[1].total, 0)
  @test.assert_eq(windows[2].total, 1)
  @test.assert_eq(windows[4].total, 1)
}

///|
test "edge duplicate lines counted but events kept" {
  let parsed = @sortlog.parse_events([
    "@0 SCAN-01 OK A", "@0 SCAN-01 OK A", "@0 SCAN-01 OK A", "  @0 SCAN-01 OK A  ",
    "@1 SCAN-01 OK B", "GARBAGE", "GARBAGE",
  ])
  // Whitespace-only difference still counts as the same line, and a
  // repeated malformed line counts as both duplicate and malformed.
  @test.assert_eq(parsed.duplicate_lines, 4)
  @test.assert_eq(parsed.malformed, 2)
  @test.assert_eq(parsed.total_lines, 7)
  @test.assert_eq(parsed.events.length(), 5)
  assert_true(
    edge_approx(@sortlog.data_quality(parsed).duplicate_rate, 4.0 / 7.0, 0.0001),
  )
}

///|
test "edge csv malformed variants" {
  @test.assert_eq(@sortlog.parse_event("100,SCAN-01,ERR,E03"), None)
  @test.assert_eq(@sortlog.parse_event("100,SCAN-01,ERR,E03,PKG-1,EXTRA"), None)
  @test.assert_eq(@sortlog.parse_event("abc,SCAN-01,OK,,PKG-1"), None)
  @test.assert_eq(@sortlog.parse_event("-5,SCAN-01,OK,,PKG-1"), None)
  @test.assert_eq(@sortlog.parse_event("100,SCAN-01,ERR,,PKG-1"), None)
  @test.assert_eq(@sortlog.parse_event("100,SCAN-01,MAYBE,,PKG-1"), None)
  @test.assert_eq(@sortlog.parse_event("100,SCAN-01,OK,,"), None)
  // "-" is accepted as the empty code for OK, fields may have spaces,
  // and an empty device id parses as unknown device (like legacy).
  let dash = @sortlog.parse_event("100,SCAN-01,OK,-,PKG-1").unwrap()
  assert_true(dash.ok)
  @test.assert_eq(dash.reason, None)
  let spaced = @sortlog.parse_event(" 100 , SCAN-01 , OK , , PKG-1 ").unwrap()
  @test.assert_eq(spaced.ts, 100)
  @test.assert_eq(spaced.device, "SCAN-01")
  @test.assert_eq(spaced.barcode, "PKG-1")
  let no_device = @sortlog.parse_event("100,,OK,,PKG-1").unwrap()
  @test.assert_eq(no_device.device, "")
  assert_true(no_device.ok)
}

///|
test "edge jsonl malformed variants" {
  @test.assert_eq(@sortlog.parse_event("{}"), None)
  @test.assert_eq(@sortlog.parse_event("{status:OK}"), None)
  @test.assert_eq(
    @sortlog.parse_event(
      "{\"ts\":200,\"device\":\"SCAN-02\",\"barcode\":\"P\"}",
    ),
    None,
  )
  @test.assert_eq(
    @sortlog.parse_event(
      "{\"ts\":200,\"device\":\"SCAN-02\",\"status\":\"OK\",\"barcode\":\"\"}",
    ),
    None,
  )
  @test.assert_eq(
    @sortlog.parse_event(
      "{\"ts\":200,\"device\":\"SCAN-02\",\"status\":\"ERR\",\"barcode\":\"P\"}",
    ),
    None,
  )
  // Key order is free, unknown keys are ignored, spaces are fine.
  let shuffled = @sortlog.parse_event(
    "{\"barcode\": \"P-9\", \"status\": \"ERR\", \"code\": \"E04\", \"device\": \"SCAN-09\", \"ts\": 42, \"extra\": \"x\"}",
  ).unwrap()
  @test.assert_eq(shuffled.ts, 42)
  @test.assert_eq(shuffled.device, "SCAN-09")
  @test.assert_eq(shuffled.barcode, "P-9")
  @test.assert_eq(shuffled.reason, Some(@sortlog.Reason::NoRead))
  // No ts key: untimed event, still counts outside window algorithms.
  let untimed = @sortlog.parse_event(
    "{\"device\":\"SCAN-01\",\"status\":\"OK\",\"barcode\":\"P-1\"}",
  ).unwrap()
  @test.assert_eq(untimed.ts, -1)
  assert_true(untimed.ok)
}

///|
test "edge window boundary exactly on the minute" {
  let parsed = @sortlog.parse_events([
    "@0 SCAN-01 OK A", "@59 SCAN-01 OK B", "@60 SCAN-01 ERR E03 C", "@119 SCAN-01 OK D",
    "@120 SCAN-01 OK E",
  ])
  let windows = @sortlog.window_rates(parsed.events, 60)
  @test.assert_eq(windows.length(), 3)
  @test.assert_eq(windows[0].start_ts, 0)
  @test.assert_eq(windows[0].total, 2)
  @test.assert_eq(windows[1].start_ts, 60)
  @test.assert_eq(windows[1].total, 2)
  @test.assert_eq(windows[1].failures, 1)
  assert_true(edge_approx(windows[1].rate, 0.5, 0.0001))
  @test.assert_eq(windows[2].start_ts, 120)
  @test.assert_eq(windows[2].total, 1)
  // Windows align to the first timed event, not the wall clock:
  // starting at @60 puts @119 in window 0 and @120 in window 1.
  let shifted = @sortlog.window_rates(
    @sortlog.parse_events([
      "@60 SCAN-01 OK A", "@119 SCAN-01 OK B", "@120 SCAN-01 OK C",
    ]).events,
    60,
  )
  @test.assert_eq(shifted.length(), 2)
  @test.assert_eq(shifted[0].start_ts, 60)
  @test.assert_eq(shifted[0].total, 2)
  @test.assert_eq(shifted[1].start_ts, 120)
  @test.assert_eq(shifted[1].total, 1)
  // Degenerate window sizes yield no windows, never a crash.
  @test.assert_eq(@sortlog.window_rates(parsed.events, -60).length(), 0)
  @test.assert_eq(@sortlog.window_rates([], 60).length(), 0)
  @test.assert_eq(
    @sortlog.window_rates(@sortlog.parse_events(["OK LEGACY"]).events, 60).length(),
    0,
  )
}

///|
test "edge wilson interval zero and extreme samples" {
  let empty = @sortlog.wilson_interval(0, 0, 1.96)
  assert_true(edge_approx(empty.low, 0.0, 0.0001))
  assert_true(edge_approx(empty.high, 1.0, 0.0001))
  assert_true(edge_approx(empty.center, 0.0, 0.0001))
  let none_failed = @sortlog.wilson_interval(0, 10, 1.96)
  assert_true(none_failed.low < 0.001)
  assert_true(edge_approx(none_failed.high, 0.2775, 0.001))
  let all_failed = @sortlog.wilson_interval(10, 10, 1.96)
  assert_true(edge_approx(all_failed.low, 0.7225, 0.001))
  assert_true(edge_approx(all_failed.high, 1.0, 0.001))
  // Negative total is treated like no sample.
  let negative = @sortlog.wilson_interval(0, -5, 1.96)
  assert_true(edge_approx(negative.high, 1.0, 0.0001))
}

///|
test "edge rate comparison degenerate proportions" {
  let both_zero = @sortlog.compare_rates(0, 100, 0, 100)
  assert_true(edge_approx(both_zero.rate_a, 0.0, 0.0001))
  assert_true(edge_approx(both_zero.z, 0.0, 0.0001))
  assert_true(!both_zero.significant)
  let both_full = @sortlog.compare_rates(100, 100, 100, 100)
  assert_true(edge_approx(both_full.rate_a, 1.0, 0.0001))
  assert_true(edge_approx(both_full.z, 0.0, 0.0001))
  assert_true(!both_full.significant)
  let no_samples = @sortlog.compare_rates(0, 0, 0, 0)
  assert_true(edge_approx(no_samples.rate_a, 0.0, 0.0001))
  assert_true(edge_approx(no_samples.rate_b, 0.0, 0.0001))
  assert_true(!no_samples.significant)
}

///|
test "edge trend forecast empty single and declining" {
  let empty = @sortlog.forecast_trend([], 0.10)
  assert_true(edge_approx(empty.slope, 0.0, 0.0001))
  assert_true(edge_approx(empty.intercept, 0.0, 0.0001))
  assert_true(!empty.will_cross)
  @test.assert_eq(empty.windows_to_threshold, None)
  // One window, however bad, is not a trend: no forecast is invented.
  let single = @sortlog.forecast_trend([edge_window(0, 100, 50)], 0.10)
  assert_true(edge_approx(single.intercept, 0.5, 0.0001))
  assert_true(edge_approx(single.slope, 0.0, 0.0001))
  assert_true(!single.will_cross)
  @test.assert_eq(single.windows_to_threshold, None)
  // Two points are enough for an exact fit.
  let two = @sortlog.forecast_trend(
    [edge_window(0, 100, 0), edge_window(1, 100, 10)],
    0.20,
  )
  assert_true(edge_approx(two.slope, 0.1, 0.0001))
  assert_true(edge_approx(two.r_squared, 1.0, 0.0001))
  assert_true(two.will_cross)
  assert_true(edge_approx(two.windows_to_threshold.unwrap(), 1.0, 0.001))
  // Declining trend never crosses an upper threshold.
  let declining = @sortlog.forecast_trend(
    [edge_window(0, 100, 10), edge_window(1, 100, 5), edge_window(2, 100, 0)],
    0.20,
  )
  assert_true(declining.slope < 0.0)
  assert_true(!declining.will_cross)
  @test.assert_eq(declining.windows_to_threshold, None)
  // Empty windows (total 0) are skipped, not read as 0% or 90%.
  let with_empty = @sortlog.forecast_trend(
    [edge_window(0, 0, 0), edge_window(1, 100, 1), edge_window(2, 100, 2)],
    0.10,
  )
  assert_true(edge_approx(with_empty.slope, 0.01, 0.0001))
  assert_true(with_empty.will_cross)
}

///|
test "edge drift detection empty and single window" {
  let empty = @sortlog.detect_drift([], 0.02, 0.01, 0.10, 0.3)
  assert_true(!empty.triggered)
  @test.assert_eq(empty.level, @sortlog.AlertLevel::Normal)
  @test.assert_eq(empty.window_index, -1)
  assert_true(edge_approx(empty.ewma, 0.02, 0.0001))
  assert_true(edge_approx(empty.cusum, 0.0, 0.0001))
  assert_true(edge_approx(empty.peak_rate, 0.0, 0.0001))
  // A single catastrophic window triggers immediately and reports
  // that window's own index, not its position in the array.
  let spike = @sortlog.detect_drift(
    [edge_window(7, 100, 100)],
    0.02,
    0.01,
    0.10,
    0.3,
  )
  assert_true(spike.triggered)
  @test.assert_eq(spike.window_index, 7)
  @test.assert_eq(spike.level, @sortlog.AlertLevel::Critical)
  assert_true(edge_approx(spike.peak_rate, 1.0, 0.0001))
  // Empty windows inside the series do not dilute the CUSUM.
  let gappy = @sortlog.detect_drift(
    [edge_window(0, 0, 0), edge_window(1, 100, 2), edge_window(2, 0, 0)],
    0.02,
    0.01,
    0.10,
    0.3,
  )
  assert_true(!gappy.triggered)
  assert_true(edge_approx(gappy.cusum, 0.0, 0.0001))
}

///|
test "edge load balance empty no-device and single device" {
  let empty = @sortlog.analyze_load([])
  @test.assert_eq(empty.device_count, 0)
  assert_true(edge_approx(empty.entropy, 0.0, 0.0001))
  assert_true(edge_approx(empty.normalized_entropy, 0.0, 0.0001))
  assert_true(edge_approx(empty.gini, 0.0, 0.0001))
  @test.assert_eq(empty.max_device, "")
  assert_true(edge_approx(empty.max_share, 0.0, 0.0001))
  assert_true(!empty.overloaded)
  assert_true(empty.advice.contains("无设备数据"))
  // Legacy lines carry no device id, so they cannot skew the load.
  let legacy = @sortlog.analyze_load(
    @sortlog.parse_events(["OK A", "ERR E03 B", "OK C"]).events,
  )
  @test.assert_eq(legacy.device_count, 0)
  assert_true(!legacy.overloaded)
  let lines : Array[String] = []
  for i in 0..<100 {
    lines.push("@\{i} SCAN-ONLY OK PKG-\{i}")
  }
  let single = @sortlog.analyze_load(@sortlog.parse_events(lines).events)
  @test.assert_eq(single.device_count, 1)
  @test.assert_eq(single.max_device, "SCAN-ONLY")
  assert_true(edge_approx(single.max_share, 1.0, 0.0001))
  assert_true(edge_approx(single.normalized_entropy, 0.0, 0.0001))
  assert_true(edge_approx(single.gini, 0.0, 0.0001))
  assert_true(!single.overloaded)
  assert_true(single.advice.contains("只有一个设备"))
}

///|
test "edge streaming matches batch on mixed formats" {
  let lines = [
    "@0 SCAN-01 OK PKG-0", "@10 SCAN-02 ERR E03 PKG-1", "20,SCAN-01,ERR,E01,LOOP",
    "{\"ts\":30,\"device\":\"SCAN-02\",\"status\":\"OK\",\"barcode\":\"PKG-3\"}",
    "@70 SCAN-01 ERR E01 LOOP", "@130 SCAN-02 ERR E01 LOOP", "@140 SCAN-01 OK PKG-6",
    "OK LEGACY", "GARBAGE", "",
  ]
  let parsed = @sortlog.parse_events(lines)
  let batch = @sortlog.diagnose(parsed.events, @sortlog.default_config())
  let stream = @sortlog.new_stream_diagnoser(@sortlog.default_config())
  for line in lines {
    stream.feed_line(line) |> ignore
  }
  let streamed = stream.finish()
  @test.assert_eq(streamed.total, batch.total)
  @test.assert_eq(streamed.failures, batch.failures)
  // Only the streaming path sees raw lines, so only it counts the
  // malformed one; every aggregate over events must agree exactly.
  @test.assert_eq(streamed.malformed, 1)
  @test.assert_eq(batch.malformed, 0)
  assert_true(edge_approx(streamed.failure_rate, batch.failure_rate, 0.0001))
  assert_true(edge_approx(streamed.ci.low, batch.ci.low, 0.0001))
  assert_true(edge_approx(streamed.ci.high, batch.ci.high, 0.0001))
  @test.assert_eq(streamed.repeats.length(), batch.repeats.length())
  @test.assert_eq(streamed.repeats[0].barcode, "LOOP")
  @test.assert_eq(streamed.windows.length(), batch.windows.length())
  for i, w in batch.windows {
    @test.assert_eq(streamed.windows[i].total, w.total)
    @test.assert_eq(streamed.windows[i].failures, w.failures)
  }
  assert_true(edge_approx(streamed.drift.cusum, batch.drift.cusum, 0.0001))
  assert_true(edge_approx(streamed.drift.ewma, batch.drift.ewma, 0.0001))
  @test.assert_eq(streamed.hypotheses.length(), batch.hypotheses.length())
  for i, h in batch.hypotheses {
    @test.assert_eq(streamed.hypotheses[i].cause, h.cause)
    assert_true(edge_approx(streamed.hypotheses[i].score, h.score, 0.0001))
  }
  @test.assert_eq(streamed.load.device_count, batch.load.device_count)
  assert_true(edge_approx(streamed.load.gini, batch.load.gini, 0.0001))
  assert_true(edge_approx(streamed.trend.slope, batch.trend.slope, 0.0001))
  @test.assert_eq(streamed.device_drifts.length(), batch.device_drifts.length())
  @test.assert_eq(streamed.tracked_barcodes, batch.tracked_barcodes)
}

///|
test "edge streaming out-of-order events clamp to first window" {
  // Documented streaming assumption: events arrive roughly in time
  // order. An event earlier than the first one lands in window 0,
  // while the batch path sorts first and sees the full span. Totals
  // still agree; only the window axis differs.
  let stream = @sortlog.new_stream_diagnoser(@sortlog.default_config())
  assert_true(stream.feed_line("@300 SCAN-01 OK LATE-FIRST"))
  assert_true(stream.feed_line("@0 SCAN-01 ERR E03 EARLY-SECOND"))
  let streamed = stream.finish()
  @test.assert_eq(streamed.total, 2)
  @test.assert_eq(streamed.failures, 1)
  @test.assert_eq(streamed.windows.length(), 1)
  @test.assert_eq(streamed.windows[0].total, 2)
  let batch = @sortlog.diagnose(
    @sortlog.parse_events([
      "@300 SCAN-01 OK LATE-FIRST", "@0 SCAN-01 ERR E03 EARLY-SECOND",
    ]).events,
    @sortlog.default_config(),
  )
  @test.assert_eq(batch.total, streamed.total)
  @test.assert_eq(batch.failures, streamed.failures)
  @test.assert_eq(batch.windows.length(), 6)
  @test.assert_eq(batch.windows[0].total, 1)
  @test.assert_eq(batch.windows[5].total, 1)
}

///|
test "edge diagnose config extremes" {
  let lines = [
    "@0 SCAN-01 ERR E03 ONCE", "@10 SCAN-01 OK A", "@70 SCAN-02 OK B",
  ]
  let events = @sortlog.parse_events(lines).events
  // window_secs = 0 disables the window axis, not the whole diagnosis.
  let no_windows = @sortlog.diagnose(events, {
    ..@sortlog.default_config(),
    window_secs: 0,
  })
  @test.assert_eq(no_windows.total, 3)
  @test.assert_eq(no_windows.failures, 1)
  @test.assert_eq(no_windows.windows.length(), 0)
  assert_true(!no_windows.drift.triggered)
  @test.assert_eq(no_windows.device_drifts.length(), 2)
  @test.assert_eq(no_windows.device_drifts[0].windows.length(), 0)
  // repeat_min_failures = 1 quarantines on the first failure.
  let strict = @sortlog.diagnose(events, {
    ..@sortlog.default_config(),
    repeat_min_failures: 1,
  })
  @test.assert_eq(strict.repeats.length(), 1)
  @test.assert_eq(strict.repeats[0].barcode, "ONCE")
  // max_tracked_barcodes = 0 is clamped to 1, aggregates stay exact.
  let capped = @sortlog.diagnose(events, {
    ..@sortlog.default_config(),
    max_tracked_barcodes: 0,
  })
  @test.assert_eq(capped.total, 3)
  assert_true(capped.tracked_barcodes <= 1)
}

///|
test "edge unknown error code stays visible" {
  let ev = @sortlog.parse_event("@0 SCAN-01 ERR E99 PKG-1").unwrap()
  @test.assert_eq(ev.reason, Some(@sortlog.Reason::Unknown))
  @test.assert_eq(@sortlog.classify("E99"), @sortlog.Reason::Unknown)
  @test.assert_eq(@sortlog.classify(""), @sortlog.Reason::Unknown)
  @test.assert_eq(
    @sortlog.reason_label(@sortlog.Reason::Unknown),
    "未知原因",
  )
  let report = @sortlog.analyze(["ERR E99 X", "ERR E99 Y", "OK Z"])
  @test.assert_eq(report.unknown, 2)
  @test.assert_eq(@sortlog.top_reason(report), Some(@sortlog.Reason::Unknown))
  @test.assert_eq(@sortlog.failure_rate(report), "66.7%")
  @test.assert_eq(@sortlog.success_rate(report), "33.3%")
  // Attention threshold is strict: exactly at the rate is not over it.
  let half = @sortlog.analyze(["ERR E03 X", "OK Y"])
  assert_true(!@sortlog.needs_attention(half, 500))
  assert_true(@sortlog.needs_attention(half, 499))
}

///|
test "edge calibration sample and window boundaries" {
  // 199 scans: one short of the 200 minimum, refused as too small.
  let small : Array[String] = []
  for i in 0..<199 {
    small.push("@\{i} SCAN-01 OK PKG-\{i}")
  }
  let too_small = @sortlog.calibrate_baseline(
    @sortlog.parse_events(small).events,
    @sortlog.default_config(),
  )
  assert_true(!too_small.calibrated)
  assert_true(too_small.verdict.contains("样本不足"))
  // 200 scans inside a single window: enough scans, too few windows.
  let one_window : Array[String] = []
  for i in 0..<200 {
    one_window.push("@\{i % 60} SCAN-01 OK PKG-\{i}")
  }
  let narrow = @sortlog.calibrate_baseline(
    @sortlog.parse_events(one_window).events,
    @sortlog.default_config(),
  )
  assert_true(!narrow.calibrated)
  @test.assert_eq(narrow.sample_total, 200)
  @test.assert_eq(narrow.windows_used, 1)
  assert_true(narrow.verdict.contains("有效时间窗口不足"))
  // Failure rate exactly at the alert line is still calibratable
  // (refusal is strictly above it); flat windows clamp the CUSUM
  // allowance/threshold to their floors.
  let at_line : Array[String] = []
  for w in 0..<10 {
    for i in 0..<100 {
      if i < 10 {
        at_line.push("@\{w * 60 + i % 60} SCAN-01 ERR E03 F-\{w}-\{i}")
      } else {
        at_line.push("@\{w * 60 + i % 60} SCAN-01 OK F-\{w}-\{i}")
      }
    }
  }
  let cal = @sortlog.calibrate_baseline(
    @sortlog.parse_events(at_line).events,
    @sortlog.default_config(),
  )
  assert_true(cal.calibrated)
  assert_true(edge_approx(cal.observed_rate, 0.10, 0.0001))
  assert_true(edge_approx(cal.config.baseline_rate, 0.10, 0.0001))
  assert_true(edge_approx(cal.config.cusum_allowance, 0.005, 0.0001))
  assert_true(edge_approx(cal.config.cusum_threshold, 0.04, 0.0001))
}

///|
test "edge hostile device and barcode rendering stays valid" {
  // Device ids / barcodes come from device logs: tabs, CR, pipes and
  // backticks must not break JSON, the Markdown table or the CSV.
  let events : Array[@sortlog.Event] = [
    {
      ts: 0,
      device: "SC\tAN|01",
      barcode: "PKG`1\r2",
      ok: false,
      reason: Some(@sortlog.ScannerDirty),
    },
    {
      ts: 60,
      device: "SC\tAN|01",
      barcode: "PKG`1\r2",
      ok: false,
      reason: Some(@sortlog.ScannerDirty),
    },
    {
      ts: 120,
      device: "SC\tAN|01",
      barcode: "PKG`1\r2",
      ok: false,
      reason: Some(@sortlog.ScannerDirty),
    },
  ]
  let d = @sortlog.diagnose(events, @sortlog.default_config())
  let json = @sortlog.render_diagnosis_json(d)
  assert_true(json.contains("SC\\tAN|01"))
  assert_true(!json.contains("\t"))
  assert_true(!json.contains("\r"))
  let md = @sortlog.render_diagnosis_markdown(d)
  assert_true(md.contains("SC\tAN\\|01"))
  assert_true(md.contains("`PKG'1 2`"))
  let csv = @sortlog.render_quarantine_csv(d)
  assert_true(csv.contains("\"PKG`1\r2\",3,3,"))
}

///|
test "edge out-of-order and untimed repeat failures keep true span" {
  // Failures fed newest-first plus an untimed legacy failure: the
  // quarantine entry must keep earliest/latest timed failures
  // instead of overwriting them with an earlier or -1 timestamp.
  let events : Array[@sortlog.Event] = [
    {
      ts: 1000,
      device: "SCAN-01",
      barcode: "PKG-X",
      ok: false,
      reason: Some(@sortlog.NoRead),
    },
    {
      ts: 100,
      device: "SCAN-01",
      barcode: "PKG-X",
      ok: false,
      reason: Some(@sortlog.NoRead),
    },
    {
      ts: -1,
      device: "",
      barcode: "PKG-X",
      ok: false,
      reason: Some(@sortlog.NoRead),
    },
  ]
  let d = @sortlog.diagnose(events, @sortlog.default_config())
  @test.assert_eq(d.repeats.length(), 1)
  @test.assert_eq(d.repeats[0].first_failure_ts, 100)
  @test.assert_eq(d.repeats[0].last_failure_ts, 1000)
  let csv = @sortlog.render_quarantine_csv(d)
  assert_true(csv.contains("PKG-X,3,3,1.0000,100,1000,900,"))
}

///|
test "edge json negative or fractional ts stays untimed" {
  let neg = @sortlog.parse_event(
    "{\"ts\":-5,\"device\":\"SCAN-01\",\"status\":\"OK\",\"barcode\":\"PKG-1\"}",
  )
  match neg {
    Some(ev) => @test.assert_eq(ev.ts, -1)
    None => assert_true(false)
  }
  let frac = @sortlog.parse_event(
    "{\"ts\":1.5,\"device\":\"SCAN-01\",\"status\":\"OK\",\"barcode\":\"PKG-1\"}",
  )
  match frac {
    Some(ev) => @test.assert_eq(ev.ts, -1)
    None => assert_true(false)
  }
  let huge = @sortlog.parse_event("@99999999999999999 SCAN-01 OK PKG-1")
  assert_true(huge == None)
}

///|
test "edge wilson and compare_rates clamp out-of-range inputs" {
  let ci = @sortlog.wilson_interval(15, 10, 1.96)
  assert_true(ci.low >= 0.0 && ci.low <= ci.high && ci.high <= 1.0)
  let ci2 = @sortlog.wilson_interval(-3, 10, 0.0)
  assert_true(ci2.low >= 0.0 && ci2.high <= 1.0)
  let cmp = @sortlog.compare_rates(15, 10, 0, 10)
  assert_true(cmp.z == cmp.z)
  assert_true(cmp.rate_a <= 1.0)
  let cmp0 = @sortlog.compare_rates(0, 0, 5, 0)
  @test.assert_eq(cmp0.z, 0.0)
  assert_true(!cmp0.significant)
}

///|
test "edge diagnosis confidence labels small samples low" {
  let small = @sortlog.diagnose(
    @sortlog.parse_events([
      "@0 SCAN-01 ERR E03 PKG-1", "@1 SCAN-01 OK PKG-2", "@2 SCAN-01 OK PKG-3",
    ]).events,
    @sortlog.default_config(),
  )
  let conf = @sortlog.diagnosis_confidence(small)
  @test.assert_eq(conf.level, "low")
  assert_true(@sortlog.render_diagnosis(small).contains("结论置信度: 低"))
  assert_true(
    @sortlog.render_diagnosis_json(small).contains(
      "\"confidence\":{\"level\":\"low\"",
    ),
  )
  assert_true(
    @sortlog.render_diagnosis_markdown(small).contains("结论置信度 | 低"),
  )
  // 2000 scans at a stable 2% failure rate: narrow interval, high.
  let big_lines : Array[String] = []
  for i in 0..<2000 {
    if i % 50 == 0 {
      big_lines.push("@\{i} SCAN-01 ERR E03 PKG-\{i}")
    } else {
      big_lines.push("@\{i} SCAN-01 OK PKG-\{i}")
    }
  }
  let big = @sortlog.diagnose(
    @sortlog.parse_events(big_lines).events,
    @sortlog.default_config(),
  )
  @test.assert_eq(@sortlog.diagnosis_confidence(big).level, "high")
  assert_true(@sortlog.render_diagnosis(big).contains("结论置信度: 高"))
}

///|
test "edge deterministic malformed log stream never crashes" {
  // LCG-generated dirty stream: truncated lines, garbage, swapped
  // fields, unknown codes, overlong lines and blanks mixed with
  // valid events in all four formats. Parsing, batch diagnosis and
  // streaming must all survive, counts must conserve, and streaming
  // must agree with batch on the same input.
  let lines : Array[String] = []
  let mut state = 42421
  let mut blank = 0
  for i in 0..<4000 {
    state = (state * 25173 + 13849) % 65536
    let pick = state % 10
    if pick == 0 {
      lines.push("")
      blank += 1
    } else if pick == 1 {
      lines.push("GARBAGE \{state} ???")
    } else if pick == 2 {
      lines.push("@\{i} SCAN-0\{i % 3} ERR E99 PKG-\{i % 97}")
    } else if pick == 3 {
      lines.push("ERR")
    } else if pick == 4 {
      let mut long_line = "@\{i} SCAN-01 OK "
      for _ in 0..<40 {
        long_line = long_line + "XXXXXXXXXXXXXXXXXXXX"
      }
      lines.push(long_line)
    } else if pick == 5 {
      lines.push("\{i},SCAN-0\{i % 3},ERR,E0\{1 + i % 4},PKG-\{i % 97}")
    } else if pick == 6 {
      lines.push(
        "{\"ts\":\{i},\"device\":\"SCAN-0\{i % 3}\",\"status\":\"ERR\",\"code\":\"E03\",\"barcode\":\"PKG-\{i % 97}\"}",
      )
    } else if pick == 7 {
      lines.push("OK PKG-\{i % 97}")
    } else if pick == 8 {
      lines.push("@notanumber SCAN-01 OK PKG-1")
    } else {
      lines.push("@\{i} SCAN-0\{i % 3} OK PKG-\{i % 97}")
    }
  }
  let parsed = @sortlog.parse_events(lines)
  @test.assert_eq(parsed.total_lines, 4000 - blank)
  @test.assert_eq(parsed.events.length() + parsed.malformed, parsed.total_lines)
  let batch = @sortlog.diagnose(parsed.events, @sortlog.default_config())
  @test.assert_eq(batch.total, parsed.events.length())
  let stream = @sortlog.new_stream_diagnoser(@sortlog.default_config())
  for line in lines {
    stream.feed_line(line) |> ignore
  }
  let streamed = stream.finish()
  @test.assert_eq(streamed.total, batch.total)
  @test.assert_eq(streamed.failures, batch.failures)
  @test.assert_eq(streamed.malformed, parsed.malformed)
  @test.assert_eq(streamed.repeats.length(), batch.repeats.length())
  @test.assert_eq(streamed.device_drifts.length(), batch.device_drifts.length())
  // Every export renders without crashing on the dirty result.
  assert_true(@sortlog.render_diagnosis(batch).length() > 0)
  assert_true(@sortlog.render_diagnosis_json(batch).contains("\"total\":"))
  assert_true(@sortlog.render_diagnosis_markdown(batch).contains("置信度"))
  assert_true(
    @sortlog.render_quarantine_csv(batch).has_prefix("barcode,failures,"),
  )
}

///|
test "trend forecast refuses astronomical crossing time" {
  // Slope 1e-6/window from a 2% base: crossing the 10% line would
  // take ~80000 windows. Beyond the 10000-window cap this is no
  // effective rising trend, not a forecast.
  let windows : Array[@sortlog.WindowStat] = []
  for i in 0..<4 {
    windows.push({
      index: i,
      start_ts: i * 60,
      total: 1000000,
      failures: 20000 + i,
      rate: 0.02 + i.to_double() * 0.000001,
    })
  }
  let f = @sortlog.forecast_trend(windows, 0.10)
  assert_true(!f.will_cross)
  @test.assert_eq(f.windows_to_threshold, None)
}

///|
test "json export carries the same action items as text report" {
  let lines : Array[String] = []
  for i in 0..<12 {
    lines.push("@\{i * 10} SCAN-01 ERR E03 LOOP")
  }
  for i in 0..<20 {
    lines.push("@\{200 + i * 10} SCAN-02 OK PKG-\{i}")
  }
  let d = @sortlog.diagnose(
    @sortlog.parse_events(lines).events,
    @sortlog.default_config(),
  )
  let text = @sortlog.render_diagnosis(d)
  let json = @sortlog.render_diagnosis_json(d)
  assert_true(json.contains("\"action_items\":["))
  // Top hypothesis action and quarantine item appear in both.
  assert_true(text.contains(d.hypotheses[0].action))
  assert_true(json.contains(d.hypotheses[0].action))
  assert_true(text.contains("隔离复检名单中"))
  assert_true(json.contains("隔离复检名单中"))
  assert_true(json.contains("人工复检后再放行"))
}

///|
test "jsonl with backslash escapes is malformed, not misread" {
  let escaped = "{\"ts\":200,\"device\":\"SC\\\"AN\",\"status\":\"ERR\",\"code\":\"E01\",\"barcode\":\"PKG-3\"}"
  @test.assert_eq(@sortlog.parse_event(escaped), None)
  let parsed = @sortlog.parse_events([
    escaped, "{\"ts\":201,\"device\":\"SCAN-02\",\"status\":\"ERR\",\"code\":\"E01\",\"barcode\":\"PKG-4\"}",
  ])
  @test.assert_eq(parsed.malformed, 1)
  @test.assert_eq(parsed.events.length(), 1)
  @test.assert_eq(parsed.events[0].barcode, "PKG-4")
}
