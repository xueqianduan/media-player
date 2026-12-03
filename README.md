# LumiPlayer

基于 Flutter 的视频播放器，支持本地视频管理、网络视频、B 站双路直播和局域网文件传输，目前主要面向 Android。

## 主要功能

- **视频**：本机 / 云库分段；继续观看续播卡、全部/收藏/分类片单/历史入口与带封面的文件夹目录；云库经 VPS 代理读取 Google Drive 空间、最近上传/文件夹/全部片单，并复用完整播放器直连播放。
- **音乐**：扫描本地音频与 MP4，按曲目/播放列表/专辑/歌手归类；支持搜索、随机播放、排序、自建播放列表、底部迷你播放卡与沉浸播放页（内嵌封面、MP4 截帧、黑胶兜底，LRC 歌词或声波律动）。
- **漫画**：图集内切换漫画书架与本地相册；新建漫画册并按话整理图片，相册选图提供相册总览、长按整本导入与滚动分页；支持左右翻页与上下连续两种阅读方式、四套阅读主题，每话独立续读。
- **播放控制**：倍速、横竖屏切换、手势调节亮度与音量、截图和画面锁定。
- **内嵌字幕与音轨**：读取视频自带字幕和多条音轨，支持自动、关闭及手动切换，并按视频记住上次选择；ASS 以纯文本显示，图片型字幕暂不支持。
- **视频管理**：收藏、分类、播放列表、观看记录和断点续播。
- **发现**：直播 / 图集 / 分享 / 磁力 四段胶囊；直播内嵌 B 站工作台，分享内嵌文件传输，磁力支持离线任务、实时上传进度、任务详情与边下边播（入口可隐藏）。
- **双路观赛**：分别选择画面与声音来源，切换原声或解说，手动调整同步。
- **局域网传输**：接收端亮码、发送端扫码配对；播放控制台可直接分享当前视频，TLS 加密传输并逐文件校验。
- **网络视频与主题**：播放 MP4 / M3U8 直链，支持浅色、深色和跟随系统。

## 界面预览

| 本地视频 | 播放列表 | 深色主题 |
| --- | --- | --- |
| <img src="docs/preview/01-local.png" width="200" alt="本地视频" /> | <img src="docs/preview/07-playlists.png" width="200" alt="播放列表" /> | <img src="docs/preview/08-dark.png" width="200" alt="深色主题" /> |

## 运行与构建

安装 Flutter，确保其 Dart 版本满足 [pubspec.yaml](pubspec.yaml) 中的要求，然后在项目目录运行：

```bash
flutter pub get
flutter run
```

构建 Android 安装包（按 ABI 拆分，避免把三套原生库打进同一个 APK）：

```bash
flutter build apk --release --split-per-abi
```

arm64 手机会生成 `build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`。

## 技术栈

Flutter · Riverpod · go_router · media_kit · mobile_scanner

更多开发说明见 [项目结构](docs/PROJECT_STRUCTURE.md) 和 [架构文档](docs/ARCHITECTURE.md)。
