# 「从相册选图」UI 设计方案（V2）

> 本文档与设计稿用于视觉与交互评审，已按此实现（`1.3.6+16`）。
>
> 配色沿用 LumiPlayer 现有主题令牌（[app_theme.dart](../lib/core/theme/app_theme.dart)）：主色 `#5A6BF0`，浅色背景 `#F5F7FD` / 卡片 `#FFFFFF`，深色背景 `#0E1018` / 卡片 `#181B25`。

## 设计要点

1. **首屏直接展示相册总览**：进入「从相册选图」后直接以 2 列封面卡片展示本机相册（与漫画书架视觉统一），顶部右上角标识当前目标章节（如 `第 1 话`），并给出一行轻提示「点击进相册选图 · 长按整本导入」。
2. **长按相册整本导入某一话**：长按任意相册卡片高亮选中并弹出底部章节面板，支持直接选择导入到「第 1 话 / 第 2 话 / … / 新建一话」，一键把该相册图片整本选入目标话。
3. **点进相册选具体图片（去掉底部已选缩略条）**：进入具体相册后以紧致 3 列网格展示图片，右上角提供「全选」，选中项带序号徽章与描边动效；底部只保留一行极简操作栏（`预览`、`清空`、`下一步 (N)`），不占网格视野。

## 浅色主题设计稿

![从相册选图 V2 浅色版 UI 设计稿](./preview/comic-gallery-picker-v2-light.jpg)

## 深色主题设计稿

![从相册选图 V2 深色版 UI 设计稿](./preview/comic-gallery-picker-v2-dark.jpg)

## 说明

- 示意图中极小字号文字存在少量 AI 生成渲染毛刺，后续用 Flutter 落地时将使用原生文本与图标组件渲染，保证清晰锐利。
- 关联代码入口（待方案定稿后再评估改动范围）：
  - [comic_gallery_picker_page.dart](../lib/features/comics/presentation/comic_gallery_picker_page.dart)
  - [comic_actions.dart](../lib/features/comics/presentation/comic_actions.dart)
  - [comic_import_confirm_page.dart](../lib/features/comics/presentation/comic_import_confirm_page.dart)
