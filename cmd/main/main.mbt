///|
/// Demo entry point: build a deterministic sample shift in which
/// scanner SCAN-01 gradually dirties (E03 failures grow window by
/// window), one parcel keeps failing and recirculating, and a couple
/// of labels carry an invalid EAN-13 check digit. Then run the full
/// diagnosis and print the report. Run with `moon run cmd/main`.
fn main {
  let lines : Array[String] = []
  let mut seq = 0
  for w in 0..<12 {
    let base = w * 60
    // Healthy scanners: 10 good scans each per minute window.
    for i in 0..<10 {
      seq += 1
      lines.push("@\{base + i} SCAN-02 OK PKG-\{seq}")
      seq += 1
      lines.push("@\{base + i} SCAN-03 OK PKG-\{seq}")
    }
    // SCAN-01: 20 scans per window, failures grow 0,1,2,...,11.
    for i in 0..<20 {
      seq += 1
      if i < w {
        lines.push("@\{base + 20 + i} SCAN-01 ERR E03 PKG-\{seq}")
      } else {
        lines.push("@\{base + 20 + i} SCAN-01 OK PKG-\{seq}")
      }
    }
  }
  // One parcel with a valid EAN-13 fails three times and recirculates.
  lines.push("@5 SCAN-01 ERR E01 6901234567892")
  lines.push("@65 SCAN-01 ERR E01 6901234567892")
  lines.push("@125 SCAN-01 ERR E01 6901234567892")
  // Two failures whose barcode check digit is invalid (label problem).
  lines.push("@200 SCAN-02 ERR E01 6901234567893")
  lines.push("@260 SCAN-03 ERR E01 6901234567893")
  let parsed = @sortlog.parse_events(lines)
  let diagnosis = @sortlog.diagnose(parsed.events, @sortlog.default_config())
  println(
    "样例: 12个1分钟窗口, SCAN-01扫描头渐进脏污 + 重复失败包裹",
  )
  println(@sortlog.render_diagnosis(diagnosis))
}
