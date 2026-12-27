# GitHub Pages 部署说明

演示页是 `web/index.html` 单文件静态页（无外部依赖，本地双击
也能开）。仓库当前**尚未开启** Pages，下面的活链接在开启并
实际打开验证前不要对外公布。

## 开启步骤（仓库所有者操作，约 2 分钟）

1. 打开 https://github.com/yangy637/sortlog → Settings → Pages。
2. Build and deployment → Source 选 **Deploy from a branch**。
3. Branch 选 `main`，文件夹选 `/ (root)`，Save。
   （GitHub 文件夹下拉只有 `/ (root)` 与 `/docs`，没有 `/web`；
   选 root 时演示页在子路径 `/web/`。）
4. 等 1–2 分钟，打开 https://yangy637.github.io/sortlog/web/
   确认加载、四场景可跑，再把 README 的演示链接换成该地址。

## 为什么不用 Actions 部署

当前结构 root + `/web/` 子路径零改动、零构建；演示页无构建
步骤，Actions 只会增加维护面。若日后要根路径演示或多页站点，
再迁移到 Actions 部署并更新本文。
