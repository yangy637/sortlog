///|
/// Offline HTML report export: one self-contained file (inline CSS,
/// inline SVG chart, no scripts, no external assets) that can be
/// mailed to a shift lead or archived with the handover record and
/// opened anywhere. Everything user-controlled (device ids,
/// barcodes, evidence text) is HTML-escaped before interpolation.

///|
/// Escape the five HTML-significant characters. Device ids and
/// barcodes come from device logs, so a value like
/// `<script>alert(1)</script>` must render as text, never markup.
fn html_escape(text : String) -> String {
  let mut out = ""
  for c in text {
    match c {
      '&' => out = out + "&amp;"
      '<' => out = out + "&lt;"
      '>' => out = out + "&gt;"
      '"' => out = out + "&quot;"
      '\'' => out = out + "&#39;"
      _ => out = out + c.to_string()
    }
  }
  out
}

///|
/// Inline SVG bar chart of window failure rates (last 60 windows,
/// mirroring the ASCII chart). Pure string generation: coordinates
/// are computed from the rates with the y scale floored at 10% so a
/// healthy shift does not render as full-height noise, and every
/// division is guarded (no windows, all-zero rates, single window).
fn html_window_chart(windows : Array[WindowStat]) -> String {
  if windows.length() == 0 {
    return "<p class=\"empty\">无带时间戳事件，无法绘制窗口趋势。</p>"
  }
  let start = if windows.length() > 60 { windows.length() - 60 } else { 0 }
  let count = windows.length() - start
  let mut peak = 0.10
  for i in start..<windows.length() {
    if windows[i].rate > peak {
      peak = windows[i].rate
    }
  }
  // Plot area: 720x220 viewBox, 44px left axis, 24px bottom labels.
  let plot_w = 720.0 - 44.0 - 12.0
  let plot_h = 220.0 - 16.0 - 24.0
  let slot = plot_w / count.to_double()
  let bar_w = if slot * 0.7 < 1.0 { 1.0 } else { slot * 0.7 }
  let mut svg = "<svg viewBox=\"0 0 720 220\" role=\"img\" " +
    "aria-label=\"窗口失败率柱状图\" class=\"chart\">"
  // Baseline axis + peak label.
  svg = svg +
    "<line x1=\"44\" y1=\"\{num2(16.0 + plot_h)}\" x2=\"708\" y2=\"\{num2(16.0 + plot_h)}\" class=\"axis\"/>"
  svg = svg +
    "<text x=\"40\" y=\"20\" text-anchor=\"end\" class=\"axis-label\">\{pct(peak)}</text>"
  svg = svg +
    "<text x=\"40\" y=\"\{num2(16.0 + plot_h)}\" text-anchor=\"end\" class=\"axis-label\">0%</text>"
  for i in start..<windows.length() {
    let w = windows[i]
    let frac = clamp01(finite_clamped(w.rate) / peak)
    let h = frac * plot_h
    let x = 44.0 + (i - start).to_double() * slot + (slot - bar_w) / 2.0
    let y = 16.0 + plot_h - h
    svg = svg +
      "<rect x=\"\{num2(x)}\" y=\"\{num2(y)}\" width=\"\{num2(bar_w)}\" height=\"\{num2(h)}\" class=\"bar\"><title>W\{w.index} \{pct(w.rate)} (\{w.failures}/\{w.total})</title></rect>"
  }
  svg = svg +
    "<text x=\"44\" y=\"214\" class=\"axis-label\">W\{windows[start].index}</text>"
  svg = svg +
    "<text x=\"708\" y=\"214\" text-anchor=\"end\" class=\"axis-label\">W\{windows[windows.length() - 1].index}</text>"
  svg + "</svg>"
}

///|
/// Render a diagnosis as a standalone offline HTML report.
///
/// Sections: overview metrics, conclusion confidence, window
/// failure-rate SVG chart, root-cause hypotheses (score / evidence
/// / action), per-device drill-down, quarantine list, load balance
/// and the disposition checklist. The file has no scripts and no
/// external references, so it is safe to archive or forward as-is.
pub fn render_diagnosis_html(d : Diagnosis) -> String {
  let conf = diagnosis_confidence(d)
  let mut text = "<!DOCTYPE html>\n<html lang=\"zh-CN\">\n<head>\n" +
    "<meta charset=\"utf-8\">\n" +
    "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n" +
    "<title>分拣扫码故障诊断报告</title>\n<style>\n" +
    ":root{color-scheme:light dark}" +
    "body{font-family:system-ui,-apple-system,'Segoe UI',sans-serif;" +
    "margin:2rem auto;max-width:880px;padding:0 1rem;line-height:1.55}" +
    "h1{font-size:1.5rem}h2{font-size:1.15rem;margin-top:2rem}" +
    "table{border-collapse:collapse;width:100%;margin:.5rem 0}" +
    "th,td{border:1px solid #8886;padding:.4rem .6rem;text-align:left;" +
    "vertical-align:top}th{background:#8882}" +
    ".cards{display:flex;flex-wrap:wrap;gap:.75rem}" +
    ".card{border:1px solid #8886;border-radius:.5rem;padding:.6rem .9rem;" +
    "min-width:8.5rem}.card b{display:block;font-size:1.3rem}" +
    ".empty{opacity:.75}.chart{width:100%;height:auto}" +
    ".bar{fill:#d97706}.axis{stroke:#8888;stroke-width:1}" +
    ".axis-label{fill:currentColor;font-size:11px;opacity:.75}" +
    "footer{margin-top:2.5rem;opacity:.75;font-size:.9rem}\n" +
    "</style>\n</head>\n<body>\n"
  text = text + "<h1>分拣扫码故障诊断报告</h1>\n"
  // Overview cards.
  text = text + "<div class=\"cards\">"
  text = text +
    "<div class=\"card\">总扫描<b>\{d.total}</b></div>" +
    "<div class=\"card\">失败<b>\{d.failures}</b></div>" +
    "<div class=\"card\">失败率<b>\{pct(d.failure_rate)}</b></div>" +
    "<div class=\"card\">95%置信区间<b>\{pct(d.ci.low)} ~ \{pct(d.ci.high)}</b></div>" +
    "<div class=\"card\">结论置信度<b>\{confidence_label(conf.level)}</b></div>" +
    "<div class=\"card\">漂移等级<b>\{alert_label(d.drift.level)}</b></div>"
  text = text + "</div>\n"
  text = text +
    "<p>结论置信度：\{confidence_label(conf.level)}（\{html_escape(conf.reason)}）</p>\n"
  if d.malformed > 0 {
    text = text + "<p>格式异常行：\{d.malformed}</p>\n"
  }
  if d.invalid_barcode_failures > 0 {
    text = text +
      "<p>校验位无效条码导致的失败：\{d.invalid_barcode_failures}（面单本身问题，非设备问题）</p>\n"
  }
  text = text +
    "<p>漂移检测：\{alert_label(d.drift.level)}，EWMA \{pct(d.drift.ewma)}，" +
    "CUSUM \{num2(d.drift.cusum)}，基线 \{pct(d.drift.baseline)}，" +
    "峰值窗口失败率 \{pct(d.drift.peak_rate)}"
  if d.drift.triggered {
    text = text +
      "；CUSUM 在第 \{d.drift.window_index} 个时间窗口越过阈值，疑似渐进退化或突发故障"
  }
  text = text + "。</p>\n"
  match d.trend.windows_to_threshold {
    Some(w) =>
      if w <= 0.0 {
        text = text +
          "<p>趋势预测：拟合失败率已达到告警阈值（斜率 \{num2(d.trend.slope * 100.0)} 个百分点/窗口，R²=\{num2(d.trend.r_squared)}）。</p>\n"
      } else {
        text = text +
          "<p>趋势预测：按当前斜率 \{num2(d.trend.slope * 100.0)} 个百分点/窗口（R²=\{num2(d.trend.r_squared)}），约 \{num2(w)} 个窗口后达到告警阈值。</p>\n"
      }
    None =>
      text = text +
        "<p>趋势预测：无上升趋势，不预测越界时间。</p>\n"
  }
  // Window chart.
  text = text +
    "<h2>窗口失败率</h2>\n" +
    html_window_chart(d.windows) +
    "\n"
  // Root-cause hypotheses.
  text = text + "<h2>根因假设（按证据评分排序）</h2>\n"
  if d.hypotheses.length() == 0 {
    text = text +
      "<p class=\"empty\">无失败事件，未生成根因假设。</p>\n"
  } else {
    text = text +
      "<table><thead><tr><th>排名</th><th>根因</th><th>评分</th><th>证据</th><th>处置</th></tr></thead><tbody>"
    for i, h in d.hypotheses {
      text = text +
        "<tr><td>\{i + 1}</td><td>\{html_escape(root_cause_label(h.cause))}</td>" +
        "<td>\{num2(h.score)}</td><td>\{html_escape(h.evidence)}</td>" +
        "<td>\{html_escape(h.action)}</td></tr>"
    }
    text = text + "</tbody></table>\n"
  }
  // Per-device drill-down.
  text = text + "<h2>设备下钻（窗口级，按漂移证据排序）</h2>\n"
  if d.device_drifts.length() == 0 {
    text = text +
      "<p class=\"empty\">无设备字段，未生成设备下钻。</p>\n"
  } else {
    text = text +
      "<table><thead><tr><th>设备</th><th>总计</th><th>失败</th><th>失败率</th>" +
      "<th>EWMA</th><th>CUSUM</th><th>等级</th><th>触发窗口</th></tr></thead><tbody>"
    for dev in d.device_drifts {
      let trigger = if dev.drift.triggered {
        "\{dev.drift.window_index}"
      } else {
        "-"
      }
      text = text +
        "<tr><td>\{html_escape(dev.device)}</td><td>\{dev.total}</td>" +
        "<td>\{dev.failures}</td><td>\{pct(dev.rate)}</td>" +
        "<td>\{pct(dev.drift.ewma)}</td><td>\{num2(dev.drift.cusum)}</td>" +
        "<td>\{alert_label(dev.drift.level)}</td><td>\{trigger}</td></tr>"
    }
    text = text + "</tbody></table>\n"
  }
  // Quarantine list.
  text = text + "<h2>需隔离复检的重复失败包裹</h2>\n"
  if d.repeats.length() == 0 {
    text = text + "<p class=\"empty\">无。</p>\n"
  } else {
    text = text +
      "<table><thead><tr><th>条码</th><th>失败次数</th><th>总扫描</th><th>首末失败间隔（秒）</th></tr></thead><tbody>"
    for r in d.repeats {
      let span = if r.first_failure_ts >= 0 && r.last_failure_ts >= 0 {
        "\{r.last_failure_ts - r.first_failure_ts}"
      } else {
        "-"
      }
      text = text +
        "<tr><td>\{html_escape(r.barcode)}</td><td>\{r.failures}</td>" +
        "<td>\{r.scans}</td><td>\{span}</td></tr>"
    }
    text = text + "</tbody></table>\n"
  }
  // Load balance + disposition checklist.
  text = text +
    "<h2>负载均衡</h2>\n<p>设备 \{d.load.device_count} 台，归一化熵 " +
    "\{num2(d.load.normalized_entropy)}，基尼系数 \{num2(d.load.gini)}，" +
    "最大负载 \{html_escape(d.load.max_device)} 占 \{pct(d.load.max_share)}。" +
    "\{html_escape(d.load.advice)}。</p>\n"
  text = text + "<h2>处置清单</h2>\n"
  let items = action_items(d)
  if items.length() == 0 {
    text = text + "<p>无需处置，保持观察。</p>\n"
  } else {
    text = text + "<ol>"
    for item in items {
      text = text + "<li>\{html_escape(item)}</li>"
    }
    text = text + "</ol>\n"
  }
  text = text +
    "<footer>由 sortlog 生成（离线单文件报告，无脚本、无外部资源）。" +
    "根因评分是可解释的证据权重，不是概率或因果证明；阈值与基线应按现场日志标定。</footer>\n"
  text + "</body>\n</html>\n"
}
