# 贡献指南 / Contributing

感谢关注 sortlog。项目是单人维护的开源库，欢迎 issue 与 PR。

## 开发环境

- MoonBit 工具链（moonc >= 1.0.0-rc3）：https://www.moonbitlang.com/download
- 克隆后：`moon test` 应全过（当前 82 个测试）。

## 提交前检查（CI 同款）

```bash
moon check --deny-warn
moon build
moon fmt --check   # 或直接 moon fmt 格式化
moon test
moon info          # 接口变化时更新 pkg.generated.mbti 并检查 diff
```

## 约定

- 代码按 `///|` 分块；新功能必须带测试，退化/边界用例放
  `edge_test.mbt` 风格的黑盒测试，命名前缀避免冲突。
- 诊断结论必须可解释：新增评分/阈值要在 `docs/algorithms.md`
  写清公式、出处与默认值理由，不接受拍脑袋阈值。
- 均匀失败反例是红线：任何根因改动不得让均匀分布的失败被
  误判为单设备故障，相关测试必须保持绿。
- 样例数据只能是构造数据，不得提交真实单位日志、内部照片或
  可识别的个人信息。
- 提交信息简洁说明做了什么；版本变更同步 `CHANGELOG.md`。

## 报告问题

用 Issue 模板：bug 请附最小复现日志（脱敏构造即可）、期望与
实际输出、`moon version --all` 结果。
