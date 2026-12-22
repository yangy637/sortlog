///|
/// sortlog: a small library for analysing parcel-sorting scan logs.
///
/// Each log line describes one scan event in a sorting centre:
///
///   OK <barcode>            the parcel was scanned and sorted
///   ERR <code> <barcode>    the scan failed; <code> says why
///
/// Known error codes:
///   E01  barcode damaged / unreadable print
///   E02  parcel in a bad orientation
///   E03  scanner window dirty
///   E04  no read (parcel missed the scanner)
///
/// The library classifies failures, aggregates a batch of log lines into
/// a report, and renders the report as plain text that can be pasted into
/// a shift handover note.

///|
/// Why a scan failed.
#derive(Eq, Debug)
pub(all) enum Reason {
  BarcodeDamaged
  BadOrientation
  ScannerDirty
  NoRead
  Unknown
}

///|
/// Map an error code from a log line to a failure reason.
/// Unknown codes are reported as `Unknown` instead of being dropped,
/// so new codes from the equipment stay visible in the report.
pub fn classify(code : String) -> Reason {
  match code {
    "E01" => BarcodeDamaged
    "E02" => BadOrientation
    "E03" => ScannerDirty
    "E04" => NoRead
    _ => Unknown
  }
}

///|
/// Human-readable label for a failure reason (Chinese, for shift notes).
pub fn reason_label(reason : Reason) -> String {
  match reason {
    BarcodeDamaged => "条码破损"
    BadOrientation => "包裹姿态不正"
    ScannerDirty => "扫描头脏污"
    NoRead => "未识别"
    Unknown => "未知原因"
  }
}

///|
/// Aggregated counts for a batch of log lines.
#derive(Debug)
pub(all) struct Report {
  mut total : Int32
  mut ok : Int32
  mut barcode_damaged : Int32
  mut bad_orientation : Int32
  mut scanner_dirty : Int32
  mut no_read : Int32
  mut unknown : Int32
  mut malformed : Int32
}

///|
/// An empty report.
pub fn empty_report() -> Report {
  {
    total: 0,
    ok: 0,
    barcode_damaged: 0,
    bad_orientation: 0,
    scanner_dirty: 0,
    no_read: 0,
    unknown: 0,
    malformed: 0,
  }
}

///|
/// Split a log line into whitespace-separated fields.
fn fields(line : String) -> Array[String] {
  let result : Array[String] = []
  for part in line.split(" ") {
    let field = part.trim().to_owned()
    if field != "" {
      result.push(field)
    }
  }
  result
}

///|
/// Feed one log line into a report.
/// Blank lines are ignored. Lines that are neither `OK ...` nor
/// `ERR <code> ...` are counted as malformed so they are not lost.
pub fn add_line(report : Report, line : String) -> Unit {
  let parts = fields(line)
  if parts.length() == 0 {
    return
  }
  report.total += 1
  match parts[0] {
    "OK" => report.ok += 1
    "ERR" =>
      if parts.length() < 2 {
        report.malformed += 1
      } else {
        match classify(parts[1]) {
          BarcodeDamaged => report.barcode_damaged += 1
          BadOrientation => report.bad_orientation += 1
          ScannerDirty => report.scanner_dirty += 1
          NoRead => report.no_read += 1
          Unknown => report.unknown += 1
        }
      }
    _ => report.malformed += 1
  }
}

///|
/// Analyse a batch of log lines.
pub fn analyze(lines : Array[String]) -> Report {
  let report = empty_report()
  for line in lines {
    add_line(report, line)
  }
  report
}

///|
/// Number of failed scans in the report.
pub fn failures(report : Report) -> Int32 {
  report.barcode_damaged +
  report.bad_orientation +
  report.scanner_dirty +
  report.no_read +
  report.unknown
}

///|
/// Scan success rate as a percentage with one decimal, e.g. "96.5%".
/// Returns "n/a" when there were no well-formed scan events.
pub fn success_rate(report : Report) -> String {
  let scanned = report.ok + failures(report)
  if scanned == 0 {
    return "n/a"
  }
  // Tenths of a percent, rounded, using integer arithmetic only.
  let tenths = (report.ok * 1000 + scanned / 2) / scanned
  "\{tenths / 10}.\{tenths % 10}%"
}

///|
/// The most frequent failure reason, if any failure was recorded.
/// Ties are broken in favour of the earliest reason in the order
/// barcode, orientation, scanner, no-read, unknown.
pub fn top_reason(report : Report) -> Reason? {
  let counts : Array[(Reason, Int32)] = [
    (BarcodeDamaged, report.barcode_damaged),
    (BadOrientation, report.bad_orientation),
    (ScannerDirty, report.scanner_dirty),
    (NoRead, report.no_read),
    (Unknown, report.unknown),
  ]
  let mut best : Reason? = None
  let mut best_count = 0
  for (reason, count) in counts {
    if count > best_count {
      best = Some(reason)
      best_count = count
    }
  }
  best
}

///|
/// Render the report as plain text for a shift handover note.
pub fn render(report : Report) -> String {
  let lines : Array[String] = []
  lines.push("分拣扫码统计")
  lines.push("总计: \{report.total}")
  lines.push("成功: \{report.ok}")
  lines.push("失败: \{failures(report)}")
  lines.push("成功率: \{success_rate(report)}")
  lines.push("失败原因:")
  lines.push("  条码破损: \{report.barcode_damaged}")
  lines.push("  包裹姿态不正: \{report.bad_orientation}")
  lines.push("  扫描头脏污: \{report.scanner_dirty}")
  lines.push("  未识别: \{report.no_read}")
  lines.push("  未知原因: \{report.unknown}")
  if report.malformed > 0 {
    lines.push("格式异常行: \{report.malformed}")
  }
  match top_reason(report) {
    Some(reason) => lines.push("主要失败原因: \{reason_label(reason)}")
    None => ()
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
/// Scan failure rate as a percentage with one decimal, e.g. "3.5%".
/// Returns "n/a" when there were no well-formed scan events.
pub fn failure_rate(report : Report) -> String {
  let scanned = report.ok + failures(report)
  if scanned == 0 {
    return "n/a"
  }
  let tenths = (failures(report) * 1000 + scanned / 2) / scanned
  "\{tenths / 10}.\{tenths % 10}%"
}

///|
/// Whether the failure rate exceeds a threshold given in tenths of a
/// percent (50 means 5.0%). False when there were no scan events, so an
/// empty shift never raises a false alarm.
pub fn needs_attention(report : Report, threshold_tenths : Int32) -> Bool {
  let scanned = report.ok + failures(report)
  if scanned == 0 {
    return false
  }
  failures(report) * 1000 > threshold_tenths * scanned
}
