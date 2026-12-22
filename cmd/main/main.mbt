///|
/// Demo entry point: analyse a small built-in sample of sorting scan
/// logs and print the shift report. Run with `moon run cmd/main`.
fn main {
  let sample = [
    "OK 6901234567801",
    "OK 6901234567802",
    "OK 6901234567803",
    "ERR E01 6901234567804",
    "OK 6901234567805",
    "ERR E02 6901234567806",
    "OK 6901234567807",
    "OK 6901234567808",
    "ERR E03 6901234567809",
    "OK 6901234567810",
    "OK 6901234567811",
    "ERR E04 6901234567812",
    "OK 6901234567813",
    "OK 6901234567814",
    "OK 6901234567815",
    "OK 6901234567816",
    "ERR E02 6901234567817",
    "OK 6901234567818",
    "OK 6901234567819",
    "OK 6901234567820",
  ]
  println(@sortlog.render(@sortlog.analyze(sample)))
}
