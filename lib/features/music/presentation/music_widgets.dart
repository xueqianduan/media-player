// -------------------------------------------------------------------------
// 功能：音乐模块通用组件
//
// 主要内容：
// - 莫兰迪图标块、封面、播放音波
// - 曲目 / 播放列表 / 专辑 / 歌手行
// - 迷你播放卡与曲目操作弹层
// -------------------------------------------------------------------------

import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/ui_kit.dart';
import '../../library/application/library_controller.dart';
import '../../library/domain/models.dart';
import '../../library/presentation/video_actions.dart';
import '../application/music_controller.dart';
import '../application/music_player_controller.dart';
import '../domain/music_models.dart';

/// 莫兰迪柔彩：4 组低饱和色循环。
({Color background, Color foreground}) musicMorandi(int index, bool isDark) {
  const List<List<Color>> light = <List<Color>>[
    <Color>[Color(0xFFF2ECE2), Color(0xFF8A6D45)],
    <Color>[Color(0xFFECEAF8), Color(0xFF6B63A8)],
    <Color>[Color(0xFFE7EEFC), Color(0xFF4D6FA8)],
    <Color>[Color(0xFFE5EFEA), Color(0xFF4C7A65)],
  ];
  const List<List<Color>> dark = <List<Color>>[
    <Color>[Color(0xFF332E26), Color(0xFFD7BE97)],
    <Color>[Color(0xFF2C2A3D), Color(0xFFB9B2E8)],
    <Color>[Color(0xFF232C3D), Color(0xFFA7C0E8)],
    <Color>[Color(0xFF22302B), Color(0xFFA6CDBB)],
  ];
  final List<Color> pair = (isDark ? dark : light)[index % 4];
  return (background: pair[0], foreground: pair[1]);
}

/// 莫兰迪色图标块；[circle] 用于歌手头像。
class MusicIconBlock extends StatelessWidget {
  const MusicIconBlock({
    super.key,
    required this.index,
    required this.icon,
    this.size = 44,
    this.circle = false,
    this.label,
  });

  final int index;
  final IconData icon;
  final double size;
  final bool circle;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final ({Color background, Color foreground}) tone = musicMorandi(
      index,
      context.isDark,
    );
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: tone.background,
        borderRadius: circle ? null : BorderRadius.circular(10),
        shape: circle ? BoxShape.circle : BoxShape.rectangle,
      ),
      child: label == null
          ? Icon(icon, size: size * 0.44, color: tone.foreground)
          : Text(
              label!,
              style: TextStyle(
                fontSize: size * 0.4,
                fontWeight: FontWeight.w700,
                color: tone.foreground,
              ),
            ),
    );
  }
}

/// 曲目封面：有图用图，没有则用柔色占位。
class MusicCover extends StatelessWidget {
  const MusicCover({
    super.key,
    required this.track,
    this.size = 44,
    this.radius = 12,
  });

  final MusicTrack track;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final Widget fallback = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            AppColors.primary.withValues(alpha: 0.18),
            AppColors.primary.withValues(alpha: 0.05),
          ],
        ),
        borderRadius: BorderRadius.circular(radius),
      ),
      child: Icon(
        track.isVideo ? Icons.videocam_outlined : Icons.music_note_rounded,
        size: size * 0.4,
        color: AppColors.primary,
      ),
    );
    final String? cover = track.coverPath;
    if (cover == null || cover.isEmpty) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: size,
        height: size,
        child: Image.file(
          File(cover),
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => fallback,
        ),
      ),
    );
  }
}

/// 正在播放的 5 竖条音波。
class MusicWaveBars extends StatefulWidget {
  const MusicWaveBars({
    super.key,
    required this.playing,
    this.color = AppColors.primary,
    this.height = 15,
  });

  final bool playing;
  final Color color;
  final double height;

  @override
  State<MusicWaveBars> createState() => _MusicWaveBarsState();
}

class _MusicWaveBarsState extends State<MusicWaveBars>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void initState() {
    super.initState();
    if (widget.playing) _controller.repeat();
  }

  @override
  void didUpdateWidget(covariant MusicWaveBars oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.playing && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!widget.playing && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 18,
      height: widget.height,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (BuildContext context, Widget? child) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              for (int i = 0; i < 5; i++)
                Container(
                  width: 2.4,
                  height:
                      widget.height *
                      (0.35 +
                          0.55 *
                              (0.5 +
                                  0.5 *
                                      math.sin(
                                        _controller.value * math.pi * 2 + i,
                                      ))),
                  decoration: BoxDecoration(
                    color: widget.color,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// 曲目行：无外框、无分割线。
class MusicTrackTile extends ConsumerWidget {
  const MusicTrackTile({
    super.key,
    required this.track,
    required this.queue,
    this.onRemove,
    this.index = 0,
  });

  final MusicTrack track;
  final List<MusicTrack> queue;
  final VoidCallback? onRemove;
  final int index;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool current = ref.watch(
      musicPlayerProvider.select(
        (MusicPlaybackState state) => state.current?.id == track.id,
      ),
    );
    final bool playing = ref.watch(
      musicPlayerProvider.select(
        (MusicPlaybackState state) =>
            state.playing && state.current?.id == track.id,
      ),
    );
    final bool liked = ref.watch(
      musicControllerProvider.select(
        (MusicState state) => state.likedIds.contains(track.id),
      ),
    );
    return InkWell(
      onTap: () =>
          ref.read(musicPlayerProvider.notifier).playTrack(track, queue: queue),
      onLongPress: () => showMusicTrackActions(
        context,
        ref,
        track,
        queue: queue,
        onRemove: onRemove,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 7, 8, 7),
        child: Row(
          children: <Widget>[
            MusicIconBlock(
              index: index,
              icon: track.isVideo
                  ? Icons.videocam_outlined
                  : Icons.music_note_rounded,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: current ? AppColors.primary : context.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '${track.artistLabel} · ${formatDuration(track.durationMs)}',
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
            if (liked)
              const Padding(
                padding: EdgeInsets.only(right: 2),
                child: Icon(
                  Icons.favorite_rounded,
                  size: 13,
                  color: AppColors.primary,
                ),
              ),
            const SizedBox(width: 8),
            if (current)
              MusicWaveBars(playing: playing)
            else
              Text(
                formatDuration(track.durationMs),
                style: TextStyle(fontSize: 10.5, color: context.textSecondary),
              ),
            IconButton(
              tooltip: '更多',
              onPressed: () => showMusicTrackActions(
                context,
                ref,
                track,
                queue: queue,
                onRemove: onRemove,
              ),
              icon: Icon(
                Icons.more_horiz_rounded,
                size: 18,
                color: context.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 播放列表行。
class MusicPlaylistTile extends StatelessWidget {
  const MusicPlaylistTile({
    super.key,
    required this.name,
    required this.count,
    required this.icon,
    required this.index,
    required this.onTap,
    this.onLongPress,
  });

  final String name;
  final int count;
  final IconData icon;
  final int index;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Row(
          children: <Widget>[
            MusicIconBlock(index: index, icon: icon),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: context.textPrimary,
                ),
              ),
            ),
            Text(
              '$count 首',
              style: TextStyle(fontSize: 10.5, color: context.textSecondary),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: context.textSecondary,
            ),
          ],
        ),
      ),
    );
  }
}

/// 专辑行。
class MusicAlbumTile extends StatelessWidget {
  const MusicAlbumTile({
    super.key,
    required this.album,
    required this.index,
    required this.onTap,
  });

  final MusicAlbum album;
  final int index;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Row(
          children: <Widget>[
            MusicCover(track: album.tracks.first, size: 44, radius: 10),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    album.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: context.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '${album.artistLabel} · ${album.tracks.length} 首',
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
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: context.textSecondary,
            ),
          ],
        ),
      ),
    );
  }
}

/// 歌手行：正圆头像 + 首字。
class MusicArtistTile extends StatelessWidget {
  const MusicArtistTile({
    super.key,
    required this.artist,
    required this.index,
    required this.onTap,
  });

  final MusicArtist artist;
  final int index;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final String initial = artist.name.isEmpty
        ? '?'
        : artist.name.substring(0, 1).toUpperCase();
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Row(
          children: <Widget>[
            MusicIconBlock(
              index: index,
              icon: Icons.person_rounded,
              circle: true,
              label: initial,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                artist.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: context.textPrimary,
                ),
              ),
            ),
            Text(
              '${artist.tracks.length} 首',
              style: TextStyle(fontSize: 10.5, color: context.textSecondary),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: context.textSecondary,
            ),
          ],
        ),
      ),
    );
  }
}

/// 底部迷你播放卡：封面 + 歌名/歌手 + 播放键 + 进度线。
class MusicMiniPlayer extends ConsumerWidget {
  const MusicMiniPlayer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final MusicPlaybackState playback = ref.watch(musicPlayerProvider);
    final MusicTrack? track = playback.current;
    if (track == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Material(
        color: context.cardColor,
        borderRadius: BorderRadius.circular(15),
        child: InkWell(
          borderRadius: BorderRadius.circular(15),
          onTap: () => context.push('/music/player'),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(15),
            child: Container(
              height: 64,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(15),
                border: Border.all(color: context.dividerColor, width: 0.8),
              ),
              child: Stack(
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 8, 8, 10),
                    child: Row(
                      children: <Widget>[
                        MusicCover(track: track, size: 40, radius: 10),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: <Widget>[
                              Text(
                                track.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: context.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                track.artistLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 10,
                                  color: context.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        GestureDetector(
                          onTap: () =>
                              ref.read(musicPlayerProvider.notifier).toggle(),
                          child: Container(
                            width: 36,
                            height: 36,
                            decoration: const BoxDecoration(
                              color: AppColors.primary,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              playback.loading
                                  ? Icons.hourglass_empty_rounded
                                  : playback.playing
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              color: Colors.white,
                              size: 21,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: SizedBox(
                      height: 2.5,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: FractionallySizedBox(
                          widthFactor: playback.progress,
                          child: const ColoredBox(color: AppColors.primary),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 曲目操作弹层。
Future<void> showMusicTrackActions(
  BuildContext context,
  WidgetRef ref,
  MusicTrack track, {
  List<MusicTrack> queue = const <MusicTrack>[],
  VoidCallback? onRemove,
}) async {
  final bool liked = ref
      .read(musicControllerProvider)
      .likedIds
      .contains(track.id);
  final String? action = await showModalBottomSheet<String>(
    context: context,
    builder: (BuildContext sheetContext) {
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SheetHeader(title: track.title),
            SheetActionTile(
              icon: liked
                  ? Icons.favorite_rounded
                  : Icons.favorite_border_rounded,
              label: liked ? '取消喜欢' : '喜欢',
              onTap: () => Navigator.of(sheetContext).pop('like'),
            ),
            SheetActionTile(
              icon: Icons.playlist_add_rounded,
              label: '添加到播放列表',
              onTap: () => Navigator.of(sheetContext).pop('playlist'),
            ),
            if (track.albumLabel != '未知专辑')
              SheetActionTile(
                icon: Icons.album_outlined,
                label: '查看专辑《${track.albumLabel}》',
                onTap: () => Navigator.of(sheetContext).pop('album'),
              ),
            if (track.isVideo && track.mediaId != null)
              SheetActionTile(
                icon: Icons.ondemand_video_outlined,
                label: '切看画面',
                onTap: () => Navigator.of(sheetContext).pop('video'),
              ),
            if (onRemove != null)
              SheetActionTile(
                icon: Icons.playlist_remove_rounded,
                label: '从播放列表移除',
                danger: true,
                onTap: () => Navigator.of(sheetContext).pop('remove'),
              ),
            const SizedBox(height: 8),
          ],
        ),
      );
    },
  );
  if (!context.mounted || action == null) return;
  switch (action) {
    case 'like':
      ref.read(musicControllerProvider.notifier).toggleLiked(track.id);
    case 'playlist':
      await showAddToPlaylistSheet(context, ref, track);
    case 'album':
      final List<MusicTrack> albumTracks = <MusicTrack>[
        for (final MusicTrack item in ref.read(musicControllerProvider).tracks)
          if (item.albumLabel == track.albumLabel) item,
      ];
      if (context.mounted) {
        await showMusicTrackListSheet(
          context,
          ref,
          title: track.albumLabel,
          tracks: albumTracks,
        );
      }
    case 'video':
      final String? mediaId = currentMediaIdFor(ref, track);
      if (mediaId == null) {
        if (context.mounted) showToast(context, '视频记录已变化，请重新扫描媒体库');
        return;
      }
      final MusicPlaybackState playback = ref.read(musicPlayerProvider);
      await ref.read(musicPlayerProvider.notifier).pause();
      if (context.mounted) {
        context.push(
          '/player',
          extra: PlayerArgs(
            mediaIds: <String>[mediaId],
            startIndex: 0,
            startPositionMs: playback.position.inMilliseconds,
          ),
        );
      }
    case 'remove':
      onRemove?.call();
  }
}

/// 添加到播放列表。
Future<void> showAddToPlaylistSheet(
  BuildContext context,
  WidgetRef ref,
  MusicTrack track,
) async {
  final MusicState state = ref.read(musicControllerProvider);
  final String? playlistId = await showModalBottomSheet<String>(
    context: context,
    builder: (BuildContext sheetContext) {
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const SheetHeader(title: '添加到播放列表'),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: <Widget>[
                  for (final MusicPlaylist playlist in state.playlists)
                    ListTile(
                      dense: true,
                      leading: const Icon(
                        Icons.queue_music_rounded,
                        size: 20,
                        color: AppColors.primary,
                      ),
                      title: Text(
                        playlist.name,
                        style: const TextStyle(fontSize: 13),
                      ),
                      subtitle: Text(
                        '${playlist.trackIds.length} 首',
                        style: TextStyle(
                          fontSize: 10.5,
                          color: sheetContext.textSecondary,
                        ),
                      ),
                      trailing: playlist.trackIds.contains(track.id)
                          ? Text(
                              '已添加',
                              style: TextStyle(
                                fontSize: 11,
                                color: sheetContext.textSecondary,
                              ),
                            )
                          : null,
                      onTap: playlist.trackIds.contains(track.id)
                          ? null
                          : () => Navigator.of(sheetContext).pop(playlist.id),
                    ),
                ],
              ),
            ),
            ListTile(
              dense: true,
              leading: const Icon(
                Icons.add_rounded,
                size: 20,
                color: AppColors.primary,
              ),
              title: const Text('新建播放列表', style: TextStyle(fontSize: 13)),
              onTap: () => Navigator.of(sheetContext).pop('__new__'),
            ),
            const SizedBox(height: 6),
          ],
        ),
      );
    },
  );
  if (!context.mounted || playlistId == null) return;
  String target = playlistId;
  if (target == '__new__') {
    final String? name = await promptPlaylistName(context);
    if (name == null || name.trim().isEmpty || !context.mounted) return;
    target = ref.read(musicControllerProvider.notifier).createPlaylist(name);
  }
  final bool added = ref
      .read(musicControllerProvider.notifier)
      .addTrackToPlaylist(target, track.id);
  if (context.mounted) {
    showToast(context, added ? '已加入播放列表' : '这首歌已在列表中');
  }
}

/// 新建/重命名播放列表。
Future<String?> promptPlaylistName(
  BuildContext context, {
  String? initial,
  String title = '新建播放列表',
}) {
  final TextEditingController controller = TextEditingController(
    text: initial ?? '',
  );
  return showDialog<String>(
    context: context,
    builder: (BuildContext dialogContext) {
      return AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 16)),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 30,
          decoration: const InputDecoration(hintText: '播放列表名称'),
          onSubmitted: (String value) => Navigator.of(dialogContext).pop(value),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('确定'),
          ),
        ],
      );
    },
  ).whenComplete(controller.dispose);
}

/// 专辑/歌手曲目列表弹层。
Future<void> showMusicTrackListSheet(
  BuildContext context,
  WidgetRef ref, {
  required String title,
  required List<MusicTrack> tracks,
}) async {
  if (tracks.isEmpty) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (BuildContext sheetContext) {
      return SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * 0.6,
          child: Column(
            children: <Widget>[
              SheetHeader(title: '$title · ${tracks.length} 首'),
              Expanded(
                child: ListView.builder(
                  itemCount: tracks.length,
                  itemBuilder: (BuildContext context, int index) {
                    return MusicTrackTile(
                      track: tracks[index],
                      queue: tracks,
                      index: index,
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// 视频扫描会重建媒体库 UUID，播放前按来源 id 或路径找回当前记录。
String? currentMediaIdFor(WidgetRef ref, MusicTrack track) {
  final String? sourceId = track.mediaId;
  final LibraryState library = ref.read(libraryControllerProvider);
  for (final MediaItem item in library.media) {
    if ((sourceId != null && item.sourceId == sourceId) ||
        item.sourceLocator == track.path) {
      return item.id;
    }
  }
  return null;
}
