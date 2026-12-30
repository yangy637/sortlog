# sortlog — 分拣扫码故障诊断引擎

[![CI](https://github.com/yangy637/sortlog/actions/workflows/stable_check.yml/badge.svg)](https://github.com/yangy637/sortlog/actions/workflows/stable_check.yml)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](https://github.com/yangy637/sortlog/blob/main/LICENSE)
[![MoonBit](https://img.shields.io/badge/MoonBit-moonc%20%3E%3D%201.0.0--rc3-orange.svg)](https://www.moonbitlang.com)
[![Tests](https://img.shields.io/badge/tests-109%20passing-brightgreen.svg)](#测试与-ci)
[![Coverage](https://img.shields.io/badge/library%20coverage-95.8%25-brightgreen.svg)](#测试与-ci)

[English README](https://github.com/yangy637/sortlog/blob/main/README.en.md) · [在线演示](https://yangy637.github.io/sortlog/web/) · [性能基准](https://github.com/yangy637/sortlog/blob/main/docs/benchmarks.md)

## 目录

- [与纯统计 / 人工排查的区别](#与纯统计--人工排查的区别)
- [在线演示](#在线演示)
- [架构](#架构) · [安装](#安装) · [快速开始](#快速开始) · [日志格式](#日志格式)
- [算法原理与参数](#算法原理与参数) · [API 一览](#api-一览)
- [真实使用流程](#真实使用流程) · [测试与 CI](#测试与-ci)
- [深入文档](#深入文档) · [FAQ](#faq) · [局限与路线图](#局限与路线图)

**一句话价值：把分拣扫码日志从"失败计数"变成"故障诊断"——哪台扫描头在渐进退化、哪个包裹该隔离、根因更像设备还是面单，一份报告说清，并给出处置清单。**

用 MoonBit 编写的开源库。参赛者在邮政分拣中心实习，扫码失败天天发生，
但班组能拿到的往往只有总失败数：看不出是扫描头脏了、面单印坏了、
上件姿态不对，还是某个包裹在分拣线上反复回流。sortlog 用确定性算法
回答这些问题，而不是再做一张统计表。

## 与纯统计 / 人工排查的区别

| 问题 | 纯计数报表 | 人工翻日志 | sortlog |
|---|---|---|---|
| 失败多少、哪类多 | ✅ | ✅ | ✅（兼容旧 API） |
| 扫描头在慢慢变脏吗 | ❌ 单窗口阈值易漏检/误报 | 靠经验猜 | EWMA + CUSUM 漂移检测，附证据数值 |
| 哪台设备在漂移 | ❌ 全线一个数 | 逐台翻日志 | 窗口级设备下钻：每台独立 EWMA/CUSUM，按证据排序 |
| 哪个包裹在回流 | ❌ | 逐条找条码 | 重复失败/短时回流自动出隔离名单 |
| 根因是设备还是面单 | ❌ | 争论 | 四类根因证据评分排序 + 处置建议 |
| 失败率可信吗、两班差异真吗 | ❌ | ❌ | Wilson 置信区间 + 两比例 z 检验 |
| 什么时候会超警戒线 | ❌ | ❌ | 最小二乘趋势预测，无趋势明确不预测 |
| 分拣口负载均衡吗 | ❌ | ❌ | 熵 + 基尼系数 + 分流建议 |
| 条码本身印错了吗 | ❌ | ❌ | EAN-13 校验位验证，区分面单与设备问题 |

## 在线演示

`web/index.html` 是单文件静态演示页（无外部依赖）：内置扫描头渐进
脏污、单设备集中故障、均匀全线失败、重复包裹+坏标签四个场景，也可
粘贴自己的日志诊断。克隆后直接用浏览器打开该文件即可；部署到
GitHub Pages 的方法见 `web/README.md`（Pages 开启后地址为
`https://yangy637.github.io/sortlog/web/`，已上线）。
演示页 JS 是核心规则的复刻，权威实现是本 MoonBit 库。

命令行同样可直接诊断日志文件：

```bash
moon run cmd/main -- examples/uniform_failure.log
moon run cmd/main -- --json examples/label_problem.log
moon run cmd/main -- --compare examples/healthy.log examples/uniform_failure.log
moon run cmd/main -- --quarantine-csv examples/sample_shift.log > quarantine.csv
moon run cmd/main -- --html examples/uniform_failure.log > report.html  # 离线单文件 HTML 报告
moon run cmd/main -- --bench   # 一键性能基准：内置10万行确定性日志
moon run cmd/main -- --help
```

## 架构

```
日志行（旧格式 / 扩展格式 / CSV / JSON Lines）
        │  parse_event / parse_events（异常行计数，不丢弃）
        ▼
   Event 事件流 ──────────────┐
        │                     │ feed_line / feed_event
        ▼                     ▼
  diagnose（批量）      StreamDiagnoser（流式，内存有界）
        └──────────┬──────────┘   批量即逐条喂流式，结果一致
                   ▼
   ┌───────────────┼────────────────┐
   ▼               ▼                ▼
重复包裹隔离   EWMA+CUSUM漂移    根因证据评分
设备下钻（每台独立窗口序列，按CUSUM排序定位漂移设备）
Wilson区间/z检验  趋势预测      负载熵/基尼 · EAN-13校验
                   │
                   ▼
        Diagnosis ──► 文本报告（含ASCII趋势图+处置清单）
                  ──► Markdown 导出（交接班文档）
                  ──► JSON 导出（含 action_items 处置清单，接入交接班/工单系统）
                  ──► HTML 离线报告（单文件、内联 SVG 窗口图，可转发归档）
```

清晰边界：只做扫码日志诊断这一件事；不连设备、不存个人信息、
无外部依赖（仅 MoonBit core 的 math），全部算法确定性可复现。

## 安装

需要 MoonBit 工具链（moonc >= 1.0.0-rc3）。作为依赖加入已有模块：

```bash
moon add yangy637/sortlog
```

或克隆源码直接运行样例与测试：

```bash
git clone https://github.com/yangy637/sortlog.git
cd sortlog
moon run cmd/main
moon test
```

## 快速开始

```bash
moon run cmd/main   # 内置样例：扫描头渐进脏污 + 重复失败包裹
moon test           # 109 个测试
```

样例真实输出（本机实跑，未改动）：

```
样例: 12个1分钟窗口, SCAN-01扫描头渐进脏污 + 重复失败包裹
分拣扫码故障诊断
总计: 485  失败: 71  失败率: 14.6%
真实失败率95%置信区间: 11.8% ~ 18.1%
结论置信度: 中（样本量485次扫描，Wilson区间宽6.3%，结论方向可信、精确数值仍有不确定性）
校验位无效条码导致的失败: 2（面单本身问题，非设备问题）
漂移检测: 严重 EWMA=22.0% CUSUM=1.41 基线=2.0% 峰值窗口失败率=27.5%
CUSUM在第3个时间窗口越过阈值，疑似渐进退化或突发故障
设备下钻（窗口级，按漂移证据排序）:
  SCAN-01 总计243 失败69 失败率28.4% EWMA=43.7% CUSUM=3.08 严重 第2窗口触发
  SCAN-03 总计121 失败1 失败率0.8% EWMA=0.3% CUSUM=0.00 正常
  SCAN-02 总计121 失败1 失败率0.8% EWMA=0.2% CUSUM=0.00 正常
趋势预测: 拟合失败率已达到告警阈值（斜率2.21个百分点/窗口，R²=0.99）
根因假设（按证据评分排序）:
  单设备故障（清洁/检修扫描头） 评分0.89
    证据: 失败最集中的设备 SCAN-01 占全部失败 97.2%，扫描头类失败(E03+E04)占 93.0%，设备集中度HHI=0.94（归一化集中度 0.92，0=均匀分散）
    处置: 清洁并检修 SCAN-01 扫描头，复测后再放行
  系统性问题（全线排查） 评分0.24
    证据: 整体失败率 14.6%，失败时间聚集度(最忙窗口占比) 15.5%，无单一主导原因(最高原因占比 93.0%)
    处置: 全线排查：电源/网络/上游供件与多设备状态一起查
  面单批次问题（条码印刷/破损） 评分0.05
    证据: 条码破损(E01)占失败 7.0%，其中校验位无效条码占失败 2.8%，失败在设备间分散度 8.3%
    处置: 抽查该批面单印刷质量，问题包裹换面单后复检
  上件姿态问题（摆正/上件培训） 评分0.00
    证据: 姿态不正(E02)占失败 0.0%，失败在设备间分散度 8.3%
    处置: 检查上件环节摆正与皮带姿态，必要时培训上件人员
需隔离复检的重复失败包裹:
  6901234567892 失败3次/共扫描3次
  6901234567893 失败2次/共扫描2次
负载均衡: 设备3台 归一化熵=0.95 基尼=0.17 最大负载设备SCAN-01占50.1%
负载建议: 设备 SCAN-01 承担 50.1% 负载，超过均分1.5倍，建议向其他分拣口分流并检查该口排队
窗口失败率趋势图（每格≈2.5%）:
  W0 2.4% # (1/41)
  W1 4.9% ## (2/41)
  W2 7.3% ### (3/41)
  W3 9.8% #### (4/41)
  W4 12.2% ##### (5/41)
  W5 12.5% ##### (5/40)
  W6 15.0% ###### (6/40)
  W7 17.5% ####### (7/40)
  W8 20.0% ######## (8/40)
  W9 22.5% ######### (9/40)
  W10 25.0% ########## (10/40)
  W11 27.5% ########### (11/40)
处置清单:
  1. 清洁并检修 SCAN-01 扫描头，复测后再放行
  2. 隔离复检名单中2件包裹，人工复检后再放行
  3. 漂移已触发：处理后观察后续窗口CUSUM是否回落，未回落继续升级
  4. 设备 SCAN-01 承担 50.1% 负载，超过均分1.5倍，建议向其他分拣口分流并检查该口排队
```

作为库使用：

```moonbit nocheck
let parsed = @sortlog.parse_events(lines)
let d = @sortlog.diagnose(parsed.events, @sortlog.default_config())
println(@sortlog.render_diagnosis(d))          // 文本报告
let md = @sortlog.render_diagnosis_markdown(d) // 交接班文档
let json = @sortlog.render_diagnosis_json(d)   // 系统接入
let csv = @sortlog.render_quarantine_csv(d)    // 隔离复检名单 CSV
let html = @sortlog.render_diagnosis_html(d)   // 离线 HTML 报告（单文件）
```

流式接入（逐条喂，内存不随事件总数膨胀）：

```moonbit nocheck
let stream = @sortlog.new_stream_diagnoser(@sortlog.default_config())
for line in incoming_lines {
  stream.feed_line(line) |> ignore
}
let d = stream.finish()
```

## 日志格式

每行一条扫码事件，四种格式可混用；异常行计入数据质量报告
（异常率/乱序率/重复率，`data_quality`），不静默丢弃：

```
OK <条码>                                  旧格式：成功
ERR <错误码> <条码>                         旧格式：失败
@<秒级时间戳> <设备> OK <条码>              扩展格式
@<秒级时间戳> <设备> ERR <错误码> <条码>
<时间戳>,<设备>,OK,,<条码>                  CSV（字段顺序固定）
<时间戳>,<设备>,ERR,<错误码>,<条码>
{"ts":123,"device":"SCAN-01","status":"ERR","code":"E03","barcode":"690..."}  JSON Lines
```

错误码：`E01` 条码破损、`E02` 包裹姿态不正、`E03` 扫描头脏污、
`E04` 未识别；未知码归入"未知原因"。旧格式无时间戳/设备，
仍计入全部统计，仅时间窗口类算法需要带时间戳的事件。
`<设备>` 可填扫描头或分拣口编号，负载均衡按此字段计算。

## 算法原理与参数

- **重复包裹隔离**：同一条码失败 ≥ `repeat_min_failures`（默认 3）次，
  或两次失败间隔 ≤ `repeat_window_secs`（默认 300 秒，短时回流），
  进入隔离复检名单。
- **漂移检测**：按 `window_secs`（默认 60 秒）分窗算失败率；
  EWMA `s=α·rate+(1-α)·s`（α 默认 0.3）看当前水平；
  单侧 CUSUM `S=max(0, S+rate-baseline-allowance)` 累积小而持续的
  上移，越过 `cusum_threshold`（默认 0.10）触发告警。基线默认 2%、
  容忍量默认 1 个百分点。渐进脏污在单窗阈值报警前就能被抓住，
  正常噪声被容忍量吸收不累积。
- **设备下钻**（`device_drifts`）：每台设备用与全线对齐的窗口序列
  独立算 EWMA/CUSUM，按 CUSUM 证据降序排序，报告含每台总计/失败/
  失败率/触发窗口，文本、Markdown、JSON 三种导出都有。健康设备
  不再稀释脏扫描头的信号；面单批次问题则表现为多台一起漂移，
  与单设备故障可区分。流式内存为 O(设备数×窗口数)，不随事件数膨胀。
- **根因评分**（0~1，可解释，非黑箱）：设备集中度先按均匀基线
  归一化，集中度 = (HHI - 1/n) / (1 - 1/n)（n=有失败的设备数；
  失败均匀分布时为 0、全部集中一台时为 1）；单设备故障 =
  集中度 × (0.55 + 0.45×扫描头类(E03+E04)占比)，即扫描头类代码
  只有在失败真集中于一台设备时才支持单设备结论，均匀分布时
  评分归零且处置明确写"不建议只检修某一台"；面单批次 = 0.65×E01 占比 +
  0.20×校验位无效占比 + 0.15×设备分散度×E01 占比；姿态问题 =
  0.80×E02 占比 + 0.20×分散度×E02 占比；系统性 = 0.40×min(1,失败率/25%)
  + 0.30×分散度×(1-最高原因占比) + 0.30×时间聚集度×(1-最高原因占比)。
  每条假设附证据数值与处置建议，均匀失败不会误判单设备（有反例测试）。
- **统计推断**：Wilson 区间估计真实失败率（小样本、近 0 率也可靠）；
  两设备/两班次失败率差异用合并两比例 z 检验，|z|>1.96 才算显著，
  避免小样本误报。
- **结论置信度**（`diagnosis_confidence`）：根因评分是证据权重不是概率，
  样本 <200 次或 Wilson 区间宽 >20 个百分点时文本/Markdown/JSON 导出
  明确标「低置信、仅供参考」；<1000 次或宽 >10 个百分点为中；其余为高。
  小样本不盲目给高分结论。
- **趋势预测**：窗口失败率对窗口序号做最小二乘回归，报告斜率与 R²，
  预测达到 `alert_rate`（默认 10%）还需几个窗口；无上升趋势时
  明确返回不预测，不编造时间。预计超过 10000 个窗口
  （1 分钟窗约 7 天）同样视为无有效上升趋势，不外推天文数字。
- **SPC p 图与变点定位**（`p_chart_limits` / `p_chart_violations` /
  `estimate_change_point`）：p 图 3σ 控制限 `p ± 3·sqrt(p(1-p)/n)`
  逐窗用自身样本量判定哪一窗统计上失控；累积偏差法定位失败率
  水平从哪一窗开始跳变。与 CUSUM（持续小幅上移）互补，公式与
  局限见 docs/algorithms.md。
- **负载均衡**：设备负载分布的 Shannon 熵（归一化，1=完全均匀）与
  基尼系数（0=均匀）；最大负载超过均分 1.5 倍且占比 >40% 判过载，
  给出分流建议。
- **EAN-13 校验**：13 位数字条码验校验位，区分"面单本身印错"
  与设备扫码失败；非 13 位内部码不做判断（`NotEan13`）。
- **流式内存**：计数器 O(1)、设备聚合 O(设备数)、窗口 O(时长/窗宽)、
  条码表上限 `max_tracked_barcodes`（默认 10000，哈希索引，满时淘汰
  失败最少者），淘汰只影响重复包裹候选，不污染聚合结果。

- **参数标定**（`calibrate_baseline`）：用已知健康的班次日志（例如
  刚清洁完扫描头、人工确认正常的一班）标定 `baseline_rate`、
  `cusum_allowance` 与 `cusum_threshold`：基线取样本失败率（下限
  0.1%），容忍量取窗口失败率标准差的一半（钳制 0.5–5 个百分点），
  阈值取容忍量的 4 倍（钳制 0.04–0.25）。样本少于 200 次扫描、
  有效窗口少于 3 个、或样本失败率已超过告警线时拒绝标定并说明
  原因——拿故障班次标定会把故障标成正常、让漂移检测失明。
  `render_calibration_record` 把样本量、置信区间、标定前后参数
  渲染成 Markdown 标定记录，贴进交接班日志可追溯参数来源。

参数表（`DiagnoseConfig`，`default_config()` 为起点，须现场标定）：

| 参数 | 默认 | 含义 |
|---|---|---|
| window_secs | 60 | 时间窗口秒数 |
| repeat_min_failures | 3 | 重复包裹失败次数阈值 |
| repeat_window_secs | 300 | 短时回流判定间隔 |
| baseline_rate | 0.02 | 正常失败率基线 |
| cusum_allowance | 0.01 | CUSUM 容忍量 |
| cusum_threshold | 0.10 | CUSUM 告警阈值 |
| ewma_alpha | 0.3 | EWMA 平滑系数 |
| alert_rate | 0.10 | 趋势预测告警线 |
| max_tracked_barcodes | 10000 | 流式条码表上限 |

## API 一览

旧 API（兼容保留）：`classify`、`reason_label`、`analyze`、`add_line`、
`failures`、`success_rate`、`failure_rate`、`needs_attention`、
`top_reason`、`render`、`empty_report`。

诊断 API：`parse_event`、`parse_events`、`data_quality`、
`check_ean13`、`ean13_check_digit`、`find_repeat_parcels`、
`window_rates`、`detect_drift`、`device_drifts`、`wilson_interval`、`compare_rates`、
`forecast_trend`、`analyze_load`、`diagnose_root_causes`、
`default_config`、`diagnose`、`new_stream_diagnoser`
（`feed_event`/`feed_line`/`finish`/`tracked_barcodes`）、
`render_diagnosis`、`render_window_chart`、
`render_diagnosis_markdown`、`render_diagnosis_json`、`render_diagnosis_html`、`render_quarantine_csv`、`diagnosis_confidence`、`calibrate_baseline`、`render_calibration_record`、
`p_chart_limits`、`p_chart_violations`、`estimate_change_point`、
`root_cause_label`、`root_cause_code`。

## 真实使用流程

1. 班后从设备导出扫码日志（或实时逐条喂流式诊断器）；
2. `parse_events` 解析，先看数据质量（异常/乱序/重复率）确认日志可信；
3. `diagnose` 出报告：先看处置清单第一条（最高分根因），
   再看设备下钻确认哪台在漂移、隔离重复包裹，最后看趋势决定是否提前清洁扫描头；
4. Markdown 贴交接班记录，JSON 进工单系统留档，HTML 报告转发
   班组长或归档，下一班对比 CUSUM 是否回落。

## 测试与 CI

```bash
moon check --deny-warn
moon fmt --check
moon test
```

109 个测试（黑盒 + 白盒，wasm/wasm-gc/js/native 四目标全过）覆盖：四种格式解析与数据质量、EAN-13、
重复包裹、窗口、漂移（渐进检出/稳定不误报）、Wilson/z 检验
（小样本不显著）、趋势（上升预测/平坦不预测）、四类根因与
均匀失败反例、负载均衡、设备下钻（漂移设备定位/无设备字段/流式一致）、
流式与批量一致性、条码表淘汰上限、参数标定（健康班次标定/小样本与故障班次拒绝标定）、
空/单事件/全成功/全失败/同时间戳/倒序/超长行边界、
12000 事件大批量；另有 `edge_test.mbt` 35 个退化用例（三设备均匀/
近均匀不误判、99/1 极端倾斜、重复包裹 2/3 次与 300s/301s 边界、
EAN-13 边界、CSV/JSONL 畸形、窗口整分钟边界、Wilson n=0、配置极端）
、敌意输入渲染（控制字符/竖线/反引号不破 JSON 与 Markdown 表）、
结论置信度标注、4000 行确定性畸形日志抗崩（计数守恒、流式=批量）、
HTML 离线报告（含注入转义）、SPC p 图控制限/变点定位、
`property_test.mbt` 属性不变式（LCG 随机流：区间/评分/流式=批量/
导出良构）与 CLI 参数解析测试。行覆盖率（`moon coverage analyze`，
2026-12-30 实测）：库代码 1047/1093 = 95.8%（diagnose.mbt 803/829、
compare.mbt 90/99、sortlog.mbt 71/77、html_report.mbt 56/61、
spc.mbt 27/27；CLI 入口多为目标门控文件 IO，不计入库覆盖率）。GitHub Actions CI 在 push/PR 时跑
`moon check --deny-warn`、`moon build`、格式检查与 `moon test`（含 `--release`）。

## 深入文档

- [docs/architecture.md](https://github.com/yangy637/sortlog/blob/main/docs/architecture.md) — 模块、数据流、复杂度、流式一致性
- [docs/algorithms.md](https://github.com/yangy637/sortlog/blob/main/docs/algorithms.md) — 公式与默认参数全表
- [docs/calibration.md](https://github.com/yangy637/sortlog/blob/main/docs/calibration.md) — 现场参数标定流程
- [docs/limitations-roadmap.md](https://github.com/yangy637/sortlog/blob/main/docs/limitations-roadmap.md) — 局限与路线图（详版）
- [docs/benchmarks.md](https://github.com/yangy637/sortlog/blob/main/docs/benchmarks.md) — 性能基准实测与复现
- [docs/pages.md](https://github.com/yangy637/sortlog/blob/main/docs/pages.md) — GitHub Pages 部署说明
- [examples/](https://github.com/yangy637/sortlog/blob/main/examples/README.md) — 五个场景样例日志与预期输出（含班次对比）
- [CONTRIBUTING.md](https://github.com/yangy637/sortlog/blob/main/CONTRIBUTING.md) · [SECURITY.md](https://github.com/yangy637/sortlog/blob/main/SECURITY.md) · [CODE_OF_CONDUCT.md](https://github.com/yangy637/sortlog/blob/main/CODE_OF_CONDUCT.md)

## 班次对比（交接班）

`compare_shifts(上一班诊断, 本班诊断)` 给出带显著性纪律的结论：
失败率变化不显著就是「无显著变化」，不把噪声报成趋势；任一班为空
是「数据不足」，不下假结论。逐台设备健康评分
`clamp(100 − 200×失败率 − 漂移惩罚, 0, 100)`（惩罚 Normal 0 /
Warning 10 / Critical 25），按评分变化升序排列，新增/消失设备单独
点名。文本与 JSON 双导出，CLI：

```bash
moon run cmd/main -- --compare examples/healthy.log examples/uniform_failure.log
moon run cmd/main -- --json --compare A.log B.log
```

预期输出见 `examples/expected/shift_compare.md`（本机实跑）。

## FAQ

**均匀失败会不会误判成某台设备坏了？** 不会。集中度用均匀基线
归一化 `(HHI-1/n)/(1-1/n)`，失败均匀分布时单设备评分归零，报告
明确提示不要只查一台（有反例测试与演示场景）。

**没有时间戳/设备字段的旧日志能用吗？** 能。旧格式计入全部计数与
根因评分，只是窗口漂移/趋势需要真实时间戳。

**阈值是拍脑袋的吗？** 默认值有出处（见 docs/algorithms.md），且
可用 `calibrate_baseline` 用健康班次日志标定并留记录。

**能实时用吗？** 能。`StreamDiagnoser` 逐条喂入、内存有界，批量
`diagnose` 即逐条喂流式，两者结果一致（有测试锁定）。

**报告能进工单系统吗？** 能。文本、Markdown、JSON、HTML 四种
导出，CLI `--json` 直接输出 JSON，`--html` 输出可离线打开的
单文件报告（无脚本、无外部资源，用户数据全部转义）。

## 局限与路线图

局限（不夸大）：根因评分是可解释的启发式证据加权，不是因果证明；
阈值与基线需用现场真实日志标定，样例为构造数据；JSON 解析为
扁平对象子集（无转义/嵌套），CSV 不支持引号内逗号；EAN 仅校验
13 位码；流式窗口以首个带时间戳事件为原点，严重乱序需先批量排序。

路线图：用真实脱敏日志完成一次现场标定并留记录（标定工具已备）；支持更多设备日志方言；
发布到 mooncakes.io。

## 许可证与 AI 使用说明

Apache-2.0。本项目为 MoonBit 线上开源黑客松参赛项目，开发过程
使用了 AI 编程工具辅助；选题、日志格式、算法选择与验收标准由
参赛者确定，参赛者能解释全部技术选择并对最终质量负责。
