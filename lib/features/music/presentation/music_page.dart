// -------------------------------------------------------------------------
// 功能：音乐首页
//
// 主要内容：
// - 曲目 / 播放列表 / 专辑 / 歌手四个子页
// - 搜索、数量统计、随机播放与排序
// - 底部迷你播放卡
// -------------------------------------------------------------------------

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:photo_manager/photo_manager.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/ui_kit.dart';
import '../application/music_controller.dart';
import '../application/music_player_controller.dart';
import '../data/music_scanner.dart';
import '../domain/music_models.dart';
import 'music_widgets.dart';

/// 音乐模块首页。
class MusicPage extends ConsumerStatefulWidget {
  const MusicPage({super.key});

  @override
  ConsumerState<MusicPage> createState() => _MusicPageState();
}

class _MusicPageState extends ConsumerState<MusicPage> {
  static const List<String> _tabs = <String>['曲目', '播放列表', '专辑', '歌手'];

  final TextEditingController _search = TextEditingController();
  int _tab = 0;
  MusicSortMode _sort = MusicSortMode.title;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final MusicState state = ref.watch(musicControllerProvider);
    ref.listen<String?>(
      musicControllerProvider.select((MusicState value) => value.message),
      (String? previous, String? next) {
        if (next == null || next == previous) return;
        showToast(context, next);
        ref.read(musicControllerProvider.notifier).clearMessage();
      },
    );
    final bool hasMini = ref.watch(
      musicPlayerProvider.select(
        (MusicPlaybackState value) => value.current != null,
      ),
    );

    return SafeArea(
      bottom: false,
      child: Column(
        children: <Widget>[
          PageHeader(
            title: '音乐',
            padding: const EdgeInsets.fromLTRB(16, 6, 8, 4),
            actions: <Widget>[
              IconButton(
                tooltip: '扫描音乐',
                onPressed: state.isScanning ? null : _scan,
                icon: state.isScanning
                    ? const SizedBox(
                        width: 17,
                        height: 17,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        Icons.refresh_rounded,
                        size: 20,
                        color: context.textPrimary,
                      ),
              ),
            ],
          ),
          _buildTabBar(),
          if (state.isScanning)
            LinearProgressIndicator(
              value: state.scanProgress <= 0 ? null : state.scanProgress,
              minHeight: 2,
            ),
          _buildSearch(context),
          _buildStatsRow(context, state),
          if (state.permission == MusicPermission.denied ||
              state.permission == MusicPermission.limited)
            _buildPermissionBanner(context, state),
          Expanded(child: _buildBody(context, state)),
          if (hasMini) const MusicMiniPlayer(),
        ],
      ),
    );
  }

  Future<void> _scan() async {
    await ref.read(musicControllerProvider.notifier).scan();
  }

  Widget _buildTabBar() {
    return Container(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: context.dividerColor, width: 0.6),
        ),
      ),
      child: Row(
        children: <Widget>[
          for (int i = 0; i < _tabs.length; i++)
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _tab = i),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 9),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        _tabs[i],
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: _tab == i
                              ? FontWeight.w700
                              : FontWeight.w400,
                          color: _tab == i
                              ? AppColors.primary
                              : context.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        height: 2.5,
                        width: _tab == i ? 18 : 0,
                        decoration: BoxDecoration(
                          color: AppColors.primary,
                          borderRadius: BorderRadius.circular(2),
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

  Widget _buildSearch(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: context.isDark
              ? const Color(0xFF181B25)
              : const Color(0xFFF3F5FA),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: <Widget>[
            Icon(Icons.search_rounded, size: 18, color: context.textSecondary),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _search,
                onChanged: (_) => setState(() {}),
                style: TextStyle(fontSize: 12.5, color: context.textPrimary),
                decoration: InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  hintText: '搜索${_tabs[_tab]}',
                  hintStyle: TextStyle(
                    fontSize: 12.5,
                    color: context.textSecondary,
                  ),
                ),
              ),
            ),
            if (_search.text.isNotEmpty)
              GestureDetector(
                onTap: () {
                  _search.clear();
                  setState(() {});
                },
                child: Icon(
                  Icons.close_rounded,
                  size: 16,
                  color: context.textSecondary,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatsRow(BuildContext context, MusicState state) {
    final List<MusicTrack> filtered = _filteredTracks(state);
    final String label = switch (_tab) {
      0 => '${filtered.length} 首曲目',
      1 => '${state.playlists.length + 1} 个播放列表',
      2 => '${_albums(filtered).length} 张专辑',
      _ => '${_artists(filtered).length} 位歌手',
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 2),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              label,
              style: TextStyle(fontSize: 10.5, color: context.textSecondary),
            ),
          ),
          if (_tab == 0 && filtered.isNotEmpty)
            _pillButton(
              icon: Icons.swap_horiz_rounded,
              label: '随机播放',
              onTap: () =>
                  ref.read(musicPlayerProvider.notifier).playShuffled(filtered),
            ),
          if (_tab == 1)
            IconButton(
              tooltip: '新建播放列表',
              onPressed: _createPlaylist,
              icon: const Icon(
                Icons.add_rounded,
                size: 20,
                color: AppColors.primary,
              ),
            ),
          IconButton(
            tooltip: '排序',
            onPressed: _showSortSheet,
            icon: Icon(
              Icons.swap_vert_rounded,
              size: 20,
              color: context.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _pillButton({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: context.softPrimary,
          borderRadius: BorderRadius.circular(15),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 15, color: AppColors.primary),
            const SizedBox(width: 4),
            Text(
              label,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: AppColors.primary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPermissionBanner(BuildContext context, MusicState state) {
    final String message = state.permission == MusicPermission.limited
        ? '当前仅能访问部分音频，可在系统设置中允许全部。'
        : '未获得音频权限，只能显示 MP4 曲目。';
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      padding: const EdgeInsets.fromLTRB(12, 7, 6, 7),
      decoration: BoxDecoration(
        color: context.softPrimary,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Row(
        children: <Widget>[
          const Icon(
            Icons.lock_outline_rounded,
            size: 14,
            color: AppColors.primary,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 10.5,
                height: 1.4,
                color: context.textSecondary,
              ),
            ),
          ),
          TextButton(
            onPressed: () => PhotoManager.openSetting(),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 30),
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            child: const Text('去设置', style: TextStyle(fontSize: 11)),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context, MusicState state) {
    switch (_tab) {
      case 0:
        return _buildTrackList(state);
      case 1:
        return _buildPlaylists(state);
      case 2:
        return _buildAlbums(state);
      default:
        return _buildArtists(state);
    }
  }

  Widget _buildTrackList(MusicState state) {
    final List<MusicTrack> tracks = _filteredTracks(state);
    if (tracks.isEmpty) {
      return EmptyState(
        icon: Icons.music_note_rounded,
        title: state.isScanning ? '正在扫描音乐…' : '还没有曲目',
        message: state.isScanning
            ? state.scanMessage ?? '正在读取本地音频与 MP4'
            : '扫描本地音频与 MP4 后，会按曲目、专辑和歌手自动归类。',
        actionLabel: state.isScanning ? null : '扫描音乐',
        onAction: state.isScanning ? null : _scan,
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.only(top: 4, bottom: 16),
      itemCount: tracks.length,
      itemBuilder: (BuildContext context, int index) {
        return MusicTrackTile(
          track: tracks[index],
          queue: tracks,
          index: index,
        );
      },
    );
  }

  Widget _buildPlaylists(MusicState state) {
    final int likedCount = state.likedTracks.length;
    final String keyword = _search.text.trim().toLowerCase();
    final List<MusicPlaylist> playlists = <MusicPlaylist>[
      for (final MusicPlaylist playlist in state.playlists)
        if (keyword.isEmpty || playlist.name.toLowerCase().contains(keyword))
          playlist,
    ];
    return ListView(
      padding: const EdgeInsets.only(top: 6, bottom: 16),
      children: <Widget>[
        if (keyword.isEmpty || '我喜欢的音乐'.contains(keyword))
          MusicPlaylistTile(
            name: '我喜欢的音乐',
            count: likedCount,
            icon: Icons.favorite_border_rounded,
            index: 1,
            onTap: () => context.push('/music/playlists/liked'),
          ),
        for (final MusicPlaylist playlist in playlists)
          MusicPlaylistTile(
            name: playlist.name,
            count: playlist.trackIds.length,
            icon: Icons.queue_music_rounded,
            index: state.playlists.indexOf(playlist),
            onTap: () => context.push('/music/playlists/${playlist.id}'),
            onLongPress: () => _showPlaylistActions(playlist),
          ),
      ],
    );
  }

  Widget _buildAlbums(MusicState state) {
    final List<MusicAlbum> albums = _albums(_filteredTracks(state));
    if (albums.isEmpty) {
      return const EmptyState(
        icon: Icons.album_outlined,
        title: '还没有专辑',
        message: '扫描音乐后，会按内嵌标签或文件夹自动归类。',
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.only(top: 6, bottom: 16),
      itemCount: albums.length,
      itemBuilder: (BuildContext context, int index) {
        return MusicAlbumTile(
          album: albums[index],
          index: index,
          onTap: () => showMusicTrackListSheet(
            context,
            ref,
            title: albums[index].name,
            tracks: albums[index].tracks,
          ),
        );
      },
    );
  }

  Widget _buildArtists(MusicState state) {
    final List<MusicArtist> artists = _artists(_filteredTracks(state));
    if (artists.isEmpty) {
      return const EmptyState(
        icon: Icons.people_outline_rounded,
        title: '还没有歌手',
        message: '扫描音乐后，会按歌手标签自动归类。',
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.only(top: 6, bottom: 16),
      itemCount: artists.length,
      itemBuilder: (BuildContext context, int index) {
        return MusicArtistTile(
          artist: artists[index],
          index: index,
          onTap: () => showMusicTrackListSheet(
            context,
            ref,
            title: artists[index].name,
            tracks: artists[index].tracks,
          ),
        );
      },
    );
  }

  List<MusicTrack> _filteredTracks(MusicState state) {
    final String keyword = _search.text.trim().toLowerCase();
    final List<MusicTrack> tracks = <MusicTrack>[
      for (final MusicTrack track in state.tracks)
        if (keyword.isEmpty || track.searchText.contains(keyword)) track,
    ];
    switch (_sort) {
      case MusicSortMode.title:
        tracks.sort(
          (MusicTrack a, MusicTrack b) => compareMusicTitle(a.title, b.title),
        );
      case MusicSortMode.duration:
        tracks.sort(
          (MusicTrack a, MusicTrack b) => b.durationMs.compareTo(a.durationMs),
        );
      case MusicSortMode.recent:
        tracks.sort(
          (MusicTrack a, MusicTrack b) => b.addedAt.compareTo(a.addedAt),
        );
    }
    return tracks;
  }

  List<MusicAlbum> _albums(List<MusicTrack> tracks) {
    final Map<String, List<MusicTrack>> groups = <String, List<MusicTrack>>{};
    for (final MusicTrack track in tracks) {
      groups.putIfAbsent(track.albumLabel, () => <MusicTrack>[]).add(track);
    }
    final List<MusicAlbum> albums = <MusicAlbum>[
      for (final MapEntry<String, List<MusicTrack>> entry in groups.entries)
        MusicAlbum(name: entry.key, tracks: entry.value),
    ];
    albums.sort(
      (MusicAlbum a, MusicAlbum b) => compareMusicTitle(a.name, b.name),
    );
    return albums;
  }

  List<MusicArtist> _artists(List<MusicTrack> tracks) {
    final Map<String, List<MusicTrack>> groups = <String, List<MusicTrack>>{};
    for (final MusicTrack track in tracks) {
      groups.putIfAbsent(track.artistLabel, () => <MusicTrack>[]).add(track);
    }
    final List<MusicArtist> artists = <MusicArtist>[
      for (final MapEntry<String, List<MusicTrack>> entry in groups.entries)
        MusicArtist(name: entry.key, tracks: entry.value),
    ];
    artists.sort(
      (MusicArtist a, MusicArtist b) => compareMusicTitle(a.name, b.name),
    );
    return artists;
  }

  Future<void> _showSortSheet() async {
    final MusicSortMode? result = await showModalBottomSheet<MusicSortMode>(
      context: context,
      builder: (BuildContext sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const SheetHeader(title: '排序方式'),
              for (final MusicSortMode mode in MusicSortMode.values)
                ListTile(
                  dense: true,
                  title: Text(
                    mode.label,
                    style: TextStyle(
                      fontSize: 13.5,
                      color: mode == _sort
                          ? AppColors.primary
                          : context.textPrimary,
                      fontWeight: mode == _sort
                          ? FontWeight.w600
                          : FontWeight.w400,
                    ),
                  ),
                  trailing: mode == _sort
                      ? const Icon(
                          Icons.check_rounded,
                          size: 18,
                          color: AppColors.primary,
                        )
                      : null,
                  onTap: () => Navigator.of(sheetContext).pop(mode),
                ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (result != null && result != _sort) setState(() => _sort = result);
  }

  Future<void> _createPlaylist() async {
    final String? name = await promptPlaylistName(context);
    if (name == null || name.trim().isEmpty || !mounted) return;
    final String id = ref
        .read(musicControllerProvider.notifier)
        .createPlaylist(name);
    context.push('/music/playlists/$id');
  }

  Future<void> _showPlaylistActions(MusicPlaylist playlist) async {
    final String? action = await showModalBottomSheet<String>(
      context: context,
      builder: (BuildContext sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              SheetHeader(title: playlist.name),
              SheetActionTile(
                icon: Icons.drive_file_rename_outline_rounded,
                label: '重命名',
                onTap: () => Navigator.of(sheetContext).pop('rename'),
              ),
              SheetActionTile(
                icon: Icons.delete_outline_rounded,
                label: '删除播放列表',
                danger: true,
                onTap: () => Navigator.of(sheetContext).pop('delete'),
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (action == null || !mounted) return;
    if (action == 'rename') {
      final String? name = await promptPlaylistName(
        context,
        initial: playlist.name,
        title: '重命名播放列表',
      );
      if (name == null || name.trim().isEmpty) return;
      ref
          .read(musicControllerProvider.notifier)
          .renamePlaylist(playlist.id, name);
      return;
    }
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('删除播放列表', style: TextStyle(fontSize: 16)),
        content: Text('「${playlist.name}」会从列表中移除，曲目文件不受影响。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      ref.read(musicControllerProvider.notifier).deletePlaylist(playlist.id);
    }
  }
}
