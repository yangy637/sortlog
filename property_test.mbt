///|
/// Property / invariant tests over deterministic pseudo-random event
/// streams. Kept in their own file (rather than growing
/// `edge_test.mbt`) because these are not degenerate-input cases:
/// they assert invariants that must hold for *every* input, across
/// seeds, scales, failure rates and device counts. The generator is
/// a fixed LCG, so a failure reproduces identically on every target
/// and every run — no RNG seed to argue about.

///|
/// One LCG step (glibc constants), computed in Int64 so the result
/// is identical on 32-bit and 64-bit targets.
fn prop_next(state : Int32) -> Int32 {
  ((state.to_int64() * 1103515245L + 12345L) % 2147483648L).to_int()
}

///|
/// Generate `count` extended-format log lines: `devices` scanners,
/// failures with probability `fail_permille`/1000 (codes rotating
/// E01..E04 plus an unknown code), barcodes cycling through a pool
/// of `barcode_pool` ids (small pool => repeat parcels), timestamps
/// ascending at 10 events/second so windows span count/600 minutes.
fn prop_lines(
  seed : Int32,
  count : Int32,
  devices : Int32,
  fail_permille : Int32,
  barcode_pool : Int32,
) -> Array[String] {
  let lines : Array[String] = []
  let mut state = if seed <= 0 { 12345 } else { seed }
  for i in 0..<count {
    state = prop_next(state)
    let roll = state % 1000
    state = prop_next(state)
    let device = state % devices
    let barcode = "PKG-\{i % barcode_pool}"
    if roll < fail_permille {
      let code = match i % 5 {
        0 => "E01"
        1 => "E02"
        2 => "E03"
        3 => "E04"
        _ => "E99"
      }
      lines.push("@\{i / 10} SCAN-0\{device} ERR \{code} \{barcode}")
    } else {
      lines.push("@\{i / 10} SCAN-0\{device} OK \{barcode}")
    }
  }
  lines
}

///|
fn prop_in_unit(x : Double) -> Bool {
  x >= 0.0 && x <= 1.0
}

///|
/// Invariants every diagnosis must satisfy, whatever the input.
fn prop_check_invariants(d : @sortlog.Diagnosis) -> Unit raise {
  assert_true(prop_in_unit(d.failure_rate))
  assert_true(prop_in_unit(d.ci.low))
  assert_true(prop_in_unit(d.ci.high))
  assert_true(d.ci.low <= d.ci.high)
  // Wilson interval always contains the observed rate.
  assert_true(d.ci.low <= d.failure_rate + 0.0000001)
  assert_true(d.failure_rate <= d.ci.high + 0.0000001)
  assert_true(d.failures <= d.total)
  // Root-cause scores are evidence weights in [0,1], ranked desc.
  assert_true(d.hypotheses.length() <= 4)
  for i, h in d.hypotheses {
    assert_true(prop_in_unit(h.score))
    if i > 0 {
      assert_true(d.hypotheses[i - 1].score >= h.score)
    }
  }
  // Quarantine entries really are repeat failures: at least two
  // failures (the >=3 rule or the short-loop rule), never more
  // failures than scans.
  for r in d.repeats {
    assert_true(r.failures >= 2)
    assert_true(r.failures <= r.scans)
  }
  // Load metrics stay in range; drift numbers are finite.
  assert_true(prop_in_unit(d.load.normalized_entropy))
  assert_true(prop_in_unit(d.load.gini))
  assert_true(prop_in_unit(d.load.max_share))
  assert_true(d.drift.ewma == d.drift.ewma)
  assert_true(d.drift.cusum >= 0.0)
  // Confidence labelling agrees with its own thresholds.
  let conf = @sortlog.diagnosis_confidence(d)
  assert_true(
    conf.level == "low" || conf.level == "medium" || conf.level == "high",
  )
  if d.total >= 1000 && conf.ci_width <= 0.10 {
    assert_true(conf.level == "high")
  }
}

///|
test "property invariants hold across seeds scales and rates" {
  // (seed, count, devices, fail_permille, barcode_pool)
  let cases = [
    (1, 1, 1, 0, 10),
    (7, 50, 1, 900, 5),
    (42, 500, 3, 20, 400),
    (99, 3000, 5, 300, 200),
    (1234, 2000, 2, 500, 50),
    (555, 800, 4, 0, 800),
    (2026, 5000, 3, 120, 1000),
  ]
  for case in cases {
    let (seed, count, devices, permille, pool) = case
    let lines = prop_lines(seed, count, devices, permille, pool)
    let parsed = @sortlog.parse_events(lines)
    @test.assert_eq(parsed.malformed, 0)
    @test.assert_eq(parsed.events.length(), count)
    let d = @sortlog.diagnose(parsed.events, @sortlog.default_config())
    @test.assert_eq(d.total, count)
    prop_check_invariants(d)
  }
}

///|
test "property streaming equals batch on random streams" {
  let cases = [
    (11, 1500, 3, 250, 120),
    (77, 4000, 5, 80, 2000),
    (3, 300, 1, 600, 20),
  ]
  for case in cases {
    let (seed, count, devices, permille, pool) = case
    let lines = prop_lines(seed, count, devices, permille, pool)
    let parsed = @sortlog.parse_events(lines)
    let batch = @sortlog.diagnose(parsed.events, @sortlog.default_config())
    let stream = @sortlog.new_stream_diagnoser(@sortlog.default_config())
    for ev in parsed.events {
      stream.feed_event(ev)
    }
    let streamed = stream.finish()
    @test.assert_eq(streamed.total, batch.total)
    @test.assert_eq(streamed.failures, batch.failures)
    assert_true(approx(streamed.failure_rate, batch.failure_rate, 0.0000001))
    @test.assert_eq(streamed.windows.length(), batch.windows.length())
    @test.assert_eq(streamed.repeats.length(), batch.repeats.length())
    @test.assert_eq(
      streamed.device_drifts.length(),
      batch.device_drifts.length(),
    )
    @test.assert_eq(streamed.hypotheses.length(), batch.hypotheses.length())
    if batch.hypotheses.length() > 0 {
      assert_true(
        approx(
          streamed.hypotheses[0].score,
          batch.hypotheses[0].score,
          0.0000001,
        ),
      )
    }
    prop_check_invariants(streamed)
  }
}

///|
test "property exports stay well formed on random streams" {
  let cases = [(21, 1200, 3, 400, 60), (8, 2500, 4, 30, 900)]
  for case in cases {
    let (seed, count, devices, permille, pool) = case
    let lines = prop_lines(seed, count, devices, permille, pool)
    let d = @sortlog.diagnose(
      @sortlog.parse_events(lines).events,
      @sortlog.default_config(),
    )
    // JSON: no raw control characters, balanced braces/brackets
    // (generated device/barcode/evidence text contains none, so a
    // plain count is a valid balance check here).
    let json = @sortlog.render_diagnosis_json(d)
    let mut braces = 0
    let mut brackets = 0
    for c in json {
      assert_true(c.to_int() >= 32)
      match c {
        '{' => braces += 1
        '}' => braces -= 1
        '[' => brackets += 1
        ']' => brackets -= 1
        _ => ()
      }
      assert_true(braces >= 0 && brackets >= 0)
    }
    @test.assert_eq(braces, 0)
    @test.assert_eq(brackets, 0)
    assert_true(json.contains("\"action_items\""))
    // HTML: standalone document, no scripts, chart present when
    // there are timed windows.
    let html = @sortlog.render_diagnosis_html(d)
    assert_true(html.has_prefix("<!DOCTYPE html>"))
    assert_true(html.has_suffix("</html>\n"))
    assert_true(!html.contains("<script"))
    assert_true(html.contains("<svg"))
    // Markdown and text render without panicking and mention the
    // same totals.
    assert_true(@sortlog.render_diagnosis(d).contains("总计: \{count}"))
    assert_true(
      @sortlog.render_diagnosis_markdown(d).contains("| 总扫描 | \{count} |"),
    )
  }
}

///|
test "property quarantine catches repeat failures in small pools" {
  // 2000 scans over only 10 barcodes at 50% failure: every barcode
  // fails ~100 times, so all 10 must be quarantined, and the list
  // is sorted by failures descending.
  let lines = prop_lines(314, 2000, 2, 500, 10)
  let d = @sortlog.diagnose(
    @sortlog.parse_events(lines).events,
    @sortlog.default_config(),
  )
  @test.assert_eq(d.repeats.length(), 10)
  for i, r in d.repeats {
    assert_true(r.failures >= 3)
    if i > 0 {
      assert_true(d.repeats[i - 1].failures >= r.failures)
    }
  }
  // SPC helpers agree with the diagnosis windows: violations are a
  // subset of window indices, change point (if any) is one too.
  let violations = @sortlog.p_chart_violations(d.windows, 0.02)
  for v in violations {
    assert_true(v >= 0 && v < d.windows.length())
  }
  match @sortlog.estimate_change_point(d.windows) {
    Some(cp) => assert_true(cp >= 0 && cp < d.windows.length())
    None => ()
  }
}
