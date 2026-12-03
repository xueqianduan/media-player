// -------------------------------------------------------------------------
// 功能：音乐库控制器
//
// 主要内容：
// - 扫描本地音频与 MP4，维护曲目索引
// - 喜欢、自建播放列表的增删改
// -------------------------------------------------------------------------

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../app/providers.dart';
import '../../library/application/library_controller.dart';
import '../../library/domain/models.dart';
import '../../settings/application/settings_controller.dart';
import '../data/music_repository.dart';
import '../data/music_scanner.dart';
import '../domain/music_models.dart';

/// 音乐库状态。
class MusicState {
  const MusicState({
    this.tracks = const <MusicTrack>[],
    this.playlists = const <MusicPlaylist>[],
    this.likedIds = const <String>{},
    this.loaded = false,
    this.isScanning = false,
    this.scanProgress = 0,
    this.scanMessage,
    this.permission = MusicPermission.granted,
    this.message,
  });

  final List<MusicTrack> tracks;
  final List<MusicPlaylist> playlists;
  final Set<String> likedIds;
  final bool loaded;
  final bool isScanning;
  final double scanProgress;
  final String? scanMessage;
  final MusicPermission permission;
  final String? message;

  List<MusicTrack> get likedTracks => <MusicTrack>[
    for (final MusicTrack track in tracks)
      if (likedIds.contains(track.id)) track,
  ];

  MusicTrack? trackById(String? id) {
    if (id == null) return null;
    for (final MusicTrack track in tracks) {
      if (track.id == id) return track;
    }
    return null;
  }

  MusicPlaylist? playlistById(String id) {
    for (final MusicPlaylist playlist in playlists) {
      if (playlist.id == id) return playlist;
    }
    return null;
  }

  List<MusicTrack> tracksOfPlaylist(String playlistId) {
    final MusicPlaylist? playlist = playlistById(playlistId);
    if (playlist == null) return const <MusicTrack>[];
    final Map<String, MusicTrack> byId = <String, MusicTrack>{
      for (final MusicTrack track in tracks) track.id: track,
    };
    return <MusicTrack>[
      for (final String id in playlist.trackIds)
        if (byId[id] != null) byId[id]!,
    ];
  }

  MusicState copyWith({
    List<MusicTrack>? tracks,
    List<MusicPlaylist>? playlists,
    Set<String>? likedIds,
    bool? loaded,
    bool? isScanning,
    double? scanProgress,
    String? scanMessage,
    MusicPermission? permission,
    String? message,
    bool clearMessage = false,
    bool clearScanMessage = false,
  }) {
    return MusicState(
      tracks: tracks ?? this.tracks,
      playlists: playlists ?? this.playlists,
      likedIds: likedIds ?? this.likedIds,
      loaded: loaded ?? this.loaded,
      isScanning: isScanning ?? this.isScanning,
      scanProgress: scanProgress ?? this.scanProgress,
      scanMessage: clearScanMessage ? null : (scanMessage ?? this.scanMessage),
      permission: permission ?? this.permission,
      message: clearMessage ? null : (message ?? this.message),
    );
  }
}

final Provider<MusicRepository> musicRepositoryProvider =
    Provider<MusicRepository>((Ref ref) {
      return MusicRepository(database: ref.watch(databaseProvider));
    });

final Provider<MusicScanner> musicScannerProvider = Provider<MusicScanner>(
  (Ref ref) => const MusicScanner(),
);

final NotifierProvider<MusicController, MusicState> musicControllerProvider =
    NotifierProvider<MusicController, MusicState>(MusicController.new);

/// 音乐库控制器。
class MusicController extends Notifier<MusicState> {
  static const Uuid _uuid = Uuid();

  @override
  MusicState build() {
    final MusicSnapshot snapshot = ref.read(musicRepositoryProvider).load();
    return MusicState(
      tracks: snapshot.tracks,
      playlists: snapshot.playlists,
      likedIds: snapshot.likedIds,
      loaded: true,
    );
  }

  Future<void> scan() async {
    if (state.isScanning) return;
    final LibraryState library = ref.read(libraryControllerProvider);
    state = state.copyWith(
      isScanning: true,
      scanProgress: 0,
      scanMessage: '准备扫描音乐…',
      clearMessage: true,
    );
    try {
      final MusicScanResult result = await ref
          .read(musicScannerProvider)
          .scan(
            library: library,
            includeVideos: ref.read(settingsControllerProvider).musicScanMp4,
            onProgress: (double progress, String message) {
              state = state.copyWith(
                scanProgress: progress,
                scanMessage: message,
                isScanning: true,
              );
            },
          );
      // 保留按路径匹配的旧封面，避免重复扫描后封面丢失。
      final Map<String, String> covers = <String, String>{
        for (final MusicTrack track in state.tracks)
          if (track.coverPath != null) track.path: track.coverPath!,
      };
      final List<MusicTrack> tracks = <MusicTrack>[
        for (final MusicTrack track in result.tracks)
          if (track.coverPath == null && covers[track.path] != null)
            track.copyWith(coverPath: covers[track.path])
          else
            track,
      ];
      final Set<String> available = <String>{
        for (final MusicTrack track in tracks) track.id,
      };
      final Set<String> liked = <String>{
        for (final String id in state.likedIds)
          if (available.contains(id)) id,
      };
      // 播放列表保留曲目 id；曲目被移除时列表里自然少一项。
      final List<MusicPlaylist> playlists = <MusicPlaylist>[
        for (final MusicPlaylist playlist in state.playlists)
          playlist.copyWith(
            trackIds: <String>[
              for (final String id in playlist.trackIds)
                if (available.contains(id)) id,
            ],
          ),
      ];
      state = state.copyWith(
        tracks: tracks,
        likedIds: liked,
        playlists: playlists,
        isScanning: false,
        scanProgress: 1,
        permission: result.permission,
        scanMessage: result.message ?? '共 ${tracks.length} 首曲目',
        message: result.permission == MusicPermission.denied
            ? '未获得音频权限，暂时只显示 MP4 曲目'
            : result.message,
      );
      final MusicRepository repository = ref.read(musicRepositoryProvider);
      repository.saveTracks(tracks);
      repository.saveLiked(liked);
      repository.savePlaylists(playlists);
    } on Object catch (error) {
      state = state.copyWith(
        isScanning: false,
        scanMessage: null,
        clearScanMessage: true,
        message: '扫描失败：$error',
      );
    }
  }

  void toggleLiked(String trackId) {
    final Set<String> liked = <String>{...state.likedIds};
    if (!liked.remove(trackId)) liked.add(trackId);
    state = state.copyWith(likedIds: liked);
    ref.read(musicRepositoryProvider).saveLiked(liked);
  }

  bool isLiked(String trackId) => state.likedIds.contains(trackId);

  String createPlaylist(String name) {
    final String trimmed = name.trim();
    final String id = _uuid.v4();
    final DateTime now = DateTime.now();
    final List<MusicPlaylist> playlists = <MusicPlaylist>[
      ...state.playlists,
      MusicPlaylist(
        id: id,
        name: trimmed.isEmpty ? '新建播放列表' : trimmed,
        trackIds: const <String>[],
        createdAt: now,
        updatedAt: now,
      ),
    ];
    _commitPlaylists(playlists);
    return id;
  }

  void renamePlaylist(String playlistId, String name) {
    final String trimmed = name.trim();
    if (trimmed.isEmpty) return;
    _commitPlaylists(<MusicPlaylist>[
      for (final MusicPlaylist playlist in state.playlists)
        playlist.id == playlistId
            ? playlist.copyWith(name: trimmed, updatedAt: DateTime.now())
            : playlist,
    ]);
  }

  void deletePlaylist(String playlistId) {
    _commitPlaylists(
      state.playlists
          .where((MusicPlaylist playlist) => playlist.id != playlistId)
          .toList(),
    );
  }

  /// 把曲目加入播放列表；已存在时返回 false。
  bool addTrackToPlaylist(String playlistId, String trackId) {
    final MusicPlaylist? playlist = state.playlistById(playlistId);
    if (playlist == null || playlist.trackIds.contains(trackId)) return false;
    _commitPlaylists(<MusicPlaylist>[
      for (final MusicPlaylist item in state.playlists)
        item.id == playlistId
            ? item.copyWith(
                trackIds: <String>[...item.trackIds, trackId],
                updatedAt: DateTime.now(),
              )
            : item,
    ]);
    return true;
  }

  void removeTrackFromPlaylist(String playlistId, String trackId) {
    final MusicPlaylist? playlist = state.playlistById(playlistId);
    if (playlist == null) return;
    _commitPlaylists(<MusicPlaylist>[
      for (final MusicPlaylist item in state.playlists)
        item.id == playlistId
            ? item.copyWith(
                trackIds: item.trackIds
                    .where((String id) => id != trackId)
                    .toList(),
                updatedAt: DateTime.now(),
              )
            : item,
    ]);
  }

  void _commitPlaylists(List<MusicPlaylist> playlists) {
    state = state.copyWith(playlists: playlists);
    ref.read(musicRepositoryProvider).savePlaylists(playlists);
  }

  void clearMessage() {
    if (state.message == null) return;
    state = state.copyWith(clearMessage: true);
  }
}
