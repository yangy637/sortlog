# GitHub Pages 部署说明

演示页是 `web/index.html` 单文件静态页（无外部依赖，本地双击
也能开）。**已上线**：https://yangy637.github.io/sortlog/web/
（`main` 分支 `/ (root)` 部署，演示页在子路径 `/web/`）。
改完 `web/index.html` 推送到 `main` 后 Pages 自动重新部署，
等 1–2 分钟打开地址确认新版生效。

## 开启方法（备查，重建仓库时用）

1. 打开 https://github.com/yangy637/sortlog → Settings → Pages。
2. Build and deployment → Source 选 **Deploy from a branch**。
3. Branch 选 `main`，文件夹选 `/ (root)`，Save。
   （GitHub 文件夹下拉只有 `/ (root)` 与 `/docs`，没有 `/web`；
   选 root 时演示页在子路径 `/web/`。）
4. 等 1–2 分钟，打开 https://yangy637.github.io/sortlog/web/
   确认加载、四场景可跑。

## 为什么不用 Actions 部署

当前结构 root + `/web/` 子路径零改动、零构建；演示页无构建
步骤，Actions 只会增加维护面。若日后要根路径演示或多页站点，
再迁移到 Actions 部署并更新本文。
