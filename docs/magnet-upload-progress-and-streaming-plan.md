# 磁力任务「上传实时进度」「任务详情 / 播放 / 边下边播」与「VPS 云盘空间 / 云库」修改方案文档

> **文档状态**：已在 `2.2.2+24` 实施（客户端 + 服务端）；三个阶段一并落地，真机与 VPS 部署需按第六节验收。
> **覆盖范围**：
> 1. **功能 A**：Drive 上传实时字节进度、速率 / ETA、子阶段提示与上传异步不阻塞
> 2. **功能 B**：任务卡片详情、已完成视频播放（手机本地 / VPS 本地 / Drive 转发）、复用现有 `PlayerPage` 播放控制台，以及基于 qBittorrent 分片校验的「顺序边下边播」
> 3. **功能 C**：由 VPS 代理返回 Google Drive 空间配额、连接状态、云库目录与云端直连播放（手机免 VPN、不落地 Google OAuth 凭据），直接驱动「视频 → 云库」界面

---

## 一、总体架构与建议实施顺序

三大功能共用同一套 VPS `rclone + qBittorrent + /magnet/` 通道与客户端 `PlayerPage`，建议按 3 个低风险阶段依次落地，每一阶段都可独立验收、互不返工：

```mermaid
flowchart TD
    S1["阶段 1：Drive 上传实时进度与异步解耦"] --> S2["阶段 2：任务详情 + 云盘空间/云库接口 + 已完成视频播放（复用 PlayerPage）"]
    S2 --> S3["阶段 3：顺序边下边播（qBittorrent 分片闸门 + 缓冲轨）"]
```

| 阶段 | 核心目标 | 主要涉及端 | 独立可验收效果 |
| --- | --- | --- | --- |
| **阶段 1** | 解决大文件上传一直卡 `0/1` 及阻塞解析问题 | VPS `magnet_jobs.py` + Flutter `magnet_page.dart` | 20 GB 上传实时看到百分比、已传字节、MB/s 速率、ETA 与哈希/核验状态，且上传期间不卡新磁力解析 |
| **阶段 2** | 打通任务卡片详情 + VPS 云盘空间/目录接口 + 三路片源统一进 `PlayerPage` 播放 | VPS `magnet_jobs.py` + `rclone serve` + Android `MagnetBridge.kt` + Flutter 播放器、磁力页与「视频 · 云库」 | 手机关 VPN 即可在「视频 → 云库」看到 Google Drive 实时空间与上传好的片单并直连播放；磁力任务点开也能看清单与播放 |
| **阶段 3** | 在阶段 2 的 `/stream` 接口上叠加「顺序边下边播」 | VPS `magnet_jobs.py` + Flutter `PlayerPage` / 任务详情 | 下载中开启顺序与首尾分片优先，通过 `pieceStates` 闸门安全流式播放，进度条展示可播缓冲区间 |

---

## 二、功能 A：Drive 上传实时进度与异步不阻塞

### A.1 现状问题定位

1. **阻塞等退出导致无进度**：[server/magnet_jobs.py](../server/magnet_jobs.py#L363-L386) 中 `Drive.run()` 使用 `subprocess.run(...)` 同步执行 `rclone copyto`，直到整个文件传完才一次性将 `uploaded_files` 加 1。
2. **前置全文件 MD5 无反馈**：第 379–380 行上传前同步计算整文件 MD5，20 GB 文件在 VPS 磁盘上需耗时数十秒，界面同样停在 `0/1`。
3. **单线程 Worker 被上传阻塞**：第 535–552 行 `Worker.run()` 顺序执行 `resolve_preview` 和 `step`，一旦进入 30 分钟的 `upload()`，新的磁力解析和其他 BT 任务进度更新全会被卡住。
4. **客户端只能按文件数算进度**：[lib/features/magnet/presentation/magnet_page.dart](../lib/features/magnet/presentation/magnet_page.dart#L393) 与 [第 438 行](../lib/features/magnet/presentation/magnet_page.dart#L438) 只用 `uploaded_files / files.length`。

---

### A.2 该改哪里、改成什么样

#### 1. `server/magnet_jobs.py` — 数据库字段平滑扩展

- **位置**：`Jobs.__init__`（第 73–110 行）
- **改动内容**：在 `jobs` 表新增与下载进度对称的上传遥测列，并在旧表存在时通过 `ALTER TABLE jobs ADD COLUMN ...` 无损迁移：

| 新增列名 | 类型与默认值 | 含义 |
| --- | --- | --- |
| `upload_progress` | `REAL NOT NULL DEFAULT 0` | 整体上传进度（`0.0 ~ 1.0`），与 `download_progress` 对称 |
| `uploaded_bytes` | `INTEGER NOT NULL DEFAULT 0` | 已上传总字节（已完成文件字节和 + 当前文件已传字节） |
| `upload_speed` | `INTEGER NOT NULL DEFAULT 0` | 实时上传速率（字节/秒） |
| `upload_eta` | `INTEGER` | 预计剩余秒数（无估算时为 `NULL`） |
| `upload_stage` | `TEXT` | 当前子阶段：`hashing` / `uploading` / `verifying` / `NULL` |
| `upload_file_name` | `TEXT` | 当前正在处理的文件名（多文件任务实用） |

- **接口兼容性**：`GET /magnet/jobs` 与 `GET /magnet/jobs/<id>` 复用现有路由，由 `public_job(row)` 直接透出新字段，**不破坏旧版客户端解析**。返回示例：

```json
{
  "id": "a1b2c3...",
  "state": "uploading",
  "destination": "drive",
  "total_bytes": 21474836480,
  "uploaded_files": 0,
  "upload_stage": "uploading",
  "upload_file_name": "Spider-Man [4k].mkv",
  "uploaded_bytes": 10307921510,
  "upload_progress": 0.48,
  "upload_speed": 13002342,
  "upload_eta": 859
}
```

#### 2. `server/magnet_jobs.py` — `Drive.upload` 改流式上报

- **位置**：`Drive` 类（第 358–387 行）与 `Worker.upload`（第 484–494 行）
- **改动内容**：
  1. **新增进度回调参数**：`Drive.upload(path, job_id, file, on_progress=None, chunk_size="64M")`。
  2. **阶段 1 — `hashing`（本地分块算 MD5）**：
     - 将一次性 `hashlib.file_digest` 改为按 `4 MiB` 分块 `read()` 更新 `hashlib.md5()`，每间隔 `>= 1.5s` 触发 `on_progress(stage="hashing", file_bytes=read_so_far, speed=..., eta=...)`，消除大文件算校验和时的“假死”。
  3. **阶段 2 — `uploading`（`rclone` JSON 实时统计）**：
     - 用 `subprocess.Popen` 启动 `rclone copyto` 并增加以下参数：
       ```text
       rclone copyto <local_path> <destination> \
         --checksum \
         --drive-chunk-size 64M \
         --use-json-log \
         --stats 2s \
         --stats-log-level NOTICE \
         --contimeout 15s \
         --timeout 1m
       ```
     - 逐行读取 `stderr`：尝试 `json.loads(line)`，若存在 `payload.get("stats")` 字典，读取：
       - `stats.get("bytes")`（当前文件已传字节，封顶不超过 `file["size"]`）
       - `stats.get("speed")`（字节/秒）
       - `stats.get("eta")`（秒，可为空）
     - 每间隔 `>= 1.5s` 节流写入 SQLite（避免高频写库）：
       - `uploaded_bytes = prior_completed_bytes + current_file_bytes`
       - `upload_progress = uploaded_bytes / total_bytes`
     - 若非 JSON 报错行保留最后 20 行作为失败诊断详情；异常退出时确保 `proc.terminate()` / `proc.wait(timeout=5)` / `proc.kill()` 避免僵尸进程。
  4. **阶段 3 — `verifying`（远端校验）**：
     - `copyto` 退出码为 `0` 后立即将 `upload_stage` 更新为 `verifying`（`upload_speed=0, upload_eta=None`），执行 `rclone lsjson --stat --hash` 核对大小和 MD5。
  5. **全部完成时收尾**：
     - 写入 `state="completed"`、`upload_progress=1`、`uploaded_bytes=total_bytes`、`upload_speed=0`、`upload_eta=None`、`upload_stage=None`、`upload_file_name=None`。

#### 3. `server/magnet_jobs.py` — `Worker` 拆出独立上传线程（不阻塞解析与下载）

- **位置**：`Worker` 类（第 389–552 行）
- **改动内容**：
  - 增加单槽位上传执行器（`self._upload_lock` + `self._uploading_job_id` + 后台守护线程），保证同一时间最多 1 个 Drive 上传任务在跑（防止打满 VPS 上行带宽和内存）；
  - `Worker.run()` 主循环遇到 `state == "uploading"` 的任务时：若当前已有该任务在传则直接跳过；若上传槽空闲则丢给上传线程执行并立刻返回主循环；
  - 效果：哪怕一个 20 GB 文件上传 30 分钟，`resolve_preview`（新磁力解析）、qBittorrent `downloading` 进度刷新和 `release_completed` 均保持每 2 秒响应一次，完全不被阻塞。

#### 4. `lib/features/magnet/presentation/magnet_page.dart` — 客户端上传进度展示

- **位置**：`_MagnetPageState._taskCard`（第 373–467 行）
- **改动内容**：
  - 增加速率与剩余时间轻量格式化函数（如 `12.4 MB/s`、`约 14 分钟` / `约 1 小时 5 分钟`）；
  - 当 `state == 'uploading'` 时：
    - 进度条 `LinearProgressIndicator(value: ...)` 改为读取 `upload_progress`（`0.0 ~ 1.0`）；当 `upload_stage == 'verifying'` 时可显示满格或不确定态动画。
    - 状态文案按 `upload_stage` 精确展示：
      - `hashing`：`正在校验本地文件（${done}/${totalFiles}）· ${pct}%`
      - `uploading`：`正在上传 Drive ${(progress * 100).toStringAsFixed(0)}% · ${_size(uploadedBytes)} / ${_size(totalBytes)} · ${_speed(uploadSpeed)} · 剩 ${_eta(uploadEta)}`
      - `verifying`：`正在核验 Drive 文件（${done + 1}/${totalFiles}）…`
      - 兼容旧服务端（无 `upload_stage` 字段）：回退到原 `正在上传并校验 ${uploadedFiles}/${files.length}`。

---

## 三、功能 B：任务详情、已完成视频播放与顺序边下边播

### B.1 现状问题定位

1. **任务卡片不可点击、无详情视图**：[magnet_page.dart](../lib/features/magnet/presentation/magnet_page.dart#L402) 的 `AppCard` 没有 `onTap`，用户无法展开查看多文件任务的全部文件与单文件状态。
2. **下载中 `files` 为空**：[magnet_jobs.py](../server/magnet_jobs.py#L480) 在 `downloading` 状态下只更新整体 `download_progress`，未写入 `files`，导致下载中看不到单文件进度。
3. **文件接口只服务「已完成的手机下载」**：[magnet_jobs.py](../server/magnet_jobs.py#L639) 写死了 `state != "completed" or destination != "phone"`，且带 `Content-Disposition: attachment` 和 15 秒 socket 超时，既不能播 Drive 任务，也不能给播放器做流式 Range 播放。
4. **Android 已保存文件没返回本地路径**：[MagnetBridge.kt](../android/app/src/main/kotlin/com/example/myplayer/magnet/MagnetBridge.kt#L74-L77) 的 `status(key)` 只返回 `state` 和 `bytes`，客户端拿不到本地已保存文件 URI 直接起播。
5. **现有 `PlayerPage` 只接本地库项且引擎未传 Header**：[media_kit_engine.dart](../lib/features/player/data/media_kit_engine.dart#L67) 调用 `Media(source)` 未透传 `httpHeaders`，且 [PlayerArgs](../lib/features/library/presentation/video_actions.dart#L75) 仅接受本地库 `mediaIds`。

---

### B.2 该改哪里、改成什么样（阶段 2：任务详情 + 已完成视频播放）

#### 1. `server/magnet_jobs.py` — 下载阶段同步写入单文件清单与进度

- **位置**：`Worker.step`（第 452–483 行）
- **改动内容**：
  - 在 `downloading` 状态每次更新 `jobs` 时，同步写入每个选中文件的清单：
    ```json
    [
      {
        "index": 0,
        "name": "Spider-Man [4k].mkv",
        "size": 28550794444,
        "progress": 0.31
      }
    ]
    ```
  - 当任务完成进入 `uploading` / `completed` 时保留并补齐 `drive_path`、`drive_id`、`md5`、`progress: 1.0`。

#### 2. `server/install-magnet-jobs.sh` — 新增回环 `rclone serve http` 代理服务

- **位置**：[server/install-magnet-jobs.sh](../server/install-magnet-jobs.sh#L46-L72)
- **为什么要加**：当 VPS 本地副本已被自动清理、只剩 Drive 副本时，mpv 播放器起播和拖进度条会高频发送多个 HTTP `Range` 请求。若每次 Range 都冷启动一次 `rclone cat` 子进程，OAuth/元数据延迟高且极易卡顿；在 VPS 本机回环跑一个常驻 `rclone serve http`，原生完美支持 `206 Partial Content`、`HEAD` 与连接复用。
- **改动内容**：新增用户级 systemd 服务 `lumiplayer-magnet-rclone.service`（仅监听本机回环，外网不可直连）：
  ```ini
  [Unit]
  Description=LumiPlayer loopback rclone Drive HTTP server

  [Service]
  ExecStart=/usr/bin/rclone serve http gdrive:LumiPlayer-Jobs --addr 127.0.0.1:8788 --read-only --vfs-cache-mode minimal --dir-cache-time 5m
  Restart=on-failure
  RestartSec=3

  [Install]
  WantedBy=default.target
  ```
- 并在 `install-magnet-jobs.sh` 末尾 `enable` 和 `restart` 该服务，作为 `lumiplayer-magnet.service` 的依赖之一。

#### 3. `server/magnet_jobs.py` — 新增统一流式播放接口与防清理租约

- **位置**：`handler_for`（第 568–695 行）与 `Worker` / `Jobs`
- **新增路由**：
  - `GET /magnet/jobs/<job_id>/files/<index>/stream`
  - `HEAD /magnet/jobs/<job_id>/files/<index>/stream`
- **接口行为规格**：
  1. **鉴权**：沿用 `Authorization: Bearer <token>`（复用 `authorized()`）。
  2. **响应头规范（专供播放器）**：
     - `Content-Type`：准确映射 `.mkv → video/x-matroska`、`.mp4/.m4v → video/mp4`、`.webm → video/webm`、`.ts → video/mp2t` 等。
     - `Content-Disposition: inline; filename*=UTF-8''...`（不再是 `attachment`）。
     - `Accept-Ranges: bytes`、`Content-Length`、`Content-Range`（Range 请求返回 `206`，非 Range 返回 `200`，越界返回 `416`）。
     - `HEAD` 请求只返回完整响应头，不读文件体。
  3. **超时保护**：进入 `send_stream` 后将 `self.request.settimeout(None)` 或单独放宽写超时（例如 `60s`），防止播放暂停/慢网速时触发原 `setup()` 的 15 秒 socket 超时误断。
  4. **双源自动回源（阶段 2）**：
     - **优先读 VPS 本地副本**：先检查 `downloads / job["work_id"] / file["name"]` 是否存在且完整（`state == 'completed'` 或该单文件 `progress >= 1`）。命中时刷新内存中的「活跃播放租约」（例如 `active_streams[job["work_id"]] = time.time() + 1800`），并让 `Worker.release_completed()` 在租约未过期时跳过删除该目录，避免用户看到一半本地副本被删。
     - **本地副本已清理，回源 Drive**：若 `file.get("drive_path")` 存在，从本机 `http://127.0.0.1:8788/<job_id>/<quote(file["name"])>` 透传 `Range` 请求头，流式按 `256 KiB` 块转发给客户端（手机始终只连 VPS，不直连 Google）。
- **同步微调 `server/install-magnet-https.sh`**：
  - 在 `location ^~ /magnet/` 中保留 `proxy_buffering off;` 并显式补充 `proxy_read_timeout 300s;` 与 `proxy_send_timeout 300s;`，保证长时串流稳定。

#### 4. `android/.../magnet/MagnetBridge.kt` — 返回已保存本地文件路径

- **位置**：`MagnetBridge.status`（第 64–79 行）
- **改动内容**：当 `DownloadManager.STATUS_SUCCESSFUL` 时，补充读取 `COLUMN_LOCAL_URI`（或通过 `downloads.getUriForDownloadedFile(id)` / 对应 `Downloads/LumiPlayer/...` 路径），在返回 Map 中增加 `"local_uri"` 字段。
- **用途**：客户端判断若某文件已在手机保存成功且本地文件可读，直接用本地路径打开 `PlayerPage`，零流量秒开。

#### 5. 客户端播放器复用 `PlayerPage` 控制台（4 处轻量扩展）

| 文件路径 | 修改位置 | 具体改成什么样 |
| --- | --- | --- |
| [playback_engine.dart](../lib/features/player/domain/playback_engine.dart#L19-L23) | `VideoPlaybackEngine.open` | 新增可选参数 `Map<String, String> httpHeaders = const <String, String>{}`、`Duration openTimeout = const Duration(seconds: 10)` |
| [media_kit_engine.dart](../lib/features/player/data/media_kit_engine.dart#L51-L120) | `MediaKitPlaybackEngine.open` 与 `_waitForDuration` | 调用 `Media(source, httpHeaders: httpHeaders)`；`_waitForDuration(timeout: openTimeout)` 按网络源放宽至 `25s`；保持原有音轨/字幕/倍速/截图/音量全部逻辑不变 |
| [video_actions.dart](../lib/features/library/presentation/video_actions.dart#L75-L91) | `PlayerArgs` | 新增 `RemotePlaybackItem`（含 `id`、`title`、`url`、`httpHeaders`、`sizeBytes`、`isStreamingPartial`、`readyRatioStream`）及可选字段 `List<RemotePlaybackItem>? remoteItems`，兼容原有 `mediaIds` 本地调用零破坏 |
| [playback_session.dart](../lib/features/player/domain/playback_session.dart) & [player_page.dart](../lib/features/player/presentation/player_page.dart) | 会话初始化与顶/底控栏 | 当 `PlayerArgs.remoteItems` 非空时：构造对应的虚拟 `MediaItem` 队列，解析源直接返回 `item.url` + `item.httpHeaders`；复用完整手势（亮度/音量/快进/双击/长按倍速/双指缩放）、音轨、字幕、锁屏、截图与续播记忆；仅对远端项隐藏不适用的「局域网分享原文件」按钮 |

#### 6. 客户端任务详情与播放入口

- **位置**：[lib/features/magnet/data/magnet_api.dart](../lib/features/magnet/data/magnet_api.dart) 与 [lib/features/magnet/presentation/magnet_page.dart](../lib/features/magnet/presentation/magnet_page.dart)
- **`MagnetApi` 新增方法**：
  - `Future<MagnetJson> job(String jobId)` → `GET /magnet/jobs/$jobId`
  - `Uri streamUrl(String jobId, int index)` → `/magnet/jobs/$jobId/files/$index/stream`
  - `Map<String, String> authHeaders()` → `{'Authorization': 'Bearer ${connection.token}'}`
- **`MagnetPage` 交互改造**：
  - 任务卡片 `AppCard` 增加 `onTap`，打开**「任务详情」底部面板 / 二级页**（独立组件，不挤占任务列表）。
  - 详情页展示：
    - 任务总标题、状态胶囊（排队中 / 下载中 / 上传中 / 已完成 / 失败）、目标（Google Drive / 手机）、总大小；
    - 选中文件列表：剥离重复顶层目录只显示清晰文件名、单文件大小、单文件状态（`已保存到手机` / `云端已就绪` / `VPS 下载中 45%`）；
    - 对每个**视频文件**，按状态提供操作：
      - 手机已有本地副本 → `播放`（本地路径进 `PlayerPage`）
      - 已在 Drive 或 VPS 本地完整就绪 → `播放`（`streamUrl` + `authHeaders` 进 `PlayerPage`）
      - 非视频文件（如 `.srt` 字幕）→ 仅展示类型图标与大小，不误显示播放按钮。

---

### B.3 该改哪里、改成什么样（阶段 3：顺序边下边播）

在阶段 2 的 `/stream` 接口与 `PlayerPage` 跑通后，叠加边下边播只需在**服务端加分片调度与闸门**、**客户端加缓冲区间展示与提示**。

#### 1. `server/magnet_jobs.py` — qBittorrent 顺序下载与首尾分片优先

- **位置**：`QBittorrent` 类（第 276–338 行）与 `Worker.step`（第 454–461 行）
- **改动内容**：
  - 给 `QBittorrent` 新增方法：
    - `properties(info_hash)` → `GET torrents/properties?hash=...`（读取 `piece_size`）
    - `piece_states(info_hash)` → `GET torrents/pieceStates?hash=...`（返回每个 piece 的 `0/1/2` 数组）
    - `enable_sequential(info_hash)` → 检查 `torrent["seq_dl"]` 和 `torrent["f_l_piece_prio"]`，未开启则分别 POST `torrents/toggleSequentialDownload` 与 `torrents/toggleFirstLastPiecePrio`
  - 新增触发接口 `POST /magnet/jobs/<job_id>/files/<index>/prepare-stream`（或对视频任务默认开启）：
    - 开启该种子的顺序下载 + 首尾分片优先；
    - 把目标视频文件的 `filePrio` 提升为 `7`（最高优先级，其余未播选中文件保持 `1`），集中带宽加速当前正在观看的视频。

#### 2. `server/magnet_jobs.py` — Piece 级流式闸门（杜绝花屏与空洞）

- **位置**：新增纯函数辅助模块（或 `magnet_jobs.py` 内的 `TorrentStreamGate`）供 `send_stream` 调用
- **核心字节到 Piece 映射逻辑**：
  1. 用 `torrents/files` 按索引顺序累加前序文件大小（或直接结合 `file["piece_range"] = [first_piece, last_piece]` 与前序文件字节偏移 `file_offset`）得出目标文件在种子全局流中的精确起始偏移 `file_offset`；
  2. 目标文件内任意字节位置 `pos` 对应的 Piece 编号为：
     `piece_idx = (file_offset + pos) // piece_size`
  3. **可播性判定（供任务详情与客户端轮询）**：
     - 首部已连续就绪：从 `first_piece` 起连续为 `2` 的字节数 `ready_prefix_bytes >= min(8 MiB, file_size)`；
     - 尾部索引已就绪：`last_piece`（及 `last_piece - 1` 若存在）状态为 `2`（确保 MP4 `moov` / MKV `Cues` 可立即解析）；
     - 满足以上两点即返回 `streamable: true`，同时返回 `ready_ratio = ready_prefix_bytes / file_size`。
  4. **`/stream` 收到 `Range: bytes=start-end` 时的闸门处理**：
     - 在按 `256 KiB` 分块循环读取 `path` 输出前，计算本块覆盖的 `[p_start, p_end]`；
     - 检查 `pieceStates[p]` 是否全为 `2`：
       - **全为 `2`**：安全读盘并写入响应流；
       - **未全为 `2`，但目标处于“头部/尾部索引区”或“距当前连续前沿 `<= 3` 个 Piece”**：进入短轮询等待（每 `300ms` 刷新一次 `pieceStates`，最多等 `20s`，期间若客户端断开立即退出释放线程）；
       - **目标远超当前下载前沿（如用户盲拖到 70% 未下载区）**：不盲等、不吐脏字节，若尚未发响应头直接返回 `503 Service Unavailable`（带 `X-Ready-Bytes: <ready_prefix_bytes>`）；若已在流中遇到边界则干净结束当前 chunk 响应。
  5. **重要细节**：未下载完的文件不能走原 `local_file(..., size)` 的强 `st_size == size` 校验（稀疏文件或未预分配文件在下载中物理大小可能小于标称 `size`），流接口对下载中文件改为校验路径安全 + 文件存在 + `pieceStates == 2`（已校验分片保证真实落盘长度覆盖该偏移）。

#### 3. 客户端 `PlayerPage` 进度条轻增强（边下边播态）

- **位置**：[lib/features/player/presentation/player_page.dart](../lib/features/player/presentation/player_page.dart)
- **改动内容**（保持原控制台视觉不变，只做增量叠加）：
  - 当 `RemotePlaybackItem.isStreamingPartial == true` 时：
    - 每 3 秒轮询 `GET /magnet/jobs/<id>` 更新 `readyRatio`（`0.0 ~ 1.0`）；
    - 在现有进度条轨道下方叠一层浅蓝紫缓冲轨，直观标出「当前已下载可播区间」；
    - 用户拖动进度条超过 `readyRatio` 时，弹轻提示「该片段尚未下载完成，当前可播至 XX%」并自动吸附/回退至安全位置（或允许缓冲重试），避免无意义卡死；
    - 当 `state` 变为 `completed` 或该文件 `progress >= 1.0` 时自动停止轮询并解锁全段任意拖动。

---

## 四、功能 C：VPS 代理返回 Google Drive 空间配额与云库目录

### C.1 架构决策：全部走 VPS 返回，不在手机本地直连 Google

1. **关 VPN 可用**：手机直连 VPS 即可查询空间配额、浏览云库目录和串流播放，彻底免代理。
2. **零二次登录与凭据更安全**：复用 VPS 上已配好的 `rclone` `gdrive:` 凭据；OAuth Refresh Token 仅留在 VPS 本机，手机继续只持有一把 `Bearer token`。
3. **免改 Nginx 路由**：所有接口统一挂载在 `/magnet/drive/` 前缀下，直接命中 [server/install-magnet-https.sh](../server/install-magnet-https.sh#L57-L60) 既有的 `location ^~ /magnet/` 转发规则。

### C.2 云库目录范围与路径规划

- 在 `server/magnet_jobs.py` 启动参数中区分两个可配置路径（默认平滑兼容现网，不丢旧数据）：
  - `--drive`（现有参数，默认 `gdrive:LumiPlayer-Jobs`）：磁力离线任务上传目标根目录；
  - `--drive-library`（新增可选参数，默认与 `--drive` 相同；可按需配成专属云片库根目录如 `gdrive:Xplayer`，或全盘 `gdrive:`）：「视频 → 云库」的可浏览根目录。
- **消除 `<job_id>` 32 位乱码目录名**：
  - 现网离线任务保存在 `<drive>/<32位job_id>/<文件名>`。服务端在返回云库列表时，通过 SQLite `jobs` 表将 `<job_id>` 映射为人类可读的任务名 `job["title"]`（并在文件夹视图中归集展示到逻辑目录「磁力离线」下），同时保留真实远端路径供播放接口回源。

### C.3 该改哪里、改成什么样

#### 1. `server/magnet_jobs.py` — 新增三个 `/magnet/drive/*` 鉴权接口与缓存

- **位置**：`Drive` 类（第 358–387 行）与 `handler_for`（第 568–695 行）
- **接口 1：`GET /magnet/drive/about`**（查询 Google Drive 空间配额 + 连接态 + 云库概要）
  - 服务端调用 `rclone about gdrive: --json`，并聚合 SQLite `jobs` 中进行中的上传任务数（`active_uploads`）与缓存的云库视频统计。
  - **缓存规则**：内存缓存 `60–120s`；支持 `?refresh=1` 强制重查；每次有 Drive 上传任务完成时主动失效缓存。若 `rclone about` 临时超时但有旧缓存，返回旧缓存并标记 `stale: true`；若 OAuth 授权失效，返回 `connected: false` 与可操作提示（`请在 VPS 执行 rclone config reconnect gdrive:`）。
  - 返回 JSON 示例（`total_bytes` / `free_bytes` 在无限盘账号下可为 `null`，前端自动兼容）：
    ```json
    {
      "connected": true,
      "provider": "Google Drive",
      "total_bytes": 5497558138880,
      "used_bytes": 137438953472,
      "free_bytes": 5360119185408,
      "trashed_bytes": 0,
      "active_uploads": 1,
      "library_videos": 49,
      "library_bytes": 307627016192,
      "stale": false,
      "updated_at": 1796292000
    }
    ```

- **接口 2：`GET /magnet/drive/items`**（驱动「视频 → 云库」的最近上传 / 文件夹 / 全部视图）
  - 查询参数：
    - `view=recent`（默认）：递归扫描云库根目录下视频文件（`rclone lsjson <library_root> --recursive --files-only --fast-list`），过滤常见视频扩展名并按修改/完成时间倒序返回，直接驱动「最近上传」与「全部」。
    - `view=folders&path=<相对目录>`：按目录层级返回子目录（含目录内视频计数与总字节）及当前层视频文件（`path` 严格经 `PurePosixPath` 校验禁止 `..`、绝对路径和反斜杠，防路径穿越）。
    - `refresh=1`：跳过 `60s` 内存缓存强制向 Drive 重新列举。
  - 单条视频返回字段：`id`（Drive ID 或稳定路径哈希）、`name`（清晰显示名）、`path`（相对 `library_root` 路径）、`folder_label`（所属目录展示名，如 `磁力离线` / `4K 电影收藏`）、`size`、`mod_time`、`job_id`（若由磁力任务转存则关联，否则 `null`）、`stream_path`（可直接拼给 `/magnet/drive/stream`）。

- **接口 3：`GET / HEAD /magnet/drive/stream?path=<相对路径>`**（云库任意视频统一串流）
  - 对 `path` 做严格路径安全校验，鉴权后直接反代本机回环常驻的 `rclone serve http`（`127.0.0.1:8788`，若 `--drive-library` 独立配置则对应挂载该根目录），透传 `Range` / `HEAD` / `206 Partial Content` 与正确视频 `Content-Type`、`Content-Disposition: inline`。
  - 与阶段 2 的 `/magnet/jobs/<id>/files/<index>/stream` 共用同一套回环代理转发函数，不重复造轮子。

#### 2. `server/install-magnet-jobs.sh` — 对齐 `rclone serve http` 挂载根目录

- **位置**：[server/install-magnet-jobs.sh](../server/install-magnet-jobs.sh) 新增的 `lumiplayer-magnet-rclone.service`
- **改动内容**：确保 `rclone serve http` 挂载的根目录与 `magnet_jobs.py` 的 `--drive-library` 一致（若离线目录是其子目录，单个回环 `rclone serve http` 即可同时服务任务播放与全云库浏览播放）。

#### 3. 客户端：`MagnetApi` 与「视频 → 云库」界面接入

- **位置**：[lib/features/magnet/data/magnet_api.dart](../lib/features/magnet/data/magnet_api.dart) 与 [lib/features/library/presentation/local_page.dart](../lib/features/library/presentation/local_page.dart#L162-L268)（对照 UI 规格 [magnet-and-cloud-library-ui-spec.md](./magnet-and-cloud-library-ui-spec.md)）
- **`MagnetApi` 新增方法**：
  - `Future<MagnetJson> driveAbout({bool refresh = false})` → `GET /magnet/drive/about`
  - `Future<MagnetJson> driveItems({String view = 'recent', String path = '', bool refresh = false})` → `GET /magnet/drive/items?...`
  - `Uri driveStreamUrl(String relativePath)` → `/magnet/drive/stream?path=<encoded>`
- **`VideoPage._buildCloud`（[local_page.dart](../lib/features/library/presentation/local_page.dart#L162-L268)）改造**：
  - 未配置 VPS 服务器时：收敛为单张精简引导卡 + 蓝紫「去配置连接」按钮；
  - 已配置连接时：撤掉原宣传占位大卡片，改为：
    1. 顶部单行 **Google Drive 状态条**（消费 `driveAbout()` 展示 `used_bytes / total_bytes`、连接状态绿点，并在 `active_uploads > 0` 时展示蓝紫胶囊 `N 项上传中 ›`）；
    2. 下方筛选行（`最近上传` / `文件夹` / `全部` + 网格切换，消费 `driveItems()` + 下拉刷新传 `refresh: true`）；
    3. 点击任意云端视频卡片直接用 `driveStreamUrl(path)` + `authHeaders()` 打开现有 `PlayerPage` 播放控制台；
    4. 点击状态条右侧 `N 项上传中 ›` 弹出独立的「云端离线任务」抽屉（复用 `GET /magnet/jobs` 实时上传进度）。

---

## 五、全量文件改动对照表

| 模块 | 文件路径 | 所属阶段 | 改动摘要 |
| --- | --- | --- | --- |
| VPS 服务 | [server/magnet_jobs.py](../server/magnet_jobs.py) | 阶段 1 / 2 / 3 | ① `jobs` 表新增上传进度列 + `Drive.upload` 改 `Popen` JSON 实时上报与 MD5 分块 + 独立上传线程；② `downloading` 同步写 `files` + 新增 `/stream`（本地 / Drive 代理 / 活跃播放租约）+ 新增 `/magnet/drive/about`、`/magnet/drive/items`、`/magnet/drive/stream`（含 `rclone about` 空间缓存、目录列举与 `<job_id>` 标题映射）；③ qBittorrent 顺序下载、首尾优先、`/prepare-stream` 与 `pieceStates` 分片闸门 |
| VPS 部署 | [server/install-magnet-jobs.sh](../server/install-magnet-jobs.sh) | 阶段 2 | 新增并启用回环 `lumiplayer-magnet-rclone.service`（`127.0.0.1:8788`，挂载与 `--drive-library` 对齐的云库根目录） |
| VPS 代理 | [server/install-magnet-https.sh](../server/install-magnet-https.sh) | 阶段 2 | `/magnet/` 代理段补充 `proxy_read_timeout 300s` / `proxy_send_timeout 300s`（`/magnet/drive/*` 自动命中现有 `/magnet/` 前缀） |
| VPS 测试 | [server/test_magnet_cleanup.py](../server/test_magnet_cleanup.py)（及新增测试） | 阶段 1 / 2 / 3 | 覆盖 `rclone` JSON stats 解析、上传字段落库、`drive/about` 缓存与空配额兼容、路径穿越防护、活跃播放租约防误删、piece 偏移映射与闸门判定 |
| Android 桥 | [MagnetBridge.kt](../android/app/src/main/kotlin/com/example/myplayer/magnet/MagnetBridge.kt) | 阶段 2 | `status(key)` 补充返回已保存本地文件 `local_uri` |
| 磁力数据层 | [lib/features/magnet/data/magnet_api.dart](../lib/features/magnet/data/magnet_api.dart) | 阶段 2 / 3 | 新增 `job(id)`、`streamUrl(...)`、`prepareStream(...)`、`driveAbout(...)`、`driveItems(...)`、`driveStreamUrl(...)`、`authHeaders()` |
| 磁力 UI 层 | [lib/features/magnet/presentation/magnet_page.dart](../lib/features/magnet/presentation/magnet_page.dart) | 阶段 1 / 2 / 3 | ① 上传态展示实时百分比/字节/速率/ETA/子阶段；② 任务卡片点击进详情页看文件清单与播放按钮；③ 下载中展示「边下边播」入口（就绪可点、未就绪提示缓冲） |
| 视频云库页 | [lib/features/library/presentation/local_page.dart](../lib/features/library/presentation/local_page.dart)（及云库子组件） | 阶段 2 | 替换原 `_buildCloud` 宣传占位页为：单行 Google Drive 空间状态条 + 最近上传/文件夹/全部片单 + 按需弹出的云端离线任务抽屉，点击视频直接进 `PlayerPage` 播放 |
| 播放引擎层 | [playback_engine.dart](../lib/features/player/domain/playback_engine.dart) · [media_kit_engine.dart](../lib/features/player/data/media_kit_engine.dart) | 阶段 2 | `open()` 支持可选 `httpHeaders` 与 `openTimeout`，透传给 `Media(source, httpHeaders: ...)` |
| 播放会话与页 | [video_actions.dart](../lib/features/library/presentation/video_actions.dart) · [playback_session.dart](../lib/features/player/domain/playback_session.dart) · [player_page.dart](../lib/features/player/presentation/player_page.dart) | 阶段 2 / 3 | `PlayerArgs` 支持 `remoteItems`，复用完整 `PlayerPage` 控制台；阶段 3 叠加已下载缓冲轨与未下区间提示 |

---

## 六、分阶段测试与真机验收清单

### 阶段 1（上传实时进度）验收标准
- [ ] 提交一个 `> 500 MB` 的 Drive 磁力任务，进入上传阶段后 5 秒内界面不再停留在 `0/1`，而是实时刷新 `hashing → uploading（百分比 + 已传/总大小 + MB/s + 剩余时间）→ verifying → completed`。
- [ ] 上传进行中同时新提交另一条磁力链接做预览解析，能够在数秒内正常返回文件清单，不被上传线程卡住。
- [ ] `rclone` 异常中断重试时，无残留僵尸进程，任务按既有重试策略恢复并最终完成校验。

### 阶段 2（任务详情 + VPS 云盘空间/云库 + 已完成视频播放）验收标准
- [ ] 手机关闭 VPN 打开「视频 → 云库」，顶部状态条正确显示 Google Drive 连接态与真实空间占用（`已用 / 总容量` 或无上限账号的 `已用`）；下拉刷新带 `?refresh=1` 可刷新最新空间与新上传视频。
- [ ] 「视频 → 云库」的「最近上传」与「文件夹」视图正常展示云端视频（且不暴露 32 位十六进制 `<job_id>` 乱码目录名），点击视频直接进入现有 `PlayerPage` 播放且拖动进度条（Range 206）流畅。
- [ ] 若 VPS 上 `gdrive:` 授权失效，接口返回 `connected: false` 与明确恢复提示，云库页面平滑降级不崩溃。
- [ ] 点击磁力页任意任务卡片可打开详情，多文件任务能看清每个选中文件的纯名称、大小和单文件状态；非视频文件（如 `.srt`）不出现误导性播放入口。
- [ ] 「保存到手机」已完成的视频点击播放直接读本机文件起播；「转存到 Drive」已完成的视频在 VPS 本地已清理后仍可通过 VPS 转发秒开播放；正在播 VPS 本地副本时后台不会中途误删。

### 阶段 3（顺序边下边播）验收标准
- [ ] 对正在下载中的视频点击「边下边播」，VPS 自动开启顺序下载 + 首尾分片优先；首尾分片就绪后几秒内起播，无花屏、绿屏或错误退出。
- [ ] 已下载区间内前后拖动正常；拖动到未下载的远端位置时有明确提示，不导致客户端卡死或服务端吐空洞数据。
- [ ] 视频完整下完后进度条自动解锁全片拖动，后续自动转存 Drive 与清理逻辑不受影响。
