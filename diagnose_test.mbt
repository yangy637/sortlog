///|
fn approx(a : Double, b : Double, eps : Double) -> Bool {
  let d = a - b
  (if d < 0.0 { -d } else { d }) < eps
}

///|
fn make_windows(rates : Array[Double]) -> Array[@sortlog.WindowStat] {
  let result : Array[@sortlog.WindowStat] = []
  for i, rate in rates {
    result.push({
      index: i,
      start_ts: i * 60,
      total: 100,
      failures: (rate * 100.0 + 0.5).to_int(),
      rate,
    })
  }
  result
}

///|
test "parse legacy and extended formats" {
  let legacy = @sortlog.parse_event("OK 6901").unwrap()
  @test.assert_eq(legacy.ts, -1)
  @test.assert_eq(legacy.device, "")
  assert_true(legacy.ok)
  let ext = @sortlog.parse_event("@1718 SCAN-03 ERR E03 6902").unwrap()
  @test.assert_eq(ext.ts, 1718)
  @test.assert_eq(ext.device, "SCAN-03")
  assert_true(!ext.ok)
  @test.assert_eq(ext.reason, Some(@sortlog.Reason::ScannerDirty))
}

///|
test "parse csv and jsonl formats" {
  let csv = @sortlog.parse_event("100,SCAN-01,ERR,E02,PKG-1").unwrap()
  @test.assert_eq(csv.ts, 100)
  @test.assert_eq(csv.reason, Some(@sortlog.Reason::BadOrientation))
  let csv_ok = @sortlog.parse_event("101,SCAN-01,OK,,PKG-2").unwrap()
  assert_true(csv_ok.ok)
  let json = @sortlog.parse_event(
    "{\"ts\":200,\"device\":\"SCAN-02\",\"status\":\"ERR\",\"code\":\"E01\",\"barcode\":\"PKG-3\"}",
  ).unwrap()
  @test.assert_eq(json.ts, 200)
  @test.assert_eq(json.device, "SCAN-02")
  @test.assert_eq(json.barcode, "PKG-3")
  @test.assert_eq(@sortlog.parse_event("{\"status\":\"OK\"}"), None)
  @test.assert_eq(@sortlog.parse_event("1,2,3"), None)
}

///|
test "parse batch sorts, counts malformed duplicate out-of-order" {
  let parsed = @sortlog.parse_events([
    "@120 SCAN-01 OK A", "@60 SCAN-01 OK B", "@60 SCAN-01 OK B", "GARBAGE", "OK LEGACY",
    "",
  ])
  @test.assert_eq(parsed.events.length(), 4)
  @test.assert_eq(parsed.events[0].barcode, "B")
  @test.assert_eq(parsed.events[3].barcode, "LEGACY")
  @test.assert_eq(parsed.malformed, 1)
  @test.assert_eq(parsed.duplicate_lines, 1)
  @test.assert_eq(parsed.out_of_order, 1)
  let q = @sortlog.data_quality(parsed)
  assert_true(approx(q.malformed_rate, 0.2, 0.001))
  assert_true(approx(q.duplicate_rate, 0.2, 0.001))
}

///|
test "ean13 validation" {
  @test.assert_eq(@sortlog.ean13_check_digit("690123456789"), Some(2))
  @test.assert_eq(
    @sortlog.check_ean13("6901234567892"),
    @sortlog.BarcodeStatus::ValidEan13,
  )
  @test.assert_eq(
    @sortlog.check_ean13("6901234567893"),
    @sortlog.BarcodeStatus::BadCheckDigit,
  )
  @test.assert_eq(
    @sortlog.check_ean13("69012345678AB"),
    @sortlog.BarcodeStatus::BadFormat,
  )
  @test.assert_eq(
    @sortlog.check_ean13("PKG-123"),
    @sortlog.BarcodeStatus::NotEan13,
  )
  @test.assert_eq(@sortlog.ean13_check_digit("123"), None)
}

///|
test "repeat parcels by count and by short loop" {
  let parsed = @sortlog.parse_events([
    "@0 SCAN-01 ERR E01 LOOP", "@1000 SCAN-01 ERR E01 LOOP", "@2000 SCAN-02 ERR E01 LOOP",
    "@0 SCAN-01 ERR E02 FAST", "@120 SCAN-01 ERR E02 FAST", "@0 SCAN-01 ERR E04 ONCE",
    "@10 SCAN-01 OK FINE",
  ])
  let repeats = @sortlog.find_repeat_parcels(parsed.events, 3, 300)
  @test.assert_eq(repeats.length(), 2)
  @test.assert_eq(repeats[0].barcode, "LOOP")
  @test.assert_eq(repeats[0].failures, 3)
  @test.assert_eq(repeats[1].barcode, "FAST")
}

///|
test "window rates keep empty windows and ignore legacy" {
  let parsed = @sortlog.parse_events([
    "@0 SCAN-01 OK A", "@10 SCAN-01 ERR E03 B", "@180 SCAN-01 OK C", "OK LEGACY",
  ])
  let windows = @sortlog.window_rates(parsed.events, 60)
  @test.assert_eq(windows.length(), 4)
  assert_true(approx(windows[0].rate, 0.5, 0.001))
  @test.assert_eq(windows[1].total, 0)
  assert_true(approx(windows[3].rate, 0.0, 0.001))
  @test.assert_eq(@sortlog.window_rates(parsed.events, 0).length(), 0)
}

///|
test "cusum detects gradual degradation" {
  let windows = make_windows([
    0.02, 0.03, 0.04, 0.05, 0.06, 0.08, 0.10, 0.12, 0.15,
  ])
  let drift = @sortlog.detect_drift(windows, 0.02, 0.01, 0.10, 0.3)
  assert_true(drift.triggered)
  assert_true(drift.window_index >= 0)
  assert_true(drift.ewma > 0.05)
}

///|
test "cusum quiet on stable rate" {
  let windows = make_windows([0.02, 0.01, 0.02, 0.03, 0.02, 0.01, 0.02])
  let drift = @sortlog.detect_drift(windows, 0.02, 0.01, 0.10, 0.3)
  assert_true(!drift.triggered)
  @test.assert_eq(drift.level, @sortlog.AlertLevel::Normal)
}

///|
test "wilson interval shrinks with sample size" {
  let small = @sortlog.wilson_interval(1, 10, 1.96)
  let large = @sortlog.wilson_interval(100, 1000, 1.96)
  assert_true(small.low >= 0.0 && small.high <= 1.0)
  assert_true(small.high - small.low > large.high - large.low)
  assert_true(large.low < 0.1 && large.high > 0.1)
  let empty = @sortlog.wilson_interval(0, 0, 1.96)
  assert_true(approx(empty.high, 1.0, 0.001))
}

///|
test "rate comparison significance needs sample size" {
  let big = @sortlog.compare_rates(100, 1000, 20, 1000)
  assert_true(big.significant)
  assert_true(big.z > 1.96)
  let small = @sortlog.compare_rates(1, 10, 0, 10)
  assert_true(!small.significant)
  let same = @sortlog.compare_rates(5, 100, 5, 100)
  assert_true(approx(same.z, 0.0, 0.001))
  assert_true(!@sortlog.compare_rates(0, 0, 1, 10).significant)
}

///|
test "trend forecast rising flat and already above" {
  let rising = @sortlog.forecast_trend(
    make_windows([0.01, 0.02, 0.03, 0.04, 0.05]),
    0.10,
  )
  assert_true(rising.will_cross)
  assert_true(approx(rising.slope, 0.01, 0.0001))
  assert_true(approx(rising.windows_to_threshold.unwrap(), 5.0, 0.01))
  assert_true(rising.r_squared > 0.99)
  let flat = @sortlog.forecast_trend(
    make_windows([0.03, 0.03, 0.03, 0.03]),
    0.10,
  )
  assert_true(!flat.will_cross)
  @test.assert_eq(flat.windows_to_threshold, None)
  let above = @sortlog.forecast_trend(make_windows([0.08, 0.10, 0.12]), 0.10)
  assert_true(above.will_cross)
  assert_true(approx(above.windows_to_threshold.unwrap(), 0.0, 0.001))
}

///|
test "root cause single device fault" {
  let lines : Array[String] = []
  for i in 0..<15 {
    lines.push("@\{i} SCAN-01 ERR E03 PKG-\{i}")
  }
  for i in 0..<40 {
    lines.push("@\{i} SCAN-02 OK PKG-9\{i}")
  }
  let hyps = @sortlog.diagnose_root_causes(@sortlog.parse_events(lines).events)
  @test.assert_eq(hyps.length(), 4)
  @test.assert_eq(hyps[0].cause, @sortlog.RootCause::SingleDeviceFault)
  assert_true(hyps[0].score > 0.7)
  assert_true(hyps[0].evidence.contains("SCAN-01"))
}

///|
test "root cause label batch and orientation" {
  let label_lines : Array[String] = []
  for d in 1..<=4 {
    for i in 0..<20 {
      label_lines.push("@\{i} SCAN-0\{d} OK PKG-\{d}-\{i}")
    }
    for i in 0..<5 {
      label_lines.push("@\{i} SCAN-0\{d} ERR E01 6901234567893")
    }
  }
  let label = @sortlog.diagnose_root_causes(
    @sortlog.parse_events(label_lines).events,
  )
  @test.assert_eq(label[0].cause, @sortlog.RootCause::LabelBatchProblem)
  let orient_lines : Array[String] = []
  for d in 1..<=4 {
    for i in 0..<20 {
      orient_lines.push("@\{i} SCAN-0\{d} OK PKG-\{d}-\{i}")
    }
    for i in 0..<5 {
      orient_lines.push("@\{i} SCAN-0\{d} ERR E02 PKG-X\{d}-\{i}")
    }
  }
  let orient = @sortlog.diagnose_root_causes(
    @sortlog.parse_events(orient_lines).events,
  )
  @test.assert_eq(orient[0].cause, @sortlog.RootCause::OrientationProblem)
}

///|
test "uniform failures are not blamed on one device" {
  let lines : Array[String] = []
  let codes = ["E01", "E02", "E03", "E04"]
  for d in 1..<=4 {
    for i in 0..<20 {
      lines.push("@0 SCAN-0\{d} OK PKG-\{d}-\{i}")
    }
    for i in 0..<5 {
      lines.push("@0 SCAN-0\{d} ERR \{codes[i % 4]} PKG-F\{d}-\{i}")
    }
  }
  let hyps = @sortlog.diagnose_root_causes(@sortlog.parse_events(lines).events)
  assert_true(hyps[0].cause != @sortlog.RootCause::SingleDeviceFault)
  @test.assert_eq(hyps[0].cause, @sortlog.RootCause::SystemicProblem)
  @test.assert_eq(
    @sortlog.diagnose_root_causes(@sortlog.parse_events(["OK A"]).events).length(),
    0,
  )
}

///|
test "uniform scanner failures on two devices are not single-device" {
  // Regression: scanner-type codes split evenly over two devices used
  // to rank SingleDeviceFault first and advise inspecting one scanner.
  let lines : Array[String] = []
  for d in 1..<=2 {
    for i in 0..<40 {
      lines.push("@\{i} SCAN-0\{d} OK PKG-\{d}-\{i}")
    }
    for i in 0..<10 {
      lines.push("@\{i} SCAN-0\{d} ERR E03 PKG-F\{d}-\{i}")
    }
  }
  let hyps = @sortlog.diagnose_root_causes(@sortlog.parse_events(lines).events)
  assert_true(hyps[0].cause != @sortlog.RootCause::SingleDeviceFault)
  @test.assert_eq(hyps[0].cause, @sortlog.RootCause::SystemicProblem)
  for h in hyps {
    if h.cause == @sortlog.RootCause::SingleDeviceFault {
      assert_true(h.score < 0.05)
      assert_true(h.action.contains("不建议只检修某一台"))
    }
  }
}

///|
test "near-uniform and concentrated scanner failures" {
  // 55/45 split is still essentially uniform: no single-device blame.
  let near : Array[String] = []
  for i in 0..<40 {
    near.push("@\{i} SCAN-01 OK PKG-A-\{i}")
    near.push("@\{i} SCAN-02 OK PKG-B-\{i}")
  }
  for i in 0..<11 {
    near.push("@\{i} SCAN-01 ERR E04 PKG-FA-\{i}")
  }
  for i in 0..<9 {
    near.push("@\{i} SCAN-02 ERR E04 PKG-FB-\{i}")
  }
  let near_hyps = @sortlog.diagnose_root_causes(
    @sortlog.parse_events(near).events,
  )
  assert_true(near_hyps[0].cause != @sortlog.RootCause::SingleDeviceFault)
  // 90/10 split is genuinely concentrated: single device must win.
  let conc : Array[String] = []
  for i in 0..<40 {
    conc.push("@\{i} SCAN-01 OK PKG-A-\{i}")
    conc.push("@\{i} SCAN-02 OK PKG-B-\{i}")
  }
  for i in 0..<18 {
    conc.push("@\{i} SCAN-01 ERR E03 PKG-FA-\{i}")
  }
  for i in 0..<2 {
    conc.push("@\{i} SCAN-02 ERR E03 PKG-FB-\{i}")
  }
  let conc_hyps = @sortlog.diagnose_root_causes(
    @sortlog.parse_events(conc).events,
  )
  @test.assert_eq(conc_hyps[0].cause, @sortlog.RootCause::SingleDeviceFault)
  assert_true(conc_hyps[0].score > 0.5)
  assert_true(conc_hyps[0].action.contains("SCAN-01"))
}

///|
test "load balance entropy gini overload" {
  let balanced_lines : Array[String] = []
  for d in 1..<=4 {
    for i in 0..<25 {
      balanced_lines.push("@\{i} SCAN-0\{d} OK PKG-\{d}-\{i}")
    }
  }
  let balanced = @sortlog.analyze_load(
    @sortlog.parse_events(balanced_lines).events,
  )
  assert_true(balanced.normalized_entropy > 0.99)
  assert_true(balanced.gini < 0.01)
  assert_true(!balanced.overloaded)
  let skewed_lines : Array[String] = []
  for i in 0..<90 {
    skewed_lines.push("@\{i} SCAN-01 OK PKG-A\{i}")
  }
  for i in 0..<10 {
    skewed_lines.push("@\{i} SCAN-02 OK PKG-B\{i}")
  }
  let skewed = @sortlog.analyze_load(@sortlog.parse_events(skewed_lines).events)
  assert_true(skewed.overloaded)
  @test.assert_eq(skewed.max_device, "SCAN-01")
  assert_true(skewed.gini > 0.3)
  let single = @sortlog.analyze_load(
    @sortlog.parse_events(["@0 SCAN-01 OK A"]).events,
  )
  @test.assert_eq(single.device_count, 1)
  assert_true(!single.overloaded)
}

///|
test "streaming matches batch" {
  let lines : Array[String] = []
  for w in 0..<6 {
    for i in 0..<20 {
      if i < w {
        lines.push("@\{w * 60 + i} SCAN-01 ERR E03 PKG-\{w}-\{i}")
      } else {
        lines.push("@\{w * 60 + i} SCAN-01 OK PKG-\{w}-\{i}")
      }
    }
  }
  lines.push("@5 SCAN-01 ERR E01 LOOP")
  lines.push("@65 SCAN-01 ERR E01 LOOP")
  lines.push("@125 SCAN-01 ERR E01 LOOP")
  let parsed = @sortlog.parse_events(lines)
  let batch = @sortlog.diagnose(parsed.events, @sortlog.default_config())
  let stream = @sortlog.new_stream_diagnoser(@sortlog.default_config())
  for line in lines {
    assert_true(stream.feed_line(line))
  }
  let streamed = stream.finish()
  @test.assert_eq(streamed.total, batch.total)
  @test.assert_eq(streamed.failures, batch.failures)
  @test.assert_eq(streamed.repeats.length(), batch.repeats.length())
  assert_true(approx(streamed.drift.cusum, batch.drift.cusum, 0.0001))
  @test.assert_eq(streamed.hypotheses[0].cause, batch.hypotheses[0].cause)
  assert_true(!stream.feed_line("NOT A LOG LINE AT ALL HERE"))
  @test.assert_eq(stream.finish().malformed, 1)
}

///|
test "streaming barcode table is capped with eviction" {
  let config = { ..@sortlog.default_config(), max_tracked_barcodes: 5, }
  let stream = @sortlog.new_stream_diagnoser(config)
  for i in 0..<100 {
    stream.feed_line("@\{i} SCAN-01 OK PKG-\{i}") |> ignore
  }
  assert_true(stream.tracked_barcodes() <= 5)
  @test.assert_eq(stream.finish().total, 100)
}

///|
test "diagnosis boundaries empty single all ok all fail" {
  let empty = @sortlog.diagnose([], @sortlog.default_config())
  @test.assert_eq(empty.total, 0)
  @test.assert_eq(empty.hypotheses.length(), 0)
  let single = @sortlog.diagnose(
    @sortlog.parse_events(["@0 SCAN-01 OK A"]).events,
    @sortlog.default_config(),
  )
  @test.assert_eq(single.failures, 0)
  let all_fail = @sortlog.diagnose(
    @sortlog.parse_events(["@0 SCAN-01 ERR E03 A", "@1 SCAN-01 ERR E03 B"]).events,
    @sortlog.default_config(),
  )
  assert_true(approx(all_fail.failure_rate, 1.0, 0.001))
  assert_true(all_fail.ci.high <= 1.0)
}

///|
test "same timestamp and overlong line do not crash" {
  let mut long_line = ""
  for _ in 0..<10000 {
    long_line = long_line + "x"
  }
  let parsed = @sortlog.parse_events([
    "@100 SCAN-01 OK A", "@100 SCAN-01 ERR E04 B", long_line,
  ])
  @test.assert_eq(parsed.events.length(), 2)
  @test.assert_eq(parsed.malformed, 1)
  @test.assert_eq(parsed.out_of_order, 0)
}

///|
test "large batch 12000 events" {
  let lines : Array[String] = []
  for i in 0..<12000 {
    let device = "SCAN-0\{i % 3 + 1}"
    if i % 10 == 0 {
      lines.push("@\{i} \{device} ERR E03 PKG-\{i}")
    } else {
      lines.push("@\{i} \{device} OK PKG-\{i}")
    }
  }
  let parsed = @sortlog.parse_events(lines)
  @test.assert_eq(parsed.events.length(), 12000)
  @test.assert_eq(parsed.malformed, 0)
  let d = @sortlog.diagnose(parsed.events, @sortlog.default_config())
  @test.assert_eq(d.total, 12000)
  @test.assert_eq(d.failures, 1200)
  assert_true(approx(d.failure_rate, 0.1, 0.0001))
  @test.assert_eq(d.repeats.length(), 0)
  @test.assert_eq(d.load.device_count, 3)
}

///|
test "render diagnosis markdown and json export" {
  let lines : Array[String] = []
  for w in 0..<6 {
    for i in 0..<20 {
      if i < w * 2 {
        lines.push("@\{w * 60 + i} SCAN-01 ERR E03 PKG-\{w}-\{i}")
      } else {
        lines.push("@\{w * 60 + i} SCAN-01 OK PKG-\{w}-\{i}")
      }
    }
  }
  lines.push("@5 SCAN-01 ERR E01 LOOP")
  lines.push("@65 SCAN-01 ERR E01 LOOP")
  lines.push("@125 SCAN-01 ERR E01 LOOP")
  let d = @sortlog.diagnose(
    @sortlog.parse_events(lines).events,
    @sortlog.default_config(),
  )
  let text = @sortlog.render_diagnosis(d)
  assert_true(text.contains("窗口失败率趋势图"))
  assert_true(text.contains("处置清单"))
  assert_true(text.contains("LOOP"))
  let md = @sortlog.render_diagnosis_markdown(d)
  assert_true(md.contains("# 分拣扫码故障诊断报告"))
  assert_true(md.contains("根因排序"))
  assert_true(md.contains("隔离复检名单"))
  let json = @sortlog.render_diagnosis_json(d)
  assert_true(json.contains("\"failure_rate\""))
  assert_true(json.contains("\"single_device_fault\""))
  assert_true(json.contains("\"quarantine\""))
  assert_true(json.contains("\"LOOP\""))
  assert_true(json.contains("\"ci95\""))
}

///|
test "device drill-down identifies the drifting scanner" {
  let lines : Array[String] = []
  for w in 0..<8 {
    for i in 0..<20 {
      // SCAN-BAD dirties gradually: failures per window 0,1,...,7.
      if i < w {
        lines.push("@\{w * 60 + i} SCAN-BAD ERR E03 PKG-B\{w}-\{i}")
      } else {
        lines.push("@\{w * 60 + i} SCAN-BAD OK PKG-B\{w}-\{i}")
      }
      // SCAN-OK stays healthy the whole shift.
      lines.push("@\{w * 60 + i} SCAN-OK OK PKG-O\{w}-\{i}")
    }
  }
  let events = @sortlog.parse_events(lines).events
  let devs = @sortlog.device_drifts(events, @sortlog.default_config())
  @test.assert_eq(devs.length(), 2)
  @test.assert_eq(devs[0].device, "SCAN-BAD")
  assert_true(devs[0].drift.triggered)
  @test.assert_eq(devs[0].total, 160)
  @test.assert_eq(devs[0].failures, 28)
  @test.assert_eq(devs[0].windows.length(), 8)
  @test.assert_eq(devs[0].windows[7].failures, 7)
  @test.assert_eq(devs[1].device, "SCAN-OK")
  assert_true(!devs[1].drift.triggered)
  assert_true(devs[0].drift.cusum > devs[1].drift.cusum)
  let d = @sortlog.diagnose(events, @sortlog.default_config())
  assert_true(@sortlog.render_diagnosis(d).contains("设备下钻"))
  assert_true(@sortlog.render_diagnosis(d).contains("SCAN-BAD"))
  assert_true(@sortlog.render_diagnosis_markdown(d).contains("设备下钻"))
  let json = @sortlog.render_diagnosis_json(d)
  assert_true(json.contains("\"device_drifts\""))
  assert_true(json.contains("\"SCAN-BAD\""))
}

///|
test "device drill-down empty without device ids" {
  let legacy = @sortlog.diagnose(
    @sortlog.parse_events(["OK A", "ERR E03 B"]).events,
    @sortlog.default_config(),
  )
  @test.assert_eq(legacy.device_drifts.length(), 0)
  let empty = @sortlog.diagnose([], @sortlog.default_config())
  @test.assert_eq(empty.device_drifts.length(), 0)
  assert_true(!@sortlog.render_diagnosis(empty).contains("设备下钻"))
}

///|
test "device drill-down streaming matches batch" {
  let lines : Array[String] = []
  for w in 0..<6 {
    for i in 0..<10 {
      if i < w {
        lines.push("@\{w * 60 + i} SCAN-01 ERR E03 PKG-\{w}-\{i}")
      } else {
        lines.push("@\{w * 60 + i} SCAN-01 OK PKG-\{w}-\{i}")
      }
      lines.push("@\{w * 60 + i} SCAN-02 OK PKG2-\{w}-\{i}")
    }
  }
  let batch = @sortlog.diagnose(
    @sortlog.parse_events(lines).events,
    @sortlog.default_config(),
  )
  let stream = @sortlog.new_stream_diagnoser(@sortlog.default_config())
  for line in lines {
    assert_true(stream.feed_line(line))
  }
  let streamed = stream.finish()
  @test.assert_eq(streamed.device_drifts.length(), batch.device_drifts.length())
  @test.assert_eq(
    streamed.device_drifts[0].device,
    batch.device_drifts[0].device,
  )
  assert_true(
    approx(
      streamed.device_drifts[0].drift.cusum,
      batch.device_drifts[0].drift.cusum,
      0.0001,
    ),
  )
  @test.assert_eq(
    streamed.device_drifts[0].windows.length(),
    batch.device_drifts[0].windows.length(),
  )
}

///|
test "calibration from a healthy baseline shift" {
  let lines : Array[String] = []
  let fails_per_window = [0, 4, 1, 5, 2, 0, 4, 1, 5, 2]
  for w, fails in fails_per_window {
    for i in 0..<100 {
      if i < fails {
        lines.push("@\{w * 60 + i % 60} SCAN-01 ERR E03 PKG-\{w}-\{i}")
      } else {
        lines.push("@\{w * 60 + i % 60} SCAN-01 OK PKG-\{w}-\{i}")
      }
    }
  }
  let events = @sortlog.parse_events(lines).events
  let cal = @sortlog.calibrate_baseline(events, @sortlog.default_config())
  assert_true(cal.calibrated)
  @test.assert_eq(cal.sample_total, 1000)
  @test.assert_eq(cal.sample_failures, 24)
  @test.assert_eq(cal.windows_used, 10)
  assert_true(approx(cal.observed_rate, 0.024, 0.0001))
  assert_true(approx(cal.config.baseline_rate, 0.024, 0.0001))
  assert_true(cal.config.cusum_allowance >= 0.005)
  assert_true(cal.config.cusum_allowance <= 0.05)
  assert_true(cal.config.cusum_threshold > cal.config.cusum_allowance)
  // Untouched parameters are inherited from the base config.
  @test.assert_eq(cal.config.window_secs, 60)
  assert_true(approx(cal.config.alert_rate, 0.10, 0.0001))
  let record = @sortlog.render_calibration_record(cal)
  assert_true(record.contains("参数标定记录"))
  assert_true(record.contains("已标定"))
  assert_true(record.contains("baseline_rate"))
  // The calibrated config still catches a later gradual degradation.
  let later : Array[String] = []
  for w in 0..<8 {
    for i in 0..<100 {
      if i < w * 2 {
        later.push("@\{w * 60 + i % 60} SCAN-01 ERR E03 L-\{w}-\{i}")
      } else {
        later.push("@\{w * 60 + i % 60} SCAN-01 OK L-\{w}-\{i}")
      }
    }
  }
  let d = @sortlog.diagnose(@sortlog.parse_events(later).events, cal.config)
  assert_true(d.drift.triggered)
}

///|
test "calibration refuses small or faulty baseline samples" {
  let small_lines : Array[String] = []
  for i in 0..<50 {
    small_lines.push("@\{i} SCAN-01 OK PKG-\{i}")
  }
  let small = @sortlog.calibrate_baseline(
    @sortlog.parse_events(small_lines).events,
    @sortlog.default_config(),
  )
  assert_true(!small.calibrated)
  assert_true(small.verdict.contains("样本不足"))
  assert_true(approx(small.config.baseline_rate, 0.02, 0.0001))
  // A shift failing at 20% is not a healthy baseline: calibrating on
  // it would normalise the fault, so it must be refused untouched.
  let faulty_lines : Array[String] = []
  for w in 0..<10 {
    for i in 0..<100 {
      if i < 20 {
        faulty_lines.push("@\{w * 60 + i % 60} SCAN-01 ERR E03 F-\{w}-\{i}")
      } else {
        faulty_lines.push("@\{w * 60 + i % 60} SCAN-01 OK F-\{w}-\{i}")
      }
    }
  }
  let faulty = @sortlog.calibrate_baseline(
    @sortlog.parse_events(faulty_lines).events,
    @sortlog.default_config(),
  )
  assert_true(!faulty.calibrated)
  assert_true(faulty.verdict.contains("拒绝标定"))
  assert_true(approx(faulty.config.baseline_rate, 0.02, 0.0001))
  assert_true(@sortlog.render_calibration_record(faulty).contains("未标定"))
  let empty = @sortlog.calibrate_baseline([], @sortlog.default_config())
  assert_true(!empty.calibrated)
  @test.assert_eq(empty.sample_total, 0)
}

///|
test "quarantine csv export rows header and escaping" {
  let lines = [
    "@0 SCAN-01 ERR E01 PKG-A", "@60 SCAN-01 ERR E01 PKG-A", "@120 SCAN-01 ERR E01 PKG-A",
    "@180 SCAN-01 OK PKG-A", "@0 SCAN-02 ERR E03 PKG-B", "@30 SCAN-02 ERR E03 PKG-B",
    "@0 SCAN-02 OK PKG-C",
  ]
  let d = @sortlog.diagnose(
    @sortlog.parse_events(lines).events,
    @sortlog.default_config(),
  )
  let csv = @sortlog.render_quarantine_csv(d)
  assert_true(
    csv.has_prefix(
      "barcode,failures,scans,failure_rate,first_failure_ts,last_failure_ts,span_secs,action\n",
    ),
  )
  // Failures desc: PKG-A (3/4, span 120s) before PKG-B (2/2 short loop).
  assert_true(csv.contains("PKG-A,3,4,0.7500,0,120,120,quarantine_recheck\n"))
  assert_true(csv.contains("PKG-B,2,2,1.0000,0,30,30,quarantine_recheck\n"))
  assert_true(!csv.contains("PKG-C"))
  // A barcode containing comma+quote must stay one quoted CSV field,
  // and untimed legacy failures get an empty span, not a fake duration.
  let weird = {
    ..d,
    repeats: [
      {
        barcode: "A,\"B",
        failures: 3,
        scans: 3,
        first_failure_ts: -1,
        last_failure_ts: -1,
      },
    ],
  }
  let weird_csv = @sortlog.render_quarantine_csv(weird)
  assert_true(
    weird_csv.contains("\"A,\"\"B\",3,3,1.0000,-1,-1,,quarantine_recheck\n"),
  )
}

///|
test "quarantine csv export empty list is header only" {
  let d = @sortlog.diagnose(
    @sortlog.parse_events(["@0 SCAN-01 OK PKG-1"]).events,
    @sortlog.default_config(),
  )
  @test.assert_eq(
    @sortlog.render_quarantine_csv(d),
    "barcode,failures,scans,failure_rate,first_failure_ts,last_failure_ts,span_secs,action\n",
  )
}

///|
test "html report sections chart and escaping" {
  // A hostile device id from a device log must render as text.
  let lines = [
    "@0 <script>alert(1)</script> ERR E03 PKG-1", "@10 <script>alert(1)</script> ERR E03 PKG-1",
    "@20 <script>alert(1)</script> ERR E03 PKG-1", "@70 SCAN-02 OK PKG-2", "@80 SCAN-02 OK PKG-3",
    // Barcode carrying every HTML-significant character.
     "@90 SCAN-02 ERR E01 A&B\"C<D>'E", "@100 SCAN-02 ERR E01 A&B\"C<D>'E", "@110 SCAN-02 ERR E01 A&B\"C<D>'E",
  ]
  let d = @sortlog.diagnose(
    @sortlog.parse_events(lines).events,
    @sortlog.default_config(),
  )
  let html = @sortlog.render_diagnosis_html(d)
  assert_true(html.has_prefix("<!DOCTYPE html>"))
  assert_true(html.contains("<svg"))
  assert_true(html.contains("<rect"))
  assert_true(html.contains("根因假设"))
  assert_true(html.contains("设备下钻"))
  assert_true(html.contains("隔离复检"))
  assert_true(html.contains("处置清单"))
  assert_true(html.contains("结论置信度"))
  // Escaped, never raw markup; the report itself ships no scripts.
  assert_true(html.contains("&lt;script&gt;alert(1)&lt;/script&gt;"))
  assert_true(!html.contains("<script>alert"))
  assert_true(!html.contains("<script"))
  assert_true(html.contains("A&amp;B&quot;C&lt;D&gt;&#39;E"))
  // Chart caps at the last 60 windows on long shifts.
  let long_lines : Array[String] = []
  for w in 0..<70 {
    long_lines.push("@\{w * 60} SCAN-01 OK PKG-\{w}")
  }
  let long_html = @sortlog.render_diagnosis_html(
    @sortlog.diagnose(
      @sortlog.parse_events(long_lines).events,
      @sortlog.default_config(),
    ),
  )
  assert_true(long_html.contains(">W10<"))
  assert_true(long_html.contains(">W69<"))
}

///|
test "html report empty diagnosis is safe" {
  let d = @sortlog.diagnose([], @sortlog.default_config())
  let html = @sortlog.render_diagnosis_html(d)
  assert_true(html.has_prefix("<!DOCTYPE html>"))
  assert_true(html.contains("无带时间戳事件"))
  assert_true(html.contains("无需处置"))
  assert_true(html.has_suffix("</html>\n"))
}

///|
test "p chart limits hand checked" {
  // p=0.02, n=100: SE = sqrt(0.02*0.98/100) = 0.014 exactly,
  // upper = 0.02 + 3*0.014 = 0.062, lower clamps to 0.
  let limits = @sortlog.p_chart_limits(0.02, 100)
  assert_true(approx(limits.center, 0.02, 0.0000001))
  assert_true(approx(limits.upper, 0.062, 0.0000001))
  assert_true(approx(limits.lower, 0.0, 0.0000001))
  // p=0.5, n=100: SE = 0.05, limits 0.35 / 0.65.
  let mid = @sortlog.p_chart_limits(0.5, 100)
  assert_true(approx(mid.lower, 0.35, 0.0000001))
  assert_true(approx(mid.upper, 0.65, 0.0000001))
  // Degenerate sample sizes return the widest limits, never NaN.
  let none = @sortlog.p_chart_limits(0.02, 0)
  assert_true(approx(none.lower, 0.0, 0.0000001))
  assert_true(approx(none.upper, 1.0, 0.0000001))
  let neg = @sortlog.p_chart_limits(0.02, -5)
  assert_true(approx(neg.upper, 1.0, 0.0000001))
}

///|
test "p chart violations use per window sample size" {
  // Baseline 2%, n=100 windows: upper limit 6.2%.
  let windows = make_windows([0.02, 0.07, 0.06, 0.20, 0.02])
  let violations = @sortlog.p_chart_violations(windows, 0.02)
  @test.assert_eq(violations.length(), 2)
  @test.assert_eq(violations[0], 1)
  @test.assert_eq(violations[1], 3)
  // Same 7% rate in a tiny window (n=10, upper ~15.3%) is noise.
  let tiny : Array[@sortlog.WindowStat] = [
    { index: 0, start_ts: 0, total: 10, failures: 1, rate: 0.10, },
    { index: 1, start_ts: 60, total: 0, failures: 0, rate: 0.0, },
  ]
  @test.assert_eq(@sortlog.p_chart_violations(tiny, 0.02).length(), 0)
  @test.assert_eq(@sortlog.p_chart_violations([], 0.02).length(), 0)
}

///|
test "estimate change point locates level shift" {
  // Five windows at 2%, then five at 20%: new regime starts at W5.
  let shifted = make_windows([
    0.02, 0.02, 0.02, 0.02, 0.02, 0.20, 0.20, 0.20, 0.20, 0.20,
  ])
  @test.assert_eq(@sortlog.estimate_change_point(shifted), Some(5))
  // Flat series: nothing to localise.
  let flat = make_windows([0.05, 0.05, 0.05, 0.05, 0.05, 0.05])
  @test.assert_eq(@sortlog.estimate_change_point(flat), None)
  // Too few windows / empty input.
  @test.assert_eq(
    @sortlog.estimate_change_point(make_windows([0.02, 0.20, 0.20])),
    None,
  )
  @test.assert_eq(@sortlog.estimate_change_point([]), None)
  // Empty windows inside the span are skipped, index stays truthful.
  let with_gap : Array[@sortlog.WindowStat] = [
    { index: 0, start_ts: 0, total: 100, failures: 2, rate: 0.02, },
    { index: 1, start_ts: 60, total: 100, failures: 2, rate: 0.02, },
    { index: 2, start_ts: 120, total: 0, failures: 0, rate: 0.0, },
    { index: 3, start_ts: 180, total: 100, failures: 2, rate: 0.02, },
    { index: 4, start_ts: 240, total: 100, failures: 20, rate: 0.20, },
    { index: 5, start_ts: 300, total: 100, failures: 20, rate: 0.20, },
    { index: 6, start_ts: 360, total: 100, failures: 20, rate: 0.20, },
  ]
  @test.assert_eq(@sortlog.estimate_change_point(with_gap), Some(4))
}
