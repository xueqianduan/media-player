// -------------------------------------------------------------------------
// 功能：音乐模块领域模型
//
// 主要内容：
// - 曲目（本地音频 + MP4）
// - 自建播放列表
// - 专辑 / 歌手分组与排序枚举
// -------------------------------------------------------------------------

/// 曲目排序方式。
enum MusicSortMode {
  title('按名称'),
  duration('按时长'),
  recent('最近添加');

  const MusicSortMode(this.label);

  final String label;
}

/// 一首可播放曲目：本地音频，或带音轨的 MP4。
class MusicTrack {
  const MusicTrack({
    required this.id,
    required this.path,
    required this.title,
    this.artist,
    this.album,
    required this.durationMs,
    required this.isVideo,
    this.coverPath,
    this.mediaId,
    this.fileSize = 0,
    required this.addedAt,
  });

  final String id;
  final String path;
  final String title;
  final String? artist;
  final String? album;
  final int durationMs;
  final bool isVideo;

  /// 内嵌封面或 MP4 截帧保存后的本地路径。
  final String? coverPath;

  /// MP4 曲目的稳定来源 id（MediaStore id）；「切看画面」时再换成当前媒体库 id。
  final String? mediaId;
  final int fileSize;
  final DateTime addedAt;

  String get artistLabel {
    final String? value = artist?.trim();
    return value == null || value.isEmpty ? '未知歌手' : value;
  }

  String get albumLabel {
    final String? value = album?.trim();
    return value == null || value.isEmpty ? '未知专辑' : value;
  }

  bool get isAudio => !isVideo;

  String get searchText =>
      '$title ${artistLabel == '未知歌手' ? '' : artistLabel} '
              '${albumLabel == '未知专辑' ? '' : albumLabel}'
          .toLowerCase();

  MusicTrack copyWith({
    String? title,
    String? artist,
    String? album,
    String? coverPath,
    int? durationMs,
  }) {
    return MusicTrack(
      id: id,
      path: path,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      durationMs: durationMs ?? this.durationMs,
      isVideo: isVideo,
      coverPath: coverPath ?? this.coverPath,
      mediaId: mediaId,
      fileSize: fileSize,
      addedAt: addedAt,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'path': path,
    'title': title,
    'artist': artist,
    'album': album,
    'durationMs': durationMs,
    'isVideo': isVideo,
    'coverPath': coverPath,
    'mediaId': mediaId,
    'fileSize': fileSize,
    'addedAt': addedAt.toIso8601String(),
  };

  static MusicTrack? fromJson(Object? value) {
    if (value is! Map) return null;
    final Map<String, dynamic> json = Map<String, dynamic>.from(value);
    final String? id = json['id'] as String?;
    final String? path = json['path'] as String?;
    if (id == null || path == null || path.isEmpty) return null;
    return MusicTrack(
      id: id,
      path: path,
      title: (json['title'] as String?)?.trim().isNotEmpty == true
          ? json['title'] as String
          : _fileTitle(path),
      artist: json['artist'] as String?,
      album: json['album'] as String?,
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
      isVideo: json['isVideo'] as bool? ?? false,
      coverPath: json['coverPath'] as String?,
      mediaId: json['mediaId'] as String?,
      fileSize: (json['fileSize'] as num?)?.toInt() ?? 0,
      addedAt:
          DateTime.tryParse(json['addedAt'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

/// 自建播放列表；「我喜欢的音乐」由收藏集合虚拟生成，不入库。
class MusicPlaylist {
  const MusicPlaylist({
    required this.id,
    required this.name,
    required this.trackIds,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final List<String> trackIds;
  final DateTime createdAt;
  final DateTime updatedAt;

  MusicPlaylist copyWith({
    String? name,
    List<String>? trackIds,
    DateTime? updatedAt,
  }) {
    return MusicPlaylist(
      id: id,
      name: name ?? this.name,
      trackIds: trackIds ?? this.trackIds,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'trackIds': trackIds,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
  };

  static MusicPlaylist? fromJson(Object? value) {
    if (value is! Map) return null;
    final Map<String, dynamic> json = Map<String, dynamic>.from(value);
    final String? id = json['id'] as String?;
    final String? name = json['name'] as String?;
    if (id == null || name == null || name.trim().isEmpty) return null;
    return MusicPlaylist(
      id: id,
      name: name,
      trackIds: (json['trackIds'] as List<dynamic>? ?? <dynamic>[])
          .whereType<String>()
          .toList(),
      createdAt:
          DateTime.tryParse(json['createdAt'] as String? ?? '') ??
          DateTime.now(),
      updatedAt:
          DateTime.tryParse(json['updatedAt'] as String? ?? '') ??
          DateTime.now(),
    );
  }
}

/// 专辑分组。
class MusicAlbum {
  const MusicAlbum({required this.name, required this.tracks});

  final String name;
  final List<MusicTrack> tracks;

  String? get coverPath {
    for (final MusicTrack track in tracks) {
      if (track.coverPath != null) return track.coverPath;
    }
    return null;
  }

  String get artistLabel {
    for (final MusicTrack track in tracks) {
      if (track.artistLabel != '未知歌手') return track.artistLabel;
    }
    return '未知歌手';
  }
}

/// 歌手分组。
class MusicArtist {
  const MusicArtist({required this.name, required this.tracks});

  final String name;
  final List<MusicTrack> tracks;
}

/// 自然排序：数字段按数值比较，避免 10 排在 2 前面。
int compareMusicTitle(String a, String b) {
  final RegExp pattern = RegExp(r'(\d+|\D+)');
  final List<String> left = pattern
      .allMatches(a.toLowerCase())
      .map((RegExpMatch match) => match.group(0)!)
      .toList();
  final List<String> right = pattern
      .allMatches(b.toLowerCase())
      .map((RegExpMatch match) => match.group(0)!)
      .toList();
  for (int i = 0; i < left.length && i < right.length; i++) {
    final String l = left[i];
    final String r = right[i];
    final int? ln = int.tryParse(l);
    final int? rn = int.tryParse(r);
    if (ln != null && rn != null) {
      if (ln != rn) return ln.compareTo(rn);
    } else {
      final int result = l.compareTo(r);
      if (result != 0) return result;
    }
  }
  return left.length.compareTo(right.length);
}

String _fileTitle(String path) {
  final String name = path.split(RegExp(r'[/\\]')).last;
  final int dot = name.lastIndexOf('.');
  return dot > 0 ? name.substring(0, dot) : name;
}
