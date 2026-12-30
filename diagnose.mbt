///|
/// sortlog diagnosis engine.
///
/// The legacy API in `sortlog.mbt` counts failures by reason. This file
/// turns the same scan events into a *diagnosis*: which parcels keep
/// failing and should be quarantined, whether a scanner is gradually
/// degrading (EWMA + one-sided CUSUM over time windows), which root
/// cause best explains the evidence, how uncertain the failure rate is
/// (Wilson interval / two-proportion z-test), where the trend is heading
/// (least-squares forecast), and whether load is balanced across
/// devices/chutes (entropy + Gini).
///
/// Supported line formats (one event per line):
///   legacy:   `OK <barcode>` / `ERR <code> <barcode>`
///   extended: `@<ts-seconds> <device> OK <barcode>`
///             `@<ts-seconds> <device> ERR <code> <barcode>`
///   CSV:      `<ts>,<device>,OK,,<barcode>` /
///             `<ts>,<device>,ERR,<code>,<barcode>`
///   JSONL:    `{"ts":123,"device":"SCAN-01","status":"ERR",`
///             `"code":"E03","barcode":"690..."}` (flat object, no escapes)
///
/// `<device>` is a scanner or chute id. Legacy lines get ts = -1 and
/// device = "" (unknown); they still count everywhere except the
/// time-window algorithms, which need real timestamps.

///|
/// One scan event.
#derive(Eq, Debug)
pub(all) struct Event {
  ts : Int32
  device : String
  barcode : String
  ok : Bool
  reason : Reason?
}

///|
/// Result of parsing a batch of lines. Malformed lines are counted, not
/// dropped silently; `out_of_order` counts timed events whose timestamp
/// is earlier than the previous timed event, `duplicate_lines` counts
/// exact repeats of an earlier non-blank line.
#derive(Debug)
pub(all) struct ParseResult {
  events : Array[Event]
  malformed : Int32
  total_lines : Int32
  out_of_order : Int32
  duplicate_lines : Int32
}

///|
/// Data-quality rates in [0, 1] derived from a `ParseResult`.
#derive(Debug)
pub(all) struct DataQuality {
  malformed_rate : Double
  out_of_order_rate : Double
  duplicate_rate : Double
}

// ---------- small numeric helpers ----------

///|
fn clamp01(x : Double) -> Double {
  if x < 0.0 {
    0.0
  } else if x > 1.0 {
    1.0
  } else {
    x
  }
}

///|
fn dabs(x : Double) -> Double {
  if x < 0.0 {
    -x
  } else {
    x
  }
}

///|
fn dmin(a : Double, b : Double) -> Double {
  if a < b {
    a
  } else {
    b
  }
}

///|
fn dmax(a : Double, b : Double) -> Double {
  if a > b {
    a
  } else {
    b
  }
}

///|
/// Rendering guard: NaN (e.g. from an out-of-range API input that
/// slipped past a clamp) must never reach a report as garbage digits,
/// and infinities / absurd magnitudes are clamped so the fixed-point
/// formatters below cannot overflow Int32/Int64.
fn finite_clamped(x : Double) -> Double {
  if x != x {
    0.0
  } else if x > 1000000000.0 {
    1000000000.0
  } else if x < -1000000000.0 {
    -1000000000.0
  } else {
    x
  }
}

///|
/// Format a ratio as a percentage with one decimal, e.g. 0.123 -> "12.3%".
fn pct(x : Double) -> String {
  let v = finite_clamped(x)
  let tenths = (dabs(v) * 1000.0 + 0.5).to_int()
  let sign = if v < 0.0 && tenths > 0 { "-" } else { "" }
  "\{sign}\{tenths / 10}.\{tenths % 10}%"
}

///|
/// Format a Double with two decimals, e.g. 1.234 -> "1.23", -0.5 -> "-0.50".
fn num2(x : Double) -> String {
  let v = finite_clamped(x)
  let hundredths = (dabs(v) * 100.0 + 0.5).to_int()
  let sign = if v < 0.0 && hundredths > 0 { "-" } else { "" }
  let frac = hundredths % 100
  let frac_text = if frac < 10 { "0\{frac}" } else { "\{frac}" }
  "\{sign}\{hundredths / 100}.\{frac_text}"
}

///|
fn digit_value(c : Char) -> Int32 {
  match c {
    '0' => 0
    '1' => 1
    '2' => 2
    '3' => 3
    '4' => 4
    '5' => 5
    '6' => 6
    '7' => 7
    '8' => 8
    '9' => 9
    _ => -1
  }
}

///|
/// Parse a non-negative integer; None on empty/non-digit input.
fn parse_uint(text : String) -> Int32? {
  if text.length() == 0 {
    return None
  }
  let mut value = 0
  for c in text {
    let d = digit_value(c)
    if d < 0 {
      return None
    }
    if value > (2147483647 - d) / 10 {
      return None
    }
    value = value * 10 + d
  }
  Some(value)
}

///|
/// djb2 string hash, bucketed. Keeps duplicate-line detection and the
/// per-barcode table near O(1) instead of O(n) scans per event.
fn hash_bucket(text : String, buckets : Int32) -> Int32 {
  let mut h = 5381
  for c in text {
    h = (h * 33 + c.to_int()) % 1000003
  }
  h % buckets
}

// ---------- parsing ----------

///|
fn split_fields(line : String, sep : String) -> Array[String] {
  let result : Array[String] = []
  for part in line.split(sep) {
    result.push(part.trim().to_owned())
  }
  result
}

///|
fn make_event(
  ts : Int32,
  device : String,
  status : String,
  code : String,
  barcode : String,
) -> Event? {
  if barcode == "" {
    return None
  }
  match status {
    "OK" => Some({ ts, device, barcode, ok: true, reason: None, })
    "ERR" =>
      if code == "" {
        None
      } else {
        Some({ ts, device, barcode, ok: false, reason: Some(classify(code)), })
      }
    _ => None
  }
}

///|
/// Parse one line in any supported format. None = malformed/blank.
pub fn parse_event(line : String) -> Event? {
  let trimmed = line.trim().to_owned()
  if trimmed == "" {
    return None
  }
  let mut first = ' '
  for c in trimmed {
    first = c
    break
  }
  if first == '{' {
    return parse_json_event(trimmed)
  }
  if trimmed.contains(",") {
    return parse_csv_event(trimmed)
  }
  let parts = split_fields(trimmed, " ")
  let fields : Array[String] = []
  for p in parts {
    if p != "" {
      fields.push(p)
    }
  }
  if fields.length() >= 2 && fields[0].length() > 1 {
    // Extended format starts with @<ts>.
    let mut is_at = false
    for c in fields[0] {
      is_at = c == '@'
      break
    }
    if is_at {
      let ts_text = fields[0][1:].to_owned()
      match parse_uint(ts_text) {
        None => return None
        Some(ts) =>
          if fields.length() == 4 {
            return make_event(ts, fields[1], fields[2], "", fields[3])
          } else if fields.length() == 5 {
            return make_event(ts, fields[1], fields[2], fields[3], fields[4])
          } else {
            return None
          }
      }
    }
  }
  // Legacy format.
  if fields.length() == 2 {
    make_event(-1, "", fields[0], "", fields[1])
  } else if fields.length() == 3 {
    make_event(-1, "", fields[0], fields[1], fields[2])
  } else {
    None
  }
}

///|
/// CSV: ts,device,status,code,barcode (code empty or "-" for OK).
fn parse_csv_event(line : String) -> Event? {
  let f = split_fields(line, ",")
  if f.length() != 5 {
    return None
  }
  match parse_uint(f[0]) {
    None => None
    Some(ts) => {
      let code = if f[3] == "-" { "" } else { f[3] }
      make_event(ts, f[1], f[2], code, f[4])
    }
  }
}

///|
/// JSON Lines subset: flat object with string/number values, no escapes.
/// Keys: ts (number), device, status, code, barcode (strings).
/// A backslash means the line uses JSON string escapes, which this
/// subset parser cannot tokenise correctly (an escaped quote would
/// shift every following field). Reject it honestly as malformed
/// instead of silently misreading device/status/barcode.
fn parse_json_event(line : String) -> Event? {
  if line.contains("\\") {
    return None
  }
  let tokens = split_fields(line, "\"")
  let mut ts = -1
  let mut device = ""
  let mut status = ""
  let mut code = ""
  let mut barcode = ""
  let mut i = 0
  while i < tokens.length() {
    let key = tokens[i]
    if key == "ts" && i + 1 < tokens.length() {
      // Next token looks like ":123," or ":123}". Parse it exactly:
      // a negative or fractional ts is not a valid timestamp and must
      // stay untimed (-1), never silently become a positive one.
      let mut raw = tokens[i + 1].trim().to_owned()
      if raw.has_prefix(":") {
        raw = raw[1:].to_owned().trim().to_owned()
      }
      if raw.has_suffix(",") || raw.has_suffix("}") {
        raw = raw[:raw.length() - 1].to_owned().trim().to_owned()
      }
      match parse_uint(raw) {
        Some(v) => ts = v
        None => ()
      }
    } else if (
        key == "device" || key == "status" || key == "code" || key == "barcode"
      ) &&
      i + 2 < tokens.length() {
      let value = tokens[i + 2]
      if key == "device" {
        device = value
      } else if key == "status" {
        status = value
      } else if key == "code" {
        code = value
      } else {
        barcode = value
      }
    }
    i += 1
  }
  if status == "" || barcode == "" {
    None
  } else {
    make_event(ts, device, status, code, barcode)
  }
}

///|
/// Parse a batch: events sorted by timestamp (stable; untimed legacy
/// events keep input order at the end), plus data-quality counters.
pub fn parse_events(lines : Array[String]) -> ParseResult {
  let events : Array[Event] = []
  // Bucket count scales with input: a fixed 1024 buckets makes
  // duplicate detection quadratic on million-line logs (measured
  // in docs/benchmarks.md).
  let bucket_count = if lines.length() / 16 < 1024 {
    1024
  } else if lines.length() / 16 > 65536 {
    65536
  } else {
    lines.length() / 16
  }
  let seen_buckets : Array[Array[String]] = []
  for _ in 0..<bucket_count {
    seen_buckets.push([])
  }
  let mut malformed = 0
  let mut total_lines = 0
  let mut out_of_order = 0
  let mut duplicate_lines = 0
  let mut last_ts = -1
  for line in lines {
    let trimmed = line.trim().to_owned()
    if trimmed == "" {
      continue
    }
    total_lines += 1
    let bucket = seen_buckets[hash_bucket(trimmed, bucket_count)]
    let mut dup = false
    for s in bucket {
      if s == trimmed {
        dup = true
        break
      }
    }
    if dup {
      duplicate_lines += 1
    } else {
      bucket.push(trimmed)
    }
    match parse_event(trimmed) {
      None => malformed += 1
      Some(ev) => {
        if ev.ts >= 0 {
          if last_ts >= 0 && ev.ts < last_ts {
            out_of_order += 1
          }
          last_ts = ev.ts
        }
        events.push(ev)
      }
    }
  }
  // Stable insertion sort by ts; untimed (-1) go last.
  let key = fn(ev : Event) -> Int32 {
    if ev.ts < 0 {
      2147483647
    } else {
      ev.ts
    }
  }
  let mut i = 1
  while i < events.length() {
    let cur = events[i]
    let mut j = i - 1
    while j >= 0 && key(events[j]) > key(cur) {
      events[j + 1] = events[j]
      j -= 1
    }
    events[j + 1] = cur
    i += 1
  }
  { events, malformed, total_lines, out_of_order, duplicate_lines, }
}

///|
pub fn data_quality(parsed : ParseResult) -> DataQuality {
  let n = parsed.total_lines.to_double()
  if parsed.total_lines == 0 {
    { malformed_rate: 0.0, out_of_order_rate: 0.0, duplicate_rate: 0.0, }
  } else {
    {
      malformed_rate: parsed.malformed.to_double() / n,
      out_of_order_rate: parsed.out_of_order.to_double() / n,
      duplicate_rate: parsed.duplicate_lines.to_double() / n,
    }
  }
}

// ---------- EAN-13 barcode validation ----------

///|
/// EAN-13 validation outcome. `NotEan13` means the code is not a
/// 13-digit candidate at all (e.g. an internal parcel id), so no
/// judgement is made; `BadCheckDigit` means the label itself is
/// invalid, which is a label problem, not a scanner problem.
#derive(Eq, Debug)
pub(all) enum BarcodeStatus {
  ValidEan13
  BadCheckDigit
  BadFormat
  NotEan13
}

///|
/// Expected EAN-13 check digit for the first 12 digits, if all digits.
pub fn ean13_check_digit(first12 : String) -> Int32? {
  if first12.length() != 12 {
    return None
  }
  let mut sum = 0
  let mut pos = 0
  for c in first12 {
    let d = digit_value(c)
    if d < 0 {
      return None
    }
    // Positions are 1-based from the left; even positions weigh 3.
    sum += if pos % 2 == 1 { d * 3 } else { d }
    pos += 1
  }
  Some((10 - sum % 10) % 10)
}

///|
pub fn check_ean13(code : String) -> BarcodeStatus {
  if code.length() != 13 {
    return NotEan13
  }
  let digits : Array[Int32] = []
  for c in code {
    let d = digit_value(c)
    if d < 0 {
      return BadFormat
    }
    digits.push(d)
  }
  let first12 = code[0:12].to_owned()
  match ean13_check_digit(first12) {
    Some(expected) =>
      if expected == digits[12] {
        ValidEan13
      } else {
        BadCheckDigit
      }
    None => BadFormat
  }
}

///|
/// A parcel that keeps failing and should be quarantined for manual
/// re-check instead of looping around the sorting line.
#derive(Debug)
pub(all) struct RepeatParcel {
  barcode : String
  failures : Int32
  scans : Int32
  first_failure_ts : Int32
  last_failure_ts : Int32
}

///|
/// Internal per-barcode aggregate shared by batch and streaming paths.
pub struct BarcodeStat {
  barcode : String
  mut scans : Int32
  mut failures : Int32
  mut first_failure_ts : Int32
  mut last_failure_ts : Int32
  mut min_failure_gap : Int32
}

///|
fn barcode_stat_new(barcode : String) -> BarcodeStat {
  {
    barcode,
    scans: 0,
    failures: 0,
    first_failure_ts: -1,
    last_failure_ts: -1,
    min_failure_gap: -1,
  }
}

///|
fn barcode_stat_add(stat : BarcodeStat, ev : Event) -> Unit {
  stat.scans += 1
  if !ev.ok {
    if ev.ts >= 0 {
      // Keep the true earliest/latest failure timestamps even when
      // events arrive out of order or an untimed legacy failure is
      // mixed in: overwriting last_failure_ts with an earlier (or
      // -1) value would corrupt the quarantine span and the
      // short-loop gap. The gap uses the distance to the previous
      // timed failure, which is exact for ordered input.
      if stat.first_failure_ts < 0 || ev.ts < stat.first_failure_ts {
        stat.first_failure_ts = ev.ts
      }
      if stat.last_failure_ts >= 0 {
        let gap = if ev.ts >= stat.last_failure_ts {
          ev.ts - stat.last_failure_ts
        } else {
          stat.last_failure_ts - ev.ts
        }
        if stat.min_failure_gap < 0 || gap < stat.min_failure_gap {
          stat.min_failure_gap = gap
        }
      }
      if ev.ts > stat.last_failure_ts {
        stat.last_failure_ts = ev.ts
      }
    }
    stat.failures += 1
  }
}

///|
/// Quarantine rule: at least `min_failures` failures, or at least two
/// failures no more than `window_secs` apart (short-loop recirculation).
fn is_repeat(
  stat : BarcodeStat,
  min_failures : Int32,
  window_secs : Int32,
) -> Bool {
  stat.failures >= min_failures ||
  (
    stat.failures >= 2 &&
    stat.min_failure_gap >= 0 &&
    stat.min_failure_gap <= window_secs
  )
}

///|
fn repeats_from_stats(
  stats : Array[BarcodeStat],
  min_failures : Int32,
  window_secs : Int32,
) -> Array[RepeatParcel] {
  let result : Array[RepeatParcel] = []
  for s in stats {
    if is_repeat(s, min_failures, window_secs) {
      result.push({
        barcode: s.barcode,
        failures: s.failures,
        scans: s.scans,
        first_failure_ts: s.first_failure_ts,
        last_failure_ts: s.last_failure_ts,
      })
    }
  }
  // Deterministic order: failures desc, then barcode asc.
  let mut i = 1
  while i < result.length() {
    let cur = result[i]
    let mut j = i - 1
    while j >= 0 &&
          (
            result[j].failures < cur.failures ||
            (
              result[j].failures == cur.failures &&
              result[j].barcode > cur.barcode
            )
          ) {
      result[j + 1] = result[j]
      j -= 1
    }
    result[j + 1] = cur
    i += 1
  }
  result
}

///|
/// Find repeat-failing parcels in a batch of events.
pub fn find_repeat_parcels(
  events : Array[Event],
  min_failures : Int32,
  window_secs : Int32,
) -> Array[RepeatParcel] {
  let config = {
    ..default_config(),
    repeat_min_failures: min_failures,
    repeat_window_secs: window_secs,
    max_tracked_barcodes: events.length() + 1,
  }
  diagnose(events, config).repeats
}

// ---------- time windows + drift detection ----------

///|
/// Failure statistics for one fixed-length time window.
#derive(Debug)
pub(all) struct WindowStat {
  index : Int32
  start_ts : Int32
  total : Int32
  failures : Int32
  rate : Double
}

///|
/// Bucket timed events into windows of `window_secs` seconds, aligned
/// to the first timed event. Empty windows inside the span are kept
/// (rate 0) so trend/drift algorithms see the real time axis.
/// Untimed legacy events are ignored here.
pub fn window_rates(
  events : Array[Event],
  window_secs : Int32,
) -> Array[WindowStat] {
  let result : Array[WindowStat] = []
  if window_secs <= 0 {
    return result
  }
  let mut origin = -1
  for ev in events {
    if ev.ts >= 0 && (origin < 0 || ev.ts < origin) {
      origin = ev.ts
    }
  }
  if origin < 0 {
    return result
  }
  let totals : Array[Int32] = []
  let fails : Array[Int32] = []
  for ev in events {
    if ev.ts < 0 {
      continue
    }
    let idx = (ev.ts - origin) / window_secs
    while totals.length() <= idx {
      totals.push(0)
      fails.push(0)
    }
    totals[idx] += 1
    if !ev.ok {
      fails[idx] += 1
    }
  }
  for i, total in totals {
    result.push({
      index: i,
      start_ts: origin + i * window_secs,
      total,
      failures: fails[i],
      rate: if total == 0 {
        0.0
      } else {
        fails[i].to_double() / total.to_double()
      },
    })
  }
  result
}

///|
#derive(Eq, Debug)
pub(all) enum AlertLevel {
  Normal
  Warning
  Critical
}

///|
/// Drift evidence: EWMA of the window failure rate and one-sided upper
/// CUSUM `S = max(0, S + rate - baseline - allowance)`. CUSUM catches
/// small persistent upward shifts (a scanner window slowly dirtying)
/// that a fixed threshold on a single window would miss, while the
/// allowance term keeps ordinary noise from accumulating.
#derive(Debug)
pub(all) struct DriftAlert {
  level : AlertLevel
  triggered : Bool
  window_index : Int32
  ewma : Double
  cusum : Double
  baseline : Double
  peak_rate : Double
}

///|
pub fn detect_drift(
  windows : Array[WindowStat],
  baseline : Double,
  allowance : Double,
  threshold : Double,
  alpha : Double,
) -> DriftAlert {
  let mut ewma = baseline
  let mut cusum = 0.0
  let mut peak = 0.0
  let mut trigger_window = -1
  for w in windows {
    if w.total == 0 {
      continue
    }
    ewma = alpha * w.rate + (1.0 - alpha) * ewma
    cusum = dmax(0.0, cusum + w.rate - baseline - allowance)
    peak = dmax(peak, w.rate)
    if trigger_window < 0 && cusum > threshold {
      trigger_window = w.index
    }
  }
  let triggered = trigger_window >= 0
  let level = if cusum > 2.0 * threshold ||
    (triggered && ewma > baseline + 4.0 * allowance + threshold) {
    Critical
  } else if triggered || cusum > threshold / 2.0 {
    Warning
  } else {
    Normal
  }
  {
    level,
    triggered,
    window_index: trigger_window,
    ewma,
    cusum,
    baseline,
    peak_rate: peak,
  }
}

///|
/// Window-level drill-down for one device: its own window series
/// (aligned to the global window origin, empty windows kept) plus the
/// same EWMA/CUSUM drift evidence computed on that series alone.
/// This answers "which scanner is degrading" instead of only
/// "the line as a whole is degrading": a healthy device diluted by a
/// dirty neighbour no longer masks it, and a line-wide label problem
/// shows up as every device drifting together rather than one outlier.
#derive(Debug)
pub(all) struct DeviceDrift {
  device : String
  total : Int32
  failures : Int32
  rate : Double
  windows : Array[WindowStat]
  drift : DriftAlert
}

///|
/// Per-device drift drill-down for a batch of events, sorted by CUSUM
/// evidence descending (EWMA, then failures, break ties), so the
/// first entry is the device to inspect first. Events without a
/// device id are ignored; untimed events count in total/failures but
/// not in the window series.
pub fn device_drifts(
  events : Array[Event],
  config : DiagnoseConfig,
) -> Array[DeviceDrift] {
  diagnose(events, config).device_drifts
}

// ---------- statistical inference ----------

///|
#derive(Debug)
pub(all) struct ConfidenceInterval {
  low : Double
  high : Double
  center : Double
}

///|
/// Wilson score interval for a binomial proportion. Unlike the naive
/// normal interval it stays inside [0, 1] and behaves for small samples
/// and rates near 0 — exactly the regime of scan failure rates.
/// `z` = 1.96 gives roughly 95% confidence.
pub fn wilson_interval(
  failures : Int32,
  total : Int32,
  z : Double,
) -> ConfidenceInterval {
  if total <= 0 {
    return { low: 0.0, high: 1.0, center: 0.0, }
  }
  // Clamp out-of-range inputs instead of returning NaN: failures
  // outside [0, total] would make p*(1-p) negative, and a
  // non-positive/NaN z is not a confidence level.
  let z = if z > 0.0 { z } else { 1.96 }
  let failures = if failures < 0 {
    0
  } else if failures > total {
    total
  } else {
    failures
  }
  let n = total.to_double()
  let p = failures.to_double() / n
  let z2 = z * z
  let denom = 1.0 + z2 / n
  let center = (p + z2 / (2.0 * n)) / denom
  let margin = z *
    @math.pow(p * (1.0 - p) / n + z2 / (4.0 * n * n), 0.5) /
    denom
  { low: clamp01(center - margin), high: clamp01(center + margin), center, }
}

///|
#derive(Debug)
pub(all) struct RateComparison {
  rate_a : Double
  rate_b : Double
  z : Double
  significant : Bool
}

///|
/// Two-proportion z-test (pooled, normal approximation): is device/shift
/// A's failure rate really different from B's, or is it small-sample
/// noise? Significant when |z| > 1.96 (roughly 95%).
pub fn compare_rates(
  failures_a : Int32,
  total_a : Int32,
  failures_b : Int32,
  total_b : Int32,
) -> RateComparison {
  if total_a <= 0 || total_b <= 0 {
    return { rate_a: 0.0, rate_b: 0.0, z: 0.0, significant: false, }
  }
  // Clamp out-of-range failure counts so rates stay in [0, 1] and
  // the pooled standard error can never go NaN.
  let failures_a = if failures_a < 0 {
    0
  } else if failures_a > total_a {
    total_a
  } else {
    failures_a
  }
  let failures_b = if failures_b < 0 {
    0
  } else if failures_b > total_b {
    total_b
  } else {
    failures_b
  }
  let na = total_a.to_double()
  let nb = total_b.to_double()
  let rate_a = failures_a.to_double() / na
  let rate_b = failures_b.to_double() / nb
  let pooled = (failures_a + failures_b).to_double() / (na + nb)
  if pooled <= 0.0 || pooled >= 1.0 {
    return { rate_a, rate_b, z: 0.0, significant: false, }
  }
  let se = @math.pow(pooled * (1.0 - pooled) * (1.0 / na + 1.0 / nb), 0.5)
  let z = (rate_a - rate_b) / se
  { rate_a, rate_b, z, significant: dabs(z) > 1.96, }
}

// ---------- trend forecast ----------

///|
/// Least-squares fit of window failure rate vs window index.
/// `windows_to_threshold` is None when there is no upward trend —
/// the engine refuses to forecast a crossing that the data does not
/// support. It is 0 when the fitted line is already at/above threshold.
#derive(Debug)
pub(all) struct TrendForecast {
  slope : Double
  intercept : Double
  r_squared : Double
  will_cross : Bool
  windows_to_threshold : Double?
}

///|
pub fn forecast_trend(
  windows : Array[WindowStat],
  threshold : Double,
) -> TrendForecast {
  let xs : Array[Double] = []
  let ys : Array[Double] = []
  for w in windows {
    if w.total > 0 {
      xs.push(w.index.to_double())
      ys.push(w.rate)
    }
  }
  let n = xs.length()
  if n < 2 {
    return {
      slope: 0.0,
      intercept: if n == 1 {
        ys[0]
      } else {
        0.0
      },
      r_squared: 0.0,
      will_cross: false,
      windows_to_threshold: None,
    }
  }
  let mut sx = 0.0
  let mut sy = 0.0
  for i in 0..<n {
    sx += xs[i]
    sy += ys[i]
  }
  let mx = sx / n.to_double()
  let my = sy / n.to_double()
  let mut sxx = 0.0
  let mut sxy = 0.0
  let mut syy = 0.0
  for i in 0..<n {
    let dx = xs[i] - mx
    let dy = ys[i] - my
    sxx += dx * dx
    sxy += dx * dy
    syy += dy * dy
  }
  if sxx <= 0.0 {
    return {
      slope: 0.0,
      intercept: my,
      r_squared: 0.0,
      will_cross: false,
      windows_to_threshold: None,
    }
  }
  let slope = sxy / sxx
  let intercept = my - slope * mx
  let r2 = if syy <= 0.0 { 0.0 } else { clamp01(sxy * sxy / (sxx * syy)) }
  let last_x = xs[n - 1]
  let fitted_last = intercept + slope * last_x
  if fitted_last >= threshold {
    {
      slope,
      intercept,
      r_squared: r2,
      will_cross: true,
      windows_to_threshold: Some(0.0),
    }
  } else if slope <= 0.0000001 {
    {
      slope,
      intercept,
      r_squared: r2,
      will_cross: false,
      windows_to_threshold: None,
    }
  } else {
    let cross_x = (threshold - intercept) / slope
    let wait = dmax(0.0, cross_x - last_x)
    if wait > 10000.0 {
      // Cap: a barely-rising slope (e.g. 2e-7/window) extrapolates
      // to an astronomical crossing time. Beyond 10000 windows
      // (about 7 days of 1-minute windows) the linear fit carries
      // no actionable signal, so report no effective rising trend
      // instead of inventing a crossing date.
      {
        slope,
        intercept,
        r_squared: r2,
        will_cross: false,
        windows_to_threshold: None,
      }
    } else {
      {
        slope,
        intercept,
        r_squared: r2,
        will_cross: true,
        windows_to_threshold: Some(wait),
      }
    }
  }
}

// ---------- load balance ----------

///|
/// Load distribution across devices/chutes. Shannon entropy (and its
/// normalised form, 1 = perfectly even) plus the Gini coefficient
/// (0 = even, towards 1 = concentrated) quantify single-point overload
/// instead of eyeballing raw counts.
#derive(Debug)
pub(all) struct LoadBalance {
  device_count : Int32
  entropy : Double
  normalized_entropy : Double
  gini : Double
  max_device : String
  max_share : Double
  overloaded : Bool
  advice : String
}

///|
fn load_from_totals(
  names : Array[String],
  totals : Array[Int32],
) -> LoadBalance {
  let n = names.length()
  let mut sum = 0
  for t in totals {
    sum += t
  }
  if n == 0 || sum == 0 {
    return {
      device_count: n,
      entropy: 0.0,
      normalized_entropy: 0.0,
      gini: 0.0,
      max_device: "",
      max_share: 0.0,
      overloaded: false,
      advice: "无设备数据，无法判断负载均衡",
    }
  }
  let mut entropy = 0.0
  let mut max_share = 0.0
  let mut max_device = ""
  for i in 0..<n {
    let p = totals[i].to_double() / sum.to_double()
    if p > 0.0 {
      entropy -= p * @math.ln(p)
    }
    if p > max_share {
      max_share = p
      max_device = names[i]
    }
  }
  let normalized = if n > 1 {
    clamp01(entropy / @math.ln(n.to_double()))
  } else {
    0.0
  }
  let mean = sum.to_double() / n.to_double()
  let mut diff_sum = 0.0
  for i in 0..<n {
    for j in 0..<n {
      diff_sum += dabs(totals[i].to_double() - totals[j].to_double())
    }
  }
  let gini = diff_sum / (2.0 * n.to_double() * n.to_double() * mean)
  let overloaded = n >= 2 && max_share > 1.5 / n.to_double() && max_share > 0.4
  let advice = if overloaded {
    "设备 \{max_device} 承担 \{pct(max_share)} 负载，超过均分1.5倍，建议向其他分拣口分流并检查该口排队"
  } else if n == 1 {
    "只有一个设备有数据，无法分流；单点故障风险需靠备机"
  } else {
    "负载分布基本均衡，无需分流"
  }
  {
    device_count: n,
    entropy,
    normalized_entropy: normalized,
    gini,
    max_device,
    max_share,
    overloaded,
    advice,
  }
}

///|
/// Analyse load balance across devices/chutes in a batch of events.
/// Events without a device id are ignored here.
pub fn analyze_load(events : Array[Event]) -> LoadBalance {
  let names : Array[String] = []
  let totals : Array[Int32] = []
  for ev in events {
    if ev.device == "" {
      continue
    }
    let mut idx = -1
    for i, name in names {
      if name == ev.device {
        idx = i
        break
      }
    }
    if idx < 0 {
      names.push(ev.device)
      totals.push(1)
    } else {
      totals[idx] += 1
    }
  }
  load_from_totals(names, totals)
}

// ---------- root-cause inference ----------

///|
#derive(Eq, Debug)
pub(all) enum RootCause {
  SingleDeviceFault
  LabelBatchProblem
  OrientationProblem
  SystemicProblem
}

///|
pub fn root_cause_label(cause : RootCause) -> String {
  match cause {
    SingleDeviceFault => "单设备故障（清洁/检修扫描头）"
    LabelBatchProblem => "面单批次问题（条码印刷/破损）"
    OrientationProblem => "上件姿态问题（摆正/上件培训）"
    SystemicProblem => "系统性问题（全线排查）"
  }
}

///|
/// One ranked root-cause hypothesis with explainable evidence.
/// `score` is in [0, 1]; formulas are documented in README.
#derive(Debug)
pub(all) struct Hypothesis {
  cause : RootCause
  score : Double
  evidence : String
  action : String
}

///|
/// Aggregated features the root-cause scoring consumes. Batch and
/// streaming paths both build this, so they cannot disagree.
priv struct Features {
  total : Int32
  failures : Int32
  barcode_damaged : Int32
  bad_orientation : Int32
  scanner_dirty : Int32
  no_read : Int32
  invalid_barcode_failures : Int32
  device_names : Array[String]
  device_failures : Array[Int32]
  burst_share : Double
}

///|
fn hypotheses_from_features(f : Features) -> Array[Hypothesis] {
  let result : Array[Hypothesis] = []
  if f.failures == 0 || f.total == 0 {
    return result
  }
  let fails = f.failures.to_double()
  let rate = fails / f.total.to_double()
  let label_share = f.barcode_damaged.to_double() / fails
  let orient_share = f.bad_orientation.to_double() / fails
  let scanner_share = (f.scanner_dirty + f.no_read).to_double() / fails
  let invalid_share = f.invalid_barcode_failures.to_double() / fails
  let mut max_reason_share = label_share
  max_reason_share = dmax(max_reason_share, orient_share)
  max_reason_share = dmax(max_reason_share, scanner_share)
  // Device concentration of failures: max share + Herfindahl index.
  let mut device_failures_total = 0
  for x in f.device_failures {
    device_failures_total += x
  }
  let mut max_device_share = 0.0
  let mut hhi = 0.0
  let mut max_device = ""
  if device_failures_total > 0 {
    for i, x in f.device_failures {
      let share = x.to_double() / device_failures_total.to_double()
      hhi += share * share
      if share > max_device_share {
        max_device_share = share
        max_device = f.device_names[i]
      }
    }
  }
  // Concentration must be measured against the uniform baseline:
  // failures split evenly over n devices give HHI = 1/n, which is
  // evidence *against* a single-device fault, not for it. Normalizing
  // HHI by that baseline maps uniform spread to 0 and all failures on
  // one device to 1, for any device count.
  let mut failing_devices = 0
  for x in f.device_failures {
    if x > 0 {
      failing_devices += 1
    }
  }
  let concentration = if failing_devices >= 2 {
    let baseline = 1.0 / failing_devices.to_double()
    clamp01((hhi - baseline) / (1.0 - baseline))
  } else if failing_devices == 1 && f.device_names.length() >= 2 {
    // Other devices were seen and never failed: maximally concentrated.
    1.0
  } else if failing_devices == 1 {
    // Only one device in the whole log: concentration cannot be
    // judged against peers, so stay neutral instead of exonerating
    // or blaming it outright.
    0.5
  } else {
    0.0
  }
  let dispersion = if device_failures_total > 0 {
    1.0 - concentration
  } else {
    0.5
  }
  // Scanner-type codes only support a single-device verdict when the
  // failures actually concentrate on that device; uniform scanner
  // failures across devices must not blame one scanner.
  let device_score = if device_failures_total > 0 {
    clamp01(concentration * (0.55 + 0.45 * scanner_share))
  } else {
    clamp01(0.30 * scanner_share)
  }
  let label_score = clamp01(
    0.65 * label_share + 0.20 * invalid_share + 0.15 * dispersion * label_share,
  )
  let orient_score = clamp01(
    0.80 * orient_share + 0.20 * dispersion * orient_share,
  )
  let systemic_score = clamp01(
    0.40 * dmin(1.0, rate / 0.25) +
    0.30 * dispersion * (1.0 - max_reason_share) +
    0.30 * f.burst_share * (1.0 - max_reason_share),
  )
  result.push({
    cause: SingleDeviceFault,
    score: device_score,
    evidence: if max_device == "" {
      "日志无设备字段，无法定位单设备；扫描头类失败(E03+E04)占 \{pct(scanner_share)}"
    } else {
      "失败最集中的设备 \{max_device} 占全部失败 \{pct(max_device_share)}，扫描头类失败(E03+E04)占 \{pct(scanner_share)}，设备集中度HHI=\{num2(hhi)}（归一化集中度 \{num2(concentration)}，0=均匀分散）"
    },
    action: if max_device == "" {
      "日志补设备字段后再定位，逐台清洁扫描头排查"
    } else if concentration < 0.20 {
      "失败未集中于单台设备，不建议只检修某一台；全线清洁扫描头后复测"
    } else {
      "清洁并检修 \{max_device} 扫描头，复测后再放行"
    },
  })
  result.push({
    cause: LabelBatchProblem,
    score: label_score,
    evidence: "条码破损(E01)占失败 \{pct(label_share)}，其中校验位无效条码占失败 \{pct(invalid_share)}，失败在设备间分散度 \{pct(dispersion)}",
    action: "抽查该批面单印刷质量，问题包裹换面单后复检",
  })
  result.push({
    cause: OrientationProblem,
    score: orient_score,
    evidence: "姿态不正(E02)占失败 \{pct(orient_share)}，失败在设备间分散度 \{pct(dispersion)}",
    action: "检查上件环节摆正与皮带姿态，必要时培训上件人员",
  })
  result.push({
    cause: SystemicProblem,
    score: systemic_score,
    evidence: "整体失败率 \{pct(rate)}，失败时间聚集度(最忙窗口占比) \{pct(f.burst_share)}，无单一主导原因(最高原因占比 \{pct(max_reason_share)})",
    action: "全线排查：电源/网络/上游供件与多设备状态一起查",
  })
  // Sort by score desc (stable for ties: device, label, orientation, systemic).
  let mut i = 1
  while i < result.length() {
    let cur = result[i]
    let mut j = i - 1
    while j >= 0 && result[j].score < cur.score {
      result[j + 1] = result[j]
      j -= 1
    }
    result[j + 1] = cur
    i += 1
  }
  result
}

///|
/// Rank root-cause hypotheses for a batch of events. Empty when there
/// are no failures — no failure, no diagnosis to invent.
pub fn diagnose_root_causes(events : Array[Event]) -> Array[Hypothesis] {
  let d = new_stream_diagnoser(default_config())
  for ev in events {
    d.feed_event(ev)
  }
  hypotheses_from_features(d.features())
}

// ---------- configuration + streaming diagnoser ----------

///|
/// Tunable parameters. Defaults are starting points and must be
/// calibrated on site (see README); they are not universal constants.
#derive(Debug)
pub(all) struct DiagnoseConfig {
  window_secs : Int32
  repeat_min_failures : Int32
  repeat_window_secs : Int32
  baseline_rate : Double
  cusum_allowance : Double
  cusum_threshold : Double
  ewma_alpha : Double
  alert_rate : Double
  max_tracked_barcodes : Int32
}

///|
pub fn default_config() -> DiagnoseConfig {
  {
    window_secs: 60,
    repeat_min_failures: 3,
    repeat_window_secs: 300,
    baseline_rate: 0.02,
    cusum_allowance: 0.01,
    cusum_threshold: 0.10,
    ewma_alpha: 0.3,
    alert_rate: 0.10,
    max_tracked_barcodes: 10000,
  }
}

///|
/// Full diagnosis output, identical whether produced in batch or by
/// streaming events one by one.
#derive(Debug)
pub(all) struct Diagnosis {
  total : Int32
  failures : Int32
  malformed : Int32
  failure_rate : Double
  ci : ConfidenceInterval
  invalid_barcode_failures : Int32
  repeats : Array[RepeatParcel]
  windows : Array[WindowStat]
  drift : DriftAlert
  device_drifts : Array[DeviceDrift]
  hypotheses : Array[Hypothesis]
  load : LoadBalance
  trend : TrendForecast
  tracked_barcodes : Int32
}

///|
/// Streaming diagnoser. Memory does not grow with the number of events:
/// counters and per-device aggregates are O(devices), windows are
/// O(timespan / window_secs), per-device window series are
/// O(devices * timespan / window_secs), and the per-barcode table is capped at
/// `config.max_tracked_barcodes` with eviction of the entry with the
/// fewest failures (oldest last failure breaks ties). Eviction can
/// only lose repeat-parcel candidates, never corrupt the aggregates.
/// Events are assumed roughly time-ordered; an event earlier than the
/// first timed event falls into window 0.
pub struct StreamDiagnoser {
  config : DiagnoseConfig
  mut total : Int32
  mut failures : Int32
  mut malformed : Int32
  mut barcode_damaged : Int32
  mut bad_orientation : Int32
  mut scanner_dirty : Int32
  mut no_read : Int32
  mut unknown : Int32
  mut invalid_barcode_failures : Int32
  device_names : Array[String]
  device_totals : Array[Int32]
  device_failures : Array[Int32]
  device_window_totals : Array[Array[Int32]]
  device_window_failures : Array[Array[Int32]]
  mut window_origin : Int32
  window_totals : Array[Int32]
  window_failures : Array[Int32]
  barcode_stats : Array[BarcodeStat]
  barcode_buckets : Array[Array[Int32]]
  // Lazy min-heap of eviction candidates keyed by
  // (failures, last_failure_ts); parallel arrays, stale entries
  // (barcode/failures no longer matching the slot) skipped on pop.
  // Keeps eviction O(log n) instead of a full table scan per insert
  // once the cap is reached (measured: 50k unique barcodes went
  // from ~9.9s to well under 1s; see docs/benchmarks.md).
  heap_failures : Array[Int32]
  heap_ts : Array[Int32]
  heap_idx : Array[Int32]
  heap_barcodes : Array[String]
}

///|
pub fn new_stream_diagnoser(config : DiagnoseConfig) -> StreamDiagnoser {
  {
    config,
    total: 0,
    failures: 0,
    malformed: 0,
    barcode_damaged: 0,
    bad_orientation: 0,
    scanner_dirty: 0,
    no_read: 0,
    unknown: 0,
    invalid_barcode_failures: 0,
    device_names: [],
    device_totals: [],
    device_failures: [],
    device_window_totals: [],
    device_window_failures: [],
    window_origin: -1,
    window_totals: [],
    window_failures: [],
    barcode_stats: [],
    barcode_buckets: {
      let buckets : Array[Array[Int32]] = []
      for _ in 0..<1024 {
        buckets.push([])
      }
      buckets
    },
    heap_failures: [],
    heap_ts: [],
    heap_idx: [],
    heap_barcodes: [],
  }
}

///|
fn StreamDiagnoser::heap_less(
  self : StreamDiagnoser,
  a : Int32,
  b : Int32,
) -> Bool {
  self.heap_failures[a] < self.heap_failures[b] ||
  (
    self.heap_failures[a] == self.heap_failures[b] &&
    self.heap_ts[a] < self.heap_ts[b]
  )
}

///|
fn StreamDiagnoser::heap_swap(
  self : StreamDiagnoser,
  a : Int32,
  b : Int32,
) -> Unit {
  let f = self.heap_failures[a]
  self.heap_failures[a] = self.heap_failures[b]
  self.heap_failures[b] = f
  let t = self.heap_ts[a]
  self.heap_ts[a] = self.heap_ts[b]
  self.heap_ts[b] = t
  let i = self.heap_idx[a]
  self.heap_idx[a] = self.heap_idx[b]
  self.heap_idx[b] = i
  let bc = self.heap_barcodes[a]
  self.heap_barcodes[a] = self.heap_barcodes[b]
  self.heap_barcodes[b] = bc
}

///|
fn StreamDiagnoser::heap_push(self : StreamDiagnoser, idx : Int32) -> Unit {
  let stat = self.barcode_stats[idx]
  self.heap_failures.push(stat.failures)
  self.heap_ts.push(stat.last_failure_ts)
  self.heap_idx.push(idx)
  self.heap_barcodes.push(stat.barcode)
  let mut child = self.heap_idx.length() - 1
  while child > 0 {
    let parent = (child - 1) / 2
    if self.heap_less(child, parent) {
      self.heap_swap(child, parent)
      child = parent
    } else {
      break
    }
  }
}

///|
/// Pop the current eviction victim: fewest failures, oldest last
/// failure on ties — exactly the entry a full scan would pick.
fn StreamDiagnoser::heap_pop_victim(self : StreamDiagnoser) -> Int32 {
  while self.heap_idx.length() > 0 {
    let top_idx = self.heap_idx[0]
    let top_failures = self.heap_failures[0]
    let top_barcode = self.heap_barcodes[0]
    let last = self.heap_idx.length() - 1
    self.heap_swap(0, last)
    self.heap_failures.pop() |> ignore
    self.heap_ts.pop() |> ignore
    self.heap_idx.pop() |> ignore
    self.heap_barcodes.pop() |> ignore
    let mut parent = 0
    while true {
      let left = parent * 2 + 1
      let right = left + 1
      let mut smallest = parent
      if left < self.heap_idx.length() && self.heap_less(left, smallest) {
        smallest = left
      }
      if right < self.heap_idx.length() && self.heap_less(right, smallest) {
        smallest = right
      }
      if smallest == parent {
        break
      }
      self.heap_swap(parent, smallest)
      parent = smallest
    }
    let stat = self.barcode_stats[top_idx]
    if stat.barcode == top_barcode && stat.failures == top_failures {
      return top_idx
    }
    // Stale entry (slot updated or replaced since push): skip.
  }
  0
}

///|
pub fn StreamDiagnoser::tracked_barcodes(self : StreamDiagnoser) -> Int32 {
  self.barcode_stats.length()
}

///|
pub fn StreamDiagnoser::feed_event(self : StreamDiagnoser, ev : Event) -> Unit {
  self.total += 1
  if !ev.ok {
    self.failures += 1
    match ev.reason {
      Some(BarcodeDamaged) => self.barcode_damaged += 1
      Some(BadOrientation) => self.bad_orientation += 1
      Some(ScannerDirty) => self.scanner_dirty += 1
      Some(NoRead) => self.no_read += 1
      _ => self.unknown += 1
    }
    if check_ean13(ev.barcode) == BadCheckDigit {
      self.invalid_barcode_failures += 1
    }
  }
  let mut device_idx = -1
  if ev.device != "" {
    for i, name in self.device_names {
      if name == ev.device {
        device_idx = i
        break
      }
    }
    if device_idx < 0 {
      device_idx = self.device_names.length()
      self.device_names.push(ev.device)
      self.device_totals.push(1)
      self.device_failures.push(if ev.ok { 0 } else { 1 })
      self.device_window_totals.push([])
      self.device_window_failures.push([])
    } else {
      self.device_totals[device_idx] += 1
      if !ev.ok {
        self.device_failures[device_idx] += 1
      }
    }
  }
  if ev.ts >= 0 && self.config.window_secs > 0 {
    if self.window_origin < 0 {
      self.window_origin = ev.ts
    }
    let mut idx = (ev.ts - self.window_origin) / self.config.window_secs
    if idx < 0 {
      idx = 0
    }
    while self.window_totals.length() <= idx {
      self.window_totals.push(0)
      self.window_failures.push(0)
    }
    self.window_totals[idx] += 1
    if !ev.ok {
      self.window_failures[idx] += 1
    }
    if device_idx >= 0 {
      let totals = self.device_window_totals[device_idx]
      let fails = self.device_window_failures[device_idx]
      while totals.length() <= idx {
        totals.push(0)
        fails.push(0)
      }
      totals[idx] += 1
      if !ev.ok {
        fails[idx] += 1
      }
    }
  }
  // Per-barcode table with capped size + eviction, hash-indexed.
  let cap = if self.config.max_tracked_barcodes < 1 {
    1
  } else {
    self.config.max_tracked_barcodes
  }
  let bucket_idx = hash_bucket(ev.barcode, 1024)
  let bucket = self.barcode_buckets[bucket_idx]
  let mut found_idx = -1
  for idx in bucket {
    if self.barcode_stats[idx].barcode == ev.barcode {
      found_idx = idx
      break
    }
  }
  if found_idx >= 0 {
    barcode_stat_add(self.barcode_stats[found_idx], ev)
    self.heap_push(found_idx)
  } else if self.barcode_stats.length() < cap {
    let stat = barcode_stat_new(ev.barcode)
    barcode_stat_add(stat, ev)
    bucket.push(self.barcode_stats.length())
    self.barcode_stats.push(stat)
    self.heap_push(self.barcode_stats.length() - 1)
  } else {
    // Evict fewest failures, oldest last failure on ties (heap).
    let victim = self.heap_pop_victim()
    // Remove victim from its old bucket.
    let old_bucket = self.barcode_buckets[hash_bucket(
        self.barcode_stats[victim].barcode,
        1024,
      )]
    let kept : Array[Int32] = []
    for idx in old_bucket {
      if idx != victim {
        kept.push(idx)
      }
    }
    self.barcode_buckets[hash_bucket(self.barcode_stats[victim].barcode, 1024)] = kept
    let stat = barcode_stat_new(ev.barcode)
    barcode_stat_add(stat, ev)
    self.barcode_stats[victim] = stat
    self.barcode_buckets[bucket_idx].push(victim)
    self.heap_push(victim)
  }
}

///|
/// Feed one raw log line; returns false (and counts malformed) when the
/// line cannot be parsed. Blank lines are ignored and return true.
pub fn StreamDiagnoser::feed_line(
  self : StreamDiagnoser,
  line : String,
) -> Bool {
  if line.trim().to_owned() == "" {
    return true
  }
  match parse_event(line) {
    Some(ev) => {
      self.feed_event(ev)
      true
    }
    None => {
      self.malformed += 1
      false
    }
  }
}

///|
fn StreamDiagnoser::features(self : StreamDiagnoser) -> Features {
  let mut burst = 0.0
  if self.failures > 0 {
    let mut max_window_failures = 0
    for x in self.window_failures {
      if x > max_window_failures {
        max_window_failures = x
      }
    }
    burst = max_window_failures.to_double() / self.failures.to_double()
  }
  {
    total: self.total,
    failures: self.failures,
    barcode_damaged: self.barcode_damaged,
    bad_orientation: self.bad_orientation,
    scanner_dirty: self.scanner_dirty,
    no_read: self.no_read,
    invalid_barcode_failures: self.invalid_barcode_failures,
    device_names: self.device_names,
    device_failures: self.device_failures,
    burst_share: burst,
  }
}

///|
pub fn StreamDiagnoser::finish(self : StreamDiagnoser) -> Diagnosis {
  let windows : Array[WindowStat] = []
  for i, total in self.window_totals {
    windows.push({
      index: i,
      start_ts: self.window_origin + i * self.config.window_secs,
      total,
      failures: self.window_failures[i],
      rate: if total == 0 {
        0.0
      } else {
        self.window_failures[i].to_double() / total.to_double()
      },
    })
  }
  // Window-level device drill-down, aligned to the global windows.
  let device_drifts : Array[DeviceDrift] = []
  for di, name in self.device_names {
    let dev_windows : Array[WindowStat] = []
    for wi in 0..<windows.length() {
      let totals = self.device_window_totals[di]
      let fails = self.device_window_failures[di]
      let total = if wi < totals.length() { totals[wi] } else { 0 }
      let failures = if wi < fails.length() { fails[wi] } else { 0 }
      dev_windows.push({
        index: wi,
        start_ts: windows[wi].start_ts,
        total,
        failures,
        rate: if total == 0 {
          0.0
        } else {
          failures.to_double() / total.to_double()
        },
      })
    }
    let total = self.device_totals[di]
    let failures = self.device_failures[di]
    device_drifts.push({
      device: name,
      total,
      failures,
      rate: if total == 0 {
        0.0
      } else {
        failures.to_double() / total.to_double()
      },
      windows: dev_windows,
      drift: detect_drift(
        dev_windows,
        self.config.baseline_rate,
        self.config.cusum_allowance,
        self.config.cusum_threshold,
        self.config.ewma_alpha,
      ),
    })
  }
  // Sort by drift evidence: CUSUM desc, EWMA desc, failures desc.
  for i in 0..<device_drifts.length() {
    for j in (i + 1)..<device_drifts.length() {
      let a = device_drifts[i]
      let b = device_drifts[j]
      if b.drift.cusum > a.drift.cusum ||
        (b.drift.cusum == a.drift.cusum && b.drift.ewma > a.drift.ewma) ||
        (
          b.drift.cusum == a.drift.cusum &&
          b.drift.ewma == a.drift.ewma &&
          b.failures > a.failures
        ) {
        device_drifts[i] = b
        device_drifts[j] = a
      }
    }
  }
  {
    total: self.total,
    failures: self.failures,
    malformed: self.malformed,
    failure_rate: if self.total == 0 {
      0.0
    } else {
      self.failures.to_double() / self.total.to_double()
    },
    ci: wilson_interval(self.failures, self.total, 1.96),
    invalid_barcode_failures: self.invalid_barcode_failures,
    repeats: repeats_from_stats(
      self.barcode_stats,
      self.config.repeat_min_failures,
      self.config.repeat_window_secs,
    ),
    windows,
    drift: detect_drift(
      windows,
      self.config.baseline_rate,
      self.config.cusum_allowance,
      self.config.cusum_threshold,
      self.config.ewma_alpha,
    ),
    device_drifts,
    hypotheses: hypotheses_from_features(self.features()),
    load: load_from_totals(self.device_names, self.device_totals),
    trend: forecast_trend(windows, self.config.alert_rate),
    tracked_barcodes: self.barcode_stats.length(),
  }
}

///|
/// Batch diagnosis. Implemented by feeding the streaming diagnoser, so
/// batch and streaming results agree by construction (tested anyway).
pub fn diagnose(events : Array[Event], config : DiagnoseConfig) -> Diagnosis {
  let d = new_stream_diagnoser(config)
  for ev in events {
    d.feed_event(ev)
  }
  d.finish()
}

///|
fn alert_label(level : AlertLevel) -> String {
  match level {
    Normal => "正常"
    Warning => "警告"
    Critical => "严重"
  }
}

///|
/// How much weight the diagnosis conclusions can carry, derived from
/// sample size and the Wilson interval width. Root-cause scores are
/// evidence weights, not probabilities; on a small sample they must
/// not be read as firm conclusions, so every export labels this.
#derive(Debug)
pub(all) struct DiagnosisConfidence {
  level : String
  reason : String
  ci_width : Double
}

///|
/// Confidence thresholds: below 200 scans the engine already refuses
/// baseline calibration as untrustworthy, and a Wilson width above
/// 20 percentage points means the true failure rate is barely pinned
/// down — either makes the diagnosis low-confidence. Below 1000
/// scans or a width above 10 points is medium; otherwise high.
pub fn diagnosis_confidence(d : Diagnosis) -> DiagnosisConfidence {
  let width = d.ci.high - d.ci.low
  if d.total < 200 || width > 0.20 {
    {
      level: "low",
      reason: "样本量\{d.total}次扫描，Wilson区间宽\{pct(width)}，根因评分仅供参考、不要据此下定论",
      ci_width: width,
    }
  } else if d.total < 1000 || width > 0.10 {
    {
      level: "medium",
      reason: "样本量\{d.total}次扫描，Wilson区间宽\{pct(width)}，结论方向可信、精确数值仍有不确定性",
      ci_width: width,
    }
  } else {
    {
      level: "high",
      reason: "样本量\{d.total}次扫描，Wilson区间宽\{pct(width)}",
      ci_width: width,
    }
  }
}

///|
fn confidence_label(level : String) -> String {
  match level {
    "low" => "低"
    "medium" => "中"
    _ => "高"
  }
}

///|
/// The disposition checklist shared by the text report and the JSON
/// export (`action_items`), in priority order: top root-cause action,
/// quarantine re-check, drift follow-up, load rebalancing. Empty
/// when nothing needs doing (the text report then says so).
fn action_items(d : Diagnosis) -> Array[String] {
  let items : Array[String] = []
  if d.hypotheses.length() > 0 {
    items.push(d.hypotheses[0].action)
  }
  if d.repeats.length() > 0 {
    items.push(
      "隔离复检名单中\{d.repeats.length()}件包裹，人工复检后再放行",
    )
  }
  if d.drift.triggered {
    items.push(
      "漂移已触发：处理后观察后续窗口CUSUM是否回落，未回落继续升级",
    )
  }
  if d.load.overloaded {
    items.push(d.load.advice)
  }
  items
}

///|
/// Render a diagnosis as a plain-text report for shift handover.
pub fn render_diagnosis(d : Diagnosis) -> String {
  let lines : Array[String] = []
  lines.push("分拣扫码故障诊断")
  lines.push(
    "总计: \{d.total}  失败: \{d.failures}  失败率: \{pct(d.failure_rate)}",
  )
  lines.push(
    "真实失败率95%置信区间: \{pct(d.ci.low)} ~ \{pct(d.ci.high)}",
  )
  let conf = diagnosis_confidence(d)
  lines.push(
    "结论置信度: \{confidence_label(conf.level)}（\{conf.reason}）",
  )
  if d.malformed > 0 {
    lines.push("格式异常行: \{d.malformed}")
  }
  if d.invalid_barcode_failures > 0 {
    lines.push(
      "校验位无效条码导致的失败: \{d.invalid_barcode_failures}（面单本身问题，非设备问题）",
    )
  }
  lines.push(
    "漂移检测: \{alert_label(d.drift.level)} EWMA=\{pct(d.drift.ewma)} CUSUM=\{num2(d.drift.cusum)} 基线=\{pct(d.drift.baseline)} 峰值窗口失败率=\{pct(d.drift.peak_rate)}",
  )
  if d.drift.triggered {
    lines.push(
      "CUSUM在第\{d.drift.window_index}个时间窗口越过阈值，疑似渐进退化或突发故障",
    )
  }
  if d.device_drifts.length() > 0 {
    lines.push("设备下钻（窗口级，按漂移证据排序）:")
    for dev in d.device_drifts {
      let trigger = if dev.drift.triggered {
        " 第\{dev.drift.window_index}窗口触发"
      } else {
        ""
      }
      lines.push(
        "  \{dev.device} 总计\{dev.total} 失败\{dev.failures} 失败率\{pct(dev.rate)} EWMA=\{pct(dev.drift.ewma)} CUSUM=\{num2(dev.drift.cusum)} \{alert_label(dev.drift.level)}\{trigger}",
      )
    }
  }
  match d.trend.windows_to_threshold {
    Some(w) =>
      if w <= 0.0 {
        lines.push(
          "趋势预测: 拟合失败率已达到告警阈值（斜率\{num2(d.trend.slope * 100.0)}个百分点/窗口，R²=\{num2(d.trend.r_squared)}）",
        )
      } else {
        lines.push(
          "趋势预测: 按当前斜率\{num2(d.trend.slope * 100.0)}个百分点/窗口（R²=\{num2(d.trend.r_squared)}），约\{num2(w)}个窗口后达到告警阈值",
        )
      }
    None => lines.push("趋势预测: 无上升趋势，不预测越界时间")
  }
  if d.hypotheses.length() > 0 {
    lines.push("根因假设（按证据评分排序）:")
    for h in d.hypotheses {
      lines.push("  \{root_cause_label(h.cause)} 评分\{num2(h.score)}")
      lines.push("    证据: \{h.evidence}")
      lines.push("    处置: \{h.action}")
    }
  }
  if d.repeats.length() > 0 {
    lines.push("需隔离复检的重复失败包裹:")
    for r in d.repeats {
      lines.push("  \{r.barcode} 失败\{r.failures}次/共扫描\{r.scans}次")
    }
  } else {
    lines.push("需隔离复检的重复失败包裹: 无")
  }
  lines.push(
    "负载均衡: 设备\{d.load.device_count}台 归一化熵=\{num2(d.load.normalized_entropy)} 基尼=\{num2(d.load.gini)} 最大负载设备\{d.load.max_device}占\{pct(d.load.max_share)}",
  )
  lines.push("负载建议: \{d.load.advice}")
  lines.push(render_window_chart(d.windows))
  lines.push("处置清单:")
  let items = action_items(d)
  if items.length() == 0 {
    lines.push("  无需处置，保持观察")
  }
  for i, item in items {
    lines.push("  \{i + 1}. \{item}")
  }
  let mut text = ""
  for i, line in lines {
    if i > 0 {
      text = text + "\n"
    }
    text = text + line
  }
  text
}

///|
/// ASCII bar chart of window failure rates (last 60 windows at most).
/// Scale: 40 characters = 100% failure rate.
pub fn render_window_chart(windows : Array[WindowStat]) -> String {
  if windows.length() == 0 {
    return "窗口失败率: 无带时间戳事件"
  }
  let start = if windows.length() > 60 { windows.length() - 60 } else { 0 }
  let mut text = "窗口失败率趋势图（每格≈2.5%）:"
  for i in start..<windows.length() {
    let w = windows[i]
    let bars = (w.rate * 40.0 + 0.5).to_int()
    let mut bar = ""
    for _ in 0..<bars {
      bar = bar + "#"
    }
    text = text +
      "\n  W\{w.index} \{pct(w.rate)} \{bar} (\{w.failures}/\{w.total})"
  }
  text
}

///|
/// Machine-readable root-cause code for JSON export.
pub fn root_cause_code(cause : RootCause) -> String {
  match cause {
    SingleDeviceFault => "single_device_fault"
    LabelBatchProblem => "label_batch_problem"
    OrientationProblem => "orientation_problem"
    SystemicProblem => "systemic_problem"
  }
}

///|
fn json_escape(text : String) -> String {
  // RFC 8259: quote, backslash and every control character below
  // U+0020 must be escaped. Device ids and barcodes come from device
  // logs and can carry tabs / CR / other control bytes; emitting
  // them raw would produce invalid JSON that strict parsers reject.
  let hex = "0123456789abcdef"
  let mut out = ""
  for c in text {
    let code = c.to_int()
    if c == '"' {
      out = out + "\\\""
    } else if c == '\\' {
      out = out + "\\\\"
    } else if code == 8 {
      out = out + "\\b"
    } else if code == 9 {
      out = out + "\\t"
    } else if code == 10 {
      out = out + "\\n"
    } else if code == 12 {
      out = out + "\\f"
    } else if code == 13 {
      out = out + "\\r"
    } else if code < 32 {
      out = out +
        "\\u00" +
        hex[code / 16:code / 16 + 1].to_owned() +
        hex[code % 16:code % 16 + 1].to_owned()
    } else {
      out = out + c.to_string()
    }
  }
  out
}

///|
/// Fixed 4-decimal rendering for JSON numbers (deterministic output).
fn num4(x : Double) -> String {
  // Int64 scaling: windows_to_threshold can legitimately reach
  // ~1e6 (a barely-rising trend), whose 4-decimal scaling overflows
  // Int32 and would render as invalid JSON. NaN/infinity are
  // clamped by finite_clamped; -0.0000 is normalised to 0.0000.
  let v = finite_clamped(x)
  let scaled = (dabs(v) * 10000.0 + 0.5).to_int64()
  let sign = if v < 0.0 && scaled > 0 { "-" } else { "" }
  let frac = (scaled % 10000).to_int()
  let mut frac_text = "\{frac}"
  while frac_text.length() < 4 {
    frac_text = "0" + frac_text
  }
  "\{sign}\{scaled / 10000}.\{frac_text}"
}

///|
/// Export the diagnosis as JSON for handover/incident systems.
/// Hand-written, deterministic field order, no external dependency.
pub fn render_diagnosis_json(d : Diagnosis) -> String {
  let mut hyps = ""
  for i, h in d.hypotheses {
    if i > 0 {
      hyps = hyps + ","
    }
    hyps = hyps +
      "{\"cause\":\"\{root_cause_code(h.cause)}\",\"score\":\{num4(h.score)},\"evidence\":\"\{json_escape(h.evidence)}\",\"action\":\"\{json_escape(h.action)}\"}"
  }
  let mut reps = ""
  for i, r in d.repeats {
    if i > 0 {
      reps = reps + ","
    }
    reps = reps +
      "{\"barcode\":\"\{json_escape(r.barcode)}\",\"failures\":\{r.failures},\"scans\":\{r.scans}}"
  }
  let mut devs = ""
  for i, dev in d.device_drifts {
    if i > 0 {
      devs = devs + ","
    }
    let dev_level = match dev.drift.level {
      Normal => "normal"
      Warning => "warning"
      Critical => "critical"
    }
    devs = devs +
      "{\"device\":\"\{json_escape(dev.device)}\",\"total\":\{dev.total},\"failures\":\{dev.failures},\"failure_rate\":\{num4(dev.rate)},\"level\":\"\{dev_level}\",\"triggered\":\{dev.drift.triggered},\"window_index\":\{dev.drift.window_index},\"ewma\":\{num4(dev.drift.ewma)},\"cusum\":\{num4(dev.drift.cusum)},\"peak_rate\":\{num4(dev.drift.peak_rate)}}"
  }
  let level = match d.drift.level {
    Normal => "normal"
    Warning => "warning"
    Critical => "critical"
  }
  let trend_windows = match d.trend.windows_to_threshold {
    Some(w) => num4(w)
    None => "null"
  }
  let conf = diagnosis_confidence(d)
  let mut actions = ""
  for i, item in action_items(d) {
    if i > 0 {
      actions = actions + ","
    }
    actions = actions + "\"\{json_escape(item)}\""
  }
  "{\"total\":\{d.total},\"failures\":\{d.failures},\"malformed\":\{d.malformed},\"failure_rate\":\{num4(d.failure_rate)},\"ci95\":{\"low\":\{num4(d.ci.low)},\"high\":\{num4(d.ci.high)}},\"confidence\":{\"level\":\"\{conf.level}\",\"reason\":\"\{json_escape(conf.reason)}\",\"ci_width\":\{num4(conf.ci_width)}},\"invalid_barcode_failures\":\{d.invalid_barcode_failures},\"drift\":{\"level\":\"\{level}\",\"triggered\":\{d.drift.triggered},\"window_index\":\{d.drift.window_index},\"ewma\":\{num4(d.drift.ewma)},\"cusum\":\{num4(d.drift.cusum)}},\"device_drifts\":[\{devs}],\"hypotheses\":[\{hyps}],\"quarantine\":[\{reps}],\"load\":{\"device_count\":\{d.load.device_count},\"normalized_entropy\":\{num4(d.load.normalized_entropy)},\"gini\":\{num4(d.load.gini)},\"max_device\":\"\{json_escape(d.load.max_device)}\",\"max_share\":\{num4(d.load.max_share)},\"overloaded\":\{d.load.overloaded}},\"trend\":{\"slope\":\{num4(d.trend.slope)},\"r_squared\":\{num4(d.trend.r_squared)},\"windows_to_threshold\":\{trend_windows}},\"action_items\":[\{actions}]}"
}

///|
/// RFC 4180 field escaping: quote when the field contains a comma,
/// quote, CR or LF, doubling embedded quotes. Barcodes come from
/// device logs, so they must never be able to break the column layout
/// (or smuggle extra rows) of the exported quarantine list.
fn csv_escape(text : String) -> String {
  if !(text.contains(",") ||
    text.contains("\"") ||
    text.contains("\n") ||
    text.contains("\r")) {
    return text
  }
  let mut out = "\""
  for c in text {
    if c == '"' {
      out = out + "\"\""
    } else {
      out = out + c.to_string()
    }
  }
  out + "\""
}

///|
/// Export the quarantine (repeat-failing parcel) list as CSV, one row
/// per parcel in the same deterministic order as `Diagnosis.repeats`
/// (failures desc, barcode asc), so a shift team can open it in a
/// spreadsheet, print it as the manual re-check checklist, or feed it
/// to a ticketing system without parsing the full report. The header
/// row is always present, even when the list is empty. Timestamps are
/// the log's own seconds (`-1` for untimed legacy lines); `span_secs`
/// is empty when either endpoint is untimed instead of inventing a
/// duration. `action` is the fixed disposition for every row.
pub fn render_quarantine_csv(d : Diagnosis) -> String {
  let mut text = "barcode,failures,scans,failure_rate,first_failure_ts,last_failure_ts,span_secs,action\n"
  for r in d.repeats {
    let rate = if r.scans > 0 {
      num4(r.failures.to_double() / r.scans.to_double())
    } else {
      "0.0000"
    }
    let span = if r.first_failure_ts >= 0 &&
      r.last_failure_ts >= r.first_failure_ts {
      "\{r.last_failure_ts - r.first_failure_ts}"
    } else {
      ""
    }
    text = text +
      "\{csv_escape(r.barcode)},\{r.failures},\{r.scans},\{rate},\{r.first_failure_ts},\{r.last_failure_ts},\{span},quarantine_recheck\n"
  }
  text
}

///|
/// Escape log-derived text (device ids, evidence, actions) for a
/// Markdown table cell: a raw "|" would split the cell into extra
/// columns and a raw newline would break the row, so both are
/// neutralised. Backslashes are doubled first so an input ending in
/// "\" cannot escape the cell delimiter we add.
fn md_escape(text : String) -> String {
  let mut out = ""
  for c in text {
    if c == '\\' {
      out = out + "\\\\"
    } else if c == '|' {
      out = out + "\\|"
    } else if c == '\n' || c == '\r' {
      out = out + " "
    } else {
      out = out + c.to_string()
    }
  }
  out
}

///|
/// Escape a barcode for a Markdown code span: backticks and newlines
/// would end the span / break the list item.
fn md_code_escape(text : String) -> String {
  let mut out = ""
  for c in text {
    if c == '`' {
      out = out + "'"
    } else if c == '\n' || c == '\r' {
      out = out + " "
    } else {
      out = out + c.to_string()
    }
  }
  out
}

///|
/// Export the diagnosis as Markdown for shift-handover documents.
pub fn render_diagnosis_markdown(d : Diagnosis) -> String {
  let mut text = "# 分拣扫码故障诊断报告\n\n"
  text = text + "| 指标 | 值 |\n|---|---|\n"
  text = text + "| 总扫描 | \{d.total} |\n"
  text = text + "| 失败 | \{d.failures} |\n"
  text = text + "| 失败率 | \{pct(d.failure_rate)} |\n"
  text = text +
    "| 真实失败率95%置信区间 | \{pct(d.ci.low)} ~ \{pct(d.ci.high)} |\n"
  let conf = diagnosis_confidence(d)
  text = text +
    "| 结论置信度 | \{confidence_label(conf.level)}（\{md_escape(conf.reason)}） |\n"
  text = text +
    "| 漂移等级 | \{alert_label(d.drift.level)}（EWMA \{pct(d.drift.ewma)}，CUSUM \{num2(d.drift.cusum)}） |\n"
  text = text +
    "| 校验位无效条码失败 | \{d.invalid_barcode_failures} |\n"
  text = text +
    "\n## 窗口失败率\n\n```\n" +
    render_window_chart(d.windows) +
    "\n```\n"
  if d.hypotheses.length() > 0 {
    text = text +
      "\n## 根因排序\n\n| 排名 | 根因 | 评分 | 证据 | 处置 |\n|---|---|---|---|---|\n"
    for i, h in d.hypotheses {
      text = text +
        "| \{i + 1} | \{root_cause_label(h.cause)} | \{num2(h.score)} | \{md_escape(h.evidence)} | \{md_escape(h.action)} |\n"
    }
  }
  if d.device_drifts.length() > 0 {
    text = text +
      "\n## 设备下钻（窗口级，按漂移证据排序）\n\n| 设备 | 总计 | 失败 | 失败率 | EWMA | CUSUM | 等级 | 触发窗口 |\n|---|---|---|---|---|---|---|---|\n"
    for dev in d.device_drifts {
      let trigger = if dev.drift.triggered {
        "\{dev.drift.window_index}"
      } else {
        "-"
      }
      text = text +
        "| \{md_escape(dev.device)} | \{dev.total} | \{dev.failures} | \{pct(dev.rate)} | \{pct(dev.drift.ewma)} | \{num2(dev.drift.cusum)} | \{alert_label(dev.drift.level)} | \{trigger} |\n"
    }
  }
  text = text + "\n## 隔离复检名单\n\n"
  if d.repeats.length() == 0 {
    text = text + "无\n"
  } else {
    for r in d.repeats {
      text = text +
        "- `\{md_code_escape(r.barcode)}` 失败\{r.failures}次/共扫描\{r.scans}次\n"
    }
  }
  text = text +
    "\n## 负载均衡\n\n设备\{d.load.device_count}台，归一化熵\{num2(d.load.normalized_entropy)}，基尼系数\{num2(d.load.gini)}，最大负载\{md_escape(d.load.max_device)}占\{pct(d.load.max_share)}。\{md_escape(d.load.advice)}。\n"
  text
}

///|
// ---------- parameter calibration from a healthy baseline shift ----------

///|
/// Result of calibrating drift parameters on a known-healthy shift.
/// `calibrated` is false (and `config` is the untouched base config)
/// when the sample is too small to trust or when the "baseline" shift
/// itself looks faulty: calibrating on a faulty shift would normalise
/// the fault and blind the CUSUM detector, so the engine refuses and
/// says why in `verdict` instead of silently absorbing it.
#derive(Debug)
pub(all) struct Calibration {
  calibrated : Bool
  config : DiagnoseConfig
  sample_total : Int32
  sample_failures : Int32
  observed_rate : Double
  ci : ConfidenceInterval
  windows_used : Int32
  peak_window_rate : Double
  window_rate_stddev : Double
  verdict : String
}

///|
fn clamp_range(x : Double, low : Double, high : Double) -> Double {
  if x < low {
    low
  } else if x > high {
    high
  } else {
    x
  }
}

///|
/// Calibrate `baseline_rate`, `cusum_allowance` and `cusum_threshold`
/// from events of a shift known to be healthy (e.g. right after scanner
/// cleaning, verified by hand). Other parameters are inherited from
/// `base` unchanged.
///
/// Method, all deterministic:
/// - baseline = observed failure rate, floored at 0.1% so a perfect
///   shift does not make every later failure look like drift;
/// - allowance = half the standard deviation of per-window failure
///   rates, clamped to [0.5pp, 5pp]: ordinary window-to-window noise
///   is absorbed, a persistent shift above it accumulates in CUSUM;
/// - threshold = 4x allowance, clamped to [4pp, 25pp], so roughly four
///   windows of allowance-sized excess are needed to trigger.
///
/// Refusals (config returned unchanged): fewer than 200 scans, fewer
/// than 3 non-empty windows, or an observed rate above the base
/// `alert_rate` — that shift is not a healthy baseline.
pub fn calibrate_baseline(
  events : Array[Event],
  base : DiagnoseConfig,
) -> Calibration {
  let mut total = 0
  let mut failures = 0
  for ev in events {
    total += 1
    if !ev.ok {
      failures += 1
    }
  }
  let observed = if total == 0 {
    0.0
  } else {
    failures.to_double() / total.to_double()
  }
  let ci = wilson_interval(failures, total, 1.96)
  let windows = window_rates(events, base.window_secs)
  let mut windows_used = 0
  let mut peak = 0.0
  let mut rate_sum = 0.0
  for w in windows {
    if w.total > 0 {
      windows_used += 1
      rate_sum += w.rate
      peak = dmax(peak, w.rate)
    }
  }
  let mut stddev = 0.0
  if windows_used > 0 {
    let mean = rate_sum / windows_used.to_double()
    let mut sq = 0.0
    for w in windows {
      if w.total > 0 {
        let diff = w.rate - mean
        sq += diff * diff
      }
    }
    stddev = @math.pow(sq / windows_used.to_double(), 0.5)
  }
  let refuse = fn(verdict : String) -> Calibration {
    {
      calibrated: false,
      config: base,
      sample_total: total,
      sample_failures: failures,
      observed_rate: observed,
      ci,
      windows_used,
      peak_window_rate: peak,
      window_rate_stddev: stddev,
      verdict,
    }
  }
  if total < 200 {
    return refuse(
      "样本不足（\{total}次扫描，至少需要200次），保持原参数不标定",
    )
  }
  if windows_used < 3 {
    return refuse(
      "有效时间窗口不足（\{windows_used}个，至少需要3个），保持原参数不标定",
    )
  }
  if observed > base.alert_rate {
    return refuse(
      "该班次失败率\{pct(observed)}已超过告警线\{pct(base.alert_rate)}，不像健康基线，拒绝标定以免把故障标成正常；先处置故障，再用健康班次标定",
    )
  }
  let baseline = clamp_range(observed, 0.001, base.alert_rate)
  let allowance = clamp_range(0.5 * stddev, 0.005, 0.05)
  let threshold = clamp_range(4.0 * allowance, 0.04, 0.25)
  {
    calibrated: true,
    config: {
      ..base,
      baseline_rate: baseline,
      cusum_allowance: allowance,
      cusum_threshold: threshold,
    },
    sample_total: total,
    sample_failures: failures,
    observed_rate: observed,
    ci,
    windows_used,
    peak_window_rate: peak,
    window_rate_stddev: stddev,
    verdict: "已用健康班次标定：基线\{pct(baseline)}，CUSUM容忍量\{pct(allowance)}，触发阈值\{num2(threshold)}",
  }
}

///|
/// Render a calibration as a Markdown record for the shift logbook, so
/// a later reader can see which sample produced the parameters in use
/// (and whether calibration was refused, and why).
pub fn render_calibration_record(cal : Calibration) -> String {
  let mut text = "# sortlog 参数标定记录\n\n"
  text = text + "| 项目 | 值 |\n|---|---|\n"
  text = text +
    "| 标定结果 | \{if cal.calibrated { "已标定" } else { "未标定（保持原参数）" }} |\n"
  text = text + "| 样本扫描 | \{cal.sample_total} |\n"
  text = text + "| 样本失败 | \{cal.sample_failures} |\n"
  text = text + "| 样本失败率 | \{pct(cal.observed_rate)} |\n"
  text = text +
    "| 真实失败率95%置信区间 | \{pct(cal.ci.low)} ~ \{pct(cal.ci.high)} |\n"
  text = text + "| 有效窗口 | \{cal.windows_used} |\n"
  text = text + "| 峰值窗口失败率 | \{pct(cal.peak_window_rate)} |\n"
  text = text +
    "| 窗口失败率标准差 | \{pct(cal.window_rate_stddev)} |\n"
  text = text + "| 基线 baseline_rate | \{pct(cal.config.baseline_rate)} |\n"
  text = text +
    "| CUSUM容忍量 cusum_allowance | \{pct(cal.config.cusum_allowance)} |\n"
  text = text +
    "| CUSUM阈值 cusum_threshold | \{num2(cal.config.cusum_threshold)} |\n"
  text = text + "\n结论：\{cal.verdict}\n"
  text
}
