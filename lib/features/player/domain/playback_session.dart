// -------------------------------------------------------------------------
// 功能：播放会话
//
// 主要内容：
// - 进度定时保存与关键时机保存
// - 95% 完成判定
// - 续播阈值与播放结束回调
// -------------------------------------------------------------------------

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../library/domain/models.dart';
import 'playback_engine.dart';
import 'playback_queue.dart';
import 'playback_tracks.dart';

/// 进度保存回调（由 Application 层落库）。
typedef ProgressSaver = void Function({
  required String mediaId,
  required int positionMs,
  required int durationMs,
  required bool completed,
});

/// 播放源解析：相册资源需要先换取本地文件路径。
typedef SourceResolver = Future<String?> Function(MediaItem item);

/// 读取某部视频上次使用的字幕与音轨。
typedef TrackPreferenceReader = MediaTrackPreference? Function(String mediaId);

/// 记录某部视频当前的字幕与音轨选择。
typedef TrackPreferenceSaver = void Function({
  required String mediaId,
  required String subtitleMode,
  required String? subtitleTrackId,
  required String audioMode,
  required String? audioTrackId,
});

class _StreamSeek {
  _StreamSeek(this.target, this.autoPlay);

  final Duration target;
  bool autoPlay;
  bool issued = false;
  bool retried = false;
}

/// 播放会话：统一管理播放引擎、播放队列与进度记忆。
///
/// 高频进度只更新 [position]，不触发整页重建。
class PlaybackSession {
  PlaybackSession({
    required this.engine,
    required this.queue,
    required this.mediaById,
    required this.resolveSource,
    required this.onSaveProgress,
    this.readTrackPreference,
    this.saveTrackPreference,
    this.httpHeadersFor,
    this.canSeekOnDemand,
    this.openTimeout = const Duration(seconds: 10),
    double initialSpeed = 1.0,
  }) : speed = ValueNotifier<double>(initialSpeed) {
    _subscriptions.addAll(<StreamSubscription<dynamic>>[
      engine.positionStream.listen((Duration value) {
        position.value = value;
        _checkStreamSeek();
      }),
      engine.durationStream.listen((Duration value) {
        if (value > Duration.zero) duration.value = value;
      }),
      engine.playingStream.listen((bool value) {
        playing.value = value;
        if (status.value != PlaybackStatus.initializing &&
            status.value != PlaybackStatus.error &&
            status.value != PlaybackStatus.completed) {
          status.value = value ? PlaybackStatus.playing : PlaybackStatus.paused;
        }
      }),
      engine.bufferingStream.listen((bool value) {
        buffering.value = value;
        _checkStreamSeek();
      }),
      engine.completedStream.listen((bool value) {
        if (value) {
          final _StreamSeek? seek = _streamSeek;
          if (seek == null) {
            unawaited(_handleCompleted());
          } else if (seek.target == duration.value && _nearStreamTarget(seek)) {
            _clearStreamSeek();
            unawaited(_handleCompleted());
          } else {
            unawaited(_retryStreamSeek(seek));
          }
        }
      }),
      engine.errorStream.listen((String message) {
        final _StreamSeek? seek = _streamSeek;
        if (seek != null) {
          unawaited(_retryStreamSeek(seek));
          return;
        }
        error.value = '播放出错：$message';
        status.value = PlaybackStatus.error;
      }),
      engine.subtitlesStream.listen((PlaybackSubtitles value) {
        if (_disposed) return;
        subtitles.value = value;
        unawaited(_restoreTracksWhenReady());
      }),
      engine.audioStream.listen((PlaybackAudio value) {
        if (_disposed) return;
        audio.value = value;
        unawaited(_restoreTracksWhenReady());
      }),
    ]);
    _autoSaveTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (playing.value) saveProgress();
    });
  }

  final VideoPlaybackEngine engine;
  final PlaybackQueue queue;
  final Map<String, MediaItem> mediaById;
  final SourceResolver resolveSource;
  final ProgressSaver onSaveProgress;
  final TrackPreferenceReader? readTrackPreference;
  final TrackPreferenceSaver? saveTrackPreference;

  /// 远端串流需要的请求头（Bearer 鉴权）；本地播放返回空表即可。
  final Map<String, String> Function(MediaItem item)? httpHeadersFor;
  final bool Function(MediaItem item)? canSeekOnDemand;

  /// 打开媒体的最长等待时间；网络源比本地文件更慢。
  final Duration openTimeout;

  final ValueNotifier<Duration> position = ValueNotifier<Duration>(
    Duration.zero,
  );
  final ValueNotifier<Duration> duration = ValueNotifier<Duration>(
    Duration.zero,
  );
  final ValueNotifier<bool> playing = ValueNotifier<bool>(false);
  final ValueNotifier<bool> buffering = ValueNotifier<bool>(false);
  final ValueNotifier<Duration?> pendingStreamSeek = ValueNotifier<Duration?>(
    null,
  );
  final ValueNotifier<double> speed;
  final ValueNotifier<String?> error = ValueNotifier<String?>(null);
  final ValueNotifier<String?> currentMediaId = ValueNotifier<String?>(null);
  final ValueNotifier<PlaybackStatus> status = ValueNotifier<PlaybackStatus>(
    PlaybackStatus.idle,
  );
  final ValueNotifier<PlaybackSubtitles> subtitles =
      ValueNotifier<PlaybackSubtitles>(const PlaybackSubtitles.loading());
  final ValueNotifier<bool> subtitleBusy = ValueNotifier<bool>(false);
  final ValueNotifier<String?> subtitleError = ValueNotifier<String?>(null);
  final ValueNotifier<PlaybackAudio> audio = ValueNotifier<PlaybackAudio>(
    const PlaybackAudio.loading(),
  );
  final ValueNotifier<bool> audioBusy = ValueNotifier<bool>(false);
  final ValueNotifier<String?> audioError = ValueNotifier<String?>(null);

  final List<StreamSubscription<dynamic>> _subscriptions =
      <StreamSubscription<dynamic>>[];
  Timer? _autoSaveTimer;
  bool _disposed = false;
  bool _opening = false;
  bool _changingSubtitle = false;
  bool _changingAudio = false;
  int _mediaRevision = 0;
  MediaTrackPreference? _pendingTrackPreference;
  bool _restoringTracks = false;
  _StreamSeek? _streamSeek;
  _StreamSeek? _failedStreamSeek;
  Timer? _streamSeekTimeout;
  Timer? _streamSeekSettle;

  MediaItem? get currentItem {
    final String? id = currentMediaId.value;
    return id == null ? null : mediaById[id];
  }

  String get currentTitle => currentItem?.displayName ?? '';

  /// 开始播放。[startAt] 为空时从头播放。
  Future<String?> _resolveWithTimeout(MediaItem item) async {
    try {
      return await resolveSource(item).timeout(const Duration(seconds: 10));
    } on TimeoutException {
      return null;
    }
  }

  // ===== 启动与打开 =====
  Future<void> start({Duration? startAt}) async {
    await _openCurrent(startAt: startAt ?? Duration.zero);
  }

  Future<void> _openCurrent({
    required Duration startAt,
    bool autoPlay = true,
    bool recoveringStream = false,
  }) async {
    if (_disposed || _opening) return;
    final String? id = queue.currentId;
    if (id == null) {
      error.value = '播放队列为空';
      status.value = PlaybackStatus.error;
      return;
    }
    final MediaItem? item = mediaById[id];
    if (item == null) {
      error.value = '视频记录不存在';
      status.value = PlaybackStatus.error;
      return;
    }

    _opening = true;
    if (!recoveringStream) {
      _clearStreamSeek();
      _failedStreamSeek = null;
    }
    _mediaRevision++;
    currentMediaId.value = id;
    _pendingTrackPreference = readTrackPreference?.call(id);
    _restoringTracks = false;
    completed.value = false;
    error.value = null;
    if (!recoveringStream) {
      position.value = Duration.zero;
      duration.value = Duration.zero;
    }
    subtitles.value = const PlaybackSubtitles.loading();
    subtitleError.value = null;
    audio.value = const PlaybackAudio.loading();
    audioError.value = null;
    status.value = PlaybackStatus.initializing;
    try {
      debugPrint(
        '[LumiPlayer] resolve start id=${item.id} '
        'type=${item.sourceType.name} locator=${item.sourceLocator}',
      );
      // 解析也要有上限：photo_manager 在云资源上可能长时间不返回。
      // 用 try/catch 而不是 onTimeout 回调，避免解析器返回非空 Future 时的类型问题。
      final String? source = await _resolveWithTimeout(item);
      if (_disposed) return;
      if (source == null || source.isEmpty) {
        throw const PlaybackException('视频文件不存在或访问权限已失效');
      }
      debugPrint('[LumiPlayer] resolve done path=$source');
      await engine
          .open(
            source,
            startAt: startAt,
            autoPlay: autoPlay,
            httpHeaders: httpHeadersFor?.call(item) ?? const <String, String>{},
            openTimeout: openTimeout,
          )
          .timeout(openTimeout + const Duration(seconds: 15));
      if (_disposed) return;
      await engine.setSpeed(speed.value);
      if (_disposed) return;
      subtitles.value = engine.subtitles;
      audio.value = engine.audio;
      status.value = autoPlay ? PlaybackStatus.playing : PlaybackStatus.paused;
    } on TimeoutException {
      if (_disposed) return;
      error.value = '加载超时，可能是文件过大或存储读取过慢，请重试';
      status.value = PlaybackStatus.error;
    } on PlaybackException catch (exception) {
      if (_disposed) return;
      error.value = exception.message;
      status.value = PlaybackStatus.error;
    } on Object catch (exception) {
      if (_disposed) return;
      debugPrint('[LumiPlayer] open failed: $exception');
      error.value = '无法播放该视频，文件可能已损坏或格式不受支持';
      status.value = PlaybackStatus.error;
    } finally {
      _opening = false;
      if (!_disposed) {
        if (status.value == PlaybackStatus.error) {
          _pendingTrackPreference = null;
        } else {
          // 轨道列表此时才真正可读，按这部视频上次的选择恢复。
          unawaited(_restoreTracksWhenReady());
        }
      }
    }
  }

  /// 等当前视频的字幕和音轨都读取完成，再套用保存的选择。
  Future<void> _restoreTracksWhenReady() async {
    final MediaTrackPreference? pending = _pendingTrackPreference;
    if (pending == null || _disposed || _opening || _restoringTracks) return;
    // 用户已经手动切换时以用户选择为准，不再套用旧偏好。
    if (_changingSubtitle || _changingAudio) return;
    final PlaybackSubtitles subtitleState = subtitles.value;
    final PlaybackAudio audioState = audio.value;
    if (subtitleState.loading || audioState.loading) return;

    _pendingTrackPreference = null;
    _restoringTracks = true;
    final int revision = _mediaRevision;
    try {
      final String? subtitleMode = pending.subtitleMode;
      final String? subtitleTrackId = pending.subtitleTrackId;
      try {
        if (subtitleMode == SubtitleSelectionMode.off.name) {
          await engine.disableSubtitles();
        } else if (subtitleMode == SubtitleSelectionMode.track.name &&
            subtitleTrackId != null &&
            subtitleState.tracks.any(
              (SubtitleTrackInfo track) =>
                  track.id == subtitleTrackId && track.supportsTextRendering,
            )) {
          await engine.selectSubtitleTrack(subtitleTrackId);
        }
        if (!_disposed && revision == _mediaRevision) {
          subtitles.value = engine.subtitles;
        }
      } on Object catch (error) {
        debugPrint('[LumiPlayer] restore subtitle failed: $error');
      }
      if (_disposed || revision != _mediaRevision) return;

      final String? audioMode = pending.audioMode;
      final String? audioTrackId = pending.audioTrackId;
      if (audioMode == AudioSelectionMode.track.name &&
          audioTrackId != null &&
          audioState.tracks.any(
            (AudioTrackInfo track) => track.id == audioTrackId,
          )) {
        try {
          await engine.selectAudioTrack(audioTrackId);
          if (!_disposed && revision == _mediaRevision) {
            audio.value = engine.audio;
          }
        } on Object catch (error) {
          debugPrint('[LumiPlayer] restore audio failed: $error');
        }
      }
    } finally {
      _restoringTracks = false;
    }
  }

  /// 用户主动切换后写入这部视频的偏好。
  void _persistTrackPreference() {
    final TrackPreferenceSaver? saver = saveTrackPreference;
    final String? id = currentMediaId.value;
    if (_disposed || saver == null || id == null) return;
    final SubtitleSelection subtitleSelection = subtitles.value.selection;
    final AudioSelection audioSelection = audio.value.selection;
    saver(
      mediaId: id,
      subtitleMode: subtitleSelection.mode.name,
      subtitleTrackId: subtitleSelection.trackId,
      audioMode: audioSelection.mode.name,
      audioTrackId: audioSelection.trackId,
    );
  }

  final ValueNotifier<bool> completed = ValueNotifier<bool>(false);

  Future<void> _handleCompleted() async {
    completed.value = true;
    saveProgress(forceCompleted: true);
    final String? nextId = queue.next(auto: true);
    if (nextId == null) {
      playing.value = false;
      status.value = PlaybackStatus.completed;
      return;
    }
    await _openCurrent(startAt: Duration.zero);
  }

  // ===== 播放控制 =====
  Future<void> togglePlay() async {
    final _StreamSeek? seek = _streamSeek;
    if (seek != null) {
      seek.autoPlay = !seek.autoPlay;
      if (_opening) return;
      if (seek.autoPlay) {
        await engine.play();
      } else {
        await engine.pause();
      }
      return;
    }
    if (status.value == PlaybackStatus.error) {
      await retry();
      return;
    }
    if (completed.value) {
      await seekTo(Duration.zero);
      completed.value = false;
    }
    if (playing.value) {
      await engine.pause();
      saveProgress();
    } else {
      await engine.play();
    }
  }

  Future<void> seekTo(Duration target) async {
    final Duration max = duration.value;
    Duration value = target;
    if (value < Duration.zero) value = Duration.zero;
    if (max > Duration.zero && value > max) value = max;
    final MediaItem? item = currentItem;
    if (item != null && canSeekOnDemand?.call(item) == true) {
      final bool autoPlay =
          _streamSeek?.autoPlay ??
          _failedStreamSeek?.autoPlay ??
          (playing.value || completed.value);
      await _beginStreamSeek(value, autoPlay: autoPlay);
      return;
    }
    await engine.seek(value);
    position.value = value;
    if (value < max && completed.value) completed.value = false;
    saveProgress();
  }

  Future<void> seekBy(Duration delta) =>
      seekTo((pendingStreamSeek.value ?? position.value) + delta);

  Future<void> retry() async {
    final _StreamSeek? failed = _failedStreamSeek;
    if (failed == null) {
      await _openCurrent(startAt: position.value);
    } else {
      await _beginStreamSeek(failed.target, autoPlay: failed.autoPlay);
    }
  }

  Future<void> _beginStreamSeek(
    Duration target, {
    required bool autoPlay,
  }) async {
    if (_disposed) return;
    _clearStreamSeek();
    _failedStreamSeek = null;
    final _StreamSeek seek = _StreamSeek(target, autoPlay);
    _streamSeek = seek;
    pendingStreamSeek.value = target;
    await _issueStreamSeek(seek);
  }

  Future<void> _issueStreamSeek(_StreamSeek seek) async {
    if (_disposed || _opening || _streamSeek != seek) return;
    if (status.value == PlaybackStatus.error) {
      await _retryStreamSeek(seek);
      return;
    }
    _watchStreamSeek(seek);
    try {
      await engine.seek(seek.target);
      if (_disposed || _streamSeek != seek || _opening) return;
      seek.issued = true;
      completed.value = false;
      _checkStreamSeek();
    } on Object {
      await _retryStreamSeek(seek);
    }
  }

  void _watchStreamSeek(_StreamSeek seek) {
    _streamSeekTimeout?.cancel();
    _streamSeekTimeout = Timer(const Duration(seconds: 65), () {
      unawaited(_retryStreamSeek(seek));
    });
  }

  bool _nearStreamTarget(_StreamSeek seek) =>
      (position.value - seek.target).abs() <= const Duration(seconds: 1);

  void _checkStreamSeek() {
    final _StreamSeek? seek = _streamSeek;
    if (seek == null ||
        !seek.issued ||
        _opening ||
        buffering.value ||
        !_nearStreamTarget(seek)) {
      _streamSeekSettle?.cancel();
      _streamSeekSettle = null;
      return;
    }
    // mpv may publish the new time just before enabling cache buffering.
    _streamSeekSettle ??= Timer(const Duration(milliseconds: 180), () {
      _streamSeekSettle = null;
      if (_streamSeek == seek && !buffering.value) {
        _clearStreamSeek();
      }
    });
  }

  Future<void> _retryStreamSeek(_StreamSeek seek) async {
    if (_disposed || _opening || _streamSeek != seek) return;
    if (seek.retried) {
      _failStreamSeek(seek);
      return;
    }
    seek.retried = true;
    seek.issued = false;
    _streamSeekTimeout?.cancel();
    _streamSeekSettle?.cancel();
    _streamSeekSettle = null;
    await _openCurrent(
      startAt: seek.target,
      autoPlay: seek.autoPlay,
      recoveringStream: true,
    );
    if (_disposed) return;
    final _StreamSeek? latest = _streamSeek;
    if (latest == null) return;
    if (status.value == PlaybackStatus.error) {
      if (latest == seek) {
        _failStreamSeek(seek);
      } else {
        await _issueStreamSeek(latest);
      }
      return;
    }
    // The user can pause or change the target while the connection reopens.
    try {
      if (latest.autoPlay != engine.isPlaying) {
        if (latest.autoPlay) {
          await engine.play();
        } else {
          await engine.pause();
        }
      }
    } on Object {
      if (!_disposed && _streamSeek == latest) _failStreamSeek(latest);
      return;
    }
    if (_disposed || _streamSeek != latest) return;
    if (latest != seek) {
      await _issueStreamSeek(latest);
      return;
    }
    seek.issued = true;
    _watchStreamSeek(seek);
    _checkStreamSeek();
  }

  void _failStreamSeek(_StreamSeek seek) {
    _failedStreamSeek = seek;
    _clearStreamSeek();
    error.value = '该位置暂时无法播放，请重试';
    status.value = PlaybackStatus.error;
  }

  void _clearStreamSeek() {
    _streamSeekTimeout?.cancel();
    _streamSeekSettle?.cancel();
    _streamSeekSettle = null;
    _streamSeek = null;
    pendingStreamSeek.value = null;
  }

  Future<void> setSpeed(double value) async {
    speed.value = value;
    await engine.setSpeed(value);
  }

  Future<void> setVolume(double value) async {
    await engine.setVolume(value.clamp(0, 1));
  }

  // ===== 内嵌字幕 =====
  Future<void> selectSubtitleTrack(String trackId) {
    return _changeSubtitle(() => engine.selectSubtitleTrack(trackId));
  }

  Future<void> selectAutomaticSubtitle() {
    return _changeSubtitle(engine.selectAutomaticSubtitle);
  }

  Future<void> disableSubtitles() {
    return _changeSubtitle(engine.disableSubtitles);
  }

  Future<void> _changeSubtitle(Future<void> Function() change) async {
    if (_disposed || _opening || _changingSubtitle || _restoringTracks) return;
    if (status.value == PlaybackStatus.idle ||
        status.value == PlaybackStatus.initializing ||
        status.value == PlaybackStatus.error) {
      return;
    }
    final int revision = _mediaRevision;
    _pendingTrackPreference = null;
    _changingSubtitle = true;
    subtitleBusy.value = true;
    subtitleError.value = null;
    try {
      await change();
      if (_disposed || revision != _mediaRevision) return;
      subtitles.value = engine.subtitles;
      _persistTrackPreference();
    } on Object catch (message) {
      debugPrint('[LumiPlayer] change subtitle failed: $message');
      if (!_disposed && revision == _mediaRevision) {
        subtitleError.value = '切换失败，请重试';
      }
    } finally {
      _changingSubtitle = false;
      if (!_disposed) subtitleBusy.value = false;
    }
  }

  // ===== 内嵌音轨 =====
  Future<void> selectAudioTrack(String trackId) {
    return _changeAudio(() => engine.selectAudioTrack(trackId));
  }

  Future<void> selectAutomaticAudio() {
    return _changeAudio(engine.selectAutomaticAudio);
  }

  Future<void> _changeAudio(Future<void> Function() change) async {
    if (_disposed || _opening || _changingAudio || _restoringTracks) return;
    if (status.value == PlaybackStatus.idle ||
        status.value == PlaybackStatus.initializing ||
        status.value == PlaybackStatus.error) {
      return;
    }
    final int revision = _mediaRevision;
    _pendingTrackPreference = null;
    _changingAudio = true;
    audioBusy.value = true;
    audioError.value = null;
    try {
      await change();
      if (_disposed || revision != _mediaRevision) return;
      audio.value = engine.audio;
      _persistTrackPreference();
    } on Object catch (message) {
      debugPrint('[LumiPlayer] change audio failed: $message');
      if (!_disposed && revision == _mediaRevision) {
        audioError.value = '切换失败，请重试';
      }
    } finally {
      _changingAudio = false;
      if (!_disposed) audioBusy.value = false;
    }
  }

  Future<void> next() async {
    final String? id = queue.next();
    if (id == null) return;
    await _openCurrent(startAt: Duration.zero);
  }

  Future<void> previous() async {
    final String? id = queue.previous();
    if (id == null) {
      await seekTo(Duration.zero);
      return;
    }
    await _openCurrent(startAt: Duration.zero);
  }

  Future<void> jumpTo(int index) async {
    final String? id = queue.jumpTo(index);
    if (id == null) return;
    await _openCurrent(startAt: Duration.zero);
  }

  void setRepeatMode(RepeatMode mode) {
    queue.setRepeatMode(mode);
    repeatMode.value = mode;
  }

  final ValueNotifier<RepeatMode> repeatMode = ValueNotifier<RepeatMode>(
    RepeatMode.sequential,
  );

  /// 保存当前进度（暂停、拖动、退出、进后台时调用）。
  void saveProgress({bool forceCompleted = false}) {
    if (_disposed) return;
    final String? id = currentMediaId.value;
    if (id == null) return;
    final int total = duration.value.inMilliseconds;
    if (total <= 0) return;
    final int currentPosition = forceCompleted
        ? total
        : position.value.inMilliseconds.clamp(0, total);
    onSaveProgress(
      mediaId: id,
      positionMs: currentPosition,
      durationMs: total,
      completed: forceCompleted,
    );
  }

  Future<void> dispose() async {
    if (_disposed) return;
    // 先停定时器，避免销毁过程中再次写进度。
    _autoSaveTimer?.cancel();
    try {
      saveProgress();
    } on Object catch (error) {
      debugPrint('保存进度失败：$error');
    }
    _disposed = true;
    _clearStreamSeek();
    for (final StreamSubscription<dynamic> subscription in _subscriptions) {
      try {
        await subscription.cancel();
      } on Object catch (error) {
        debugPrint('取消订阅失败：$error');
      }
    }
    _subscriptions.clear();
    // 无论前面的清理是否抛错，都必须释放播放引擎，否则 mpv 实例会一直存活。
    try {
      await engine.dispose();
    } on Object catch (error) {
      debugPrint('释放播放引擎失败：$error');
    }
    position.dispose();
    duration.dispose();
    playing.dispose();
    buffering.dispose();
    pendingStreamSeek.dispose();
    speed.dispose();
    error.dispose();
    currentMediaId.dispose();
    status.dispose();
    completed.dispose();
    repeatMode.dispose();
    subtitles.dispose();
    subtitleBusy.dispose();
    subtitleError.dispose();
    audio.dispose();
    audioBusy.dispose();
    audioError.dispose();
  }
}
