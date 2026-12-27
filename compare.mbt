///|
/// Shift-over-shift comparison: did the line get better or worse
/// between two shifts, and which device moved?
///
/// A single-shift `Diagnosis` answers "what is wrong now". Handover
/// needs the delta: failure-rate change with a significance test
/// (so a 0.3pp wobble on 200 scans is not reported as a trend),
/// per-device health-score movement, devices that appeared or
/// disappeared, and whether the top root cause changed. Everything
/// is derived from two `Diagnosis` values, so batch, streaming and
/// CLI paths all compare identically.

///|
/// Health score of one device in one shift, 0 (worst) to 100
/// (best). Transparent formula, documented in docs/algorithms.md:
///
///   score = clamp(100 - 200 * failure_rate - drift_penalty, 0, 100)
///   drift_penalty = 0 (Normal) / 10 (Warning) / 25 (Critical)
///
/// A device failing at the 2% baseline with no drift scores 96; at
/// 10% failures it scores 80 before any drift penalty; at 50% it
/// scores 0. The score is a ranking aid for handover, not a
/// physical quantity.
pub fn device_health_score(device : DeviceDrift) -> Double {
  let penalty = match device.drift.level {
    Normal => 0.0
    Warning => 10.0
    Critical => 25.0
  }
  let raw = 100.0 - 200.0 * device.rate - penalty
  if raw < 0.0 {
    0.0
  } else if raw > 100.0 {
    100.0
  } else {
    raw
  }
}

///|
/// One device's movement between shift A (earlier) and shift B
/// (later). `present_a` / `present_b` distinguish "device was not
/// in that shift's log" from "device had zero failures"; the
/// missing side reports total/failures/rate/score as 0 and must be
/// read together with the presence flags.
#derive(Debug)
pub(all) struct DeviceShiftDelta {
  device : String
  present_a : Bool
  present_b : Bool
  total_a : Int32
  failures_a : Int32
  rate_a : Double
  score_a : Double
  total_b : Int32
  failures_b : Int32
  rate_b : Double
  score_b : Double
  /// rate_b - rate_a in ratio units (0.01 = 1 percentage point).
  rate_delta : Double
  /// score_b - score_a; negative means the device got worse.
  score_delta : Double
  /// Two-proportion z-test on this device alone; false when the
  /// device is missing on either side or samples are too small.
  significant : Bool
}

///|
/// Whole-line comparison of two shifts. `verdict` is one of
/// "improved" / "worsened" / "unchanged" / "insufficient_data":
/// improved/worsened require the overall rate change to be
/// statistically significant (|z| > 1.96); a non-significant move
/// is "unchanged" no matter its sign, and an empty shift on either
/// side is "insufficient_data" rather than a fake verdict.
#derive(Debug)
pub(all) struct ShiftComparison {
  total_a : Int32
  failures_a : Int32
  rate_a : Double
  total_b : Int32
  failures_b : Int32
  rate_b : Double
  rate_delta : Double
  z : Double
  significant : Bool
  verdict : String
  /// Per-device deltas, worst score movement first (devices that
  /// disappeared sort by their lost score, new devices last among
  /// equals by name) so the first row is the handover priority.
  devices : Array[DeviceShiftDelta]
  /// Top root-cause code of each shift ("" when no hypothesis,
  /// e.g. an empty or all-success shift).
  top_cause_a : String
  top_cause_b : String
  cause_changed : Bool
  repeats_a : Int32
  repeats_b : Int32
  invalid_barcode_a : Int32
  invalid_barcode_b : Int32
}

///|
fn find_device(devices : Array[DeviceDrift], name : String) -> DeviceDrift? {
  for d in devices {
    if d.device == name {
      return Some(d)
    }
  }
  None
}

///|
fn top_cause_code(d : Diagnosis) -> String {
  if d.hypotheses.length() == 0 {
    ""
  } else {
    root_cause_code(d.hypotheses[0].cause)
  }
}

///|
/// Compare shift A (earlier) with shift B (later). Pure function of
/// the two diagnoses; callers parse/diagnose each shift however
/// they like (batch or streaming) and compare the results.
pub fn compare_shifts(a : Diagnosis, b : Diagnosis) -> ShiftComparison {
  let overall = compare_rates(a.failures, a.total, b.failures, b.total)
  let verdict = if a.total <= 0 || b.total <= 0 {
    "insufficient_data"
  } else if !overall.significant {
    "unchanged"
  } else if overall.rate_b < overall.rate_a {
    "improved"
  } else {
    "worsened"
  }
  // Union of device names, A order first then B-only devices.
  let names : Array[String] = []
  for d in a.device_drifts {
    names.push(d.device)
  }
  for d in b.device_drifts {
    if find_device(a.device_drifts, d.device) is None {
      names.push(d.device)
    }
  }
  let deltas : Array[DeviceShiftDelta] = []
  for name in names {
    let da = find_device(a.device_drifts, name)
    let db = find_device(b.device_drifts, name)
    let (total_a, failures_a, rate_a, score_a) = match da {
      Some(d) => (d.total, d.failures, d.rate, device_health_score(d))
      None => (0, 0, 0.0, 0.0)
    }
    let (total_b, failures_b, rate_b, score_b) = match db {
      Some(d) => (d.total, d.failures, d.rate, device_health_score(d))
      None => (0, 0, 0.0, 0.0)
    }
    let sig = match (da, db) {
      (Some(x), Some(y)) =>
        compare_rates(x.failures, x.total, y.failures, y.total).significant
      _ => false
    }
    deltas.push({
      device: name,
      present_a: da is Some(_),
      present_b: db is Some(_),
      total_a,
      failures_a,
      rate_a,
      score_a,
      total_b,
      failures_b,
      rate_b,
      score_b,
      rate_delta: rate_b - rate_a,
      score_delta: score_b - score_a,
      significant: sig,
    })
  }
  // Worst score movement first; name breaks ties deterministically.
  deltas.sort_by(fn(x, y) {
    if x.score_delta != y.score_delta {
      if x.score_delta < y.score_delta {
        -1
      } else {
        1
      }
    } else if x.device < y.device {
      -1
    } else if x.device > y.device {
      1
    } else {
      0
    }
  })
  let cause_a = top_cause_code(a)
  let cause_b = top_cause_code(b)
  {
    total_a: a.total,
    failures_a: a.failures,
    rate_a: overall.rate_a,
    total_b: b.total,
    failures_b: b.failures,
    rate_b: overall.rate_b,
    rate_delta: overall.rate_b - overall.rate_a,
    z: overall.z,
    significant: overall.significant,
    verdict,
    devices: deltas,
    top_cause_a: cause_a,
    top_cause_b: cause_b,
    cause_changed: cause_a != cause_b,
    repeats_a: a.repeats.length(),
    repeats_b: b.repeats.length(),
    invalid_barcode_a: a.invalid_barcode_failures,
    invalid_barcode_b: b.invalid_barcode_failures,
  }
}

///|
fn signed_pct_points(delta : Double) -> String {
  let sign = if delta > 0.0 { "+" } else if delta < 0.0 { "-" } else { "" }
  "\{sign}\{pct(dabs(delta))}"
}

///|
fn signed_num1(x : Double) -> String {
  let sign = if x > 0.0 { "+" } else if x < 0.0 { "-" } else { "" }
  let tenths = (dabs(x) * 10.0 + 0.5).to_int()
  "\{sign}\{tenths / 10}.\{tenths % 10}"
}

///|
fn verdict_label(verdict : String) -> String {
  match verdict {
    "improved" => "改善（失败率显著下降）"
    "worsened" => "恶化（失败率显著上升）"
    "unchanged" => "无显著变化（差异在统计噪声内）"
    _ => "数据不足（任一班次为空，不下结论）"
  }
}

///|
/// Human-readable handover comparison. Devices are listed worst
/// health-score movement first; disappeared/new devices are called
/// out explicitly instead of being averaged away.
pub fn render_shift_comparison(c : ShiftComparison) -> String {
  let mut out = "班次对比（A=上一班 B=本班）\n"
  out = out +
    "结论: \{verdict_label(c.verdict)}\n" +
    "失败率: A \{pct(c.rate_a)}（\{c.failures_a}/\{c.total_a}） -> " +
    "B \{pct(c.rate_b)}（\{c.failures_b}/\{c.total_b}），" +
    "变化 \{signed_pct_points(c.rate_delta)}，z=\{num2(c.z)}" +
    (if c.significant { "（显著）" } else { "（不显著）" }) +
    "\n"
  out = out +
    "首要根因: A " +
    (if c.top_cause_a == "" { "无" } else { c.top_cause_a }) +
    " -> B " +
    (if c.top_cause_b == "" { "无" } else { c.top_cause_b }) +
    (if c.cause_changed { "（已变化）" } else { "" }) +
    "\n"
  out = out +
    "重复包裹隔离: A \{c.repeats_a} 件 -> B \{c.repeats_b} 件；" +
    "校验位无效失败: A \{c.invalid_barcode_a} -> B \{c.invalid_barcode_b}\n"
  if c.devices.length() == 0 {
    out = out + "设备健康: 两班均无设备字段，无逐台对比\n"
  } else {
    out = out + "设备健康（按评分变化升序，最差在前）:\n"
    for d in c.devices {
      if d.present_a && d.present_b {
        out = out +
          "  \{d.device} 评分 \{num2(d.score_a)} -> \{num2(d.score_b)}" +
          "（\{signed_num1(d.score_delta)}）失败率 \{pct(d.rate_a)} -> " +
          "\{pct(d.rate_b)}（\{signed_pct_points(d.rate_delta)}）" +
          (if d.significant { " 显著" } else { "" }) +
          "\n"
      } else if d.present_a {
        out = out +
          "  \{d.device} 本班未出现（A 评分 \{num2(d.score_a)}，" +
          "失败率 \{pct(d.rate_a)}）——确认停机/下线还是日志缺失\n"
      } else {
        out = out +
          "  \{d.device} 本班新增（B 评分 \{num2(d.score_b)}，" +
          "失败率 \{pct(d.rate_b)}）\n"
      }
    }
  }
  out
}

///|
/// Machine-readable comparison for handover/ticket systems.
/// Numbers use the same fixed 4-decimal rendering as
/// `render_diagnosis_json`, so output is byte-deterministic.
pub fn render_shift_comparison_json(c : ShiftComparison) -> String {
  let mut devs = ""
  for i, d in c.devices {
    if i > 0 {
      devs = devs + ","
    }
    devs = devs +
      "{\"device\":\"\{json_escape(d.device)}\"," +
      "\"present_a\":\{d.present_a},\"present_b\":\{d.present_b}," +
      "\"total_a\":\{d.total_a},\"failures_a\":\{d.failures_a}," +
      "\"rate_a\":\{num4(d.rate_a)},\"score_a\":\{num4(d.score_a)}," +
      "\"total_b\":\{d.total_b},\"failures_b\":\{d.failures_b}," +
      "\"rate_b\":\{num4(d.rate_b)},\"score_b\":\{num4(d.score_b)}," +
      "\"rate_delta\":\{num4(d.rate_delta)}," +
      "\"score_delta\":\{num4(d.score_delta)}," +
      "\"significant\":\{d.significant}}"
  }
  "{\"verdict\":\"\{c.verdict}\"," +
  "\"total_a\":\{c.total_a},\"failures_a\":\{c.failures_a}," +
  "\"rate_a\":\{num4(c.rate_a)}," +
  "\"total_b\":\{c.total_b},\"failures_b\":\{c.failures_b}," +
  "\"rate_b\":\{num4(c.rate_b)}," +
  "\"rate_delta\":\{num4(c.rate_delta)},\"z\":\{num4(c.z)}," +
  "\"significant\":\{c.significant}," +
  "\"top_cause_a\":\"\{json_escape(c.top_cause_a)}\"," +
  "\"top_cause_b\":\"\{json_escape(c.top_cause_b)}\"," +
  "\"cause_changed\":\{c.cause_changed}," +
  "\"repeats_a\":\{c.repeats_a},\"repeats_b\":\{c.repeats_b}," +
  "\"invalid_barcode_a\":\{c.invalid_barcode_a}," +
  "\"invalid_barcode_b\":\{c.invalid_barcode_b}," +
  "\"devices\":[\{devs}]}"
}
