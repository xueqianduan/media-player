// -------------------------------------------------------------------------
// 功能：磁力任务详情面板
//
// 主要内容：
// - 任务状态、总大小与上传/下载实时进度
// - 单文件清单、类型与就绪状态
// - 手机本地 / VPS / Drive 串流播放与边下边播
// -------------------------------------------------------------------------

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/ui_kit.dart';
import '../../library/presentation/video_actions.dart';
import '../data/magnet_api.dart';
import 'magnet_channel.dart';
import 'magnet_progress.dart';

final RegExp _videoPattern = RegExp(
  r'\.(mp4|mkv|webm|mov|avi|ts|m4v|flv|wmv|mpeg|mpg)$',
  caseSensitive: false,
);

final RegExp _subtitlePattern = RegExp(
  r'\.(srt|ass|ssa|vtt|sub|idx)$',
  caseSensitive: false,
);

List<MagnetJson> _jobFiles(MagnetJson job) =>
    (job['files'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<MagnetJson>()
        .toList();

/// 剥离重复的顶层目录，返回展示名与所属目录。
({String name, String? dir}) _splitName(String path) {
  final List<String> parts = path
      .split('/')
      .where((String part) => part.trim().isNotEmpty)
      .toList();
  if (parts.length <= 1) return (name: path, dir: null);
  return (name: parts.last, dir: parts[parts.length - 2]);
}

bool _isVideo(MagnetJson file) =>
    _videoPattern.hasMatch(file['name'] as String? ?? '');

Future<void> showMagnetJobDetailSheet(
  BuildContext context, {
  required MagnetApi api,
  required MagnetJson job,
  Map<String, MagnetJson> phone = const <String, MagnetJson>{},
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (BuildContext sheetContext) => FractionallySizedBox(
      heightFactor: 0.88,
      child: _MagnetJobDetailSheet(api: api, job: job, phone: phone),
    ),
  );
}

class _MagnetJobDetailSheet extends StatefulWidget {
  const _MagnetJobDetailSheet({
    required this.api,
    required this.job,
    required this.phone,
  });

  final MagnetApi api;
  final MagnetJson job;
  final Map<String, MagnetJson> phone;

  @override
  State<_MagnetJobDetailSheet> createState() => _MagnetJobDetailSheetState();
}

class _MagnetJobDetailSheetState extends State<_MagnetJobDetailSheet> {
  late MagnetJson _job = widget.job;
  late final Map<String, MagnetJson> _phone = <String, MagnetJson>{
    ...widget.phone,
  };
  Timer? _timer;
  bool _refreshing = false;
  bool _opening = false;

  String get _jobId => _job['id'] as String;

  bool get _active =>
      _job['state'] == 'queued' ||
      _job['state'] == 'downloading' ||
      _job['state'] == 'uploading';

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _timer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (_active) unawaited(_refresh());
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final MagnetJson latest = await widget.api.job(_jobId);
      if (!mounted) return;
      setState(() => _job = latest);
      if (latest['state'] != 'queued' &&
          latest['state'] != 'downloading' &&
          latest['state'] != 'uploading') {
        _timer?.cancel();
      }
      if (latest['destination'] == 'phone') {
        for (final MagnetJson file in _jobFiles(latest)) {
          final int index = (file['index'] as num?)?.toInt() ?? 0;
          final String key = '$_jobId:$index';
          try {
            final Map<dynamic, dynamic>? result = await magnetChannel
                .invokeMapMethod<dynamic, dynamic>('status', <String, String>{
                  'key': key,
                });
            if (result != null && mounted) {
              setState(() => _phone[key] = Map<String, dynamic>.from(result));
            }
          } on Object {
            // 非 Android 或通道未注册时忽略。
          }
        }
      }
    } on Object {
      // 轮询失败保留上一份快照。
    } finally {
      _refreshing = false;
    }
  }

  int? _totalBytes() {
    final num? total = _job['total_bytes'] as num?;
    if (total != null && total > 0) return total.toInt();
    int sum = 0;
    for (final MagnetJson file in _jobFiles(_job)) {
      sum += (file['size'] as num?)?.toInt() ?? 0;
    }
    return sum > 0 ? sum : null;
  }

  Map<String, dynamic>? _streamingFor(int index) {
    final dynamic streaming = _job['streaming'];
    if (streaming is Map && streaming['index'] == index) {
      return Map<String, dynamic>.from(streaming);
    }
    return null;
  }

  bool _streamable(int index) =>
      _streamingFor(index)?['streamable'] == true ||
      _streamingFor(index)?['mode'] == 'on_demand' ||
      (_job['state'] != 'downloading' &&
          _jobFiles(_job).any(
            (MagnetJson file) =>
                (file['index'] as num?)?.toInt() == index &&
                ((file['progress'] as num?) ?? 1) >= 1,
          ));

  bool _isReady(MagnetJson file, int index) {
    final Map<String, dynamic>? streaming = _streamingFor(index);
    final bool downloading = _job['state'] == 'downloading';
    if (downloading) {
      if (streaming != null) return streaming['streamable'] == true;
      return false;
    }
    return ((file['progress'] as num?) ?? 1) >= 1;
  }

  String _fileName(MagnetJson file) =>
      _splitName(file['name'] as String? ?? '未命名文件').name;

  String _fileDir(MagnetJson file) {
    final String? dir = _splitName(file['name'] as String? ?? '').dir;
    return dir == null || dir.isEmpty ? '' : '$dir · ';
  }

  Future<void> _play(MagnetJson file) async {
    if (_opening) return;
    final int index = (file['index'] as num?)?.toInt() ?? 0;
    final String name = _fileName(file);
    final int? size = (file['size'] as num?)?.toInt();
    final String key = '$_jobId:$index';
    final Map<String, dynamic>? local = _phone[key];
    String? localUri;
    if (local?['state'] == 'saved') {
      localUri = local?['local_uri'] as String?;
    }
    final bool playableLocal =
        localUri != null &&
        (localUri.startsWith('file:') || localUri.startsWith('/'));
    if (playableLocal) {
      // 已保存到手机：直接读本地文件，零流量秒开。
      String path = localUri;
      final Uri uri = Uri.tryParse(localUri) ?? Uri();
      if (uri.scheme == 'file') path = uri.toFilePath();
      openRemotePlayer(
        context,
        items: <RemotePlaybackItem>[
          RemotePlaybackItem(
            id: 'local:$key',
            title: name,
            url: path,
            sizeBytes: size,
          ),
        ],
      );
      return;
    }

    final bool partial = _job['state'] == 'downloading';
    if (partial) {
      _opening = true;
      try {
        final MagnetJson prepared = await widget.api.prepareStream(
          _jobId,
          index,
        );
        if (mounted) setState(() => _job = prepared);
      } on Object {
        // prepare 失败时继续用当前快照判断是否已就绪。
      } finally {
        _opening = false;
      }
      if (!mounted) return;
      if (_streamingFor(index)?['mode'] != 'on_demand' &&
          !_isReady(file, index)) {
        // 首尾分片还没落盘：只开启优先下载并提示，避免播放器直接报错。
        showToast(context, '首尾分片仍在缓冲，稍后可播时会自动解锁');
        unawaited(_refresh());
        return;
      }
    }

    if (!mounted) return;
    final bool onDemand =
        partial && _streamingFor(index)?['mode'] == 'on_demand';
    openRemotePlayer(
      context,
      items: <RemotePlaybackItem>[
        RemotePlaybackItem(
          id: 'magnet:$_jobId:$index',
          title: name,
          url: widget.api.streamUrl(_jobId, index).toString(),
          httpHeaders: widget.api.authHeaders(),
          sizeBytes: size,
          isStreamingPartial: partial,
          isOnDemandStream: onDemand,
          progressLoader: partial && !onDemand
              ? () => widget.api.streamProgress(_jobId, index)
              : null,
        ),
      ],
    );
  }

  Color _stateColor(BuildContext context) {
    final String state = _job['state'] as String? ?? '';
    if (state == 'failed') return Theme.of(context).colorScheme.error;
    if (state == 'completed') return AppColors.success;
    if (state == 'downloading' || state == 'uploading') {
      return AppColors.primary;
    }
    return context.textSecondary;
  }

  String _stateText() {
    return switch (_job['state']) {
      'queued' => '排队中',
      'downloading' => '下载中',
      'uploading' => '上传中',
      'completed' => '已完成',
      'failed' => '失败',
      _ => '${_job['state']}',
    };
  }

  @override
  Widget build(BuildContext context) {
    final List<MagnetJson> files = _jobFiles(_job);
    final int? totalBytes = _totalBytes();
    final bool uploading = _job['state'] == 'uploading';
    final bool downloading = _job['state'] == 'downloading';
    final String stateText = _stateText();
    final double progress = magnetProgress(_job);

    return Container(
      decoration: BoxDecoration(
        color: context.appBackground,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: <Widget>[
          const SizedBox(height: 8),
          Container(
            width: 38,
            height: 4,
            decoration: BoxDecoration(
              color: context.dividerColor,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 10, 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        _job['title'] as String? ??
                            (_job['info_hash'] as String? ?? _jobId).substring(
                              0,
                              8,
                            ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: <Widget>[
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: _stateColor(context)
                                  .withValues(alpha: .12),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              stateText,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: _stateColor(context),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              <String>[
                                _job['destination'] == 'phone'
                                    ? '保存到手机'
                                    : 'Google Drive',
                                if (totalBytes != null) formatBytes(totalBytes),
                                '${files.length} 个文件',
                              ].join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10.5,
                                color: context.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: Icon(
                    Icons.close_rounded,
                    size: 20,
                    color: context.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          if (downloading || uploading)
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 6, 18, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      minHeight: 5,
                      value: progress,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    magnetStateLabel(_job, saved: 0, saving: false),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.45,
                      color: context.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          if (_job['error'] is String)
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 4, 18, 0),
              child: Text(
                _job['error'] as String,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
          const SizedBox(height: 6),
          Expanded(
            child: files.isEmpty
                ? Center(
                    child: Text(
                      downloading ? '正在读取文件清单…' : '没有文件记录',
                      style: TextStyle(
                        fontSize: 12,
                        color: context.textSecondary,
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
                    itemCount: files.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (BuildContext context, int position) {
                      final MagnetJson file = files[position];
                      return _fileCard(file);
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
              child: Text(
                '边下边播会自动开启顺序下载与首尾分片优先；'
                '拖动进度条时只允许跳到已下载区间。',
                style: TextStyle(
                  fontSize: 10,
                  height: 1.5,
                  color: context.textSecondary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _fileCard(MagnetJson file) {
    final int index = (file['index'] as num?)?.toInt() ?? 0;
    final String name = _fileName(file);
    final bool video = _isVideo(file);
    final bool subtitle = _subtitlePattern.hasMatch(name);
    final int size = (file['size'] as num?)?.toInt() ?? 0;
    final String key = '$_jobId:$index';
    final bool saved = _phone[key]?['state'] == 'saved';
    final bool ready = saved || _isReady(file, index);
    final String jobState = _job['state'] as String? ?? '';
    final bool queued = jobState == 'queued';
    final bool failed = jobState == 'failed';
    final bool downloading = jobState == 'downloading' && !ready;
    final double progress = ((file['progress'] as num?) ?? 1).toDouble().clamp(
      0.0,
      1.0,
    );

    return AppCard(
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      radius: 14,
      child: Row(
        children: <Widget>[
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: context.softPrimary,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(
              subtitle
                  ? Icons.subtitles_outlined
                  : video
                  ? Icons.movie_outlined
                  : Icons.insert_drive_file_outlined,
              size: 18,
              color: video ? AppColors.primary : context.textSecondary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  <String>[
                    '${_fileDir(file)}${size > 0 ? formatBytes(size) : '大小未知'}',
                    saved
                        ? '已保存到手机'
                        : queued
                        ? '排队中，尚未开始下载'
                        : failed
                        ? '任务失败，文件未下载完成'
                        : downloading
                        ? magnetFileStatus(file, driveReady: false)
                        : magnetFileStatus(
                            file,
                            driveReady: _job['destination'] != 'phone',
                          ),
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    color: saved || ready
                        ? AppColors.success
                        : context.textSecondary,
                  ),
                ),
                if (downloading && progress > 0) ...<Widget>[
                  const SizedBox(height: 5),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(
                      minHeight: 3,
                      value: progress,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (video) ...<Widget>[
            const SizedBox(width: 8),
            if (queued || (failed && !ready))
              Text(
                '等待下载',
                style: TextStyle(fontSize: 10.5, color: context.textSecondary),
              )
            else if (downloading && !_streamable(index))
              OutlinedButton(
                onPressed: () => _play(file),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('缓冲中', style: TextStyle(fontSize: 11)),
              )
            else
              FilledButton.tonal(
                onPressed: () => _play(file),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  saved
                      ? '播放'
                      : downloading
                      ? '边下边播'
                      : '播放',
                  style: const TextStyle(fontSize: 11),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
