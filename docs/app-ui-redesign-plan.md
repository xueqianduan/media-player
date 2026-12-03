# LumiPlayer 全项目 UI 体检与统一重设计方案

> 本文档为全项目视觉与交互评审稿，**当前尚未修改 `lib/` 下任何业务代码**。
>
> 配色延用并收敛 LumiPlayer 现有品牌令牌（[app_theme.dart](../lib/core/theme/app_theme.dart)）：
> - 主强调色：`#5A6BF0`（深强调 `#4051E0`，柔和浅底 `#EDEFFF`）
> - 浅色体系：页面 `#F5F7FD` · 卡片 `#FFFFFF` · 细描边 `#E8ECF6` · 主文 `#1B1D2A` · 次文 `#8A90A4`
> - 深色体系：页面 `#0E1018` · 卡片 `#181B25` · 抬升控件 `#212533` · 细描边 `#252938` · 主文 `#F2F4FA` · 次文 `#A7AEC3`

---

## 一、全项目 UI 体检：发现的共性与细节问题

### 1. 全局设计语言不统一（最影响整体质感）

| 问题类别 | 当前现状与对应位置 | 建议统一标准 |
| --- | --- | --- |
| **分段切换器混用 3 套样式** | [local_page.dart](../lib/features/library/presentation/local_page.dart) 与 [select_files_page.dart](../lib/features/transfer/presentation/select_files_page.dart) 用 36–38px 矩形边框 + 淡蓝高亮；[network_page.dart](../lib/features/network/presentation/network_page.dart) 用 42px 胶囊灰底 + 实心蓝紫滑块；同页「弹幕来源」又用 34px 小矩形实心蓝块 | 收口为**统一滑动胶囊分段器**（浅色灰底白滑块 + 蓝紫字，深色暗底抬升滑块 + 柔和亮蓝字），切 Tab 观感完全一致 |
| **底部弹窗深浅主题割裂** | [network_page.dart](../lib/features/network/presentation/network_page.dart#L173) 和 [live_search_page.dart](../lib/features/network/presentation/live_search_page.dart#L165) 将 `BottomSheet` 背景硬编码为 `0xFF16181F` 黑底白字，浅色模式下弹出会非常突兀；[transfer_home_page.dart](../lib/features/transfer/presentation/transfer_home_page.dart#L105) 又用透明悬浮卡片弹窗 | 所有底部弹窗全部跟随 `BottomSheetTheme`（浅白 / 深灰），复用统一的 [SheetHeader](../lib/core/widgets/ui_kit.dart) 与 [SheetActionTile](../lib/core/widgets/ui_kit.dart) |
| **顶栏高度与返回图标不齐** | 一级页中 [transfer_home_page.dart](../lib/features/transfer/presentation/transfer_home_page.dart#L33-L54) 手写 `Row` 标题，与 `PageHeader` 高度差 4–6dp，切底栏时标题上下跳动；二级页混用系统 `AppBar`（默认返回箭 + 20px 标题）和 `PageHeader`（iOS 细左箭 + 22px 标题） | 4 个一级页统一使用等高 `PageHeader`；所有二级页统一返回图标 `arrow_back_ios_new_rounded` 与标题/副标题排版 |
| **卡片圆角与边界层级零散** | 首页/我的用 18px 无边框阴影卡，传输双主卡用 16px 描边卡，漫画页序/单话页用 10px 实线框 `Container`，深色模式卡片边界不够清晰 | 统一卡片体系：**16px 圆角**（弹窗顶角 24px）+ 极细 `0.5px` 描边 + 浅色微阴影，明暗两态边界都利落 |
| **底部导航栏偏素、选中弱** | [home_shell.dart](../lib/features/shell/presentation/home_shell.dart) 中图标与 10px 小字平铺，「传输」Tab 选中/未选中共用同一图标，视觉反馈偏弱 | 升级为**柔和胶囊指示器底栏**（选中项带 `softPrimary` 胶囊底纹 + 实心图标 + 11px 半粗体文案） |
| **局部字号过小** | 多处出现 `9px`、`10px`、`10.5px`（如版本号、底栏文字、日期、张数、漫画副标题、受限权限提示） | 建立清晰字号下限：正文 `14px`、次要说明 `12px`、标签角标不低于 `11px` |

### 2. 各业务模块的细节优化点

1. **本地视频（[local_page.dart](../lib/features/library/presentation/local_page.dart) / [folder_page.dart](../lib/features/library/presentation/folder_page.dart) / [media_tiles.dart](../lib/features/library/presentation/widgets/media_tiles.dart)）**
   - 首页在快捷区上方增加轻量的**「继续观看」续播卡**（有播放记录时出现，一键续播上次视频）。
   - 文件夹列表左侧从单一蓝文件夹图标升级为带最新视频缩略图的小拼图预览，一眼分辨文件夹内容。
   - 文件夹内视频行拆分为带呼吸感的独立圆角卡片，缩略图扩大为标准 16:9（`116×66`），播放进度条内嵌到缩略图底缘，清晰度（`1080P` / `4K`）用轻量标签呈现。
2. **本地漫画（[comic_shelf_view.dart](../lib/features/comics/presentation/comic_shelf_view.dart) / [comic_gallery_picker_page.dart](../lib/features/comics/presentation/comic_gallery_picker_page.dart) / [comic_import_confirm_page.dart](../lib/features/comics/presentation/comic_import_confirm_page.dart)）**
   - 漫画书架将续读位置（如 `第 2 话 · 5/24 页`）收进封面底角半透明渐变胶囊，封面下方只保留干净书名和总话数，卡片层次更干净。
   - 「从相册选图」采用已确定的 **V2 相册优先方案**（详见 [comic-gallery-picker-ui-design.md](./comic-gallery-picker-ui-design.md)）：入口首屏 2 列相册总览 → 长按相册直接选入某一话 / 点进相册极简 3 列选图（无底部已选缩略条），同时修复选图时的缩略图整屏闪烁问题。
   - 漫画阅读器保持现有四套独立护眼主题与极简沉浸交互，微调顶/底栏圆角按钮层次。
3. **网络观赛（[network_page.dart](../lib/features/network/presentation/network_page.dart)）**
   - 现状顶部连堆 4 层（页头 → B站大卡片 → 搜索框 → 分段器），把核心「双路观赛」挤到屏幕下半截。
   - 优化为：B站账号收拢成顶栏右侧精致小头像胶囊；「添加链接」并入搜索栏右侧 `+` 按钮，首屏立刻完整呈现「双路观赛」核心卡。
   - 「画面来源 / 声音来源」改为内嵌浅底子卡片槽位，弹幕来源收紧为单行三胶囊。
4. **局域网传输（[transfer_home_page.dart](../lib/features/transfer/presentation/transfer_home_page.dart) / [transfer_receive_page.dart](../lib/features/transfer/presentation/transfer_receive_page.dart) / [transfer_task_page.dart](../lib/features/transfer/presentation/transfer_task_page.dart)）**
   - 传输首页增加一行局域网直传提示胶囊；「发送文件」采用柔蓝紫渐变主卡，「接收文件」采用高洁白底描边副卡，视觉对比更柔和高级。
   - 接收二维码页升级为居中「二维码通行证」大卡片，顶部展示局域网地址与有效期倒计时胶囊，底部增加一键「刷新二维码」按钮。
5. **我的与设置（[profile_page.dart](../lib/features/profile/presentation/profile_page.dart) / [settings_pages.dart](../lib/features/settings/presentation/settings_pages.dart)）**
   - 品牌卡副标题更新为全功能定位（`本地视频 · 漫画 · 直播 · 传输`），下方增加三列本地媒体数据概览（视频数 / 漫画册 / 占用空间）。
   - 移除与首页重复的「收藏 / 播放列表 / 最近播放」以及尚未实现的「回收站」占位，精简为一行 4 个高价值工具入口（隐藏文件夹 / 媒体扫描 / 传输记录 / 清理缓存）。
   - 设置项图标统一加上 `32×32` 柔和浅底圆角徽章；「外观与主题」页改用 3 列迷你预览卡片直观选择浅色 / 深色 / 跟随系统。

---

## 二、全项目 UI 设计图（4 套 · 共 12 屏）

### ① 本地视频与播放模块

![本地视频与播放模块 UI 设计稿](./preview/app-ui-01-local-video.jpg)

### ② 本地漫画全链路（书架 · 相册选图 V2 · 阅读器）

![本地漫画全链路 UI 设计稿](./preview/app-ui-02-comics.jpg)

### ③ 网络观赛与局域网传输模块

![网络观赛与局域网传输 UI 设计稿](./preview/app-ui-03-network-transfer.jpg)

### ④ 「我的」、外观主题与全局深色模式示范

![我的、主题与深色模式 UI 设计稿](./preview/app-ui-04-profile-dark.jpg)

---

## 三、建议的分阶段落地顺序（待确认后再实施）

如果后续你决定按本方案改造代码，建议拆成 4 个互不干扰的批次逐批确认与实施：

1. **阶段 A — 统一基础视觉层**：收口 `ui_kit.dart`（统一分段器、底栏胶囊、`PageHeader` 等高、卡片描边与字号规范），顺带修复网络页硬编码黑底弹窗。
2. **阶段 B — 漫画选图 V2 与漫画书架/确认页**：落地「从相册选图 V2」（首屏相册 + 长按选话 + 无缩略条极简底栏 + 缩略图缓存防闪烁）及书架进度胶囊。
3. **阶段 C — 本地视频首页与文件夹列表**：补齐「继续观看」续播卡、文件夹缩略图、16:9 呼吸感视频卡片。
4. **阶段 D — 网络、传输与「我的」精简升级**：顶栏收拢 B站账号、传输双卡与二维码通行证、「我的」数据概览与可视化主题页。

> 注：AI 生成的设计示意图中极小字号文字存在少量渲染毛刺（例如色值标签或极小数字），实际 Flutter 代码实现时均采用原生文本与图标组件，不会出现此类问题。
