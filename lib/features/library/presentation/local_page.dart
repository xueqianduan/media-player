// -------------------------------------------------------------------------
// 功能：视频首页（本机 / 云库）
//
// 主要内容：
// - 继续观看续播卡
// - 全部 / 收藏 / 分类片单 / 历史 四个快捷入口
// - 带封面的文件夹目录、权限与扫描状态
// - 云库（Google Drive 5 TB）预留位
// -------------------------------------------------------------------------

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/providers.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/ui_kit.dart';
import '../../settings/application/settings_controller.dart';
import '../application/library_controller.dart';
import '../domain/models.dart';
import 'import_action.dart';
import 'video_actions.dart';
import 'widgets/media_selection.dart';

/// 视频页：本机与云库两个分区。
class VideoPage extends ConsumerStatefulWidget {
  const VideoPage({super.key});

  @override
  ConsumerState<VideoPage> createState() => _VideoPageState();
}

class _VideoPageState extends ConsumerState<VideoPage> {
  int _section = 0;

  @override
  Widget build(BuildContext context) {
    final LibraryState state = ref.watch(libraryControllerProvider);
    final SettingsController settings = ref.read(
      settingsControllerProvider.notifier,
    );

    return SafeArea(
      bottom: false,
      child: Column(
        children: <Widget>[
          PageHeader(
            title: '视频',
            actions: <Widget>[
              MediaPageActions(
                onSearch: () => context.push('/search'),
                onSort: () async {
                  final SortOption? option = await showSortSheet(
                    context,
                    ref.read(settingsControllerProvider).sortOption,
                  );
                  if (option != null) settings.setSortOption(option);
                },
                showViewToggle: false,
                showMore: true,
                onMore: () => _showMoreActions(context, ref),
              ),
            ],
          ),
          _VideoSectionSwitch(
            section: _section,
            onChanged: (int value) => setState(() => _section = value),
          ),
          Expanded(
            child: IndexedStack(
              index: _section,
              children: <Widget>[
                RefreshIndicator(
                  onRefresh: () =>
                      ref.read(libraryControllerProvider.notifier).scan(),
                  color: AppColors.primary,
                  child: _buildLocal(context, state),
                ),
                _buildCloud(context),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLocal(BuildContext context, LibraryState state) {
    final List<SourceFolder> folders = state.visibleFolders;
    final ({MediaItem item, PlaybackProgress progress})? resume =
        _continueWatching(state);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: <Widget>[
        if (resume != null) ...<Widget>[
          _ContinueWatchingCard(item: resume.item, progress: resume.progress),
          const SizedBox(height: 12),
        ],
        _QuickActions(state: state),
        if (state.isScanning) ...<Widget>[
          const SizedBox(height: 12),
          _ScanningBanner(state: state),
        ],
        if (!state.permission.canRead &&
            state.permission != MediaPermission.unsupported) ...<Widget>[
          const SizedBox(height: 12),
          _PermissionBanner(
            permission: state.permission,
            message: state.scanMessage,
          ),
        ],
        if (state.scanMessage != null &&
            !state.isScanning &&
            state.permission.canRead) ...<Widget>[
          const SizedBox(height: 10),
          Text(
            state.scanMessage!,
            style: TextStyle(fontSize: 11.5, color: context.textSecondary),
          ),
        ],
        const SizedBox(height: 16),
        if (folders.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 24),
            child: EmptyState(
              icon: Icons.video_library_outlined,
              title: state.isScanning ? '正在扫描视频…' : '还没有找到视频',
              message: state.permission == MediaPermission.unsupported
                  ? '当前平台无法自动扫描系统相册，可以从文件中导入视频。'
                  : '授权访问相册后即可自动建立文件夹列表，也可以手动导入视频。',
              actionLabel: '导入视频',
              onAction: () => _importVideos(context, ref),
            ),
          )
        else
          ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: Column(
              children: <Widget>[
                for (int i = 0; i < folders.length; i++) ...<Widget>[
                  _FolderTile(
                    folder: folders[i],
                    cover: _firstItemOf(state, folders[i].id),
                    subtitle:
                        '${folders[i].itemCount} 个视频 · ${formatBytes(folders[i].totalSize)}',
                    dateLabel: _latestDate(state, folders[i].id),
                    onTap: () => context.push('/folder/${folders[i].id}'),
                  ),
                  if (i != folders.length - 1)
                    Divider(height: 1, indent: 68, color: context.dividerColor),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildCloud(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
      children: <Widget>[
        Container(
          padding: const EdgeInsets.fromLTRB(18, 20, 18, 20),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: <Color>[
                AppColors.primary.withValues(alpha: 0.18),
                AppColors.primary.withValues(alpha: 0.06),
              ],
            ),
            border: Border.all(
              color: AppColors.primary.withValues(alpha: 0.16),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  const Icon(
                    Icons.cloud_queue_rounded,
                    size: 26,
                    color: AppColors.primary,
                  ),
                  const SizedBox(width: 10),
                  Text(
                    '5 TB 云片库',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: context.textPrimary,
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: context.cardColor,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '未连接',
                      style: TextStyle(
                        fontSize: 10,
                        color: context.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                '预留 Google Drive 接入位：接入后可直接浏览云端片库并串流播放，'
                '本地索引与播放进度保持独立。',
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.6,
                  color: context.textSecondary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        AppCard(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
          child: Column(
            children: <Widget>[
              _CloudFeature(
                icon: Icons.play_circle_outline_rounded,
                title: '云端直连播放',
                subtitle: '不下载也能起播，按需缓存',
              ),
              Divider(height: 1, color: context.dividerColor),
              _CloudFeature(
                icon: Icons.devices_rounded,
                title: '多端同步',
                subtitle: '手机、平板共用一份观看进度',
              ),
              Divider(height: 1, color: context.dividerColor),
              _CloudFeature(
                icon: Icons.download_for_offline_outlined,
                title: '离线缓存',
                subtitle: '常用片单提前下载到本机',
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Center(
          child: Text(
            '云库将在后续版本开放，当前不影响本机使用。',
            style: TextStyle(fontSize: 10.5, color: context.textSecondary),
          ),
        ),
      ],
    );
  }

  ({MediaItem item, PlaybackProgress progress})? _continueWatching(
    LibraryState state,
  ) {
    PlaybackProgress? latest;
    MediaItem? item;
    for (final PlaybackProgress progress in state.progress.values) {
      if (progress.completed) continue;
      if (progress.positionMs < PlaybackProgress.resumeThresholdMs) continue;
      final MediaItem? candidate = state.itemById(progress.mediaId);
      if (candidate == null) continue;
      if (latest == null ||
          progress.lastPlayedAt.isAfter(latest.lastPlayedAt)) {
        latest = progress;
        item = candidate;
      }
    }
    if (latest == null || item == null) return null;
    return (item: item, progress: latest);
  }

  MediaItem? _firstItemOf(LibraryState state, String folderId) {
    for (final MediaItem item in state.mediaInFolder(folderId)) {
      return item;
    }
    return null;
  }

  String? _latestDate(LibraryState state, String folderId) {
    DateTime? latest;
    for (final MediaItem item in state.mediaInFolder(folderId)) {
      final DateTime value = item.modifiedAt ?? item.createdAt;
      if (latest == null || value.isAfter(latest)) latest = value;
    }
    return latest == null ? null : formatDateTime(latest);
  }

  Future<void> _importVideos(BuildContext context, WidgetRef ref) =>
      importVideosWithFeedback(context, ref);

  Future<void> _showMoreActions(BuildContext context, WidgetRef ref) async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const SheetHeader(title: '更多操作'),
              SheetActionTile(
                icon: Icons.refresh_rounded,
                label: '重新扫描视频',
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  ref.read(libraryControllerProvider.notifier).scan();
                },
              ),
              SheetActionTile(
                icon: Icons.file_download_outlined,
                label: '导入视频文件',
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _importVideos(context, ref);
                },
              ),
              SheetActionTile(
                icon: Icons.visibility_off_outlined,
                label: '隐藏文件夹管理',
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  context.push('/hidden-folders');
                },
              ),
              SheetActionTile(
                icon: Icons.perm_media_outlined,
                label: '媒体扫描管理',
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  context.push('/settings/media');
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }
}

/// 本机 / 云库分段。
class _VideoSectionSwitch extends StatelessWidget {
  const _VideoSectionSwitch({required this.section, required this.onChanged});

  final int section;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
      child: Container(
        height: 38,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: context.cardColor,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(color: context.dividerColor, width: 0.8),
        ),
        child: Row(
          children: <Widget>[
            _SectionButton(
              label: '本机',
              icon: Icons.smartphone_rounded,
              selected: section == 0,
              onTap: () => onChanged(0),
            ),
            _SectionButton(
              label: '云库',
              icon: Icons.cloud_outlined,
              selected: section == 1,
              onTap: () => onChanged(1),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionButton extends StatelessWidget {
  const _SectionButton({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? context.softPrimary : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(
                icon,
                size: 15,
                color: selected ? AppColors.primary : context.textSecondary,
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? AppColors.primary : context.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 继续观看卡片。
class _ContinueWatchingCard extends StatelessWidget {
  const _ContinueWatchingCard({required this.item, required this.progress});

  final MediaItem item;
  final PlaybackProgress progress;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      onTap: () => context.push(
        '/player',
        extra: PlayerArgs(mediaIds: <String>[item.id], startIndex: 0),
      ),
      child: Row(
        children: <Widget>[
          _VideoThumb(item: item, size: 76, radius: 12),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  '继续观看',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.primary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  item.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: context.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: progress.fraction.clamp(0.0, 1.0),
                    minHeight: 3,
                    backgroundColor: context.dividerColor,
                    color: AppColors.primary,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  '${formatWatchPercent(progress.fraction)} · '
                  '${formatDuration(progress.positionMs)} / '
                  '${formatDuration(progress.durationMs)}',
                  style: TextStyle(fontSize: 10, color: context.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          Icon(
            Icons.play_circle_fill_rounded,
            size: 30,
            color: AppColors.primary,
          ),
        ],
      ),
    );
  }
}

/// 视频缩略图：按媒体 id 缓存 Future，避免列表重建时闪烁。
class _VideoThumb extends ConsumerStatefulWidget {
  const _VideoThumb({required this.item, required this.size, this.radius = 10});

  final MediaItem item;
  final double size;
  final double radius;

  @override
  ConsumerState<_VideoThumb> createState() => _VideoThumbState();
}

class _VideoThumbState extends ConsumerState<_VideoThumb> {
  late Future<File?> _future = _load();

  Future<File?> _load() =>
      ref.read(thumbnailServiceProvider).thumbnailOf(widget.item);

  @override
  void didUpdateWidget(covariant _VideoThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id) {
      _future = _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<File?>(
      future: _future,
      builder: (BuildContext context, AsyncSnapshot<File?> snapshot) {
        final File? file = snapshot.data;
        if (file == null) {
          return Container(
            width: widget.size,
            height: widget.size,
            decoration: BoxDecoration(
              color: context.softPrimary,
              borderRadius: BorderRadius.circular(widget.radius),
            ),
            child: Icon(
              Icons.movie_outlined,
              size: widget.size * 0.36,
              color: AppColors.primary,
            ),
          );
        }
        return ClipRRect(
          borderRadius: BorderRadius.circular(widget.radius),
          child: Image.file(
            file,
            width: widget.size,
            height: widget.size,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => Container(
              width: widget.size,
              height: widget.size,
              color: context.softPrimary,
              child: Icon(
                Icons.movie_outlined,
                size: widget.size * 0.36,
                color: AppColors.primary,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _CloudFeature extends StatelessWidget {
  const _CloudFeature({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 20, color: context.textSecondary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: context.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: context.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ===== 快捷操作 =====
class _QuickActions extends StatelessWidget {
  const _QuickActions({required this.state});

  final LibraryState state;

  @override
  Widget build(BuildContext context) {
    final int favorites = state.media
        .where((MediaItem item) => item.isFavorite)
        .length;
    final List<_QuickActionData> actions = <_QuickActionData>[
      _QuickActionData(
        icon: Icons.video_library_rounded,
        label: '全部',
        count: '${state.media.length}',
        route: '/videos',
      ),
      _QuickActionData(
        icon: Icons.star_rounded,
        label: '收藏',
        count: '$favorites',
        route: '/favorites',
      ),
      _QuickActionData(
        icon: Icons.folder_special_rounded,
        label: '分类片单',
        count: '${state.categories.length}',
        route: '/categories',
      ),
      _QuickActionData(
        icon: Icons.history_rounded,
        label: '历史',
        count: '${state.progress.length}',
        route: '/recent',
      ),
    ];
    return AppCard(
      radius: 18,
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 4),
      child: Row(
        children: <Widget>[
          for (final _QuickActionData action in actions)
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => context.push(action.route),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      SoftIconBadge(icon: action.icon, size: 44, iconSize: 21),
                      const SizedBox(height: 7),
                      Text(
                        action.label,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: context.textPrimary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        action.count,
                        style: TextStyle(
                          fontSize: 9.5,
                          color: context.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _QuickActionData {
  const _QuickActionData({
    required this.icon,
    required this.label,
    required this.count,
    required this.route,
  });

  final IconData icon;
  final String label;
  final String count;
  final String route;
}

// ===== 文件夹与状态横幅 =====
class _FolderTile extends StatelessWidget {
  const _FolderTile({
    required this.folder,
    required this.subtitle,
    required this.onTap,
    this.cover,
    this.dateLabel,
  });

  final SourceFolder folder;
  final MediaItem? cover;
  final String subtitle;
  final String? dateLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.cardColor,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 11, 10, 11),
          child: Row(
            children: <Widget>[
              if (cover != null)
                _VideoThumb(item: cover!, size: 46, radius: 10)
              else
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: context.softPrimary,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(
                    Icons.folder_rounded,
                    size: 22,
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
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: context.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: context.textSecondary,
                      ),
                    ),
                    if (dateLabel != null) ...<Widget>[
                      const SizedBox(height: 2),
                      Text(
                        dateLabel!,
                        style: TextStyle(
                          fontSize: 10.5,
                          color: context.textSecondary.withValues(alpha: 0.8),
                        ),
                      ),
                    ],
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
}

class _ScanningBanner extends StatelessWidget {
  const _ScanningBanner({required this.state});

  final LibraryState state;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: <Widget>[
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: AppColors.primary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              state.scanMessage ?? '正在扫描视频…',
              style: TextStyle(fontSize: 12, color: context.textPrimary),
            ),
          ),
          Text(
            '${(state.scanProgress * 100).clamp(0, 100).round()}%',
            style: TextStyle(fontSize: 11, color: context.textSecondary),
          ),
        ],
      ),
    );
  }
}

class _PermissionBanner extends ConsumerWidget {
  const _PermissionBanner({required this.permission, this.message});

  final MediaPermission permission;
  final String? message;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool limited = permission == MediaPermission.limited;
    return AppCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      child: Row(
        children: <Widget>[
          Icon(
            limited ? Icons.lock_outline_rounded : Icons.video_library_outlined,
            size: 20,
            color: AppColors.primary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  limited ? '当前只能访问部分视频' : '还没有获得相册权限',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: context.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  message ?? (limited ? '可在系统设置中允许访问全部视频。' : '授权后即可自动扫描本机视频。'),
                  style: TextStyle(
                    fontSize: 10.5,
                    height: 1.4,
                    color: context.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: () => ref
                .read(libraryControllerProvider.notifier)
                .openSystemPermissionSettings(),
            child: const Text('去设置', style: TextStyle(fontSize: 11.5)),
          ),
        ],
      ),
    );
  }
}
