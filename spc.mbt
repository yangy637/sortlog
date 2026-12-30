///|
/// Statistical process control (SPC) helpers for window failure
/// rates: p-chart control limits and change-point localisation.
///
/// These are pure functions over `WindowStat` series, independent of
/// the `Diagnosis` struct, so callers can run them on windows from
/// `window_rates`, `device_drifts`, or their own aggregation. They
/// complement the EWMA/CUSUM drift detector: CUSUM accumulates small
/// sustained shifts, a p-chart flags single windows that are
/// statistically out of control, and the change point estimates
/// *when* the level shifted.

///|
/// Three-sigma p-chart control limits for a failure-rate baseline.
/// `center` is the (clamped) baseline rate itself.
#derive(Debug)
pub(all) struct PChartLimits {
  lower : Double
  upper : Double
  center : Double
}

///|
/// Classic p-chart limits for a proportion: with baseline failure
/// rate `p` and a window of `n` scans, the standard error of the
/// observed rate is `sqrt(p(1-p)/n)` and the control limits are
/// `p ± 3 * SE`, clamped to `[0, 1]` (a negative lower limit means
/// even a zero-failure window is in control, which is normal for
/// low baselines).
///
/// Degenerate inputs stay safe instead of producing NaN: a
/// `sample_size <= 0` returns the widest possible limits `(0, 1)`
/// (nothing can violate them), and an out-of-range or NaN baseline
/// is clamped into `[0, 1]` first.
pub fn p_chart_limits(
  baseline_rate : Double,
  sample_size : Int32,
) -> PChartLimits {
  let center = clamp01(finite_clamped(baseline_rate))
  if sample_size <= 0 {
    { lower: 0.0, upper: 1.0, center, }
  } else {
    let se = @math.pow(center * (1.0 - center) / sample_size.to_double(), 0.5)
    {
      lower: clamp01(center - 3.0 * se),
      upper: clamp01(center + 3.0 * se),
      center,
    }
  }
}

///|
/// Indices of windows whose failure rate exceeds the p-chart upper
/// control limit for `baseline_rate`. Each window is judged with
/// its own sample size (a small window gets wider limits, so the
/// same observed rate can be noise in a quiet window and a real
/// excursion in a busy one). Empty windows (`total <= 0`) are
/// skipped: they carry no evidence either way.
///
/// Only the upper side is reported: for scan failures the costly
/// direction is "worse than baseline". A rate below the lower
/// limit is good news, not an alarm.
pub fn p_chart_violations(
  windows : Array[WindowStat],
  baseline_rate : Double,
) -> Array[Int32] {
  let result : Array[Int32] = []
  for w in windows {
    if w.total > 0 && w.rate > p_chart_limits(baseline_rate, w.total).upper {
      result.push(w.index)
    }
  }
  result
}

///|
/// Estimate the window where the failure-rate level shifted, using
/// the classic cumulative-deviation (CUSUM-style) estimator: with
/// `mean` the average rate over non-empty windows, form
/// `S_k = Σ_{i<=k} (rate_i - mean)`. For a series that sits below
/// the mean and then jumps above it, `S_k` falls while the old
/// regime lasts and rises afterwards, so the split point is where
/// `|S_k|` is largest. Returns the `index` of the first window of
/// the new regime (the window right after the split).
///
/// Returns `None` when there is nothing to localise: fewer than 4
/// non-empty windows, or a perfectly flat series (every deviation
/// is zero, so no split stands out). Limitations: this finds a
/// single level shift; a gradual ramp reports a point near its
/// middle, and multiple shifts need recursive segmentation. It is
/// an estimate for "look here first", not proof of a cause.
pub fn estimate_change_point(windows : Array[WindowStat]) -> Int32? {
  let live : Array[WindowStat] = []
  let mut sum = 0.0
  for w in windows {
    if w.total > 0 {
      live.push(w)
      sum += w.rate
    }
  }
  let n = live.length()
  if n < 4 {
    return None
  }
  let mean = sum / n.to_double()
  let mut cumulative = 0.0
  let mut best_split = -1
  let mut best_abs = 0.0
  // The last window is excluded: S over the full series is 0 by
  // construction, and a split after it would leave no new regime.
  for k in 0..<(n - 1) {
    cumulative += live[k].rate - mean
    if dabs(cumulative) > best_abs {
      best_abs = dabs(cumulative)
      best_split = k
    }
  }
  // Epsilon, not exact zero: a flat series of 0.05 rates still
  // leaves ~1e-17 floating residue in the cumulative sum.
  if best_split < 0 || best_abs <= 0.000000001 {
    None
  } else {
    Some(live[best_split + 1].index)
  }
}
