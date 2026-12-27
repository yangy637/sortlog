# 班次对比预期输出（healthy -> uniform_failure）

本机实跑 `moon run cmd/main -- --compare examples/healthy.log examples/uniform_failure.log` 真实输出：

```
班次对比（A=上一班 B=本班）
结论: 恶化（失败率显著上升）
失败率: A 1.7%（6/360） -> B 20.0%（48/240），变化 +18.3%，z=-7.69（显著）
首要根因: A orientation_problem -> B systemic_problem（已变化）
重复包裹隔离: A 0 件 -> B 0 件；校验位无效失败: A 0 -> B 0
设备健康（按评分变化升序，最差在前）:
  SCAN-03 本班未出现（A 评分 96.67，失败率 1.7%）——确认停机/下线还是日志缺失
  SCAN-01 评分 96.67 -> 35.00（-61.7）失败率 1.7% -> 20.0%（+18.3%） 显著
  SCAN-02 评分 96.67 -> 35.00（-61.7）失败率 1.7% -> 20.0%（+18.3%） 显著

```

看点：结论为显著恶化；SCAN-03 本班未出现被单独点名（确认停机还是日志缺失），不被平均掩盖；首要根因由 orientation_problem 变为 systemic_problem。
