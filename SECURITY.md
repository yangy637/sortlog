# 安全策略 / Security Policy

## 支持范围

仅最新发布版（mooncakes.io 上 `yangy637/sortlog` 的 latest）
接受安全修复；旧版本请先升级再报告。

## 报告漏洞

请勿在公开 issue 中贴漏洞细节。通过 GitHub 仓库的
Security → Report a vulnerability（私密报告）提交；若该入口
不可用，开一个只写「security report request」的 issue，
维护者会联系你私下沟通。

## 设计边界（与安全相关）

- 库本身不联网、不读文件、不存个人信息；文件读取只在
  `cmd/main` CLI 中，路径由调用方显式给出。
- 日志解析对畸形行计数而非崩溃；流式条码表有上限淘汰，
  内存不随事件数无界增长（见 docs/architecture.md）。
- 演示页 `web/index.html` 全部在浏览器本地计算，不上传数据。
