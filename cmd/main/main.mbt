///|
/// Command-line entry point for the sortlog diagnosis engine.
///
/// Usage:
///   moon run cmd/main                  sample shift, text report
///   moon run cmd/main -- --sample      same as no arguments
///   moon run cmd/main -- --json        sample shift, JSON report
///   moon run cmd/main -- --html        sample shift, offline HTML report
///   moon run cmd/main -- <log-file>    diagnose a log file (text)
///   moon run cmd/main -- --json <log-file>
///                                      diagnose a log file (JSON)
///   moon run cmd/main -- --help        print usage
///
/// Log files hold one scan event per line in any format the library
/// parses (legacy / extended / CSV / JSONL, mixed is fine).
/// Reading files needs `@moonbitlang/core/async/fs`, which exists on
/// the wasm and native targets; on js / wasm-gc the sample, --json
/// and --help modes still work and a file argument reports that the
/// target cannot read files instead of failing obscurely.

///|
/// What the command line asked for. `Bool` is the --json flag.
enum Cli {
  Help
  Sample(Bool)
  LogFile(String, Bool)
  Compare(String, String, Bool)
  QuarantineSample
  QuarantineFile(String)
  HtmlSample
  HtmlFile(String)
  Bench
  Bad(String)
}

///|
fn usage() -> String {
  "sortlog 分拣扫码故障诊断\n" +
  "用法:\n" +
  "  moon run cmd/main                    样例班次诊断（文本报告）\n" +
  "  moon run cmd/main -- --sample        同上\n" +
  "  moon run cmd/main -- --json          样例班次诊断（JSON报告）\n" +
  "  moon run cmd/main -- <日志文件>      诊断日志文件（文本报告）\n" +
  "  moon run cmd/main -- --json <日志文件>  诊断日志文件（JSON报告）\n" +
  "  moon run cmd/main -- --compare A.log B.log\n" +
  "                                       对比两班日志（A上一班 B本班）\n" +
  "  moon run cmd/main -- --json --compare A.log B.log\n" +
  "                                       班次对比（JSON）\n" +
  "  moon run cmd/main -- --quarantine-csv [日志文件]\n" +
  "                                       只导出隔离复检名单 CSV（无文件则用样例）\n" +
  "  moon run cmd/main -- --html [日志文件]  离线 HTML 报告（无文件则用样例，可重定向成 .html）\n" +
  "  moon run cmd/main -- --bench         一键性能基准（内置10万行确定性日志）\n" +
  "  moon run cmd/main -- --help          显示本说明\n" +
  "日志每行一条扫码事件，支持 legacy / extended(@时间 设备) / CSV / JSONL 格式，可混排。"
}

///|
fn ends_with(text : String, suffix : String) -> Bool {
  text.length() >= suffix.length() &&
  text[text.length() - suffix.length():].to_owned() == suffix
}

///|
/// Parse `@env.args()`. The first entry is the executable (on JS it
/// is the Node binary and the script path follows), so launcher
/// entries are skipped before looking at real arguments.
fn parse_cli(args : Array[String]) -> Cli {
  let mut i = 1
  if i < args.length() && ends_with(args[i], ".js") {
    i += 1
  }
  let mut json = false
  let mut sample = false
  let mut compare = false
  let mut quarantine_csv = false
  let mut html = false
  let mut bench = false
  let mut file : String? = None
  let mut file2 : String? = None
  while i < args.length() {
    let arg = args[i]
    i += 1
    match arg {
      "--help" | "-h" => return Help
      "--json" => json = true
      "--sample" => sample = true
      "--compare" => compare = true
      "--quarantine-csv" => quarantine_csv = true
      "--html" => html = true
      "--bench" => bench = true
      "--" => ()
      _ =>
        if arg.has_prefix("-") {
          return Bad("未知参数: \{arg}")
        } else {
          match (file, file2) {
            (None, _) => file = Some(arg)
            (Some(_), None) => file2 = Some(arg)
            _ => return Bad("最多指定两个日志文件（--compare）")
          }
        }
    }
  }
  if quarantine_csv && (json || compare) {
    return Bad("--quarantine-csv 不能与 --json / --compare 同时使用")
  }
  if html && (json || compare || quarantine_csv || bench) {
    return Bad(
      "--html 不能与 --json / --compare / --quarantine-csv / --bench 同时使用",
    )
  }
  if bench && (json || compare || quarantine_csv || sample) {
    return Bad(
      "--bench 不能与 --json / --compare / --quarantine-csv / --sample 同时使用",
    )
  }
  match (file, file2) {
    (Some(a), Some(b)) =>
      if html {
        Bad("--html 只接受一个日志文件")
      } else if bench {
        Bad("--bench 不接受日志文件（内置生成10万行）")
      } else if sample {
        Bad("--sample 不能与日志文件同时使用")
      } else if compare {
        Compare(a, b, json)
      } else {
        Bad("两个日志文件需要 --compare")
      }
    (Some(path), None) =>
      if bench {
        Bad("--bench 不接受日志文件（内置生成10万行）")
      } else if sample {
        Bad("--sample 不能与日志文件同时使用")
      } else if html {
        HtmlFile(path)
      } else if quarantine_csv {
        QuarantineFile(path)
      } else if compare {
        Bad("--compare 需要两个日志文件（A上一班 B本班）")
      } else {
        LogFile(path, json)
      }
    (None, _) =>
      if bench {
        Bench
      } else if compare {
        Bad("--compare 需要两个日志文件（A上一班 B本班）")
      } else if html {
        HtmlSample
      } else if quarantine_csv {
        QuarantineSample
      } else {
        Sample(json)
      }
  }
}

///|
/// The deterministic sample shift: scanner SCAN-01 gradually dirties
/// (E03 failures grow window by window), one parcel keeps failing
/// and recirculating, and a couple of labels carry an invalid
/// EAN-13 check digit.
fn sample_lines() -> Array[String] {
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
  lines
}

///|
/// Diagnose raw log lines. The batch API takes parsed events, so the
/// malformed-line count from parsing is folded back into the report
/// instead of being lost.
fn diagnose_lines(lines : Array[String]) -> @sortlog.Diagnosis {
  let parsed = @sortlog.parse_events(lines)
  let diagnosis = @sortlog.diagnose(parsed.events, @sortlog.default_config())
  { ..diagnosis, malformed: parsed.malformed, }
}

///|
fn print_report(lines : Array[String], json : Bool, header : String) -> Unit {
  let diagnosis = diagnose_lines(lines)
  if json {
    println(@sortlog.render_diagnosis_json(diagnosis))
  } else {
    println(header)
    println(@sortlog.render_diagnosis(diagnosis))
  }
}

///|
fn print_quarantine_csv(lines : Array[String]) -> Unit {
  // println adds its own newline, so drop the CSV's trailing one to
  // keep redirected output a clean file with no blank last line.
  let csv = @sortlog.render_quarantine_csv(diagnose_lines(lines))
  // Defensive: only strip a trailing newline when one is present,
  // so an empty or newline-less CSV can never slice out of range.
  let body = if csv.has_suffix("\n") {
    csv[:csv.length() - 1].to_owned()
  } else {
    csv
  }
  println(body)
}

///|
fn print_html(lines : Array[String]) -> Unit {
  println(@sortlog.render_diagnosis_html(diagnose_lines(lines)))
}

///|
#cfg(any(target="native", target="wasm"))
fn split_lines(content : String) -> Array[String] {
  let lines : Array[String] = []
  for line in content.split("\n") {
    lines.push(line.to_owned())
  }
  lines
}

///|
#cfg(any(target="native", target="wasm"))
fn print_comparison(
  lines_a : Array[String],
  lines_b : Array[String],
  json : Bool,
) -> Unit {
  let comparison = @sortlog.compare_shifts(
    diagnose_lines(lines_a),
    diagnose_lines(lines_b),
  )
  if json {
    println(@sortlog.render_shift_comparison_json(comparison))
  } else {
    println(@sortlog.render_shift_comparison(comparison))
  }
}

///|
/// Deterministic benchmark log: 100k extended-format lines over
/// three scanners. SCAN-01 dirties gradually (failure share grows
/// with time), the other two stay near 2%; a fixed modular pattern
/// decides failures, so every run and every target generates the
/// identical input — no RNG seed to argue about. Barcodes cycle
/// through 50k ids so the per-barcode table and eviction path are
/// exercised, and timestamps ascend so windows span ~2.8 hours.
fn bench_lines() -> Array[String] {
  let lines : Array[String] = []
  for i in 0..<100000 {
    let ts = i / 10
    let device = match i % 3 {
      0 => "SCAN-01"
      1 => "SCAN-02"
      _ => "SCAN-03"
    }
    // Failure threshold per mille: SCAN-01 climbs 20 -> 200 over the
    // run, healthy scanners stay at 20.
    let threshold = if i % 3 == 0 { 20 + i * 180 / 100000 } else { 20 }
    let failed = (i * 37 + 11) % 1000 < threshold
    let barcode = "PKG-\{i % 50000}"
    if failed {
      lines.push("@\{ts} \{device} ERR E03 \{barcode}")
    } else {
      lines.push("@\{ts} \{device} OK \{barcode}")
    }
  }
  lines
}

///|
/// One-command reproducible benchmark: generate the deterministic
/// 100k-line log, run the full parse + diagnose pipeline, and print
/// throughput. Timing uses @env.now() (millisecond wall clock,
/// available on wasm/js/wasm-gc/native); generation time is excluded.
fn run_bench() -> Unit {
  let lines = bench_lines()
  let start = @env.now()
  let diagnosis = diagnose_lines(lines)
  let elapsed_ms = (@env.now() - start).to_int()
  let shown_ms = if elapsed_ms < 1 { 1 } else { elapsed_ms }
  println(
    "sortlog 性能基准（内置确定性日志，parse + diagnose 全流程）",
  )
  println(
    "行数: \{lines.length()}  解析事件: \{diagnosis.total}  异常行: \{diagnosis.malformed}",
  )
  println(
    "失败: \{diagnosis.failures}  隔离名单: \{diagnosis.repeats.length()} 件  设备: \{diagnosis.device_drifts.length()} 台",
  )
  println(
    "耗时: \{elapsed_ms} ms  吞吐: \{lines.length() * 1000 / shown_ms} 行/秒",
  )
  println(
    "复现: moon run cmd/main -- --bench（输入确定性生成，各目标结果一致）",
  )
}

///|
fn run_sample(json : Bool) -> Unit {
  print_report(
    sample_lines(),
    json,
    "样例: 12个1分钟窗口, SCAN-01扫描头渐进脏污 + 重复失败包裹",
  )
}

///|
/// Read a whole log file as text, or None when it does not exist or
/// is not a regular file. Only wasm/native have async file IO.
#cfg(any(target="native", target="wasm"))
async fn read_log_file(path : String) -> String? {
  if !@fs.exists(path) {
    return None
  }
  match @fs.kind(path) {
    Regular | SymLink => Some(@fs.read_text(path))
    _ => None
  }
}

///|
#cfg(any(target="native", target="wasm"))
async fn main {
  match parse_cli(@env.args()) {
    Help => println(usage())
    Sample(json) => run_sample(json)
    QuarantineSample => print_quarantine_csv(sample_lines())
    HtmlSample => print_html(sample_lines())
    Bench => run_bench()
    Bad(message) => {
      println("错误: \{message}")
      println(usage())
      @env.exit(2)
    }
    Compare(path_a, path_b, json) =>
      match (read_log_file(path_a), read_log_file(path_b)) {
        (Some(content_a), Some(content_b)) =>
          print_comparison(split_lines(content_a), split_lines(content_b), json)
        _ => {
          println(
            "错误: 无法读取对比日志文件: \{path_a} / \{path_b}（不存在或不是普通文件）",
          )
          @env.exit(1)
        }
      }
    QuarantineFile(path) =>
      match read_log_file(path) {
        Some(content) => print_quarantine_csv(split_lines(content))
        None => {
          println(
            "错误: 无法读取日志文件: \{path}（不存在或不是普通文件）",
          )
          @env.exit(1)
        }
      }
    HtmlFile(path) =>
      match read_log_file(path) {
        Some(content) => print_html(split_lines(content))
        None => {
          println(
            "错误: 无法读取日志文件: \{path}（不存在或不是普通文件）",
          )
          @env.exit(1)
        }
      }
    LogFile(path, json) =>
      match read_log_file(path) {
        Some(content) =>
          print_report(split_lines(content), json, "文件: \{path}")
        None => {
          println(
            "错误: 无法读取日志文件: \{path}（不存在或不是普通文件）",
          )
          @env.exit(1)
        }
      }
  }
}

///|
/// js / wasm-gc have no file IO in the standard library, so only the
/// sample / --json / --help modes run there.
#cfg(any(target="js", target="wasm-gc"))
fn main {
  match parse_cli(@env.args()) {
    Help => println(usage())
    Sample(json) => run_sample(json)
    QuarantineSample => print_quarantine_csv(sample_lines())
    HtmlSample => print_html(sample_lines())
    Bench => run_bench()
    Bad(message) => {
      println("错误: \{message}")
      println(usage())
      @env.exit(2)
    }
    Compare(path_a, path_b, json) => {
      ignore(json)
      println(
        "错误: 当前目标（js/wasm-gc）不支持读文件，无法对比 \{path_a} / \{path_b}；请用 wasm 或 native 目标运行",
      )
      @env.exit(1)
    }
    QuarantineFile(path) => {
      println(
        "错误: 当前目标（js/wasm-gc）不支持读文件，无法导出 \{path} 的隔离名单；请用 wasm 或 native 目标运行，如 moon run cmd/main -- --quarantine-csv \{path}",
      )
      @env.exit(1)
    }
    HtmlFile(path) => {
      println(
        "错误: 当前目标（js/wasm-gc）不支持读文件，无法导出 \{path} 的 HTML 报告；请用 wasm 或 native 目标运行，如 moon run cmd/main -- --html \{path}",
      )
      @env.exit(1)
    }
    LogFile(path, json) => {
      ignore(json)
      println(
        "错误: 当前目标（js/wasm-gc）不支持读文件，无法诊断 \{path}；请用 wasm 或 native 目标运行，如 moon run cmd/main -- \{path}",
      )
      @env.exit(1)
    }
  }
}
