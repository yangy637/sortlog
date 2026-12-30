# sortlog 在线演示页

`index.html` 是单文件静态演示页：无外部 CDN 依赖，CSS/JS 全部内嵌，
双击本地打开或部署到 GitHub Pages 均可。页面中文、响应式深色布局，
打开即自动跑第一个样例。

> 本页 JS 是为浏览器演示复刻的核心规则（解析四格式、均匀基线归一化集中度、
> 根因评分、EAN-13 校验、EWMA/CUSUM、Wilson 区间），公式与 MoonBit 库一致；
> **权威实现是 MoonBit 库本身**：https://github.com/yangy637/sortlog

## 功能

- 4 个预置样例按钮：扫描头渐进脏污、单设备集中故障、**均匀全线失败（反例）**、
  重复包裹 + 坏标签。
- `textarea` 粘贴自定义日志，点「诊断」出结果；全部在浏览器本地计算，不上传。
- 解析四种格式可混用：扩展 `@秒 设备 OK|ERR [码] 条码`、旧 `OK 条码` / `ERR 码 条码`、
  CSV `秒,设备,ERR,码,条码`、JSON Lines；异常行计数提示，不静默丢弃。
- 输出：总/成功/失败与失败率（含 Wilson 95% 区间）、结论置信度标注
  （样本小/Wilson 区间宽时明确标低置信，与库同一阈值）、EWMA+CUSUM
  漂移等级、按设备失败率与占全部失败比例、归一化集中度、按原因
  （E01–E04）计数、窗口失败率柱状图（纯 CSS）、根因四假设排序
  （带证据数字与处置）、隔离名单（≥3 次或 300 秒内回流失败，
  可一键下载 CSV，与库 `render_quarantine_csv` 同格式）、
  班次对比（存上一班后与当前班对比，z 检验显著性纪律与库一致；
  设备健康分演示版只含失败率项）、EAN-13 校验位无效条码清单。
- 均匀反例防线：集中度 = (HHI − 1/n) / (1 − 1/n)（n = 有失败的设备数），
  失败均匀分布时集中度与单设备评分归零，页面明确提示「不要只查一台」。

## 自测方法与结果（2026-12-30 复测，node v24.22.1）

核心函数在 `index.html` 中以 `/*CORE_START*/ … /*CORE_END*/` 标记，
用 node 抽取后直接跑四个预置样例与格式/EAN 断言：

```js
const fs = require('fs');
const html = fs.readFileSync('web/index.html', 'utf8');
const m = html.match(/\/\*CORE_START\*\/([\s\S]*?)\/\*CORE_END\*\//);
const core = new Function(m[1] +
  ';return {parseEvents, diagnose, checkEan13, SAMPLES};')();
for (const s of core.SAMPLES) {
  const d = core.diagnose(core.parseEvents(s.make()).events);
  console.log(s.id, d.total, d.failures, d.concentration.toFixed(3),
              d.topDevice.device, d.causes[0].key, d.causes[0].score.toFixed(3));
}
```

实测结果（全部断言 PASS）：

| 样例 | 总/失败（率） | 集中度 | 定位设备 | 首要根因（评分） |
|---|---|---|---|---|
| 扫描头渐进脏污 | 480 / 75（15.6%） | 0.922 | **SCAN-01**（占失败 97.3%，73/240） | 单设备故障 0.911，漂移严重、CUSUM 第 5 窗口触发 |
| 单设备集中故障 | 300 / 67（22.3%） | 0.941 | SCAN-02（占失败 98.5%） | 单设备故障 0.935 |
| 均匀全线失败（反例） | 360 / 108（30.0%，三台各 36/120） | **0.000** | 无（各占 33.3%） | 系统性问题 0.653；**单设备评分 0.000，未误判**，且给出「不建议只检修某一台」 |
| 重复包裹 + 坏标签 | 229 / 67（29.3%） | 0.000 | 无 | 面单批次 0.866；隔离名单 3 件（失败 5/4/4 次）；校验位无效失败 22 次 |

另验（2026-12-30）：短时回流 2 次失败（60 秒间隔）正确进隔离名单
且 CSV 导出与库同格式；小样本置信度标「低」；班次对比 z 检验
显著性正确；整段页面 JS 通过 `node --check` 语法检查。
注：演示页分散度/漂移等级/隔离规则已与 MoonBit 库逐项对齐
（分散度 = 1 − 归一化集中度、EWMA 从基线起步、空窗口保留）。

## GitHub Pages 状态：已上线

演示页已部署在 https://yangy637.github.io/sortlog/web/
（仓库 Settings → Pages，Deploy from a branch，`main` + `/ (root)`，
演示页在子路径 `/web/`）。以下保留开启方法备查（重建仓库时用）：

1. 打开仓库 https://github.com/yangy637/sortlog → **Settings** → 左侧 **Pages**。
2. **Build and deployment → Source** 选 **Deploy from a branch**。
3. **Branch** 选 `main`，文件夹选 **`/ (root)`**，点 **Save**。
   - 注意：GitHub 的文件夹下拉只有 `/ (root)` 和 `/docs` 两个选项，
     **没有 `/web` 可选**。选 root 时本页地址为
     `https://yangy637.github.io/sortlog/web/`（子路径 `/web/`）。
   - 若想让演示页就在站点根路径，需把 `index.html` 另放到 `docs/` 并选 `/docs`，
     或改用 GitHub Actions 部署；当前仓库结构下推荐 root + `/web/` 子路径，零改动。
4. 等 1–2 分钟，Pages 设置页会显示站点 URL；打开
   `https://yangy637.github.io/sortlog/web/` 确认能加载后再对外公布链接。

改完 `index.html` 推送到 `main` 后 Pages 会自动重新部署，
等 1–2 分钟打开上面的地址确认新版生效。
