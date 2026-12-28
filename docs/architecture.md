# sortlog 架构说明

本文描述当前代码的真实结构（`sortlog.mbt` + `diagnose.mbt`，版本见
`moon.mod`），不描述计划中的功能。算法公式见 [algorithms.md](algorithms.md)，
参数标定见 [calibration.md](calibration.md)，已知局限见
[limitations-roadmap.md](limitations-roadmap.md)。

## 模块划分

sortlog 是一个 MoonBit 包（根目录 `moon.pkg`），没有子包拆分；
唯一的运行时依赖是 MoonBit core 的 `math`（`ln`、`pow`），测试依赖
core 的 `test`。文件分工：

| 文件 | 职责 |
|---|---|
| `sortlog.mbt` | 旧版兼容 API：错误码分类（`classify`/`reason_label`）、按原因计数（`analyze`/`add_line`/`empty_report`）、成功/失败率、主要原因、阈值提醒（`needs_attention`）、文本统计报告（`render`） |
| `diagnose.mbt` | 诊断引擎：四种日志格式解析、数据质量、EAN-13 校验、重复包裹隔离、时间窗口、EWMA+CUSUM 漂移（全线 + 设备下钻）、Wilson 区间、两比例 z 检验、最小二乘趋势、负载熵/基尼、根因评分、流式诊断器、文本/Markdown/JSON 渲染、参数标定 |
| `cmd/main/main.mbt` | 可执行演示：构造 SCAN-01 渐进脏污的确定性样例班次，打印完整文本报告（`moon run cmd/main`） |
| `diagnose_test.mbt` / `sortlog_test.mbt` / `sortlog_wbtest.mbt` | 黑盒 + 白盒测试（`moon test`） |
| `examples/*.log` | 构造的场景日志（见 `examples/README.md` 与 `examples/expected/`） |
| `pkg.generated.mbti` | `moon info` 生成的公开接口清单 |

`diagnose.mbt` 内部按段组织（`///|` 分块）：数值小工具 → 解析 →
EAN-13 → 重复包裹 → 窗口与漂移 → 统计推断 → 趋势 → 负载 →
根因评分 → 配置与流式诊断器 → 渲染 → 参数标定。段与段之间只通过
公开结构体和少量内部聚合结构（`BarcodeStat`、`Features`）耦合。

## 数据流

```
日志行（String 数组 / 逐行喂入）
  │  parse_event：按首字符/逗号分流到 JSONL / CSV / 扩展 / 旧格式
  │  parse_events：批量解析 + 异常/乱序/重复计数 + 按时间戳稳定排序
  ▼
Event { ts, device, barcode, ok, reason }
  │  diagnose(events, config)          —— 批量入口
  │  StreamDiagnoser.feed_event/line   —— 流式入口
  ▼
StreamDiagnoser 聚合状态（见下）
  │  finish()
  ▼
Diagnosis { total, failures, failure_rate, ci, repeats, windows,
            drift, device_drifts, hypotheses, load, trend, ... }
  │
  ├─ render_diagnosis            文本报告（含 ASCII 窗口图 + 处置清单）
  ├─ render_diagnosis_markdown   交接班 Markdown
  ├─ render_diagnosis_json       机器可读 JSON（字段子集，见局限文档）
  └─ render_quarantine_csv       隔离复检名单 CSV（RFC 4180 转义）
```

要点：

- 库本身不做文件/网络 I/O。调用方负责读日志、切行、把行数组或逐行
  喂进来；报告也是返回字符串，由调用方决定落盘/上报。
- 旧格式行（`OK <条码>` / `ERR <码> <条码>`）解析为 `ts = -1`、
  `device = ""`。它们计入总量、失败原因、根因评分与重复包裹，
  但不进时间窗口类算法（窗口、漂移、趋势、时间聚集度），
  也不进设备下钻与负载均衡（无设备字段）。
- 异常行不静默丢弃：批量路径在 `ParseResult` 中计数
  （`malformed`/`out_of_order`/`duplicate_lines`，`data_quality`
  换算成比率）；流式 `feed_line` 返回 `false` 并累计到
  `Diagnosis.malformed`。空行在两条路径都被忽略、不计入分母。
- 根因评分消费的是内部聚合 `Features`（各原因计数、校验位无效
  失败数、每设备失败数、最忙窗口失败占比），批量与流式共用同一
  构造路径，因此两条路径的根因结论不会互相矛盾。

## 流式与批量一致性

一致性是构造出来的，不是靠两套实现对齐：

- `diagnose(events, config)` 的实现就是新建 `StreamDiagnoser`、
  逐条 `feed_event`、再 `finish()`。`find_repeat_parcels`、
  `device_drifts`、`diagnose_root_causes` 同样委托到这条路径
  （`find_repeat_parcels` 会把条码表上限临时放大到事件数+1，
  避免淘汰影响批量结果）。
- 因此：**同一串事件、同一顺序、同一配置，批量与流式结果逐字段
  一致**（有专门测试覆盖，含设备下钻一致性）。
- 顺序前提需要注意：`parse_events` 会先按时间戳稳定排序
  （无时间戳的旧格式事件保持输入顺序排在最后），而流式
  `feed_line` 按喂入顺序处理、不排序。若原始日志严重乱序，
  「先 `parse_events` 再 `diagnose`」与「逐行 `feed_line`」的
  窗口原点和重复包裹间隔可能不同（见局限文档）。推荐做法：
  实时接入保证大致有序；班后分析走 `parse_events` 排序路径。

## StreamDiagnoser 的聚合状态与内存

`feed_event` 每条事件只更新聚合量，不保存事件本身：

| 状态 | 规模 |
|---|---|
| 总量/失败/各原因计数、校验位无效失败数、异常行数 | O(1) |
| 每设备总量/失败数（`device_names` 等平行数组，首次出现顺序） | O(D)，D = 设备数 |
| 全线窗口总量/失败数 | O(W)，W = 时间跨度 / `window_secs` |
| 每设备窗口序列（与全线窗口对齐） | O(D × W) |
| 条码表 `barcode_stats`（哈希桶索引，1024 桶） | 上限 `max_tracked_barcodes`（默认 10000） |
| 固定 1024 个哈希桶数组 | O(1) |

条码表满时淘汰「失败次数最少、并列时最近一次失败最早」的条目，
腾位给新条码。淘汰只可能漏掉重复包裹候选，不影响任何聚合计数、
窗口、漂移、根因与负载结果。`tracked_barcodes()` 可查当前表大小。

`finish()` 在聚合量上一次性算出窗口序列、全线与每设备的
EWMA/CUSUM、Wilson 区间、根因排序、负载指标、趋势拟合与隔离
名单，组装 `Diagnosis`。`finish()` 不清空状态，之后继续喂事件
再 `finish()` 会得到累计结果。

## 复杂度

记 N = 事件数、D = 设备数、W = 窗口数、C = 条码表上限、
R = 隔离名单长度、L = 日志行数。

| 操作 | 时间 | 说明 |
|---|---|---|
| `parse_event` | O(行长) | 分流 + 切分字段 |
| `parse_events` | O(L × 行长 + N²) | 重复行检测走 1024 桶哈希（近 O(1)/行）；按时间戳用插入排序，最坏 O(N²)——大批量乱序日志是主要成本 |
| `feed_event` | 近 O(D) | 设备查找是线性扫描设备名数组；条码查找走哈希桶；窗口数组按需扩容（摊还 O(1)，但时间戳跳跃大时会一次扩很多空窗） |
| 条码表淘汰 | O(C) / 次 | 表满后每个新条码都要线性扫全表找淘汰对象；条码种类远超上限时这是流式路径的主要成本 |
| `finish` | O(D × W + D² + R²) | 每设备窗口物化 O(D×W)；设备下钻排序与隔离名单排序为插入/选择式 O(D²)、O(R²)；基尼系数两两差 O(D²) |
| `window_rates` | O(N + W) | 先扫一遍找最小时间戳作原点，再分桶；空窗保留 |
| `detect_drift` / `forecast_trend` | O(W) | 单遍扫描（跳过空窗） |
| `analyze_load` | O(N × D + D²) | 批量版设备查找同样线性扫描 |
| 渲染（文本/Markdown/JSON） | O(输出长度) | 字符串拼接；窗口图最多画最后 60 个窗口 |

实际量级参考：测试含 12000 事件大批量用例。设备数通常是个位数到
几十台，O(D) 线性查找不是瓶颈；真正需要留意的是 `parse_events`
的 O(N²) 排序（十万行级乱序日志会明显变慢）和条码表淘汰的 O(C)
扫描（上限默认 10000 时，每个新条码最坏扫一万条）。

## 确定性

全部算法为确定性计算：无随机数、无外部状态、哈希为固定 djb2。
并列时的顺序有明确规则：隔离名单按失败次数降序、条码升序；
根因同分时保持「单设备 → 面单 → 姿态 → 系统性」的初始顺序；
设备下钻按 CUSUM 降序、EWMA 降序、失败数降序；最大负载/最集中
设备取首次达到最大者。同一输入多次运行输出逐字一致，JSON 字段
顺序固定、数值固定 4 位小数，适合做快照比对与工单系统接入。
