// -------------------------------------------------------------------------
// 功能：播放列表详情
//
// 主要内容：
// - 「我喜欢的音乐」与自建列表的曲目列表
// - 整列表播放、单曲移除
// -------------------------------------------------------------------------

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/ui_kit.dart';
import '../application/music_controller.dart';
import '../application/music_player_controller.dart';
import '../domain/music_models.dart';
import 'music_widgets.dart';

/// 播放列表详情页；[playlistId] 为 `liked` 时展示喜欢的曲目。
class MusicPlaylistPage extends ConsumerWidget {
  const MusicPlaylistPage({super.key, required this.playlistId});

  final String playlistId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final MusicState state = ref.watch(musicControllerProvider);
    final bool liked = playlistId == 'liked';
    final MusicPlaylist? playlist = liked
        ? null
        : state.playlistById(playlistId);
    final List<MusicTrack> tracks = liked
        ? state.likedTracks
        : state.tracksOfPlaylist(playlistId);
    final String title = liked ? '我喜欢的音乐' : (playlist?.name ?? '播放列表');

    return Scaffold(
      backgroundColor: context.appBackground,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: <Widget>[
            PageHeader(
              title: title,
              subtitle: '${tracks.length} 首',
              leading: IconButton(
                onPressed: () => context.pop(),
                icon: Icon(
                  Icons.arrow_back_ios_new_rounded,
                  size: 18,
                  color: context.textPrimary,
                ),
              ),
              actions: <Widget>[
                IconButton(
                  tooltip: '播放全部',
                  onPressed: tracks.isEmpty
                      ? null
                      : () => ref
                            .read(musicPlayerProvider.notifier)
                            .playQueue(tracks),
                  icon: const Icon(
                    Icons.play_circle_outline_rounded,
                    size: 23,
                    color: AppColors.primary,
                  ),
                ),
              ],
            ),
            Expanded(
              child: tracks.isEmpty
                  ? EmptyState(
                      icon: liked
                          ? Icons.favorite_border_rounded
                          : Icons.queue_music_rounded,
                      title: liked ? '还没有喜欢的音乐' : '这个播放列表还是空的',
                      message: liked
                          ? '在曲目里长按或点更多，就能把喜欢的歌收进来。'
                          : '在曲目里长按并选择「添加到播放列表」。',
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.only(bottom: 24),
                      itemCount: tracks.length,
                      itemBuilder: (BuildContext context, int index) {
                        final MusicTrack track = tracks[index];
                        return MusicTrackTile(
                          track: track,
                          queue: tracks,
                          index: index,
                          onRemove: liked
                              ? null
                              : () {
                                  ref
                                      .read(musicControllerProvider.notifier)
                                      .removeTrackFromPlaylist(
                                        playlistId,
                                        track.id,
                                      );
                                  showToast(context, '已从播放列表移除');
                                },
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
