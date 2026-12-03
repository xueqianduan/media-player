// -------------------------------------------------------------------------
// 功能：音乐数据仓库
//
// 主要内容：
// - 曲目索引、播放列表、喜欢与上次播放位置的读写
// - 全部数据存本地 JSON 的 music 表，旧库自动补空表
// -------------------------------------------------------------------------

import 'dart:async';

import '../../../core/database/local_database.dart';
import '../domain/music_models.dart';

/// 从本地库读出的音乐快照。
class MusicSnapshot {
  const MusicSnapshot({
    this.tracks = const <MusicTrack>[],
    this.playlists = const <MusicPlaylist>[],
    this.likedIds = const <String>{},
    this.lastTrackId,
    this.lastPositionMs = 0,
  });

  final List<MusicTrack> tracks;
  final List<MusicPlaylist> playlists;
  final Set<String> likedIds;
  final String? lastTrackId;
  final int lastPositionMs;
}

/// 音乐仓库：只负责持久化，不包含扫描与播放逻辑。
class MusicRepository {
  const MusicRepository({required this.database});

  final LocalDatabase database;

  MusicSnapshot load() {
    final Map<String, dynamic> table = database.readTable('music');
    final List<MusicTrack> tracks = <MusicTrack>[];
    for (final Object? entry
        in table['tracks'] as List<dynamic>? ?? <dynamic>[]) {
      final MusicTrack? track = MusicTrack.fromJson(entry);
      if (track != null) tracks.add(track);
    }
    final List<MusicPlaylist> playlists = <MusicPlaylist>[];
    for (final Object? entry
        in table['playlists'] as List<dynamic>? ?? <dynamic>[]) {
      final MusicPlaylist? playlist = MusicPlaylist.fromJson(entry);
      if (playlist != null) playlists.add(playlist);
    }
    return MusicSnapshot(
      tracks: tracks,
      playlists: playlists,
      likedIds: (table['liked'] as List<dynamic>? ?? <dynamic>[])
          .whereType<String>()
          .toSet(),
      lastTrackId: table['lastTrackId'] as String?,
      lastPositionMs: (table['lastPositionMs'] as num?)?.toInt() ?? 0,
    );
  }

  void saveTracks(List<MusicTrack> tracks) {
    final Map<String, dynamic> table = database.readTable('music');
    table['tracks'] = tracks.map((MusicTrack track) => track.toJson()).toList();
    database.writeTable('music', table);
    unawaited(database.flush());
  }

  void savePlaylists(List<MusicPlaylist> playlists) {
    final Map<String, dynamic> table = database.readTable('music');
    table['playlists'] = playlists
        .map((MusicPlaylist playlist) => playlist.toJson())
        .toList();
    database.writeTable('music', table);
    unawaited(database.flush());
  }

  void saveLiked(Set<String> likedIds) {
    final Map<String, dynamic> table = database.readTable('music');
    table['liked'] = likedIds.toList();
    database.writeTable('music', table);
    unawaited(database.flush());
  }

  void saveLastPlayed(String? trackId, int positionMs) {
    final Map<String, dynamic> table = database.readTable('music');
    table['lastTrackId'] = trackId;
    table['lastPositionMs'] = positionMs;
    database.writeTable('music', table);
    unawaited(database.flush());
  }
}
