// -------------------------------------------------------------------------
// 功能：沉浸听歌页
//
// 主要内容：
// - 封面 / 黑胶切换（内嵌封面 → MP4 截帧 → 黑胶）
// - 歌词滚动展示，无歌词时显示声波律动
// - 播放控制、进度与「切看画面」
// -------------------------------------------------------------------------

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/ui_kit.dart';
import '../../library/presentation/video_actions.dart';
import '../application/music_player_controller.dart';
import '../domain/music_models.dart';
import 'music_widgets.dart';

/// 沉浸播放页。
class MusicPlayerPage extends ConsumerStatefulWidget {
  const MusicPlayerPage({super.key});

  @override
  ConsumerState<MusicPlayerPage> createState() => _MusicPlayerPageState();
}

class _MusicPlayerPageState extends ConsumerState<MusicPlayerPage>
    with SingleTickerProviderStateMixin {
  late final AnimationController _vinyl = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 18),
  );
  bool _showVinyl = false;
  String? _lyricsTrackId;
  Future<List<_LyricLine>>? _lyrics;
  double? _dragMs;

  @override
  void dispose() {
    _vinyl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final MusicPlaybackState playback = ref.watch(musicPlayerProvider);
    final MusicTrack? track = playback.current;
    if (track == null) {
      return Scaffold(
        backgroundColor: context.appBackground,
        appBar: AppBar(backgroundColor: context.appBackground),
        body: const EmptyState(
          icon: Icons.music_note_rounded,
          title: '还没有正在播放的曲目',
          message: '回到音乐页选一首歌开始播放。',
        ),
      );
    }
    if (playback.playing) {
      if (!_vinyl.isAnimating) _vinyl.repeat();
    } else if (_vinyl.isAnimating) {
      _vinyl.stop();
    }
    if (_lyricsTrackId != track.id) {
      _lyricsTrackId = track.id;
      _lyrics = _loadLyrics(track);
      _showVinyl = track.coverPath == null;
    }

    final double durationMs = playback.duration.inMilliseconds > 0
        ? playback.duration.inMilliseconds.toDouble()
        : track.durationMs.toDouble();
    final double positionMs =
        _dragMs ??
        playback.position.inMilliseconds.toDouble().clamp(
          0,
          durationMs <= 0 ? 1 : durationMs,
        );

    return Scaffold(
      backgroundColor: context.appBackground,
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[
              AppColors.primary.withValues(alpha: context.isDark ? 0.22 : 0.10),
              context.appBackground,
            ],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: <Widget>[
              _buildHeader(context, track),
              Expanded(
                child: LayoutBuilder(
                  builder: (BuildContext context, BoxConstraints constraints) {
                    final double coverSize = math.min(
                      MediaQuery.sizeOf(context).width * 0.68,
                      math.min(constraints.maxHeight * 0.44, 320),
                    );
                    return SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
                      child: Column(
                        children: <Widget>[
                          GestureDetector(
                            onTap: () {
                              if (track.coverPath != null) {
                                setState(() => _showVinyl = !_showVinyl);
                              }
                            },
                            child: _showVinyl
                                ? _buildVinyl(track, coverSize)
                                : _buildCover(track, coverSize),
                          ),
                          const SizedBox(height: 22),
                          Text(
                            track.title,
                            maxLines: 2,
                            textAlign: TextAlign.center,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 19,
                              fontWeight: FontWeight.w700,
                              color: context.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '${track.artistLabel} · ${track.albumLabel}',
                            maxLines: 1,
                            textAlign: TextAlign.center,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: context.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 14),
                          _buildLyricsArea(context, playback, track),
                          const SizedBox(height: 10),
                          SliderTheme(
                            data: SliderTheme.of(context).copyWith(
                              trackHeight: 3,
                              activeTrackColor: AppColors.primary,
                              inactiveTrackColor: context.dividerColor,
                              thumbColor: AppColors.primary,
                              thumbShape: const RoundSliderThumbShape(
                                enabledThumbRadius: 6,
                              ),
                              overlayShape: const RoundSliderOverlayShape(
                                overlayRadius: 14,
                              ),
                            ),
                            child: Slider(
                              value: positionMs.clamp(
                                0,
                                durationMs <= 0 ? 1 : durationMs,
                              ),
                              min: 0,
                              max: durationMs <= 0 ? 1 : durationMs,
                              onChanged: (double value) =>
                                  setState(() => _dragMs = value),
                              onChangeEnd: (double value) {
                                setState(() => _dragMs = null);
                                ref
                                    .read(musicPlayerProvider.notifier)
                                    .seek(
                                      Duration(milliseconds: value.round()),
                                    );
                              },
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: <Widget>[
                                Text(
                                  formatDuration(positionMs.round()),
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: context.textSecondary,
                                  ),
                                ),
                                Text(
                                  formatDuration(durationMs.round()),
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: context.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          _buildControls(context, playback, track),
                          if (playback.error != null) ...<Widget>[
                            const SizedBox(height: 10),
                            Text(
                              playback.error!,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 11,
                                color: Color(0xFFE5484D),
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context, MusicTrack track) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 2, 6, 0),
      child: Row(
        children: <Widget>[
          IconButton(
            onPressed: () => context.pop(),
            icon: Icon(
              Icons.keyboard_arrow_down_rounded,
              size: 26,
              color: context.textPrimary,
            ),
          ),
          Expanded(
            child: Text(
              '正在播放',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: context.textSecondary,
              ),
            ),
          ),
          IconButton(
            tooltip: '添加到播放列表',
            onPressed: () => showAddToPlaylistSheet(context, ref, track),
            icon: Icon(
              Icons.playlist_add_rounded,
              size: 22,
              color: context.textPrimary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCover(MusicTrack track, double size) {
    final String? cover = track.coverPath;
    if (cover == null) {
      return _buildVinyl(track, size);
    }
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.18),
            blurRadius: 26,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: Image.file(
          File(cover),
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _buildVinyl(track, size),
        ),
      ),
    );
  }

  Widget _buildVinyl(MusicTrack track, double size) {
    final double disc = size * 0.92;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          RotationTransition(
            turns: _vinyl,
            child: Container(
              width: disc,
              height: disc,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: <Color>[
                    Color(0xFF2A2A2E),
                    Color(0xFF141416),
                    Color(0xFF242427),
                    Color(0xFF101012),
                  ],
                  stops: <double>[0.0, 0.42, 0.72, 1.0],
                ),
              ),
              child: Center(
                child: Container(
                  width: disc * 0.34,
                  height: disc * 0.34,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: AppColors.primary,
                    image: track.coverPath == null
                        ? null
                        : DecorationImage(
                            image: FileImage(File(track.coverPath!)),
                            fit: BoxFit.cover,
                          ),
                  ),
                  child: track.coverPath == null
                      ? const Icon(
                          Icons.music_note_rounded,
                          color: Colors.white,
                          size: 26,
                        )
                      : null,
                ),
              ),
            ),
          ),
          // 极简唱臂。
          Positioned(
            right: size * 0.02,
            top: size * 0.02,
            child: Transform.rotate(
              angle: 0.5,
              alignment: Alignment.topCenter,
              child: Column(
                children: <Widget>[
                  Container(
                    width: 8,
                    height: 8,
                    decoration: const BoxDecoration(
                      color: Color(0xFFB9BEC9),
                      shape: BoxShape.circle,
                    ),
                  ),
                  Container(
                    width: 3,
                    height: size * 0.36,
                    decoration: BoxDecoration(
                      color: const Color(0xFFB9BEC9),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  Container(
                    width: 10,
                    height: 16,
                    decoration: BoxDecoration(
                      color: const Color(0xFF9AA1AF),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLyricsArea(
    BuildContext context,
    MusicPlaybackState playback,
    MusicTrack track,
  ) {
    final Future<List<_LyricLine>> future =
        _lyrics ?? Future<List<_LyricLine>>.value(const <_LyricLine>[]);
    return SizedBox(
      height: 104,
      child: FutureBuilder<List<_LyricLine>>(
        future: future,
        builder:
            (BuildContext context, AsyncSnapshot<List<_LyricLine>> snapshot) {
              final List<_LyricLine> lines =
                  snapshot.data ?? const <_LyricLine>[];
              if (lines.isEmpty) {
                return _WaveLine(
                  playing: playback.playing,
                  color: AppColors.primary,
                );
              }
              int current = 0;
              for (int i = 0; i < lines.length; i++) {
                if (lines[i].time <= playback.position) current = i;
              }
              final int start = (current - 1).clamp(0, lines.length - 1);
              final int end = math.min(lines.length, current + 3);
              return Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  for (int i = start; i < end; i++)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Text(
                        lines[i].text,
                        maxLines: 1,
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: i == current ? 13.5 : 11.5,
                          height: 1.4,
                          fontWeight: i == current
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: i == current
                              ? AppColors.primary
                              : context.textSecondary.withValues(alpha: 0.75),
                        ),
                      ),
                    ),
                ],
              );
            },
      ),
    );
  }

  Widget _buildControls(
    BuildContext context,
    MusicPlaybackState playback,
    MusicTrack track,
  ) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        IconButton(
          tooltip: '上一首',
          onPressed: () => ref.read(musicPlayerProvider.notifier).previous(),
          icon: Icon(
            Icons.skip_previous_rounded,
            size: 30,
            color: context.textPrimary,
          ),
        ),
        const SizedBox(width: 18),
        GestureDetector(
          onTap: () => ref.read(musicPlayerProvider.notifier).toggle(),
          child: Container(
            width: 58,
            height: 58,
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
              size: 32,
            ),
          ),
        ),
        const SizedBox(width: 18),
        IconButton(
          tooltip: '下一首',
          onPressed: () => ref.read(musicPlayerProvider.notifier).next(),
          icon: Icon(
            Icons.skip_next_rounded,
            size: 30,
            color: context.textPrimary,
          ),
        ),
        if (track.isVideo && track.mediaId != null)
          IconButton(
            tooltip: '切看画面',
            onPressed: () async {
              final String? mediaId = currentMediaIdFor(ref, track);
              if (mediaId == null) {
                showToast(context, '视频记录已变化，请重新扫描媒体库');
                return;
              }
              final MusicPlaybackState playback = ref.read(musicPlayerProvider);
              await ref.read(musicPlayerProvider.notifier).pause();
              if (!context.mounted) return;
              context.push(
                '/player',
                extra: PlayerArgs(
                  mediaIds: <String>[mediaId],
                  startIndex: 0,
                  startPositionMs: playback.position.inMilliseconds,
                ),
              );
            },
            icon: Icon(
              Icons.ondemand_video_outlined,
              size: 22,
              color: context.textPrimary,
            ),
          ),
      ],
    );
  }

  Future<List<_LyricLine>> _loadLyrics(MusicTrack track) async {
    try {
      final int dot = track.path.lastIndexOf('.');
      final String base = dot > 0 ? track.path.substring(0, dot) : track.path;
      final List<File> candidates = <File>[
        File('$base.lrc'),
        File('${track.path}.lrc'),
      ];
      for (final File file in candidates) {
        if (!await file.exists()) continue;
        final String content = await file.readAsString();
        final List<_LyricLine> lines = _parseLrc(content);
        if (lines.isNotEmpty) return lines;
      }
    } on Object {
      // 部分目录受系统限制，读不到歌词时回退声波。
    }
    return const <_LyricLine>[];
  }

  List<_LyricLine> _parseLrc(String content) {
    final RegExp pattern = RegExp(r'\[(\d{1,2}):(\d{1,2})(?:[.:](\d{1,3}))?\]');
    final List<_LyricLine> lines = <_LyricLine>[];
    for (final String raw in content.split('\n')) {
      final Iterable<RegExpMatch> matches = pattern.allMatches(raw);
      if (matches.isEmpty) continue;
      final String text = raw.replaceAll(pattern, '').trim();
      if (text.isEmpty) continue;
      for (final RegExpMatch match in matches) {
        final int minutes = int.tryParse(match.group(1) ?? '0') ?? 0;
        final int seconds = int.tryParse(match.group(2) ?? '0') ?? 0;
        final String fraction = match.group(3) ?? '0';
        final int millis =
            int.tryParse(fraction.padRight(3, '0').substring(0, 3)) ?? 0;
        lines.add(
          _LyricLine(
            time: Duration(
              minutes: minutes,
              seconds: seconds,
              milliseconds: millis,
            ),
            text: text,
          ),
        );
      }
    }
    lines.sort((_LyricLine a, _LyricLine b) => a.time.compareTo(b.time));
    return lines;
  }
}

class _LyricLine {
  const _LyricLine({required this.time, required this.text});

  final Duration time;
  final String text;
}

/// 无歌词时的柔和声波律动条。
class _WaveLine extends StatefulWidget {
  const _WaveLine({required this.playing, required this.color});

  final bool playing;
  final Color color;

  @override
  State<_WaveLine> createState() => _WaveLineState();
}

class _WaveLineState extends State<_WaveLine>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  @override
  void initState() {
    super.initState();
    if (widget.playing) _controller.repeat();
  }

  @override
  void didUpdateWidget(covariant _WaveLine oldWidget) {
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
    return AnimatedBuilder(
      animation: _controller,
      builder: (BuildContext context, Widget? child) {
        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            for (int i = 0; i < 28; i++)
              Container(
                width: 2.6,
                height:
                    4 +
                    26 *
                        (0.5 +
                            0.5 *
                                math.sin(
                                  _controller.value * math.pi * 2 + i * 0.55,
                                )),
                margin: const EdgeInsets.symmetric(horizontal: 1.6),
                decoration: BoxDecoration(
                  color: widget.color.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
          ],
        );
      },
    );
  }
}
