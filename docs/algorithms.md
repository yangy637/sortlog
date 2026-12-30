# sortlog 算法原理

本文公式与 `diagnose.mbt` 当前实现逐条对应。参数默认值来自
`default_config()`；它们是起点、不是普适常数，现场使用前应按
[calibration.md](calibration.md) 标定。

## 参数总表（DiagnoseConfig 默认值）

| 参数 | 默认 | 含义 |
|---|---|---|
| `window_secs` | 60 | 时间窗口秒数（漂移/趋势/聚集度的分窗宽度） |
| `repeat_min_failures` | 3 | 重复包裹：失败次数达到此值进隔离名单 |
| `repeat_window_secs` | 300 | 重复包裹：两次失败间隔 ≤ 此秒数视为短时回流 |
| `baseline_rate` | 0.02 | 正常失败率基线（CUSUM/EWMA 的参照水平） |
| `cusum_allowance` | 0.01 | CUSUM 容忍量（每窗允许的正常上偏，1 个百分点） |
| `cusum_threshold` | 0.10 | CUSUM 触发阈值（严格大于才算触发） |
| `ewma_alpha` | 0.3 | EWMA 平滑系数 |
| `alert_rate` | 0.10 | 趋势预测的告警线；也是标定拒绝的上限 |
| `max_tracked_barcodes` | 10000 | 流式条码表上限（满时淘汰，见架构文档） |

配置结构体不做合法性校验：`window_secs <= 0` 时窗口类算法直接
无窗口；`ewma_alpha` 不钳制到 [0,1]；阈值填负数等都会按公式
原样计算。调用方应保证参数合理。

## 时间窗口

带时间戳的事件按固定宽度分窗：窗口序号
`idx = (ts - origin) / window_secs`（整数除法），窗口失败率
`rate = failures / total`。原点 `origin` 的取法两条路径不同：

- 批量 `window_rates`：取全部带时间戳事件的**最小**时间戳；
- 流式 `StreamDiagnoser`：取**第一个**喂入的带时间戳事件的时间戳，
  之后到达的更早事件落入窗口 0（不回溯改原点）。

跨度内的空窗保留（`total = 0`、`rate = 0`），保证时间轴真实；
但漂移与趋势计算会跳过空窗（趋势保留其窗口序号作为 x 坐标）。
无时间戳的旧格式事件不进窗口。

## EWMA + 单侧 CUSUM 漂移检测

对非空窗口序列逐窗更新（`detect_drift`，全线与每台设备各算一份）：

```
ewma_0 = baseline_rate
ewma_t = α · rate_t + (1 - α) · ewma_{t-1}          α = ewma_alpha = 0.3

cusum_0 = 0
cusum_t = max(0, cusum_{t-1} + rate_t - baseline_rate - cusum_allowance)
```

- EWMA 回答「当前失败率水平大概在哪」：α=0.3 时最近窗口权重
  最高、约 3 个窗口前的权重衰减到三成以下。
- CUSUM 回答「是否出现了小而持续的上移」：每窗只累积超出
  「基线 + 容忍量」的部分，正常噪声（rate ≤ 基线+容忍量）不累积
  甚至让 cusum 回落到 0；扫描头渐进脏污造成的持续小幅上移会
  逐窗累积，最终越过 `cusum_threshold`。单窗阈值报警要等某一窗
  本身冲得很高，CUSUM 在此之前就能触发。
- 触发：`cusum > cusum_threshold`（严格大于）的第一个窗口记为
  `window_index`，`triggered = true`。
- 等级（用**最终** cusum/ewma 判定，不是历史峰值）：

```
Critical：cusum > 2 × threshold
          或（已触发 且 ewma > baseline + 4×allowance + threshold）
Warning ：已触发，或 cusum > threshold / 2
Normal  ：其余
```

默认参数下：基线 2%、容忍量 1 个百分点，即窗口失败率持续高于
3% 就开始累积；每窗高出 3% 的部分累加超过 0.10 触发——例如
失败率稳定在 8.3% 时每窗累积约 0.053，第 1 个窗口（第二个窗）
即触发（见 `examples/expected/label_problem.md` 的实跑结果）。

设备下钻（`device_drifts`）对每台设备用与全线对齐的窗口序列
独立跑同一套 EWMA/CUSUM，按 cusum 降序（ewma、失败数破平）
排序。单台脏扫描头不会被健康邻居稀释；面单批次问题则表现为
多台设备一起漂移——漂移本身只说明「失败率上移」，归因要结合
下面的根因评分看。

## 根因评分与均匀基线归一化

四类假设各得一个 [0,1] 分数，降序排列，每条附证据数值与处置
建议。分数是启发式证据加权，**不是概率、更不是因果证明**，
四条分数之和不必为 1。无失败时返回空列表（不编造诊断）。

先算失败在设备间的集中度。设 n = 有失败的设备数，
share_i = 设备 i 失败数 / 全部带设备字段的失败数：

```
HHI = Σ share_i²                       （Herfindahl 指数）
concentration = (HHI - 1/n) / (1 - 1/n)   钳制到 [0,1]，n ≥ 2 时
dispersion = 1 - concentration
```

均匀基线归一化的理由：失败均匀分到 n 台设备时 HHI = 1/n
（如两台各半 HHI=0.50），这恰恰是「不是单台设备问题」的证据；
若直接拿 HHI 当集中度，均匀失败也会得到 0.50 的假集中。
归一化后均匀分布 → concentration = 0，全部集中一台 → 1，
与设备台数无关。边界情形：

- 只有 1 台设备有失败、但日志里还有其他设备（从未失败）：
  concentration = 1（最大集中）；
- 整个日志只有 1 台设备：concentration = 0.5（无同行可比，
  保持中立，不免责也不定罪）；
- 失败全无设备字段：concentration = 0、dispersion = 0.5，
  单设备分退化为 `0.30 × 扫描头类占比`。

四类评分（占比的分母均为全部失败数；E01=条码破损、E02=姿态
不正、E03=扫描头脏污、E04=未识别，未知码不进任何分子）：

```
单设备故障 = concentration × (0.55 + 0.45 × (E03+E04)占比)
面单批次   = 0.65×E01占比 + 0.20×校验位无效占比
             + 0.15 × dispersion × E01占比
姿态问题   = 0.80×E02占比 + 0.20 × dispersion × E02占比
系统性     = 0.40 × min(1, 整体失败率 / 0.25)
             + 0.30 × dispersion × (1 - 最高原因占比)
             + 0.30 × 时间聚集度 × (1 - 最高原因占比)
```

设计意图：扫描头类错误码只有在失败真集中于一台设备时才支持
「单设备故障」——两台设备均匀出现 E03 时 concentration=0、
单设备分归零，处置文案明确写「失败未集中于单台设备，不建议
只检修某一台」（concentration < 0.20 时）；面单/姿态类则在
失败越分散（多台都中招）时越可信。时间聚集度 = 最忙窗口的
失败数 / 全部失败数。最高原因占比取 E01、E02、(E03+E04)
三组占比的最大值。

## Wilson 置信区间

失败率点估计在小样本、近 0 率时不可靠，报告给出 Wilson
score 区间（`wilson_interval(failures, total, z)`，诊断中固定
z = 1.96，约 95% 置信）：

```
p = failures / total，  denom = 1 + z²/total
center = (p + z²/(2·total)) / denom
margin = z · sqrt(p(1-p)/total + z²/(4·total²)) / denom
区间 = [clamp01(center - margin), clamp01(center + margin)]
```

相比正态近似区间，Wilson 区间不会越出 [0,1]，失败数为 0 时
上界仍为正（「这班没失败」不等于「真实失败率为 0」）。
`total <= 0` 时返回 [0, 1]、center = 0。

## 两比例 z 检验

`compare_rates(fail_a, total_a, fail_b, total_b)` 比较两台设备
或两个班次的失败率差异是否超出抽样噪声（合并比例、正态近似、
无连续性校正）：

```
pooled = (fail_a + fail_b) / (total_a + total_b)
se = sqrt(pooled(1-pooled) · (1/total_a + 1/total_b))
z = (rate_a - rate_b) / se，  |z| > 1.96 判显著
```

任一 total ≤ 0、或 pooled 为 0/1 时返回 z = 0、不显著。
该函数不出现在 `Diagnosis` 里，由调用方拿设备下钻或两班的
计数自行调用；样本很小时正态近似本身粗糙，应结合 Wilson
区间一起看。

## 最小二乘趋势预测

`forecast_trend(windows, alert_rate)` 对非空窗口做
失败率对窗口序号的一元线性回归（不按窗口样本量加权）：

```
slope = Sxy / Sxx，  intercept = ȳ - slope·x̄
R² = Sxy² / (Sxx·Syy)（钳制 [0,1]；Syy = 0 时 R² = 0）
```

判定顺序（与代码一致）：

1. 非空窗口 < 2：不预测（`windows_to_threshold = None`）；
2. 拟合线在最后一个窗口已 ≥ `alert_rate`：`will_cross = true`，
   `windows_to_threshold = 0`——注意这条在斜率判定之前，
   所以失败率**平坦但已高于告警线**时也会报「拟合失败率已
   达到告警阈值」（见 uniform_failure 样例，斜率 0.00）；
3. slope ≤ 1e-7：无上升趋势，明确不预测越界时间；
4. 否则外推交点，`windows_to_threshold = 交点序号 - 最后窗口序号`；
   若预计等待超过 10000 个窗口（1 分钟窗约 7 天），同样视为
   无有效上升趋势（`will_cross = false`），不外推天文数字。

线性外推只适用于「渐进退化」这类近似匀速上移；R² 低时斜率
本身不可信，报告会同时给出 R² 供判断。

## 负载均衡：熵 + 基尼

`analyze_load` / `Diagnosis.load` 按设备字段统计总扫描量分布
（无设备字段的事件不计）：

```
p_i = 设备 i 扫描量 / 总扫描量
entropy = -Σ p_i · ln p_i                    （自然对数，Shannon 熵）
normalized_entropy = entropy / ln(D)          D = 设备数，1 = 完全均匀
gini = Σ_i Σ_j |x_i - x_j| / (2 · D² · mean) 0 = 均匀，趋近 1 = 集中
overloaded = D ≥ 2 且 max_share > 1.5/D 且 max_share > 0.4
```

注意过载判定的双条件：D=2 时实际要求最大占比 > 75%；
D ≥ 4 时 40% 的绝对下限起主导作用。D=1 时 normalized_entropy
记为 0（无从比较），建议文案提示单点故障风险；无设备数据时
各项为 0 并给出「无设备数据」建议。

## EAN-13 校验位

`check_ean13(code)` 返回四种状态：

- 长度不是 13：`NotEan13`（内部码等，不做判断）；
- 13 位但含非数字：`BadFormat`；
- 校验位不符：`BadCheckDigit`（面单本身印错，非设备问题）；
- 相符：`ValidEan13`。

校验位算法（`ean13_check_digit`，前 12 位）：从左起 1-based
位置，偶数位权重 3、奇数位权重 1，
`check = (10 - (加权和 mod 10)) mod 10`，与第 13 位比较。

诊断中 `invalid_barcode_failures` 只统计**失败事件**中
`BadCheckDigit` 的数量，并进入面单批次评分的「校验位无效
占比」。成功事件即使条码校验位无效也不计数；`BadFormat`
（13 位含非数字）不算校验位无效。

## 重复包裹隔离

同一条码满足任一条件即进隔离名单（`RepeatParcel`，含失败
次数、总扫描次数、首次/末次失败时间戳）：

- 失败次数 ≥ `repeat_min_failures`（默认 3）；或
- 失败 ≥ 2 次且相邻两次失败的最小间隔 ≤ `repeat_window_secs`
  （默认 300 秒，短时回流）。

间隔按事件到达顺序的相邻失败计算，假设事件大致按时间有序
（批量路径经 `parse_events` 排序后满足）。无时间戳的旧格式
失败只有计数规则生效（时间戳 -1 不产生间隔）。名单按失败
次数降序、条码升序排列。流式路径受条码表上限与淘汰影响，
可能漏报（见架构文档）。

## 班次对比与设备健康评分（0.6.0）

`compare_shifts(a, b)` 是两个 `Diagnosis` 的纯函数：

- **整体结论**：两比例 z 检验（pooled）判断失败率变化是否显著
  （|z| > 1.96）。显著下降 = improved，显著上升 = worsened，
  不显著 = unchanged（不把噪声报成趋势），任一班次为空 =
  insufficient_data（不下假结论）。
- **设备健康评分**：`clamp(100 − 200×失败率 − 漂移惩罚, 0, 100)`，
  漂移惩罚 Normal 0 / Warning 10 / Critical 25。锚点：2% 失败率
  无漂移 = 96 分，10% = 80 分（惩罚前），50% = 0 分。评分是交接
  排序工具，不是物理量；公式透明、可复算。
- **逐台变化**：两班设备取并集，评分变化升序（最差在前）；
  只在一班出现的设备标 present 标志并单独点名（新增/未出现），
  不用 0 分冒充真实评分参与平均。每台另做独立 z 检验。
- **根因变化**：比较两班首要根因 code，变化时明确标注。

## SPC p 图控制限与变点定位（0.8.0）

`spc.mbt` 提供与 `Diagnosis` 解耦的纯函数，输入任意
`WindowStat` 序列（`window_rates`、`device_drifts` 或自有聚合）：

- **p 图控制限** `p_chart_limits(p, n)`：基线失败率 p、窗口样本量
  n 时，观测失败率的标准误 `SE = sqrt(p(1-p)/n)`，控制限
  `p ± 3·SE` 钳制到 [0,1]。例：p=2%、n=100 时 SE=1.4%，上控制限
  6.2%、下控制限钳制为 0。`n <= 0` 返回最宽限 (0, 1)，不产生 NaN。
- **超限窗口** `p_chart_violations(windows, p)`：逐窗用自身样本量
  算上控制限，返回失败率严格超过上控制限的窗口 index。样本量
  小的窗口限更宽，同一失败率在清闲窗口是噪声、在繁忙窗口是
  真异常。只报上侧：失败率低于下限是好消息不是告警。空窗跳过。
- **变点定位** `estimate_change_point(windows)`：累积偏差法。
  设非空窗口失败率均值为 mean，`S_k = Σ_{i<=k} (rate_i - mean)`；
  水平先低后高时 S_k 先降后升，`|S_k|` 最大处即分割点，返回
  新水平第一个窗口的 index。非空窗口 <4 或全平（|S_k| 恒为
  浮点残差量级）返回 `None`。局限：只定位单个水平跳变；渐进
  爬坡会报在中段附近；多个跳变需递归分段。它回答「从哪一窗
  开始变坏」，与 CUSUM「是否在持续上移」、p 图「哪一窗统计上
  失控」互补，不替代根因评分。
