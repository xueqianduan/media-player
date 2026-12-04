# LumiPlayer VPS 磁力任务服务

使用 Python 3.11+、qBittorrent-nox 4.6 和已有的 rclone `gdrive:`。Ubuntu 上可为新任务启用 `python3-libtorrent`，支持按播放请求优先下载分片。服务在 VPS 上接收磁力链接，把任务写入 SQLite，后台下载并把文件逐一转存到 `gdrive:LumiPlayer-Jobs/<job_id>/`。Drive 返回的文件大小和 MD5 与本地文件一致后，任务才会显示 `completed`。

## 安装

将 `magnet_jobs.py`、`magnet_libtorrent.py`、`magnet_drive_cache.py` 和 LF 换行的 `install-magnet-jobs.sh` 放到 VPS 上的同一目录。用拥有 `gdrive:` 配置的普通用户运行以下命令。

```bash
bash install-magnet-jobs.sh
```

在 Ubuntu 安装 `python3-libtorrent` 后，运行 `bash install-magnet-jobs.sh --libtorrent` 为新资源启用 libtorrent。资源使用的下载引擎随任务记录保存。再次用无参数命令安装，只会将之后的新资源切回 qBittorrent，已有 libtorrent 任务仍需要这个 Python 包。

qBittorrent 管理接口、任务 API 和 Drive 回源分别监听本机 `8081`、`8787` 和 `8788`。systemd 用户服务在退出 SSH 后继续运行。下载文件、SQLite 数据库、libtorrent 断点和 API 令牌位于 `~/.local/share/lumiplayer-magnet/`。

Drive 播放会预读约 24 MiB，并把已读取的数据存到 `drive-stream-cache/`。缓存以 2 MiB 块滚动淘汰，上限 1024 MiB，服务重启时清空。

## 提交与查询

在 VPS 终端读取令牌，然后通过 API 提交公开测试磁力。

```bash
token=$(cat ~/.local/share/lumiplayer-magnet/api-token)
curl --fail-with-body -sS http://127.0.0.1:8787/magnet/jobs \
  -H "Authorization: Bearer $token" -H 'Content-Type: application/json' \
  --data '{"magnet":"magnet:?xt=urn:btih:08ada5a7a6183aae1e09d831df6748d566095a10&dn=Sintel&tr=udp%3A%2F%2Ftracker.opentrackr.org%3A1337"}'
```

响应中的 `id` 是任务号。同一 BitTorrent v1 info hash 返回已有任务。若可重试的错误已耗尽自动尝试，再提交同一磁力可从失败阶段继续。把 `<job_id>` 换成实际任务号，查询状态。

```bash
curl --fail-with-body -sS 'http://127.0.0.1:8787/magnet/jobs/<job_id>' \
  -H "Authorization: Bearer $token"
```

状态依次为 `queued`、`downloading`、`uploading`、`completed`。响应包含下载进度比例、上传完成的文件数、校验值和 Drive 路径。时间字段为 Unix 时间戳。后端调用失败时会重试，耗尽尝试后用 `failed`、`error_stage` 和 `error` 显示失败环节。

Drive 任务在文件大小和 MD5 全部核对通过后，先写入完成记录，再排队清理本地副本。清理只移除本任务已校验的下载文件，同时保留 Drive 文件及任务记录。若同一资源还有解析、未完成任务或手机任务引用，后台将延后清理。升级前的已完成任务按原记录保留。

提交后可以退出 SSH。重新登录时重新读取令牌，再按任务号查询结果。用下面的命令查看服务日志。

```bash
journalctl --user -u lumiplayer-magnet.service --no-pager -n 30
```

Google OAuth 继续使用该 Linux 用户已有的 rclone 凭据。若 Google 撤销授权或授权到期，用 `rclone config reconnect gdrive:` 更新。

## LumiPlayer 接入

App 的「发现 → 磁力」可以使用已经开通的 HTTPS 地址 `https://66.245.221.244`。首次在服务器设置中填入该 Linux 用户的 `~/.local/share/lumiplayer-magnet/api-token` 文件内容。令牌由 App 存在安全存储中。

`POST /magnet/previews` 提交磁力进行元数据解析。用 `GET /magnet/previews/<id>` 查询文件清单，拿到文件索引后，通过 `POST /magnet/jobs` 提交 `preview_id`、`file_indexes` 和 `destination`。`destination` 可以是 `drive` 或 `phone`。App 重新打开磁力页后，从 `GET /magnet/jobs` 恢复最近任务。

保存到手机时，由 VPS 下载选中的文件。资源就绪后，App 通过有认证的 `/magnet/jobs/<id>/files/<index>` 启动 Android 系统下载，文件保存到「下载/LumiPlayer」。服务端提供字节范围请求。保存到 Drive 时，VPS 转存选中的文件并核对 MD5。

公网 HTTPS 由 Nginx 转发到本机任务 API。`install-magnet-https.sh prepare <公网 IPv4>` 签发证书并启用续签定时器，`cutover` 将已验证的临时 SSH 监听切换为 HTTPS。日常管理可用 Vultr 网页控制台，证书定时器为 `lumiplayer-cert-renew.timer`。
