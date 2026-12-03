// -------------------------------------------------------------------------
// 功能：视频 → 云库
//
// 主要内容：
// - Google Drive 单行状态条与「N 项上传中」入口
// - 最近上传 / 文件夹 / 全部三种浏览方式，列表与网格切换
// - 云端离线任务抽屉与完整播放器串流
// -------------------------------------------------------------------------

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/ui_kit.dart';
import '../../magnet/data/magnet_api.dart';
import '../../magnet/presentation/magnet_connection_dialog.dart';
import '../../magnet/presentation/magnet_job_detail_sheet.dart';
import '../../magnet/presentation/magnet_progress.dart';
import '../../magnet/presentation/magnet_task_sheet.dart';
import 'video_actions.dart';

/// 云库视图；[active] 为 true 时才开始读连接与请求接口。
class CloudLibraryView extends StatefulWidget {
  const CloudLibraryView({super.key, required this.active});

  final bool active;

  @override
  State<CloudLibraryView> createState() => _CloudLibraryViewState();
}

class _CloudLibraryViewState extends State<CloudLibraryView> {
  MagnetConnection? _connection;
  MagnetApi? _api;
  bool _initialized = false;
  // 未激活时不要挂一个看不见却持续转圈的加载指示器，
  // 否则 IndexedStack 里的云库会一直调度帧，阻塞页面稳定。
  bool _loading = false;
  String? _error;
  MagnetJson? _about;
  List<_CloudItem> _items = <_CloudItem>[];
  List<_CloudFolder> _folders = <_CloudFolder>[];
  String _view = 'recent';
  String _path = '';
  bool _grid = false;

  @override
  void initState() {
    super.initState();
    if (widget.active) _init();
  }

  @override
  void didUpdateWidget(covariant CloudLibraryView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !_initialized) _init();
  }

  @override
  void dispose() {
    _api?.close();
    super.dispose();
  }

  Future<void> _init() async {
    _initialized = true;
    final MagnetConnection? connection = await MagnetConnection.read();
    if (!mounted) return;
    setState(() {
      _connection = connection;
      _api?.close();
      _api = connection == null ? null : MagnetApi(connection);
      _loading = connection != null;
    });
    if (connection != null) await _load();
  }

  Future<void> _connect() async {
    final MagnetConnection? connection = await showMagnetConnectionDialog(
      context,
      current: _connection,
    );
    if (connection == null || !mounted) return;
    await connection.save();
    if (!mounted) return;
    setState(() {
      _connection = connection;
      _api?.close();
      _api = MagnetApi(connection);
      _loading = true;
      _error = null;
    });
    await _load();
  }

  Future<void> _load({bool refresh = false}) async {
    final MagnetApi? api = _api;
    if (api == null) return;
    try {
      final MagnetJson about = await api.driveAbout(refresh: refresh);
      final MagnetJson items = await api.driveItems(
        view: _view,
        path: _path,
        refresh: refresh,
      );
      if (!mounted || api != _api) return;
      setState(() {
        _about = about;
        _items = _itemsOf(items);
        _folders = _foldersOf(items);
        _error = null;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _loading = false;
      });
    }
  }

  List<_CloudItem> _itemsOf(MagnetJson json) {
    final Object? raw = json['items'] ?? json['videos'];
    if (raw is! List) return <_CloudItem>[];
    return raw
        .whereType<Map<Object?, Object?>>()
        .map((Map<Object?, Object?> map) => _CloudItem.from(map))
        .where((_CloudItem item) => item.name.isNotEmpty)
        .toList();
  }

  List<_CloudFolder> _foldersOf(MagnetJson json) {
    final Object? raw = json['folders'];
    if (raw is! List) return <_CloudFolder>[];
    return raw
        .whereType<Map<Object?, Object?>>()
        .map((Map<Object?, Object?> map) => _CloudFolder.from(map))
        .where((_CloudFolder folder) => folder.name.isNotEmpty)
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.active && !_initialized) return const SizedBox.shrink();
    if (_loading) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (_connection == null) return _buildConnectState(context);
    if (_error != null && _about == null) return _buildErrorState(context);
    return Column(
      children: <Widget>[
        _buildStatusBar(context),
        _buildFilterBar(context),
        Expanded(child: _buildContent(context)),
      ],
    );
  }

  Widget _buildConnectState(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 28),
      children: <Widget>[
        Center(
          child: Container(
            width: 96,
            height: 96,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: <Color>[
                  AppColors.primary.withValues(alpha: 0.18),
                  AppColors.primary.withValues(alpha: 0.04),
                ],
              ),
            ),
            child: const Icon(
              Icons.cloud_queue_rounded,
              size: 42,
              color: AppColors.primary,
            ),
          ),
        ),
        const SizedBox(height: 18),
        Text(
          '连接云片库',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: context.textPrimary,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          '云库由 VPS 上的 Google Drive 提供，手机不保存 Google 凭据，也无需 VPN。',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 11.5,
            height: 1.6,
            color: context.textSecondary,
          ),
        ),
        const SizedBox(height: 20),
        Center(
          child: FilledButton(
            onPressed: _connect,
            style: FilledButton.styleFrom(
              minimumSize: const Size(180, 44),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: const Text('去设置连接'),
          ),
        ),
      ],
    );
  }

  Widget _buildErrorState(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 28),
      children: <Widget>[
        AppCard(
          padding: const EdgeInsets.fromLTRB(18, 20, 18, 20),
          child: Column(
            children: <Widget>[
              Icon(
                Icons.cloud_off_rounded,
                size: 38,
                color: context.textSecondary,
              ),
              const SizedBox(height: 12),
              Text(
                '云库接口暂时不可用',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: context.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _error ?? '',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.5,
                  color: context.textSecondary,
                ),
              ),
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  OutlinedButton(
                    onPressed: () => _load(refresh: true),
                    child: const Text('重试'),
                  ),
                  const SizedBox(width: 10),
                  TextButton(onPressed: _connect, child: const Text('检查服务器')),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildStatusBar(BuildContext context) {
    final MagnetJson? about = _about;
    final bool connected = about?['connected'] as bool? ?? true;
    final int active = (about?['active_uploads'] as num?)?.toInt() ?? 0;
    final int? total = (about?['total_bytes'] as num?)?.toInt();
    final int? used = (about?['used_bytes'] as num?)?.toInt();
    final int libraryVideos =
        (about?['library_videos'] as num?)?.toInt() ?? _items.length;
    final int libraryBytes =
        (about?['library_bytes'] as num?)?.toInt() ??
        _items.fold<int>(0, (int sum, _CloudItem item) => sum + item.size);
    final String subtitle = total != null && total > 0 && used != null
        ? '${formatBytes(used)} / ${formatBytes(total)}'
        : '已同步 $libraryVideos 个云端视频 · ${formatBytes(libraryBytes)}';

    return GestureDetector(
      onTap: () => _showTasks(context),
      child: Container(
        height: 52,
        margin: const EdgeInsets.fromLTRB(16, 2, 16, 10),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: context.cardColor,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: context.dividerColor, width: 0.8),
        ),
        child: Row(
          children: <Widget>[
            Icon(
              Icons.add_to_drive_rounded,
              size: 24,
              color: connected ? AppColors.primary : context.textSecondary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Text(
                        'Google Drive',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: context.textPrimary,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: connected
                              ? AppColors.success
                              : context.textSecondary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    connected ? subtitle : '云盘未连接，请在服务器检查 rclone 授权',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: context.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (active > 0)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: context.softPrimary,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Container(
                      width: 6,
                      height: 6,
                      decoration: const BoxDecoration(
                        color: AppColors.primary,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '$active 项上传中 ›',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: AppColors.primary,
                      ),
                    ),
                  ],
                ),
              )
            else
              Text(
                '已同步',
                style: TextStyle(fontSize: 11, color: context.textSecondary),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterBar(BuildContext context) {
    return SizedBox(
      height: 36,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: <Widget>[
            _filterPill('最近上传', 'recent'),
            const SizedBox(width: 8),
            _filterPill('文件夹', 'folders'),
            const SizedBox(width: 8),
            _filterPill('全部', 'all'),
            const Spacer(),
            GestureDetector(
              onTap: () => setState(() => _grid = !_grid),
              child: Icon(
                _grid ? Icons.view_list_rounded : Icons.grid_view_rounded,
                size: 20,
                color: context.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _filterPill(String label, String value) {
    final bool active = _view == value;
    return GestureDetector(
      onTap: () {
        if (_view == value) return;
        setState(() {
          _view = value;
          _path = '';
          _loading = true;
        });
        _load();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: active ? AppColors.primary : context.cardColor,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: active ? AppColors.primary : context.dividerColor,
            width: 0.8,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            color: active ? Colors.white : context.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _buildContent(BuildContext context) {
    if (_view == 'folders' && _path.isNotEmpty) {
      return Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 2, 16, 2),
            child: Row(
              children: <Widget>[
                IconButton(
                  onPressed: () {
                    setState(() {
                      _path = '';
                      _loading = true;
                    });
                    _load();
                  },
                  icon: Icon(
                    Icons.arrow_back_ios_new_rounded,
                    size: 16,
                    color: context.textPrimary,
                  ),
                ),
                Expanded(
                  child: Text(
                    _path == '@jobs' ? '磁力离线' : _path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: context.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(child: _buildBody(context)),
        ],
      );
    }
    return _buildBody(context);
  }

  Widget _buildBody(BuildContext context) {
    if (_error != null) {
      return Center(
        child: TextButton(
          onPressed: () => _load(refresh: true),
          child: const Text('加载失败，点此重试'),
        ),
      );
    }
    final bool foldersView = _view == 'folders';
    final bool empty = foldersView
        ? _folders.isEmpty && _items.isEmpty
        : _items.isEmpty;
    if (empty) {
      return EmptyState(
        icon: Icons.cloud_outlined,
        title: '云库里还没有视频',
        message: '把磁力任务保存到 Google Drive，完成后会自动出现在这里。',
        actionLabel: '添加磁力链接',
        onAction: _addMagnet,
      );
    }
    return RefreshIndicator(
      onRefresh: () => _load(refresh: true),
      color: AppColors.primary,
      child: foldersView
          ? ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: <Widget>[
                if (_folders.isNotEmpty)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(18),
                    child: Column(
                      children: <Widget>[
                        for (int i = 0; i < _folders.length; i++) ...<Widget>[
                          _buildFolderTile(context, _folders[i]),
                          if (i != _folders.length - 1)
                            Divider(
                              height: 1,
                              indent: 64,
                              color: context.dividerColor,
                            ),
                        ],
                      ],
                    ),
                  ),
                if (_folders.isNotEmpty && _items.isNotEmpty)
                  const SizedBox(height: 14),
                for (final _CloudItem item in _items) ...<Widget>[
                  _buildVideoCard(context, item),
                  const SizedBox(height: 10),
                ],
                const SizedBox(height: 6),
                Text(
                  '磁力保存到 Google Drive 的视频会自动归入「磁力离线」',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: context.textSecondary,
                  ),
                ),
              ],
            )
          : _grid
          ? GridView.builder(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 0.92,
              ),
              itemCount: _items.length,
              itemBuilder: (BuildContext context, int index) =>
                  _buildVideoCard(context, _items[index], grid: true),
            )
          : ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              itemCount: _items.length,
              itemBuilder: (BuildContext context, int index) => Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: _buildVideoCard(context, _items[index]),
              ),
            ),
    );
  }

  Widget _buildFolderTile(BuildContext context, _CloudFolder folder) {
    return Material(
      color: context.cardColor,
      child: InkWell(
        onTap: () {
          setState(() {
            _path = folder.path;
            _loading = true;
          });
          _load();
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
          child: Row(
            children: <Widget>[
              Container(
                width: 48,
                height: 48,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: context.softPrimary,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.folder_rounded,
                  size: 24,
                  color: AppColors.primary,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      folder.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: context.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${folder.count} 个视频 · ${formatBytes(folder.size)}',
                      style: TextStyle(
                        fontSize: 10.5,
                        color: context.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: context.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildVideoCard(
    BuildContext context,
    _CloudItem item, {
    bool grid = false,
  }) {
    final String? badge = _qualityBadge(item.name);
    final Widget cover = Stack(
      children: <Widget>[
        Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: <Color>[
                AppColors.primary.withValues(alpha: 0.22),
                AppColors.primary.withValues(alpha: 0.06),
              ],
            ),
          ),
          alignment: Alignment.center,
          child: const Icon(
            Icons.movie_creation_outlined,
            size: 26,
            color: AppColors.primary,
          ),
        ),
        Positioned(
          right: 6,
          bottom: 6,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              '云库',
              style: TextStyle(
                fontSize: 9,
                color: Colors.white.withValues(alpha: 0.9),
              ),
            ),
          ),
        ),
      ],
    );

    if (grid) {
      return AppCard(
        radius: 16,
        padding: const EdgeInsets.all(8),
        onTap: () => _play(item),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            AspectRatio(aspectRatio: 16 / 9, child: cover),
            const SizedBox(height: 7),
            Text(
              item.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: context.textPrimary,
              ),
            ),
            const Spacer(),
            Text(
              formatBytes(item.size),
              style: TextStyle(fontSize: 10, color: context.textSecondary),
            ),
          ],
        ),
      );
    }

    return AppCard(
      radius: 16,
      padding: const EdgeInsets.all(10),
      onTap: () => _play(item),
      child: Row(
        children: <Widget>[
          SizedBox(width: 112, height: 64, child: cover),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  item.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: context.textPrimary,
                  ),
                ),
                const SizedBox(height: 5),
                Row(
                  children: <Widget>[
                    if (badge != null) ...<Widget>[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: context.softPrimary,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          badge,
                          style: const TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.w700,
                            color: AppColors.primary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 5),
                    ],
                    Expanded(
                      child: Text(
                        '${formatBytes(item.size)} · ${_timeLabel(item.modTime)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10,
                          color: context.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: context.softPrimary,
              shape: BoxShape.circle,
            ),
            child: IconButton(
              padding: EdgeInsets.zero,
              onPressed: () => _play(item),
              icon: const Icon(
                Icons.play_arrow_rounded,
                size: 20,
                color: AppColors.primary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _play(_CloudItem item) async {
    final MagnetApi? api = _api;
    if (api == null) return;
    // 复用完整 PlayerPage 控制台：手势、倍速、字幕/音轨、锁屏与截图全部可用。
    openRemotePlayer(
      context,
      title: item.name,
      items: <RemotePlaybackItem>[
        RemotePlaybackItem(
          id: 'drive:${item.id}',
          title: item.name,
          url: api
              .driveStreamUrl(
                item.streamPath.isEmpty ? item.path : item.streamPath,
              )
              .toString(),
          httpHeaders: api.authHeaders(),
          sizeBytes: item.size,
        ),
      ],
    );
  }

  Future<void> _addMagnet() async {
    String? link;
    try {
      link = magnetIn((await Clipboard.getData(Clipboard.kTextPlain))?.text);
    } on Object {
      link = null;
    }
    if (!mounted) return;
    if (link == null) {
      showToast(context, '请先复制磁力链接，或到「发现 → 磁力」手动添加');
      return;
    }
    final MagnetJson? job = await showMagnetTaskSheet(context, magnet: link);
    if (job != null && mounted) {
      await _load(refresh: true);
      if (mounted) showToast(context, '已加入离线任务');
    }
  }

  Future<void> _showTasks(BuildContext context) async {
    final MagnetApi? api = _api;
    if (api == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext sheetContext) => FractionallySizedBox(
        heightFactor: 0.68,
        child: Container(
          decoration: BoxDecoration(
            color: sheetContext.cardColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          clipBehavior: Clip.antiAlias,
          child: _CloudTasksSheet(api: api),
        ),
      ),
    );
    if (mounted) await _load(refresh: true);
  }

  String? _qualityBadge(String name) {
    final String lower = name.toLowerCase();
    if (lower.contains('2160p') || lower.contains('4k')) return '4K';
    if (lower.contains('hdr')) return 'HDR';
    if (lower.contains('1080p')) return '1080P';
    if (lower.contains('720p')) return '720P';
    return null;
  }

  String _timeLabel(DateTime time) {
    final DateTime local = time.toLocal();
    final DateTime now = DateTime.now();
    final Duration diff = now.difference(local);
    if (diff.inMinutes < 1) return '刚刚上传';
    if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
    if (diff.inDays < 1) return '今天';
    if (diff.inDays < 2) return '昨天';
    return '${local.month}-${local.day}';
  }
}

class _CloudItem {
  const _CloudItem({
    required this.id,
    required this.name,
    required this.path,
    required this.streamPath,
    required this.size,
    required this.modTime,
    this.folderLabel,
  });

  final String id;
  final String name;
  final String path;
  final String streamPath;
  final int size;
  final DateTime modTime;
  final String? folderLabel;

  factory _CloudItem.from(Map<Object?, Object?> map) {
    final String path = (map['path'] as String? ?? '').trim();
    return _CloudItem(
      id: map['id'] as String? ?? path,
      name: map['name'] as String? ?? path.split('/').last,
      path: path,
      streamPath: map['stream_path'] as String? ?? '',
      size: (map['size'] as num?)?.toInt() ?? 0,
      modTime: _parseTime(map['mod_time']),
      folderLabel: map['folder_label'] as String?,
    );
  }

  static DateTime _parseTime(Object? value) {
    if (value is num) {
      final int raw = value.toInt();
      return DateTime.fromMillisecondsSinceEpoch(
        raw > 100000000000 ? raw : raw * 1000,
      );
    }
    return DateTime.tryParse('$value') ?? DateTime.now();
  }
}

class _CloudFolder {
  const _CloudFolder({
    required this.name,
    required this.path,
    required this.count,
    required this.size,
  });

  final String name;
  final String path;
  final int count;
  final int size;

  factory _CloudFolder.from(Map<Object?, Object?> map) => _CloudFolder(
    name: map['name'] as String? ?? '',
    path: map['path'] as String? ?? '',
    count: (map['count'] as num?)?.toInt() ?? 0,
    size: (map['size'] as num?)?.toInt() ?? 0,
  );
}

class _CloudTasksSheet extends StatefulWidget {
  const _CloudTasksSheet({required this.api});

  final MagnetApi api;

  @override
  State<_CloudTasksSheet> createState() => _CloudTasksSheetState();
}

class _CloudTasksSheetState extends State<_CloudTasksSheet> {
  bool _loading = true;
  String? _error;
  List<MagnetJson> _jobs = <MagnetJson>[];
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    // 抽屉打开期间持续刷新，上传百分比/速率与任务列表保持实时。
    _timer = Timer.periodic(const Duration(seconds: 2), (_) {
      unawaited(_load(silent: true));
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    try {
      final List<MagnetJson> jobs = await widget.api.jobs();
      if (!mounted) return;
      setState(() {
        _jobs = jobs;
        _error = null;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      if (silent) return;
      setState(() {
        _error = error.toString();
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final List<MagnetJson> active = _jobs
        .where(
          (MagnetJson job) => const <String>{
            'queued',
            'downloading',
            'uploading',
          }.contains(job['state']),
        )
        .toList();
    final List<MagnetJson> done = _jobs
        .where(
          (MagnetJson job) =>
              job['state'] == 'completed' && job['destination'] == 'drive',
        )
        .take(6)
        .toList();

    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 10, 4),
          child: Column(
            children: <Widget>[
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: context.dividerColor,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '云端离线任务',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: context.textPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(
                      Icons.close_rounded,
                      size: 20,
                      color: context.textSecondary,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: _loading
              ? const Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : _error != null
              ? Center(
                  child: TextButton(
                    onPressed: _load,
                    child: const Text('加载失败，点此重试'),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                  children: <Widget>[
                    if (active.isNotEmpty) ...<Widget>[
                      _sectionTitle(context, '进行中 (${active.length})'),
                      for (final MagnetJson job in active) ...<Widget>[
                        _jobCard(context, job, active: true),
                        const SizedBox(height: 8),
                      ],
                    ],
                    if (done.isNotEmpty) ...<Widget>[
                      _sectionTitle(context, '近期已完成'),
                      for (final MagnetJson job in done) ...<Widget>[
                        _jobCard(context, job, active: false),
                        const SizedBox(height: 8),
                      ],
                    ],
                    if (active.isEmpty && done.isEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 30),
                        child: Text(
                          '还没有云端离线任务',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12,
                            color: context.textSecondary,
                          ),
                        ),
                      ),
                  ],
                ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () {
                  Navigator.pop(context);
                  showToast(context, '请到「发现 → 磁力」粘贴新链接或管理服务器');
                },
                style: FilledButton.styleFrom(
                  backgroundColor: context.softPrimary,
                  foregroundColor: AppColors.primary,
                  elevation: 0,
                ),
                child: const Text('去磁力页添加新链接'),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _sectionTitle(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.only(top: 8, bottom: 6),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 11.5,
        fontWeight: FontWeight.w600,
        color: context.textSecondary,
      ),
    ),
  );

  Widget _jobCard(
    BuildContext context,
    MagnetJson job, {
    required bool active,
  }) {
    final String state = job['state'] as String? ?? '';
    final double progress = magnetProgress(job);
    final String? uploadLabel = magnetUploadLabel(job);
    final String label =
        uploadLabel ??
        switch (state) {
          'downloading' => 'VPS 下载中 · ${(progress * 100).round()}%',
          'queued' => '排队中',
          'failed' => '任务失败',
          'completed' =>
            '已存入云库 · ${formatBytes((job['total_bytes'] as num?)?.toInt() ?? 0)}',
          _ => state,
        };

    return AppCard(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      radius: 14,
      onTap: () => showMagnetJobDetailSheet(context, api: widget.api, job: job),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: context.softPrimary,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(
                  active
                      ? Icons.cloud_upload_outlined
                      : Icons.check_circle_outline_rounded,
                  size: 18,
                  color: active ? AppColors.primary : AppColors.success,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  job['title'] as String? ?? '磁力任务',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: context.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            label,
            style: TextStyle(fontSize: 10.5, color: context.textSecondary),
          ),
          if (active) ...<Widget>[
            const SizedBox(height: 7),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: progress.clamp(0.0, 1.0),
                minHeight: 4,
                backgroundColor: context.dividerColor,
                color: AppColors.primary,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
