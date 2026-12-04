import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:myplayer/features/library/domain/models.dart';
import 'package:myplayer/features/player/domain/playback_engine.dart';
import 'package:myplayer/features/player/domain/playback_queue.dart';
import 'package:myplayer/features/player/domain/playback_session.dart';
import 'package:myplayer/features/player/domain/playback_tracks.dart';

void main() {
  late _FakeEngine engine;
  late List<_SavedProgress> saved;
  late PlaybackSession session;
  late bool onDemand;

  MediaItem item(String id) => MediaItem(
    id: id,
    folderId: 'f',
    sourceType: MediaSourceType.imported,
    sourceId: 'imported:$id',
    sourceLocator: '/videos/$id.mp4',
    displayName: id,
    originalName: '$id.mp4',
    mimeType: 'video/mp4',
    durationMs: 100000,
    width: 1920,
    height: 1080,
    fileSize: 1024,
    createdAt: DateTime(2025),
    updatedAt: DateTime(2025),
  );

  setUp(() {
    engine = _FakeEngine();
    saved = <_SavedProgress>[];
    onDemand = false;
    session = PlaybackSession(
      engine: engine,
      queue: PlaybackQueue(
        mediaIds: <String>['a', 'b'],
        repeatMode: RepeatMode.sequential,
      ),
      mediaById: <String, MediaItem>{'a': item('a'), 'b': item('b')},
      resolveSource: (MediaItem media) async => '/resolved/${media.id}.mp4',
      canSeekOnDemand: (MediaItem media) => onDemand && media.id == 'a',
      onSaveProgress:
          ({
            required String mediaId,
            required int positionMs,
            required int durationMs,
            required bool completed,
          }) {
            saved.add(
              _SavedProgress(
                mediaId: mediaId,
                positionMs: positionMs,
                durationMs: durationMs,
                completed: completed,
              ),
            );
          },
    );
  });

  tearDown(() async {
    await session.dispose();
  });

  test('开始播放时打开解析后的本地路径', () async {
    await session.start();

    expect(engine.opened, <String>['/resolved/a.mp4']);
    expect(session.currentMediaId.value, 'a');
    expect(engine.playing, isTrue);
  });

  test('暂停时立即保存当前进度', () async {
    await session.start();
    engine.emitDuration(const Duration(seconds: 100));
    engine.emitPosition(const Duration(seconds: 42));
    await Future<void>.delayed(Duration.zero);

    await session.togglePlay(); // 正在播放 → 暂停

    expect(saved, isNotEmpty);
    expect(saved.last.mediaId, 'a');
    expect(saved.last.positionMs, 42000);
    expect(saved.last.durationMs, 100000);
    expect(saved.last.completed, isFalse);
  });

  test('旧任务跳转立即更新位置，沿用原来的播放路径', () async {
    await session.start();
    await session.seekTo(const Duration(seconds: 70));

    expect(session.position.value, const Duration(seconds: 70));
    expect(session.pendingStreamSeek.value, isNull);
    expect(engine.opened, hasLength(1));
  });

  test('按需跳转保留最后一次目标，等到实际位置就绪才结束缓冲', () async {
    onDemand = true;
    engine.holdSeek = true;
    await session.start();
    engine.emitPosition(const Duration(seconds: 5));
    engine.emitBuffering(true);
    await Future<void>.delayed(Duration.zero);

    await session.seekTo(const Duration(seconds: 70));
    await session.seekTo(const Duration(seconds: 90));
    engine.emitPosition(const Duration(seconds: 70));
    await Future<void>.delayed(Duration.zero);
    expect(session.pendingStreamSeek.value, const Duration(seconds: 90));

    engine.emitPosition(const Duration(seconds: 90));
    await Future<void>.delayed(const Duration(milliseconds: 210));
    expect(session.pendingStreamSeek.value, const Duration(seconds: 90));

    engine.emitBuffering(false);
    await Future<void>.delayed(const Duration(milliseconds: 240));
    expect(session.pendingStreamSeek.value, isNull);
    expect(session.position.value, const Duration(seconds: 90));
    expect(engine.playing, isTrue);
    expect(engine.opened, hasLength(1));
  });

  test('按需跳转读流失败时自动从目标位置重开，尊重暂停', () async {
    onDemand = true;
    engine.holdSeek = true;
    await session.start();
    await session.togglePlay();
    await Future<void>.delayed(Duration.zero);

    await session.seekTo(const Duration(seconds: 75));
    engine.emitError('HTTP 503');
    await Future<void>.delayed(const Duration(milliseconds: 240));

    expect(engine.opened, hasLength(2));
    expect(engine.openedAt.last, const Duration(seconds: 75));
    expect(session.pendingStreamSeek.value, isNull);
    expect(session.error.value, isNull);
    expect(engine.playing, isFalse);
  });

  test('播放完成写入已看完并自动播放下一集', () async {
    await session.start();
    engine.emitDuration(const Duration(seconds: 100));
    engine.emitPosition(const Duration(seconds: 99));

    engine.emitCompleted();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(saved.any((_SavedProgress p) => p.completed), isTrue);
    expect(engine.opened.last, '/resolved/b.mp4');
    expect(session.currentMediaId.value, 'b');
  });

  test('顺序播放到最后一集后停止', () async {
    await session.start();
    await session.next();
    expect(session.currentMediaId.value, 'b');

    engine.emitDuration(const Duration(seconds: 100));
    engine.emitCompleted();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(engine.opened.length, 2);
    expect(session.status.value, PlaybackStatus.completed);
  });

  test('单曲循环在播放结束后重播当前视频', () async {
    session.setRepeatMode(RepeatMode.loopOne);
    await session.start();
    engine.emitDuration(const Duration(seconds: 100));
    engine.emitCompleted();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(engine.opened.length, 2);
    expect(engine.opened.last, '/resolved/a.mp4');
  });

  test('视频不可访问时给出可读错误', () async {
    await session.dispose();
    session = PlaybackSession(
      engine: engine,
      queue: PlaybackQueue(mediaIds: <String>['a']),
      mediaById: <String, MediaItem>{'a': item('a')},
      resolveSource: (MediaItem media) async => null,
      onSaveProgress: ({
        required String mediaId,
        required int positionMs,
        required int durationMs,
        required bool completed,
      }) {},
    );

    await session.start();

    expect(session.error.value, contains('不存在'));
    expect(session.status.value, PlaybackStatus.error);
    expect(engine.opened, isEmpty);
  });
}

class _SavedProgress {
  const _SavedProgress({
    required this.mediaId,
    required this.positionMs,
    required this.durationMs,
    required this.completed,
  });

  final String mediaId;
  final int positionMs;
  final int durationMs;
  final bool completed;
}

class _FakeEngine implements VideoPlaybackEngine {
  final StreamController<Duration> _position =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _duration =
      StreamController<Duration>.broadcast();
  final StreamController<bool> _playing = StreamController<bool>.broadcast();
  final StreamController<bool> _buffering = StreamController<bool>.broadcast();
  final StreamController<bool> _completed = StreamController<bool>.broadcast();
  final StreamController<String> _error = StreamController<String>.broadcast();

  final List<String> opened = <String>[];
  final List<Duration> openedAt = <Duration>[];
  bool holdSeek = false;
  bool playing = false;
  double _speed = 1;
  Duration _positionValue = Duration.zero;
  Duration _durationValue = Duration.zero;

  void emitPosition(Duration value) {
    _positionValue = value;
    _position.add(value);
  }

  void emitDuration(Duration value) {
    _durationValue = value;
    _duration.add(value);
  }

  void emitCompleted() => _completed.add(true);

  void emitBuffering(bool value) => _buffering.add(value);

  void emitError(String message) => _error.add(message);

  @override
  Future<void> open(
    String source, {
    Duration startAt = Duration.zero,
    bool autoPlay = true,
    Map<String, String> httpHeaders = const <String, String>{},
    Duration openTimeout = const Duration(seconds: 10),
  }) async {
    opened.add(source);
    openedAt.add(startAt);
    emitDuration(const Duration(seconds: 100));
    if (startAt > Duration.zero) {
      emitPosition(startAt);
    }
    playing = autoPlay;
    _playing.add(autoPlay);
  }

  @override
  Future<void> play() async {
    playing = true;
    _playing.add(true);
  }

  @override
  Future<void> pause() async {
    playing = false;
    _playing.add(false);
  }

  @override
  Future<void> seek(Duration position) async {
    if (!holdSeek) emitPosition(position);
  }

  @override
  Future<void> setSpeed(double speed) async => _speed = speed;

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> selectSubtitleTrack(String trackId) async {}

  @override
  Future<void> selectAutomaticSubtitle() async {}

  @override
  Future<void> disableSubtitles() async {}

  @override
  Future<void> selectAudioTrack(String trackId) async {}

  @override
  Future<void> selectAutomaticAudio() async {}

  @override
  Future<void> dispose() async {
    await _position.close();
    await _duration.close();
    await _playing.close();
    await _buffering.close();
    await _completed.close();
    await _error.close();
  }

  @override
  Stream<Duration> get positionStream => _position.stream;

  @override
  Stream<Duration> get durationStream => _duration.stream;

  @override
  Stream<bool> get playingStream => _playing.stream;

  @override
  Stream<bool> get bufferingStream => _buffering.stream;

  @override
  Stream<bool> get completedStream => _completed.stream;

  @override
  Stream<String> get errorStream => _error.stream;

  @override
  Stream<PlaybackSubtitles> get subtitlesStream =>
      const Stream<PlaybackSubtitles>.empty();

  @override
  PlaybackSubtitles get subtitles => const PlaybackSubtitles.loading();

  @override
  Stream<PlaybackAudio> get audioStream => const Stream<PlaybackAudio>.empty();

  @override
  PlaybackAudio get audio => const PlaybackAudio.loading();

  @override
  Duration get position => _positionValue;

  @override
  Duration get duration => _durationValue;

  @override
  bool get isPlaying => playing;

  @override
  double get speed => _speed;
}
