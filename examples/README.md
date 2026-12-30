# 示例

最小可运行样例在 `cmd/main`：构造一个扫描头渐进脏污的班次
（12 个 1 分钟窗口、重复失败包裹、校验位无效面单），跑完整诊断并
打印报告。

```bash
moon run cmd/main
```

本目录的 `.log` 是构造的场景日志（扩展格式，时间戳为班次内
相对秒数），可直接喂给库 API。库本身不读文件，由调用方把
文件读成行数组后传入：

```moonbit nocheck
let parsed = @sortlog.parse_events(lines)
let d = @sortlog.diagnose(parsed.events, @sortlog.default_config())
println(@sortlog.render_diagnosis(d))
```

## 场景索引

每个场景的预期关键结论在 `expected/` 下同名 `.md` 中，
数字均为本机实跑 `parse_events` + `diagnose`（默认配置）+
`render_diagnosis` 的真实输出，非推测。

| 日志 | 场景 | 规模 | 预期看点 |
|---|---|---|---|
| `sample_shift.log` | 扩展格式节选：重复失败包裹回流 | 12 行 | 隔离名单命中同一条码失败 3 次；小样本 Wilson 区间很宽 |
| `healthy.log` | 健康班次：失败低且均匀轮换 | 360 行，6 窗 | 漂移正常、CUSUM=0.00、负载熵 1.00；可作标定演示样本 |
| `uniform_failure.log` | 两台设备均匀 E03 失败（反例） | 240 行，6 窗 | 单设备评分归零、处置「不建议只检修某一台」，系统性居首 |
| `label_problem.log` | 面单批次：30 次失败全为校验位无效 EAN-13、设备间均匀 | 360 行，6 窗 | 面单评分 1.00 居首；三台一起漂移「严重」，靠根因而非漂移归因 |
| `load_imbalance.log` | 负载倾斜：SCAN-01 占 71.4%，失败率健康 | 420 行，6 窗 | 过载判定触发分流建议，归一化熵 0.72、基尼 0.38 |

`expected/sample_shift.html` 是 `sample_shift.log` 的离线 HTML
报告预期文件，实跑生成：
`moon run cmd/main -- --html examples/sample_shift.log > report.html`。

构造方式：确定性生成（每窗事件数、失败分布固定，条码互不
重复，label_problem 的坏条码为前 12 位合法数字、校验位
故意写错一位），无随机成分，重复运行结果一致。

## 相关文档

- 架构与复杂度：`../docs/architecture.md`
- 算法公式与默认参数：`../docs/algorithms.md`
- 用健康班次标定参数：`../docs/calibration.md`
- 局限与路线图：`../docs/limitations-roadmap.md`
