# 示例

最小可运行样例在 `cmd/main`：构造一个扫描头渐进脏污的班次
（12 个 1 分钟窗口、重复失败包裹、校验位无效面单），跑完整诊断并
打印报告。

```bash
moon run cmd/main
```

`sample_shift.log` 是同类场景的扩展格式日志样例（节选），可直接
喂给库 API：

```moonbit nocheck
let parsed = @sortlog.parse_events(lines)
let d = @sortlog.diagnose(parsed.events, @sortlog.default_config())
println(@sortlog.render_diagnosis(d))
```
