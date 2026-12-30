# sortlog — Parcel-Sorting Scan Fault Diagnosis Engine

[![CI](https://github.com/yangy637/sortlog/actions/workflows/stable_check.yml/badge.svg)](https://github.com/yangy637/sortlog/actions/workflows/stable_check.yml)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
[![MoonBit](https://img.shields.io/badge/MoonBit-moonc%20%3E%3D%201.0.0--rc3-orange.svg)](https://www.moonbitlang.com)
[![Tests](https://img.shields.io/badge/tests-109%20passing-brightgreen.svg)](#tests--ci)
[![Coverage](https://img.shields.io/badge/library%20coverage-95.8%25-brightgreen.svg)](#tests--ci)

[中文 README](README.md) · [Live demo (static page)](web/index.html) ·
[Benchmarks](docs/benchmarks.md) · [Algorithms](docs/algorithms.md)

**One-line value: turn sorting scan logs from "failure counts" into
"fault diagnosis" — which scanner head is gradually degrading,
which parcel should be quarantined, and whether the root cause
looks like equipment or labels, in one report with an action list.**

An open-source library written in MoonBit. The author interns at a
postal sorting center, where scan failures happen daily but shift
teams usually only get a total failure count: no way to tell a
dirty scanner head from a badly printed label, poor induction
posture, or a parcel recirculating on the line. sortlog answers
those questions with deterministic algorithms instead of another
statistics table.

## How it differs from plain counting / manual log reading

| Question | Count report | Manual reading | sortlog |
|---|---|---|---|
| How many failures, which kind | ✅ | ✅ | ✅ (legacy API kept) |
| Is a scanner head slowly dirtying? | ❌ single-window thresholds miss/false-alarm | guesswork | EWMA + CUSUM drift detection with evidence numbers |
| Which device is drifting? | ❌ one line-wide number | read logs per device | window-level per-device drill-down, ranked by evidence |
| Which parcel keeps recirculating? | ❌ | hunt barcodes by eye | repeat-failure / short-loop quarantine list |
| Equipment or label root cause? | ❌ | arguments | four root-cause evidence scores + actions |
| Is the rate / shift difference real? | ❌ | ❌ | Wilson interval + two-proportion z-test |
| When will it cross the alarm line? | ❌ | ❌ | least-squares trend forecast; no trend, no forecast |
| Is chute load balanced? | ❌ | ❌ | entropy + Gini coefficient + diversion advice |
| Is the barcode itself misprinted? | ❌ | ❌ | EAN-13 check-digit validation |
| Did this shift improve vs last? | ❌ | ❌ | shift comparison: significance verdict + per-device health-score deltas |

## Demo

`web/index.html` is a single-file static demo (no external
dependencies): four built-in scenarios (gradually dirtying scanner,
single-device concentration, uniform line-wide failure, repeat
parcels + bad labels) plus paste-your-own-log diagnosis. Open it
directly in a browser after cloning; GitHub Pages deployment is
documented in [docs/pages.md](docs/pages.md) (Pages is not enabled
yet — do not treat the future URL as live). The demo JS mirrors
the core rules; the authoritative implementation is this library.

CLI:

```bash
moon run cmd/main -- examples/uniform_failure.log
moon run cmd/main -- --json examples/label_problem.log
moon run cmd/main -- --compare examples/healthy.log examples/uniform_failure.log
moon run cmd/main -- --quarantine-csv examples/sample_shift.log > quarantine.csv
moon run cmd/main -- --bench   # one-command benchmark: built-in deterministic 100k-line log
moon run cmd/main -- --help
```

## Architecture

```
log lines (legacy / extended / CSV / JSON Lines)
        │  parse_event / parse_events (malformed counted, not dropped)
        ▼
   Event stream ─────────────┐
        │                    │ feed_line / feed_event
        ▼                    ▼
  diagnose (batch)     StreamDiagnoser (streaming, bounded memory)
        └──────────┬─────────┘   batch = feed streaming one by one
                   ▼
   ┌───────────────┼────────────────┐
   ▼               ▼                ▼
repeat-parcel    EWMA+CUSUM drift  root-cause evidence scoring
quarantine       per-device drill-down (own window series, CUSUM-ranked)
Wilson/z-test    trend forecast    load entropy/Gini · EAN-13 check
                   │
                   ▼
        Diagnosis ──► text report (ASCII trend chart + actions)
                  ──► Markdown export (handover document)
                  ──► JSON export (incl. action_items checklist, for ticket systems)
        compare_shifts(A, B) ──► verdict + device health deltas
                                 (text / JSON)
```

Clear boundary: scan-log diagnosis only. No device connections, no
personal data stored, no external dependencies (MoonBit core math
only), every algorithm deterministic and reproducible.

## Install

Requires the MoonBit toolchain (moonc >= 1.0.0-rc3). As a
dependency:

```bash
moon add yangy637/sortlog
```

Or clone and run the sample and tests:

```bash
git clone https://github.com/yangy637/sortlog.git
cd sortlog
moon run cmd/main
moon test
```

## Quick start

```bash
moon run cmd/main   # built-in sample: dirtying scanner + repeat parcel
moon test           # 109 tests
```

Library use:

```moonbit nocheck
let parsed = @sortlog.parse_events(lines)
let d = @sortlog.diagnose(parsed.events, @sortlog.default_config())
println(@sortlog.render_diagnosis(d))
let html = @sortlog.render_diagnosis_html(d) // offline single-file HTML report
// Shift handover:
let cmp = @sortlog.compare_shifts(prev_diagnosis, d)
println(@sortlog.render_shift_comparison(cmp))
```

## Log formats

Four formats, mixable in one file; malformed lines are counted and
reported, never silently dropped:

- Extended: `@<seconds> <device> OK <barcode>` /
  `@<seconds> <device> ERR <code> <barcode>`
- Legacy: `OK <barcode>` / `ERR <code> <barcode>` (no time/device;
  counted in totals and root-cause scoring, excluded from windows)
- CSV: `<seconds>,<device>,OK|ERR,<code>,<barcode>`
- JSON Lines: flat object with `ts` / `device` / `status` / `code` /
  `barcode` fields (subset parser: no escapes/nesting)

Error codes E01–E04 map to barcode-damaged / orientation /
scanner-dirty / no-read reasons; unknown codes are kept as unknown,
not guessed.

## Algorithms (summary)

Full formulas and parameter table: [docs/algorithms.md](docs/algorithms.md).

- **Drift**: per-window failure rate → EWMA + one-sided upper CUSUM
  against a baseline (default 2%); per-device drill-down runs the
  same detector on each device's own window series.
- **Root cause**: four hypotheses (single-device fault, label
  batch, orientation, systemic) scored from evidence features.
  Concentration is normalized against the uniform baseline,
  `(HHI − 1/n) / (1 − 1/n)`, so uniformly distributed failures
  score zero for single-device fault — the report explicitly says
  "do not inspect only one device" (regression-tested).
- **Statistics**: Wilson score interval for the true failure rate;
  pooled two-proportion z-test for device/shift differences;
  least-squares trend forecast that refuses to forecast flat data
  (or crossings more than 10000 windows out).
- **SPC p-chart & change point** (`p_chart_limits` /
  `p_chart_violations` / `estimate_change_point`): 3-sigma p-chart
  limits `p ± 3·sqrt(p(1-p)/n)` judged per window with its own
  sample size, plus cumulative-deviation change-point localisation
  for "which window did the level shift at". Complements CUSUM;
  formulas and limits in docs/algorithms.md.
- **Load balance**: normalized entropy + Gini over chute/device
  volumes with overload diversion advice.
- **Calibration**: `calibrate_baseline` derives baseline/CUSUM
  parameters from a known-healthy shift and refuses small or
  already-faulty samples, with a Markdown calibration record.
- **Shift comparison**: overall verdict requires statistical
  significance; per-device health score
  `clamp(100 − 200·rate − drift_penalty, 0, 100)`
  (penalty 0/10/25 for Normal/Warning/Critical); appeared and
  disappeared devices are called out explicitly.

## Performance

Measured on the development VM (AMD EPYC, 4 vCPU, 2026-12-30):
1,000,000 log lines diagnosed end-to-end via the CLI in 11.2s
median (~89k lines/s, near-linear above 100k lines); see
[docs/benchmarks.md](docs/benchmarks.md) for the real table,
method, and reproduction command. Streaming mode memory is bounded
independent of event count.

## Tests & CI

```bash
moon check --deny-warn
moon fmt --check
moon test
```

109 tests (blackbox + whitebox, wasm/wasm-gc/js/native) covering:
four-format parsing and data quality, EAN-13, repeat parcels,
windows, drift (gradual detection / stable no-false-alarm), Wilson
and z-tests (small samples not significant), trend (rising
forecast / flat no-forecast), four root causes including the
uniform-failure counterexample, load balance, device drill-down,
streaming-vs-batch agreement, barcode-table eviction cap,
calibration (healthy accepted / small and faulty rejected),
shift comparison (worsened/improved/unchanged/insufficient-data,
appeared/disappeared devices, health-score formula), CLI parsing,
hostile-input rendering (control characters / pipes / backticks
cannot break JSON or Markdown tables), diagnosis-confidence
labelling, a 4000-line deterministic malformed-log soak test
(count conservation, streaming = batch), offline HTML report
(injection escaping), SPC p-chart limits / change-point
localisation, property invariants in `property_test.mbt`
(LCG random streams: intervals, scores, streaming = batch,
export well-formedness), and 35 degenerate-input cases in
`edge_test.mbt`.
Library line coverage (`moon coverage analyze`, 2026-12-30):
1047/1093 = 95.8% (diagnose.mbt 803/829, compare.mbt 90/99,
sortlog.mbt 71/77, html_report.mbt 56/61, spc.mbt 27/27;
CLI entry excluded as it is mostly target-gated file IO). GitHub Actions CI runs check, build, format check,
tests (including `--release`) on Ubuntu + Windows, plus a coverage
summary step on Ubuntu.

## Docs

- [docs/architecture.md](docs/architecture.md) — modules, data flow, complexity
- [docs/algorithms.md](docs/algorithms.md) — formulas and default parameters
- [docs/calibration.md](docs/calibration.md) — on-site parameter calibration
- [docs/benchmarks.md](docs/benchmarks.md) — measured throughput/latency
- [docs/pages.md](docs/pages.md) — GitHub Pages deployment
- [docs/limitations-roadmap.md](docs/limitations-roadmap.md) — limitations and roadmap
- [examples/](examples/README.md) — scenario logs with expected outputs
- [CONTRIBUTING.md](CONTRIBUTING.md) · [SECURITY.md](SECURITY.md) ·
  [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)

## FAQ

**Will uniform failures be misdiagnosed as one broken device?**
No. Concentration is uniform-baseline normalized; uniform failures
zero the single-device score and the report says not to inspect
only one device (counterexample test + demo scenario).

**Do legacy logs without timestamps/devices work?** Yes for totals
and root-cause scoring; window drift/trend need real timestamps.

**Are thresholds made up?** Defaults are documented with sources
in docs/algorithms.md and can be calibrated from a healthy shift
with `calibrate_baseline`, leaving an auditable record.

**Real-time use?** Yes: `StreamDiagnoser` is incremental with
bounded memory; batch `diagnose` feeds it one by one, so results
agree (test-locked).

**Ticket-system integration?** Text, Markdown, JSON, and offline
HTML exports; CLI `--json` emits machine-readable output and
`--html` a single-file report (no scripts, no external assets,
all user data escaped).

## Limitations

Root-cause scoring is interpretable heuristic evidence weighting,
not causal proof; thresholds need on-site calibration with real
logs (samples here are constructed data); JSON parsing is a
flat-object subset, CSV does not support quoted commas; EAN checks
cover EAN-13 only. See docs/limitations-roadmap.md.

## License

Apache-2.0. See [LICENSE](LICENSE).
