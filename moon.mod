// Learn more about moon.mod configuration:
// https://docs.moonbitlang.com/en/latest/toolchain/moon/module.html
//
// To add a dependency, run this command in your terminal:
//   moon add moonbitlang/x
//
// Or manually declare it in `import`, for example:
// import {
//   "moonbitlang/x@0.4.6",
// }

name = "yangy637/sortlog"

version = "0.2.0"

readme = "README.mbt.md"

repository = "https://github.com/yangy637/sortlog"

license = "Apache-2.0"

keywords = [ "sorting", "diagnosis", "cusum", "log-analysis" ]

preferred_target = "wasm"

description = "Parcel-sorting scan fault diagnosis engine: drift detection, root-cause scoring, repeat-parcel quarantine"
