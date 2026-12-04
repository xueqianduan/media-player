// -------------------------------------------------------------------------
// 功能：视频操作集合（业务动作）
//
// 主要内容：
// - 打开播放器 openPlayer
// - 收藏夹 / 分类 / 播放列表面板
// - 单条与批量操作菜单（重命名、删除、分享）
// -------------------------------------------------------------------------

import 'package:flutter/material.dart' hide RepeatMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/dialogs.dart';
import '../../../core/widgets/ui_kit.dart';
import '../../transfer/presentation/transfer_entry.dart';
import '../application/library_controller.dart';
import '../domain/models.dart';
import 'widgets/media_collection_view.dart';

// ===== 公共：底部面板统一入口 =====
/// 打开底部面板的统一入口。
///
/// 真机上出现过「点了没反应」的反馈，这里兜一层：万一路由/构建抛异常，
/// 至少给用户一个可见提示（同时写日志），而不是完全静默。
Future<T?> _openSheet<T>(
  BuildContext context,
  WidgetBuilder builder, {
  bool transparent = false,
}) async {
  try {
    return await showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      backgroundColor: transparent ? Colors.transparent : null,
      builder: builder,
    );
  } on Object catch (error, stack) {
    debugPrint('[LumiPlayer] open sheet failed: $error\n$stack');
    if (context.mounted) {
      showToast(context, '面板打开失败，请重试');
    }
    return null;
  }
}

// ===== 播放入口 =====
/// 打开播放器（支持队列与起始位置）。
void openPlayer(
  BuildContext context, {
  required List<MediaItem> items,
  int index = 0,
  String? title,
  RepeatMode repeatMode = RepeatMode.sequential,
}) {
  if (items.isEmpty) return;
  context.push(
    '/player',
    extra: PlayerArgs(
      mediaIds: items.map((MediaItem item) => item.id).toList(),
      startIndex: index.clamp(0, items.length - 1),
      title: title,
      repeatMode: repeatMode,
    ),
  );
}

/// 只播放单个视频（不进入任何播放队列）。
void playSingleVideo(BuildContext context, MediaItem item) {
  openPlayer(context, items: <MediaItem>[item]);
}

/// 播放器路由参数。
class PlayerArgs {
  const PlayerArgs({
    required this.mediaIds,
    required this.startIndex,
    this.title,
    this.repeatMode = RepeatMode.sequential,
    this.startPositionMs,
    this.remoteItems = const <RemotePlaybackItem>[],
  });

  final List<String> mediaIds;
  final int startIndex;
  final String? title;
  final RepeatMode repeatMode;

  /// 指定起播位置（毫秒）；为空时按观看记录续播。
  final int? startPositionMs;

  /// 远端串流队列（磁力任务 / 云库）；非空时用 [mediaIds] 对应它们的 id。
  final List<RemotePlaybackItem> remoteItems;
}

/// 远端串流条目：直接交给播放器，不进入本地媒体库。
class RemotePlaybackItem {
  const RemotePlaybackItem({
    required this.id,
    required this.title,
    required this.url,
    this.httpHeaders = const <String, String>{},
    this.sizeBytes,
    this.isStreamingPartial = false,
    this.isOnDemandStream = false,
    this.progressLoader,
  });

  final String id;
  final String title;
  final String url;
  final Map<String, String> httpHeaders;
  final int? sizeBytes;

  /// 正在下载、允许边下边播。
  final bool isStreamingPartial;

  /// The VPS can prioritize arbitrary ranges while this file is downloading.
  final bool isOnDemandStream;

  /// 返回 0~1 的可播进度；null 表示服务端暂未给出。
  final Future<double?> Function()? progressLoader;

  /// 播放器内部使用的虚拟媒体项，不写入媒体库。
  MediaItem toMediaItem() {
    final String name = title.trim().isEmpty ? '云端视频' : title.trim();
    final String lower = name.toLowerCase();
    final String mime = lower.endsWith('.mp4') || lower.endsWith('.m4v')
        ? 'video/mp4'
        : lower.endsWith('.webm')
        ? 'video/webm'
        : lower.endsWith('.ts')
        ? 'video/mp2t'
        : 'video/x-matroska';
    final DateTime now = DateTime.now();
    return MediaItem(
      id: id,
      folderId: 'remote',
      sourceType: MediaSourceType.imported,
      sourceId: id,
      sourceLocator: url,
      displayName: name,
      originalName: name,
      mimeType: mime,
      durationMs: 0,
      width: 0,
      height: 0,
      fileSize: sizeBytes ?? 0,
      createdAt: now,
      updatedAt: now,
    );
  }
}

/// 打开远端串流队列（磁力 / 云库），复用完整播放器控制台。
void openRemotePlayer(
  BuildContext context, {
  required List<RemotePlaybackItem> items,
  int index = 0,
  String? title,
}) {
  if (items.isEmpty) return;
  final int safe = index.clamp(0, items.length - 1);
  context.push(
    '/player',
    extra: PlayerArgs(
      mediaIds: items.map((RemotePlaybackItem item) => item.id).toList(),
      startIndex: safe,
      title: title ?? items[safe].title,
      remoteItems: items,
    ),
  );
}

// ===== 排序面板 =====
/// 排序选择。
Future<SortOption?> showSortSheet(BuildContext context, SortOption current) {
  return showModalBottomSheet<SortOption>(
    context: context,
    isScrollControlled: true,
    builder: (BuildContext sheetContext) {
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const SheetHeader(title: '排序方式'),
            ...SortOption.values.map(
              (SortOption option) => ListTile(
                onTap: () => Navigator.of(sheetContext).pop(option),
                title: Text(
                  option.label,
                  style: TextStyle(
                    fontSize: 14.5,
                    color: sheetContext.textPrimary,
                  ),
                ),
                trailing: option == current
                    ? const Icon(
                        Icons.check_rounded,
                        size: 20,
                        color: AppColors.primary,
                      )
                    : null,
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      );
    },
  );
}

// ===== 单条 / 批量操作菜单 =====
/// 视频操作菜单。
Future<void> showVideoActionSheet(
  BuildContext context,
  WidgetRef ref,
  MediaItem item,
) async {
  final LibraryController controller = ref.read(
    libraryControllerProvider.notifier,
  );
  final PlaybackProgress? record = ref
      .read(libraryControllerProvider)
      .progressOf(item.id);
  await _openSheet<void>(context, (BuildContext sheetContext) {
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SheetHeader(title: item.displayName, subtitle: '选择一个操作'),
          SheetActionTile(
            icon: item.isFavorite
                ? Icons.star_rounded
                : Icons.star_border_rounded,
            label: '收藏到收藏夹',
            onTap: () {
              Navigator.of(sheetContext).pop();
              showFavoriteSheet(context, ref, mediaIds: <String>{item.id});
            },
          ),
          if (item.isFavorite)
            SheetActionTile(
              icon: Icons.star_outline_rounded,
              label: '取消收藏',
              onTap: () {
                Navigator.of(sheetContext).pop();
                controller.setFavorite(<String>{item.id}, false);
                showToast(context, '已取消收藏');
              },
            ),
          SheetActionTile(
            icon: Icons.folder_copy_outlined,
            label: '添加到分类',
            onTap: () {
              Navigator.of(sheetContext).pop();
              showCategoryPicker(context, ref, mediaIds: <String>{item.id});
            },
          ),
          SheetActionTile(
            icon: Icons.playlist_add_rounded,
            label: '添加到播放列表',
            onTap: () {
              Navigator.of(sheetContext).pop();
              showPlaylistPicker(context, ref, mediaIds: <String>{item.id});
            },
          ),
          SheetActionTile(
            icon: Icons.drive_file_rename_outline_rounded,
            label: '重命名显示名称',
            onTap: () async {
              Navigator.of(sheetContext).pop();
              final String? name = await showTextInputDialog(
                context,
                title: '重命名',
                description: '只修改 LumiPlayer 中显示的名称，不会重命名手机里的文件。',
                initialValue: item.displayName,
                hintText: '输入新的显示名称',
              );
              if (name == null || name.isEmpty) return;
              controller.rename(item.id, name);
              if (!context.mounted) return;
              showToast(context, '已更新显示名称');
            },
          ),
          SheetActionTile(
            icon: Icons.info_outline_rounded,
            label: '查看视频详情',
            onTap: () {
              Navigator.of(sheetContext).pop();
              showMediaDetailDialog(context, item);
            },
          ),
          if (record != null)
            SheetActionTile(
              icon: Icons.history_toggle_off_rounded,
              label: '清除播放记录',
              onTap: () {
                Navigator.of(sheetContext).pop();
                controller.clearHistoryEntry(item.id);
                showToast(context, '已清除播放记录');
              },
            ),
          SheetActionTile(
            icon: Icons.share_outlined,
            label: '分享视频',
            onTap: () {
              Navigator.of(sheetContext).pop();
              openTransferShare(context, <MediaItem>[item]);
            },
          ),
          Divider(height: 1, color: sheetContext.dividerColor),
          SheetActionTile(
            icon: Icons.playlist_remove_rounded,
            label: '从 LumiPlayer 移除',
            danger: true,
            onTap: () async {
              Navigator.of(sheetContext).pop();
              final bool confirmed = await showConfirmDialog(
                context,
                title: '从 LumiPlayer 移除',
                message: '只会删除应用内的记录与播放进度，不会删除手机中的原始视频文件。',
                confirmLabel: '移除',
                danger: true,
              );
              if (!confirmed) return;
              controller.removeFromLibrary(<String>{item.id});
              if (!context.mounted) return;
              showToast(context, '已从 LumiPlayer 移除');
            },
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  });
}

/// 多选批量操作：添加至收藏、播放列表、分享（占位）、重命名、删除。
Future<void> showBatchActionSheet(
  BuildContext context,
  WidgetRef ref,
  Set<String> mediaIds, {
  String? categoryId,
}) async {
  if (mediaIds.isEmpty) return;
  final LibraryController controller = ref.read(
    libraryControllerProvider.notifier,
  );
  final LibraryState snapshot = ref.read(libraryControllerProvider);
  final List<MediaItem> items = snapshot.media
      .where((MediaItem item) => mediaIds.contains(item.id))
      .toList();

  await _openSheet<void>(context, (BuildContext sheetContext) {
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SheetHeader(title: '已选择 ${mediaIds.length} 个视频', subtitle: '批量操作'),
          SheetActionTile(
            icon: Icons.star_border_rounded,
            label: '添加至收藏',
            onTap: () {
              Navigator.of(sheetContext).pop();
              showFavoriteSheet(context, ref, mediaIds: mediaIds);
            },
          ),
          SheetActionTile(
            icon: Icons.playlist_add_rounded,
            label: '添加到播放列表',
            onTap: () {
              Navigator.of(sheetContext).pop();
              showPlaylistPicker(context, ref, mediaIds: mediaIds);
            },
          ),
          SheetActionTile(
            icon: Icons.ios_share_rounded,
            label: '分享',
            onTap: () {
              Navigator.of(sheetContext).pop();
              openTransferShare(context, items);
            },
          ),
          SheetActionTile(
            icon: Icons.drive_file_rename_outline_rounded,
            label: '重命名',
            onTap: () async {
              Navigator.of(sheetContext).pop();
              final bool single = items.length == 1;
              final String? name = await showTextInputDialog(
                context,
                title: '重命名',
                description: single
                    ? '只修改 LumiPlayer 中显示的名称，不会重命名手机里的文件。'
                    : '多个视频会按「名称 1」「名称 2」依次命名。',
                initialValue: single ? items.first.displayName : '',
                hintText: '输入新的显示名称',
              );
              final String trimmed = (name ?? '').trim();
              if (trimmed.isEmpty) return;
              if (single) {
                controller.rename(items.first.id, trimmed);
              } else {
                for (int i = 0; i < items.length; i++) {
                  controller.rename(items[i].id, '$trimmed ${i + 1}');
                }
              }
              if (!context.mounted) return;
              showToast(
                context,
                single ? '已更新显示名称' : '已重命名 ${items.length} 个视频',
              );
            },
          ),
          if (categoryId != null)
            SheetActionTile(
              icon: Icons.remove_circle_outline_rounded,
              label: '从当前分类移除',
              onTap: () {
                Navigator.of(sheetContext).pop();
                controller.removeFromCategory(mediaIds, categoryId);
                showToast(context, '已从分类移除');
              },
            ),
          Divider(height: 1, color: sheetContext.dividerColor),
          SheetActionTile(
            icon: Icons.delete_outline_rounded,
            label: '删除',
            danger: true,
            onTap: () async {
              Navigator.of(sheetContext).pop();
              final bool confirmed = await showConfirmDialog(
                context,
                title: '删除 ${mediaIds.length} 个视频',
                message: '只会删除应用内记录，不会删除手机中的原始视频文件。',
                confirmLabel: '删除',
                danger: true,
              );
              if (!confirmed) return;
              controller.removeFromLibrary(mediaIds);
              if (!context.mounted) return;
              showToast(context, '已删除 ${mediaIds.length} 个视频');
            },
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  });
}

// ===== 分类 / 播放列表选择器 =====
/// 分类选择弹窗（添加语义）。
///
/// - 没有分类时只提供「新建分类并添加」，不会先建空分类再等确认；
/// - 已有分类时不预勾选，一个都没选时确认按钮不可点；
/// - 已包含当前视频的分类显示「已添加」并禁用。
Future<void> showCategoryPicker(
  BuildContext context,
  WidgetRef ref, {
  required Set<String> mediaIds,
}) async {
  if (mediaIds.isEmpty) return;
  final LibraryController controller = ref.read(
    libraryControllerProvider.notifier,
  );
  final Set<String> selected = <String>{};

  /// 新建后立即写入归属，避免留下「创建成功但视频没加进去」的空分类。
  Future<void> createAndAdd(BuildContext sheetContext) async {
    final String? name = await showTextInputDialog(
      sheetContext,
      title: '新建分类',
      hintText: '例如：学习资料',
    );
    final String trimmed = (name ?? '').trim();
    if (trimmed.isEmpty) return;
    final String? newId = controller.createCategoryAndGetId(trimmed);
    if (newId == null) return;
    controller.addToCategories(mediaIds, <String>{newId});
    if (!sheetContext.mounted) return;
    Navigator.of(sheetContext).pop();
    showToast(context, '已添加到「$trimmed」');
  }

  await _openSheet<void>(context, (BuildContext sheetContext) {
    return StatefulBuilder(
      builder: (BuildContext context, StateSetter setState) {
        final List<Category> current = ref
            .read(libraryControllerProvider)
            .categories;
        final bool hasSelectable = current.any(
          (Category category) => !mediaIds.every(category.mediaIds.contains),
        );
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                SheetHeader(
                  title: '添加到分类',
                  subtitle: '一个视频可以同时属于多个分类',
                  trailing: current.isEmpty
                      ? null
                      : TextButton(
                          onPressed: () => createAndAdd(sheetContext),
                          child: const Text('新建并添加'),
                        ),
                ),
                if (current.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '还没有自定义分类。新建后会把当前视频直接加入。',
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.5,
                            color: context.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 14),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton(
                            onPressed: () => createAndAdd(sheetContext),
                            style: _addButtonStyle(),
                            child: const Text('新建分类并添加'),
                          ),
                        ),
                      ],
                    ),
                  )
                else ...<Widget>[
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 340),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: current.length,
                      itemBuilder: (BuildContext context, int index) {
                        final Category category = current[index];
                        final bool added = mediaIds.every(
                          category.mediaIds.contains,
                        );
                        final int contained = mediaIds
                            .where(category.mediaIds.contains)
                            .length;
                        return CheckboxListTile(
                          value: added || selected.contains(category.id),
                          onChanged: added
                              ? null
                              : (bool? value) {
                                  setState(() {
                                    if (value == true) {
                                      selected.add(category.id);
                                    } else {
                                      selected.remove(category.id);
                                    }
                                  });
                                },
                          activeColor: AppColors.primary,
                          title: Text(
                            category.name,
                            style: TextStyle(
                              fontSize: 14,
                              color: added
                                  ? context.textSecondary
                                  : context.textPrimary,
                            ),
                          ),
                          subtitle: Text(
                            added
                                ? '已添加 · ${category.mediaIds.length} 个视频'
                                : contained > 0
                                ? '已包含 $contained/${mediaIds.length} · ${category.mediaIds.length} 个视频'
                                : '${category.mediaIds.length} 个视频',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: context.textSecondary,
                            ),
                          ),
                          controlAffinity: ListTileControlAffinity.trailing,
                        );
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        !hasSelectable ? '这些视频已在全部分类中' : '请至少选择一个分类',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: context.textSecondary,
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 6),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: selected.isEmpty
                            ? null
                            : () {
                                controller.addToCategories(mediaIds, selected);
                                Navigator.of(sheetContext).pop();
                                showToast(
                                  context,
                                  '已添加到 ${selected.length} 个分类',
                                );
                              },
                        style: _addButtonStyle(),
                        child: const Text('确认添加'),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  });
}

/// 选择器底部主按钮的统一样式（含禁用态）。
ButtonStyle _addButtonStyle() {
  return FilledButton.styleFrom(
    backgroundColor: AppColors.primary,
    disabledBackgroundColor: AppColors.primary.withValues(alpha: 0.28),
    disabledForegroundColor: Colors.white70,
    padding: const EdgeInsets.symmetric(vertical: 13),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
  );
}

/// 播放列表选择弹窗（添加语义，规则与分类一致）。
Future<void> showPlaylistPicker(
  BuildContext context,
  WidgetRef ref, {
  required Set<String> mediaIds,
}) async {
  if (mediaIds.isEmpty) return;
  final LibraryController controller = ref.read(
    libraryControllerProvider.notifier,
  );
  final Set<String> selected = <String>{};

  /// 新建后立即写入归属，避免留下空的播放列表。
  Future<void> createAndAdd(BuildContext sheetContext) async {
    final String? name = await showTextInputDialog(
      sheetContext,
      title: '新建播放列表',
      hintText: '例如：周末电影',
    );
    final String trimmed = (name ?? '').trim();
    if (trimmed.isEmpty) return;
    final String? newId = controller.createPlaylistAndGetId(trimmed);
    if (newId == null) return;
    controller.addToPlaylists(mediaIds, <String>{newId});
    if (!sheetContext.mounted) return;
    Navigator.of(sheetContext).pop();
    showToast(context, '已添加到「$trimmed」');
  }

  await _openSheet<void>(context, (BuildContext sheetContext) {
    return StatefulBuilder(
      builder: (BuildContext context, StateSetter setState) {
        final List<Playlist> current = ref
            .read(libraryControllerProvider)
            .playlists;
        final bool hasSelectable = current.any(
          (Playlist playlist) => !mediaIds.every(playlist.mediaIds.contains),
        );
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                SheetHeader(
                  title: '添加到播放列表',
                  subtitle: '用于组织播放顺序',
                  trailing: current.isEmpty
                      ? null
                      : TextButton(
                          onPressed: () => createAndAdd(sheetContext),
                          child: const Text('新建并添加'),
                        ),
                ),
                if (current.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '还没有播放列表。新建后会把当前视频直接加入。',
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.5,
                            color: context.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 14),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton(
                            onPressed: () => createAndAdd(sheetContext),
                            style: _addButtonStyle(),
                            child: const Text('新建播放列表并添加'),
                          ),
                        ),
                      ],
                    ),
                  )
                else ...<Widget>[
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 320),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: current.length,
                      itemBuilder: (BuildContext context, int index) {
                        final Playlist playlist = current[index];
                        final bool added = mediaIds.every(
                          playlist.mediaIds.contains,
                        );
                        final int contained = mediaIds
                            .where(playlist.mediaIds.contains)
                            .length;
                        return CheckboxListTile(
                          value: added || selected.contains(playlist.id),
                          onChanged: added
                              ? null
                              : (bool? value) {
                                  setState(() {
                                    if (value == true) {
                                      selected.add(playlist.id);
                                    } else {
                                      selected.remove(playlist.id);
                                    }
                                  });
                                },
                          activeColor: AppColors.primary,
                          title: Text(
                            playlist.name,
                            style: TextStyle(
                              fontSize: 14,
                              color: added
                                  ? context.textSecondary
                                  : context.textPrimary,
                            ),
                          ),
                          subtitle: Text(
                            added
                                ? '已添加 · ${playlist.mediaIds.length} 个视频'
                                : contained > 0
                                ? '已包含 $contained/${mediaIds.length} · ${playlist.mediaIds.length} 个视频'
                                : '${playlist.mediaIds.length} 个视频',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: context.textSecondary,
                            ),
                          ),
                          controlAffinity: ListTileControlAffinity.trailing,
                        );
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        !hasSelectable ? '这些视频已在全部播放列表中' : '请至少选择一个播放列表',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: context.textSecondary,
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 6),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: selected.isEmpty
                            ? null
                            : () {
                                controller.addToPlaylists(mediaIds, selected);
                                Navigator.of(sheetContext).pop();
                                showToast(
                                  context,
                                  '已添加到 ${selected.length} 个播放列表',
                                );
                              },
                        style: _addButtonStyle(),
                        child: const Text('确认添加'),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  });
}

// ===== 收藏夹面板 =====
/// 收藏夹选择面板：占屏幕约 40%，顶部可新建收藏夹。
Future<void> showFavoriteSheet(
  BuildContext context,
  WidgetRef ref, {
  required Set<String> mediaIds,
}) async {
  if (mediaIds.isEmpty) return;

  final LibraryController controller = ref.read(
    libraryControllerProvider.notifier,
  );
  final Set<String> initial = <String>{
    for (final FavoriteFolder folder
        in ref.read(libraryControllerProvider).favoriteFolders)
      if (mediaIds.every(folder.mediaIds.contains)) folder.id,
  };
  final Set<String> selected = <String>{...initial};
  // 屏幕高度的 40%，并保证最低高度，避免横屏/小屏时头部把列表压没。
  final double sheetHeight = (MediaQuery.sizeOf(context).height * 0.4).clamp(
    280.0,
    520.0,
  );

  await _openSheet<void>(context, (BuildContext sheetContext) {
    return StatefulBuilder(
      builder: (BuildContext context, StateSetter setState) {
        final List<FavoriteFolder> folders = ref
            .read(libraryControllerProvider)
            .favoriteFolders;
        // 用 Material 而不是带底色的 Container：ListTile 的水波纹需要
        // 最近的 Material 祖先，否则会触发 Flutter 断言。
        return SizedBox(
          height: sheetHeight,
          child: Material(
            color: context.cardColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
            clipBehavior: Clip.antiAlias,
            child: SafeArea(
              top: false,
              child: Column(
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 12, 8, 4),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Text(
                                '收藏到收藏夹',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: context.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '已选择 ${mediaIds.length} 个视频',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: context.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          onPressed: () => Navigator.of(sheetContext).pop(),
                          icon: Icon(
                            Icons.close_rounded,
                            size: 20,
                            color: context.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  // 顶部新建入口
                  InkWell(
                    onTap: () async {
                      final String? name = await showTextInputDialog(
                        context,
                        title: '新建收藏夹',
                        hintText: '例如：课程、电影、待看',
                      );
                      if (name == null || name.trim().isEmpty) return;
                      final String? id = controller
                          .createFavoriteFolderAndGetId(name.trim());
                      if (id != null) {
                        setState(() => selected.add(id));
                      }
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 11,
                      ),
                      child: Row(
                        children: <Widget>[
                          Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: AppColors.primary.withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(9),
                            ),
                            child: const Icon(
                              Icons.create_new_folder_outlined,
                              size: 17,
                              color: AppColors.primary,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            '新建收藏夹',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: AppColors.primary,
                            ),
                          ),
                          const Spacer(),
                          Icon(
                            Icons.add_rounded,
                            size: 18,
                            color: AppColors.primary,
                          ),
                        ],
                      ),
                    ),
                  ),
                  Divider(height: 1, color: context.dividerColor),
                  Expanded(
                    child: folders.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 24,
                              ),
                              child: Text(
                                '还没有收藏夹，点上方「新建收藏夹」创建一个。',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 1.6,
                                  color: context.textSecondary,
                                ),
                              ),
                            ),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            itemCount: folders.length,
                            itemBuilder: (BuildContext context, int index) {
                              final FavoriteFolder folder = folders[index];
                              return CheckboxListTile(
                                value: selected.contains(folder.id),
                                onChanged: (bool? value) {
                                  setState(() {
                                    if (value == true) {
                                      selected.add(folder.id);
                                    } else {
                                      selected.remove(folder.id);
                                    }
                                  });
                                },
                                activeColor: AppColors.primary,
                                dense: true,
                                secondary: Icon(
                                  Icons.folder_rounded,
                                  size: 20,
                                  color: context.textSecondary,
                                ),
                                title: Text(
                                  folder.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    color: context.textPrimary,
                                  ),
                                ),
                                subtitle: Text(
                                  '${folder.itemCount} 个视频',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: context.textSecondary,
                                  ),
                                ),
                                controlAffinity:
                                    ListTileControlAffinity.trailing,
                              );
                            },
                          ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 6, 18, 10),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: () {
                          Navigator.of(sheetContext).pop();
                        },
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.primary,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: const Text(
                          '完成',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }, transparent: true);

  final Set<String> add = selected.difference(initial);
  final Set<String> remove = initial.difference(selected);
  if (add.isEmpty && remove.isEmpty) return;

  if (add.isNotEmpty) controller.addToFavoriteFolders(mediaIds, add);
  if (remove.isNotEmpty) controller.removeFromFavoriteFolders(mediaIds, remove);
  if (!context.mounted) return;
  final String message = add.isEmpty
      ? '已从收藏夹移除'
      : (remove.isEmpty ? '已收藏到 ${add.length} 个收藏夹' : '已更新收藏夹');
  showToast(context, message);
}
