# LumiPlayer 磁力功能从手机到 VPS 的实现与部署

这套设计让 LumiPlayer 负责识别链接、选文件和查看任务，VPS 负责下载和保存。手机只需能通过 HTTPS 访问 VPS。提交后可以退出 App，服务器会继续处理，回到磁力页时 App 会重新查询服务器上的任务。

文档以 **LumiPlayer 2.1.0 ARM64** 对应的当前工作区实现和大阪 VPS 的部署记录为准。源码链接指向项目中的原文件。图的源码证据使用本次工作区快照，涵盖仍有本地改动的 Flutter、Android 和服务端文件。

## 一、整体流程和设计原因

搭建时，电脑绕过代理直连 Google Drive API 超时。随后大阪 VPS 能访问 Drive API，并成功上传文件，手机流量关闭 VPN 后也能访问 VPS 的 HTTPS 端口。这些结果决定了访问路径：手机连 VPS，VPS 再连 Drive。

从 [① 公网访问与运行拓扑](../.archify/architecture-magnet-implementation-20261203-163949/topology.html) 可以看到手机、VPS、qBittorrent 和 Google Drive 的职责。

| 设计 | 原因和效果 |
| --- | --- |
| 由 VPS 执行 BT 下载 | qBittorrent 与任务服务都运行在 VPS。SSH 只用于维护，手机和电脑退出后，VPS 仍能完成下载和上传。 |
| 先解析资源，再创建下载任务 | 磁力本身主要提供种子的标识。VPS 先让 qBittorrent 获取元数据，App 拿到文件名和大小后再让用户挑选。实测新磁力在预览就绪时下载的文件数据为 0 字节。 |
| 任务写入 SQLite，App 通过 GET 查询 | 网络请求先返回任务号，后台慢慢执行。服务保存预览、任务、进度和文件结果，App 重新打开时可恢复列表。 |
| 手机和 Drive 使用不同的保存路径 | 选择手机时，VPS 先备好文件，再由 Android 取回。选择 Drive 时，VPS 直接上传到已授权账号，并在服务器端核对文件完整性。 |
| 公网入口使用可信 HTTPS | 手机需要发送磁力和访问令牌。Nginx 在公网 `443` 接收 HTTPS，证书覆盖实际公网 IP，任务 API 和 qBittorrent 则使用 VPS 内部端口。 |

## 二、客户端是怎么写的

1. **接收磁力。** Android 注册了 `magnet:` 链接和文本分享入口。`MainActivity` 把启动或重新打开时收到的 Intent 交给 `MagnetBridge`，再通过 MethodChannel 通知 Flutter。App 进入前台时，`HomeShell` 也会在磁力入口开启的情况下检查剪贴板，识别到链接后打开磁力任务页，并对已处理过的剪贴板磁力去重。 [Android 入口](../android/app/src/main/AndroidManifest.xml) · [MainActivity](../android/app/src/main/kotlin/com/example/myplayer/MainActivity.kt) · [Flutter 启动与剪贴板处理](../lib/features/shell/presentation/home_shell.dart)
2. **提交和展示。** `MagnetPage` 的文件预览弹窗先发起解析，再约每 2 秒查询一次。资源可用后显示文件名和大小，优先勾选视频，并提供「仅视频」「全选」和保存位置选项。提交后，磁力页在前台约每 3 秒刷新任务列表。 [磁力任务页](../lib/features/magnet/presentation/magnet_page.dart)
3. **建立连接。** `MagnetConnection` 接收 HTTPS 地址和访问令牌，并从安全存储恢复。`MagnetApi` 用 Dart `HttpClient` 请求，在业务请求头里带上 Bearer 令牌，读回 JSON，并处理未授权、连接或证书校验失败。 [App API 客户端](../lib/features/magnet/data/magnet_api.dart)
4. **保存到手机。** App 记录由本机提交的手机保存任务。前台刷新看到这类任务已在 VPS 下载完成时，App 把文件地址和认证交给 Android `DownloadManager`，手机保存进「下载 / LumiPlayer」。App 读取系统下载进度，系统完成写入后才显示「已保存到手机」。如果 VPS 下载时 App 已退出，重开磁力页即可触发这一步。 [Android 磁力桥接与系统下载](../android/app/src/main/kotlin/com/example/myplayer/magnet/MagnetBridge.kt)

## 三、服务端是怎么写的

服务端运行一个 Python 进程，HTTP 请求由 `ThreadingHTTPServer` 处理，后台 `Worker` 线程循环扫描 SQLite 中待处理的预览和任务。服务可先确认受理，把耗时的下载和上传留给后台。SQLite 记录预览、下载阶段、上传文件数、远端结果和错误。 [API、存储和后台任务源码](../server/magnet_jobs.py)

- **解析。** 服务从磁力取出 BitTorrent v1 info hash，相同资源可以复用预览和本地缓存。后台通过 qBittorrent 本机 Web API 添加种子，首次解析设置 `MetadataReceived` 停止条件，获取文件索引、名称和大小后写入预览结果。
- **下载。** 创建任务时验证文件索引属于已就绪的预览。资源哈希、保存目标和排序后的文件索引构成去重键。后台改变文件优先级并恢复下载，按所选文件的大小和完成比例计算总进度。所选文件全部下载后，检查它们位于预期的资源目录，而且实际大小与清单一致。
- **保存。** 选择 Drive 时，Worker 转入上传阶段，逐文件调用 rclone，并读取远端元数据核对大小和 MD5，全部通过后写入完成状态。选择手机时，服务端 `completed` 表示文件已在 VPS 就绪，手机端另有正在保存和保存完成状态。
- **失败与续做。** 暂时性的 qBittorrent 或 rclone 调用失败会按 5、15、60 秒退避重试。耗尽后任务记录失败阶段和原因。再次提交同一组可重试的任务参数，可从原阶段继续，并复用已经完成的下载。

[② 下载完成后如何保存到手机或 Drive](../.archify/architecture-magnet-implementation-20261203-163949/save-paths.html) 展示了两个目标各自如何判定完成。

## 四、POST 和 GET 的接口设计

[③ 从解析到提交再到查进度的接口时序](../.archify/architecture-magnet-implementation-20261203-163949/http-requests.html) 展示了请求、响应和后台处理之间的先后关系。

**POST 用来提交处理请求。** 页面提交后，先得到已经写入服务器记录的 ID。HTTP `202` 表示请求已受理，App 后续用 GET 读取进度。

| HTTP 方法和路径 | 调用时机 | 请求与返回 |
| --- | --- | --- |
| `POST /magnet/previews` | 用户粘贴或打开磁力 | 传 `magnet`。返回 `202` 和预览 ID、状态。 |
| `GET /magnet/previews/{id}` | 文件选择弹窗等待解析 | 按预览 ID 返回 `resolving`、`ready` 或 `failed`。就绪时 `files` 中有文件的 `index`、`name`、`size`。 |
| `POST /magnet/jobs` | 用户确认文件和目标 | 传 `preview_id`、`file_indexes`、`destination`。目标为 `phone` 或 `drive`。返回 `202` 和任务 ID。 |
| `GET /magnet/jobs` | App 打开磁力页或刷新 | 返回最近 100 个任务。App 目前用这条接口恢复列表和进度。 |
| `GET /magnet/jobs/{id}` | 单查任务或排查问题 | 返回单条任务，包含状态、下载进度、已上传文件数和文件结果。 |
| `GET /magnet/jobs/{id}/files/{index}` | Android 保存 VPS 上已就绪的文件 | 返回选中文件的字节。整文件返回 `200`，合法的 `Range` 请求返回 `206`，无效范围返回 `416`。 |
| `GET /healthz` | 检查入口与 API 是否存活 | 返回 `200`。健康检查可以直接访问，业务接口要求 Bearer 令牌。 |

业务请求使用 HTTPS。令牌无效时返回 `401`，输入参数不合法时返回 `400`，指定任务或文件不可用时返回 `404`。服务端同时保留了早期直接传 `magnet` 创建 Drive 整种任务的方式，App 用的是先预览、再选文件提交的流程。 [App 请求构造](../lib/features/magnet/data/magnet_api.dart) · [服务端路由与响应](../server/magnet_jobs.py)

## 五、部署和公网接入

[④ VPS 部署和公网 HTTPS 切换](../.archify/architecture-magnet-implementation-20261203-163949/deployment.html) 展示了从上传代码到实际对外提供 HTTPS 的步骤。

1. **把代码传到 VPS。** 本次先从 Windows 用已有的 SSH 密钥连接大阪 VPS，再用 SCP 将 Python 服务端和安装脚本上传到 VPS 上的暂存目录。安装脚本把程序放入 `~/.local/share/lumiplayer-magnet`。升级已有实例时，先备份 SQLite，再由服务启动时迁移旧任务表。 [后台服务安装脚本](../server/install-magnet-jobs.sh)
2. **让任务脱离登录会话。** 安装脚本为 `linuxuser` 注册 `lumiplayer-magnet.service` 和 `lumiplayer-magnet-qbt.service`，并启用 systemd 的 linger。Python API 在 `127.0.0.1:8787`，qBittorrent Web API 在 `127.0.0.1:8081`。Google OAuth 由同一个 Linux 用户的 rclone 配置持有。 [安装和运行说明](../server/README.md)
3. **配置证书和公网入口。** VPS 的公网 IPv4 是 `66.245.221.244`。Certbot 经 `80` 端口上的 HTTP-01 验证申请可信 IP 证书。Nginx 在 `443` 终止 TLS，将 `/healthz` 和 `/magnet/` 转发到本机 API。systemd 每天两次检查续签，证书更新后重载 Nginx。 [HTTPS 安装脚本](../server/install-magnet-https.sh) · [Let’s Encrypt IP 证书说明](https://letsencrypt.org/2026/01/15/6day-and-ip-general-availability)
4. **切换 443 并保留管理入口。** 为绕开本地 SSH `22` 超时，搭建时曾临时在 `443` 跑 SSH。证书和 Nginx 配置就绪后，切换脚本先核对监听 PID，再释放 `443` 并让 Nginx 接手。如果 HTTPS 检查失败，脚本回滚 HTTPS 配置并恢复临时 SSH。切换后可通过 Vultr 网页控制台管理 VPS。 [切换与回滚实现](../server/install-magnet-https.sh)
5. **安装 App 并开始访问。** [ARM64 APK](../output/LumiPlayer-v2.1.0-arm64.apk) 安装到 Android 后，在「发现 → 磁力 → 服务器设置」用预填的 HTTPS 地址保存访问令牌。App 访问公网 IP，Nginx 将请求交给 VPS 内的 Python API，后台已经完成的任务可以在 App 内重新查询。

## 六、实测范围

- **后台任务。** 已确认通过 API 提交任务、查询进度、退出提交用的 SSH 会话后由 VPS 继续执行。Drive 下载转存验收中，11 个文件的 MD5 与 VPS 上一致。
- **选择和保存接口。** 已用未缓存的公开磁力实测预览，获得文件清单时实际文件下载量为 0。也实测从同一资源选一个文件走手机和 Drive 两个保存目标，分别核对了完整响应、Range 和 Drive 校验结果。
- **公网。** 可信 IP 证书和续签演练已通过。本次复查通过公网拿到健康检查 `200` 和无令牌任务请求 `401`。手机流量已测到 VPS 的 HTTPS 端口，关闭 VPN 用 APK 提交、退出、重开并完成本机保存，由手机使用者做最后验收。

日常上传使用 VPS 上的 Google OAuth 授权。若 Google 项目面向外部用户且仍在「测试」发布状态，Drive 权限的刷新令牌会在 7 天后过期，需要重新授权。 [Google OAuth 刷新令牌说明](https://developers.google.com/identity/protocols/oauth2#expiration)
