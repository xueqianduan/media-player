// -------------------------------------------------------------------------
// 功能：音乐播放控制器
//
// 主要内容：
// - media_kit 音频播放、队列与进度（首次播放时才创建 Player）
// - 迷你播放器与沉浸播放页共用的播放状态
// - 上次播放位置恢复
// -------------------------------------------------------------------------

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';

import '../data/music_repository.dart';
import '../domain/music_models.dart';
import 'music_controller.dart';

/// 播放状态快照。
class MusicPlaybackState {
  const MusicPlaybackState({
    this.queue = const <MusicTrack>[],
    this.index = 0,
    this.playing = false,
    this.loading = false,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.error,
  });

  final List<MusicTrack> queue;
  final int index;
  final bool playing;
  final bool loading;
  final Duration position;
  final Duration duration;
  final String? error;

  MusicTrack? get current =>
      index >= 0 && index < queue.length ? queue[index] : null;

  double get progress {
    final int total = duration.inMilliseconds;
    if (total <= 0) return 0;
    return (position.inMilliseconds / total).clamp(0.0, 1.0);
  }

  MusicPlaybackState copyWith({
    List<MusicTrack>? queue,
    int? index,
    bool? playing,
    bool? loading,
    Duration? position,
    Duration? duration,
    String? error,
    bool clearError = false,
  }) {
    return MusicPlaybackState(
      queue: queue ?? this.queue,
      index: index ?? this.index,
      playing: playing ?? this.playing,
      loading: loading ?? this.loading,
      position: position ?? this.position,
      duration: duration ?? this.duration,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

final NotifierProvider<MusicPlayerController, MusicPlaybackState>
musicPlayerProvider =
    NotifierProvider<MusicPlayerController, MusicPlaybackState>(
      MusicPlayerController.new,
    );

/// 音乐播放控制器：全局单实例，切换页面不会中断。
class MusicPlayerController extends Notifier<MusicPlaybackState> {
  Player? _player;
  final List<StreamSubscription<dynamic>> _subscriptions =
      <StreamSubscription<dynamic>>[];
  int _loadToken = 0;
  String? _openedTrackId;
  late final MusicRepository _repository;
  DateTime _lastSavedAt = DateTime.fromMillisecondsSinceEpoch(0);
  String? _lastTrackId;
  Duration _lastPosition = Duration.zero;

  @override
  MusicPlaybackState build() {
    _repository = ref.read(musicRepositoryProvider);
    ref.onDispose(() {
      for (final StreamSubscription<dynamic> subscription in _subscriptions) {
        unawaited(subscription.cancel());
      }
      final String? lastTrackId = _lastTrackId;
      if (lastTrackId != null) {
        _repository.saveLastPlayed(lastTrackId, _lastPosition.inMilliseconds);
      }
      final Player? player = _player;
      if (player != null) unawaited(player.dispose());
    });

    // 恢复上次的曲目与位置（保持暂停，不自动播放，也不创建播放器）。
    final MusicSnapshot snapshot = _repository.load();
    final MusicTrack? last = ref
        .read(musicControllerProvider)
        .trackById(snapshot.lastTrackId);
    if (last == null) return const MusicPlaybackState();
    _lastTrackId = last.id;
    _lastPosition = Duration(milliseconds: snapshot.lastPositionMs);
    return MusicPlaybackState(
      queue: <MusicTrack>[last],
      index: 0,
      position: Duration(milliseconds: snapshot.lastPositionMs),
      duration: Duration(milliseconds: last.durationMs),
    );
  }

  /// 首次真正需要播放时才初始化 media_kit Player。
  Player _ensurePlayer() {
    final Player? existing = _player;
    if (existing != null) return existing;
    final Player player = Player(
      configuration: const PlayerConfiguration(title: 'LumiPlayer Music'),
    );
    _player = player;
    _subscriptions.add(
      player.stream.playing.listen((bool value) {
        if (state.playing != value) {
          state = state.copyWith(playing: value);
          if (!value) _savePosition();
        }
      }),
    );
    _subscriptions.add(
      player.stream.position.listen((Duration value) {
        if (state.loading) return;
        _lastPosition = value;
        state = state.copyWith(position: value);
        _savePositionThrottled(value);
      }),
    );
    _subscriptions.add(
      player.stream.duration.listen((Duration value) {
        if (value <= Duration.zero) return;
        state = state.copyWith(duration: value);
      }),
    );
    _subscriptions.add(
      player.stream.completed.listen((bool value) {
        if (value) _handleCompleted();
      }),
    );
    _subscriptions.add(
      player.stream.error.listen((String value) {
        state = state.copyWith(error: '播放失败：$value', loading: false);
      }),
    );
    return player;
  }

  /// 播放单曲；[queue] 为所在列表，便于上一首/下一首。
  Future<void> playTrack(MusicTrack track, {List<MusicTrack>? queue}) async {
    final List<MusicTrack> list = (queue == null || queue.isEmpty)
        ? <MusicTrack>[track]
        : List<MusicTrack>.of(queue);
    int index = list.indexWhere((MusicTrack item) => item.id == track.id);
    if (index < 0) {
      list.insert(0, track);
      index = 0;
    }
    state = MusicPlaybackState(
      queue: list,
      index: index,
      loading: true,
      position: Duration.zero,
      duration: Duration(milliseconds: track.durationMs),
    );
    await _open(track, autoPlay: true);
    _saveLastTrack(track, Duration.zero);
  }

  Future<void> playQueue(List<MusicTrack> tracks, {int startIndex = 0}) async {
    if (tracks.isEmpty) return;
    final int index = startIndex.clamp(0, tracks.length - 1);
    await playTrack(tracks[index], queue: tracks);
  }

  Future<void> playShuffled(List<MusicTrack> tracks) async {
    if (tracks.isEmpty) return;
    final List<MusicTrack> shuffled = List<MusicTrack>.of(tracks)..shuffle();
    await playQueue(shuffled);
  }

  Future<void> toggle() async {
    final MusicTrack? track = state.current;
    if (track == null) return;
    if (_openedTrackId != track.id) {
      await _open(track, startAt: state.position, autoPlay: true);
      return;
    }
    await _ensurePlayer().playOrPause();
  }

  Future<void> pause() async {
    final Player? player = _player;
    if (player != null && player.state.playing) await player.pause();
  }

  Future<void> next() async {
    if (state.queue.isEmpty) return;
    final int target = state.index + 1;
    if (target >= state.queue.length) {
      final Player? player = _player;
      if (player != null) {
        await player.pause();
        await player.seek(Duration.zero);
      }
      return;
    }
    final MusicTrack track = state.queue[target];
    state = state.copyWith(
      index: target,
      loading: true,
      position: Duration.zero,
      duration: Duration(milliseconds: track.durationMs),
      clearError: true,
    );
    await _open(track, autoPlay: true);
    _saveLastTrack(track, Duration.zero);
  }

  Future<void> previous() async {
    if (state.queue.isEmpty) return;
    final Player? player = _player;
    if (state.position > const Duration(seconds: 3) && player != null) {
      await player.seek(Duration.zero);
      return;
    }
    final int target = state.index - 1;
    if (target < 0) {
      if (player != null) await player.seek(Duration.zero);
      return;
    }
    final MusicTrack track = state.queue[target];
    state = state.copyWith(
      index: target,
      loading: true,
      position: Duration.zero,
      duration: Duration(milliseconds: track.durationMs),
      clearError: true,
    );
    await _open(track, autoPlay: true);
    _saveLastTrack(track, Duration.zero);
  }

  Future<void> seek(Duration position) async {
    final Player? player = _player;
    if (_openedTrackId == null || player == null) return;
    _lastPosition = position;
    state = state.copyWith(position: position);
    await player.seek(position);
    _savePosition();
  }

  Future<void> stop() async {
    await _player?.stop();
    state = const MusicPlaybackState();
    _openedTrackId = null;
  }

  Future<void> _open(
    MusicTrack track, {
    Duration startAt = Duration.zero,
    required bool autoPlay,
  }) async {
    final int token = ++_loadToken;
    _openedTrackId = track.id;
    try {
      final Player player = _ensurePlayer();
      await player.open(Media(track.path), play: false);
      if (token != _loadToken) return;
      if (startAt > Duration.zero) {
        await player.seek(startAt);
        if (token != _loadToken) return;
      }
      if (autoPlay) await player.play();
      if (token != _loadToken) return;
      state = state.copyWith(loading: false, clearError: true);
    } on Object catch (error) {
      if (token != _loadToken) return;
      _openedTrackId = null;
      state = state.copyWith(
        loading: false,
        playing: false,
        error: '无法播放：$error',
      );
    }
  }

  void _handleCompleted() {
    if (state.queue.isEmpty) return;
    if (state.index < state.queue.length - 1) {
      unawaited(next());
      return;
    }
    final Player? player = _player;
    if (player != null) {
      unawaited(player.pause());
      unawaited(player.seek(Duration.zero));
    }
  }

  void _savePositionThrottled(Duration position) {
    final DateTime now = DateTime.now();
    if (now.difference(_lastSavedAt).inSeconds < 5) return;
    _lastSavedAt = now;
    _savePosition(position);
  }

  void _savePosition([Duration? value]) {
    final String? trackId = _lastTrackId;
    if (trackId == null) return;
    final Duration position = value ?? _lastPosition;
    _lastPosition = position;
    _repository.saveLastPlayed(trackId, position.inMilliseconds);
  }

  void _saveLastTrack(MusicTrack track, Duration position) {
    _lastTrackId = track.id;
    _lastPosition = position;
    _repository.saveLastPlayed(track.id, position.inMilliseconds);
  }
}
