// -------------------------------------------------------------------------
// 功能：音乐扫描
//
// 主要内容：
// - photo_manager 扫描本地音频，读取时长与内嵌标签
// - 从视频媒体库挑出 MP4 作为可听曲目
// - 原生标签桥缺失时回退文件名解析
// -------------------------------------------------------------------------

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:photo_manager/photo_manager.dart';

import '../../library/data/media_resolver.dart';
import '../../library/domain/models.dart';
import '../domain/music_models.dart';

/// 音乐权限状态。
enum MusicPermission { granted, limited, denied, unsupported }

/// 扫描结果。
class MusicScanResult {
  const MusicScanResult({
    required this.tracks,
    required this.permission,
    this.message,
  });

  final List<MusicTrack> tracks;
  final MusicPermission permission;
  final String? message;
}

/// 本地音乐扫描器。
class MusicScanner {
  const MusicScanner();

  static const MethodChannel _channel = MethodChannel('lumiplayer/music');

  bool get isSupported => Platform.isAndroid || Platform.isIOS;

  Future<MusicPermission> requestPermission() async {
    if (!isSupported) return MusicPermission.unsupported;
    try {
      final PermissionState state = await PhotoManager.requestPermissionExtend(
        requestOption: PermissionRequestOption(
          androidPermission: AndroidPermission(
            type: RequestType.audio,
            mediaLocation: false,
          ),
        ),
      );
      return switch (state) {
        PermissionState.authorized => MusicPermission.granted,
        PermissionState.limited => MusicPermission.limited,
        _ => MusicPermission.denied,
      };
    } on Object {
      return MusicPermission.denied;
    }
  }

  /// 扫描音频与媒体库里的 MP4。
  Future<MusicScanResult> scan({
    required LibraryState library,
    bool includeVideos = true,
    void Function(double progress, String message)? onProgress,
  }) async {
    final MusicPermission permission = await requestPermission();
    onProgress?.call(0.02, '正在读取音乐权限…');

    final List<MusicTrack> tracks = <MusicTrack>[];
    if (permission == MusicPermission.granted ||
        permission == MusicPermission.limited) {
      tracks.addAll(await _scanAudio(onProgress: onProgress));
    }

    if (includeVideos) {
      onProgress?.call(0.9, '正在整理 MP4 曲目…');
      tracks.addAll(await _videoTracks(library));
    }

    // 同一路径只保留一条，音频优先。
    final Map<String, MusicTrack> unique = <String, MusicTrack>{};
    for (final MusicTrack track in tracks) {
      unique.putIfAbsent(track.path, () => track);
    }
    final List<MusicTrack> result = unique.values.toList()
      ..sort(
        (MusicTrack a, MusicTrack b) => compareMusicTitle(a.title, b.title),
      );
    onProgress?.call(1, '共找到 ${result.length} 首');
    return MusicScanResult(
      tracks: result,
      permission: permission,
      message: permission == MusicPermission.limited
          ? '仅能访问部分音频，可在系统设置中允许全部。'
          : null,
    );
  }

  Future<List<MusicTrack>> _scanAudio({
    void Function(double progress, String message)? onProgress,
  }) async {
    try {
      final List<AssetPathEntity> paths = await PhotoManager.getAssetPathList(
        type: RequestType.audio,
        onlyAll: true,
      );
      if (paths.isEmpty) return <MusicTrack>[];
      final AssetPathEntity all = paths.first;

      final List<AssetEntity> assets = <AssetEntity>[];
      int page = 0;
      while (true) {
        final List<AssetEntity> batch = await all.getAssetListPaged(
          page: page,
          size: 200,
        );
        assets.addAll(batch);
        if (batch.length < 200) break;
        page += 1;
      }
      if (assets.isEmpty) return <MusicTrack>[];

      final List<MusicTrack> tracks = <MusicTrack>[];
      const int batchSize = 12;
      for (int start = 0; start < assets.length; start += batchSize) {
        final int end = (start + batchSize).clamp(0, assets.length);
        final List<MusicTrack?> batch = await Future.wait(
          assets.sublist(start, end).map(_trackFromAsset),
        );
        for (final MusicTrack? track in batch) {
          if (track != null) tracks.add(track);
        }
        onProgress?.call(
          0.05 + 0.8 * (end / assets.length),
          '正在读取音乐标签 $end / ${assets.length}',
        );
      }
      return tracks;
    } on Object {
      return <MusicTrack>[];
    }
  }

  Future<MusicTrack?> _trackFromAsset(AssetEntity asset) async {
    try {
      final File? file = await asset.file;
      if (file == null || !await file.exists()) return null;
      final Map<String, dynamic>? tags = await _readTags(file.path);
      final String fallback = _titleFromName(asset.title ?? file.path);
      final String? tagTitle = (tags?['title'] as String?)?.trim();
      final String? artist = (tags?['artist'] as String?)?.trim();
      final String? album = (tags?['album'] as String?)?.trim();
      final int tagDuration = (tags?['durationMs'] as num?)?.toInt() ?? 0;
      final int durationMs = tagDuration > 0
          ? tagDuration
          : asset.duration * 1000;
      return MusicTrack(
        id: 'audio:${asset.id}',
        path: file.path,
        title: tagTitle == null || tagTitle.isEmpty ? fallback : tagTitle,
        artist: artist == null || artist.isEmpty ? null : artist,
        album: album == null || album.isEmpty ? null : album,
        durationMs: durationMs,
        isVideo: false,
        coverPath: tags?['coverPath'] as String?,
        fileSize: await file.length(),
        addedAt: asset.createDateTime,
      );
    } on Object {
      return null;
    }
  }

  /// 媒体库里的 MP4 也进入音乐库；标题取文件名，歌手/专辑取所在文件夹。
  Future<List<MusicTrack>> _videoTracks(LibraryState library) async {
    const MediaResolver resolver = MediaResolver();
    final List<MusicTrack> tracks = <MusicTrack>[];
    for (final MediaItem item in library.media) {
      final String name = item.originalName.toLowerCase();
      if (!name.endsWith('.mp4') && !name.endsWith('.m4v')) continue;
      String path = item.sourceLocator;
      if (!path.startsWith('/')) {
        // 相册资源可能只存了 asset id，播放前必须换成真实路径。
        final String? resolved = await resolver.resolve(item);
        if (resolved == null) continue;
        path = resolved;
      }
      final SourceFolder? folder = library.folderById(item.folderId);
      tracks.add(
        MusicTrack(
          // 视频扫描会重建 UUID，sourceId（MediaStore id）才是稳定的。
          id: 'video:${item.sourceId}',
          path: path,
          title: _titleFromName(item.displayName),
          artist: folder?.name,
          album: folder?.name,
          durationMs: item.durationMs,
          isVideo: true,
          coverPath: item.thumbnailPath,
          mediaId: item.sourceId,
          fileSize: item.fileSize,
          addedAt: item.createdAt,
        ),
      );
    }
    return tracks;
  }

  Future<Map<String, dynamic>?> _readTags(String path) async {
    if (!Platform.isAndroid) return null;
    try {
      final Map<Object?, Object?>? raw = await _channel
          .invokeMethod<Map<Object?, Object?>>('readTags', <String, dynamic>{
            'path': path,
          });
      if (raw == null) return null;
      return raw.map(
        (Object? key, Object? value) =>
            MapEntry<String, dynamic>('$key', value),
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static String _titleFromName(String value) {
    final String name = value.split(RegExp(r'[/\\]')).last;
    final int dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }
}
