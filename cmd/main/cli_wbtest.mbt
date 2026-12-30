// Whitebox tests for the CLI argument parsing and sample data.
// File reading itself is exercised manually per target (async fs
// exists only on wasm/native); everything parseable is pinned here.

///|
test "cli parse sample and json modes" {
  match parse_cli(["main.wasm"]) {
    Sample(false) => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "--sample"]) {
    Sample(false) => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "--json"]) {
    Sample(true) => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "--sample", "--json"]) {
    Sample(true) => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "--help"]) {
    Help => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "-h"]) {
    Help => ()
    _ => assert_true(false)
  }
}

///|
test "cli parse log file modes" {
  match parse_cli(["main.wasm", "shift.log"]) {
    LogFile("shift.log", false) => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "--json", "shift.log"]) {
    LogFile("shift.log", true) => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "shift.log", "--json"]) {
    LogFile("shift.log", true) => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "--", "shift.log"]) {
    LogFile("shift.log", false) => ()
    _ => assert_true(false)
  }
  // On the JS target argv is [node, script.js, ...real args].
  match parse_cli(["/usr/bin/node", "main.js", "--json", "shift.log"]) {
    LogFile("shift.log", true) => ()
    _ => assert_true(false)
  }
}

///|
test "cli parse rejects bad combinations" {
  match parse_cli(["main.wasm", "--bogus"]) {
    Bad(message) => assert_true(message.contains("--bogus"))
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "a.log", "b.log"]) {
    Bad(_) => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "--sample", "a.log"]) {
    Bad(_) => ()
    _ => assert_true(false)
  }
}

///|
test "cli sample shift shape and malformed folding" {
  let lines = sample_lines()
  @test.assert_eq(lines.length(), 485)
  let d = diagnose_lines(lines)
  @test.assert_eq(d.total, 485)
  @test.assert_eq(d.failures, 71)
  @test.assert_eq(d.malformed, 0)
  assert_true(d.drift.triggered)
  @test.assert_eq(d.repeats.length(), 2)
  let with_garbage = diagnose_lines(["@0 SCAN-01 OK A", "GARBAGE"])
  @test.assert_eq(with_garbage.total, 1)
  @test.assert_eq(with_garbage.malformed, 1)
  assert_true(usage().contains("--help"))
  assert_true(usage().contains("日志文件"))
  assert_true(ends_with("main.js", ".js"))
  assert_true(!ends_with("shift.log", ".js"))
  assert_true(!ends_with("js", ".js"))
}

///|
test "cli parse compare modes" {
  match parse_cli(["main.wasm", "--compare", "a.log", "b.log"]) {
    Compare("a.log", "b.log", false) => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "--json", "--compare", "a.log", "b.log"]) {
    Compare("a.log", "b.log", true) => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "--compare", "a.log"]) {
    Bad(_) => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "a.log", "b.log"]) {
    Bad(_) => ()
    _ => assert_true(false)
  }
}

///|
test "cli parse quarantine csv modes" {
  match parse_cli(["main.wasm", "--quarantine-csv"]) {
    QuarantineSample => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "--quarantine-csv", "shift.log"]) {
    QuarantineFile("shift.log") => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "--json", "--quarantine-csv"]) {
    Bad(_) => ()
    _ => assert_true(false)
  }
  match
    parse_cli(["main.wasm", "--compare", "--quarantine-csv", "a.log", "b.log"]) {
    Bad(_) => ()
    _ => assert_true(false)
  }
  assert_true(usage().contains("--quarantine-csv"))
}

///|
test "cli parse bench mode and conflicts" {
  match parse_cli(["main.wasm", "--bench"]) {
    Bench => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "--bench", "--json"]) {
    Bad(_) => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "--bench", "shift.log"]) {
    Bad(_) => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "--bench", "--quarantine-csv"]) {
    Bad(_) => ()
    _ => assert_true(false)
  }
  assert_true(usage().contains("--bench"))
  let lines = bench_lines()
  @test.assert_eq(lines.length(), 100000)
  @test.assert_eq(lines[0], bench_lines()[0])
  @test.assert_eq(lines[99999], bench_lines()[99999])
}

///|
test "cli parse html modes and conflicts" {
  match parse_cli(["main.wasm", "--html"]) {
    HtmlSample => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "--sample", "--html"]) {
    HtmlSample => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "--html", "shift.log"]) {
    HtmlFile("shift.log") => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "--html", "--json"]) {
    Bad(_) => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "--html", "--compare", "a.log", "b.log"]) {
    Bad(_) => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "--html", "--quarantine-csv"]) {
    Bad(_) => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "--html", "--bench"]) {
    Bad(_) => ()
    _ => assert_true(false)
  }
  match parse_cli(["main.wasm", "--html", "a.log", "b.log"]) {
    Bad(_) => ()
    _ => assert_true(false)
  }
  assert_true(usage().contains("--html"))
}
