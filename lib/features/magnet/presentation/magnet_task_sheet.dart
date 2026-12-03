// -------------------------------------------------------------------------
// 功能：添加磁力任务底部面板
//
// 主要内容：
// - 解析磁力资源、文件勾选与仅视频/全选
// - 保存目标（Google Drive / 手机）选择与记忆
// - 全局可直接唤起，不再跳转磁力工作台
// -------------------------------------------------------------------------

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/ui_kit.dart';
import '../data/magnet_api.dart';
import 'magnet_connection_dialog.dart';

const FlutterSecureStorage _storage = FlutterSecureStorage();
const String _destinationKey = 'lumiplayer.magnet.destination';

/// 在当前页面直接拉起「添加磁力任务」面板，返回提交后的任务。
Future<MagnetJson?> showMagnetTaskSheet(
  BuildContext context, {
  required String magnet,
}) async {
  MagnetConnection? connection = await MagnetConnection.read();
  if (connection == null) {
    if (!context.mounted) return null;
    connection = await showMagnetConnectionDialog(context);
    if (connection == null) return null;
    await connection.save();
  }
  if (!context.mounted) return null;
  final MagnetApi api = MagnetApi(connection);
  try {
    return await showModalBottomSheet<MagnetJson>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext sheetContext) {
        return FractionallySizedBox(
          heightFactor: 0.86,
          child: Container(
            decoration: BoxDecoration(
              color: sheetContext.cardColor,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(24),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: MagnetTaskSheet(api: api, magnet: magnet),
          ),
        );
      },
    );
  } finally {
    api.close();
  }
}

/// 面板主体；独立成公共组件，便于测试与后续复用。
class MagnetTaskSheet extends StatefulWidget {
  const MagnetTaskSheet({super.key, required this.api, required this.magnet});

  final MagnetApi api;
  final String magnet;

  @override
  State<MagnetTaskSheet> createState() => _MagnetTaskSheetState();
}

class _MagnetTaskSheetState extends State<MagnetTaskSheet> {
  MagnetJson? _manifest;
  Set<int> _selected = <int>{};
  String _destination = 'drive';
  String? _error;
  bool _submitting = false;
  bool _targetOpen = false;
  bool _slowResolve = false;

  @override
  void initState() {
    super.initState();
    unawaited(_restoreDestination());
    unawaited(_resolve());
    Future<void>.delayed(const Duration(seconds: 15), () {
      if (mounted && _manifest == null) setState(() => _slowResolve = true);
    });
  }

  Future<void> _restoreDestination() async {
    try {
      final String? saved = await _storage.read(key: _destinationKey);
      if (!mounted || saved == null) return;
      if (saved == 'drive' || (saved == 'phone' && Platform.isAndroid)) {
        setState(() => _destination = saved);
      }
    } on Object {
      // 读取失败时保持默认 Google Drive。
    }
  }

  Future<void> _resolve() async {
    try {
      setState(() {
        _error = null;
        _manifest = null;
        _slowResolve = false;
      });
      MagnetJson manifest = await widget.api.startPreview(widget.magnet);
      while (mounted && manifest['state'] == 'resolving') {
        await Future<void>.delayed(const Duration(seconds: 2));
        if (!mounted) return;
        manifest = await widget.api.preview(manifest['id'] as String);
      }
      if (!mounted) return;
      if (manifest['state'] != 'ready') {
        setState(() => _error = manifest['error'] as String? ?? '资源解析失败');
        return;
      }
      final List<MagnetJson> files = _files(manifest);
      final List<MagnetJson> videos = files.where(_isVideo).toList();
      setState(() {
        _manifest = manifest;
        _selected = (videos.isEmpty ? files : videos)
            .map((MagnetJson file) => file['index'] as int)
            .toSet();
      });
    } on Object catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  Future<void> _submit() async {
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await _storage.write(key: _destinationKey, value: _destination);
      final MagnetJson job = await widget.api.submit(
        _manifest!['id'] as String,
        _selected,
        _destination,
      );
      if (mounted) Navigator.pop(context, job);
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _error = error.toString();
        });
      }
    }
  }

  Future<void> _copyLink() async {
    await Clipboard.setData(ClipboardData(text: widget.magnet));
    await markMagnetClipboard(widget.magnet);
    if (mounted) showToast(context, '已复制磁力链接');
  }

  @override
  Widget build(BuildContext context) {
    final List<MagnetJson> files = _manifest == null
        ? <MagnetJson>[]
        : _files(_manifest!);
    final List<MagnetJson> videos = files.where(_isVideo).toList();
    final int selectedBytes = files
        .where((MagnetJson file) => _selected.contains(file['index']))
        .fold<int>(
          0,
          (int sum, MagnetJson file) => sum + ((file['size'] as num).toInt()),
        );
    final int totalBytes = files.fold<int>(
      0,
      (int sum, MagnetJson file) => sum + ((file['size'] as num).toInt()),
    );
    final bool allSelected =
        files.isNotEmpty && _selected.length == files.length;
    final bool allVideosSelected =
        videos.isNotEmpty &&
        videos.every((MagnetJson file) => _selected.contains(file['index']));

    return Column(
      children: <Widget>[
        _buildHeader(context),
        if (_manifest != null)
          _buildSummary(context, files, totalBytes)
        else
          const SizedBox.shrink(),
        if (_manifest != null) ...<Widget>[
          _buildFilterBar(
            context,
            files: files,
            videos: videos,
            selectedBytes: selectedBytes,
            allSelected: allSelected,
            allVideosSelected: allVideosSelected,
          ),
          Divider(height: 1, color: context.dividerColor),
        ],
        Expanded(
          child: _manifest == null
              ? _buildResolveState(context)
              : _buildFileList(context, files),
        ),
        if (_manifest != null) _buildBottomBar(context),
      ],
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
      child: Column(
        children: <Widget>[
          Center(
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: context.dividerColor,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '添加磁力任务',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: context.textPrimary,
                  ),
                ),
              ),
              IconButton(
                onPressed: () => Navigator.pop(context),
                icon: Icon(
                  Icons.close_rounded,
                  size: 22,
                  color: context.textSecondary,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSummary(
    BuildContext context,
    List<MagnetJson> files,
    int totalBytes,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
      child: Row(
        children: <Widget>[
          Container(
            width: 46,
            height: 46,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: <Color>[Color(0xFF4E8DF5), Color(0xFF5A6BF0)],
              ),
            ),
            child: const Text(
              'BT',
              style: TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  _manifest!['title'] as String? ?? '磁力资源',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: context.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${files.length} 个文件 · ${formatBytes(totalBytes)}',
                  style: TextStyle(fontSize: 12, color: context.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          GestureDetector(
            onTap: _copyLink,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    Icons.link_rounded,
                    size: 20,
                    color: context.textSecondary,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '复制',
                    style: TextStyle(
                      fontSize: 10.5,
                      color: context.textSecondary,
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

  Widget _buildFilterBar(
    BuildContext context, {
    required List<MagnetJson> files,
    required List<MagnetJson> videos,
    required int selectedBytes,
    required bool allSelected,
    required bool allVideosSelected,
  }) {
    return SizedBox(
      height: 40,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                '已选 ${_selected.length}/${files.length} 个文件 · '
                '${formatBytes(selectedBytes)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: context.textSecondary),
              ),
            ),
            if (videos.isNotEmpty)
              _Indicator(
                label: '仅视频',
                active: allVideosSelected,
                onTap: () => setState(() {
                  _selected = videos
                      .map((MagnetJson file) => file['index'] as int)
                      .toSet();
                }),
              ),
            const SizedBox(width: 12),
            _Indicator(
              label: '全选',
              active: allSelected,
              onTap: () => setState(() {
                _selected = allSelected
                    ? <int>{}
                    : files
                          .map((MagnetJson file) => file['index'] as int)
                          .toSet();
              }),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFileList(BuildContext context, List<MagnetJson> files) {
    final _DisplayNames names = _displayNames(files);
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: files.length,
      itemBuilder: (BuildContext context, int index) {
        final MagnetJson file = files[index];
        final int id = file['index'] as int;
        final bool selected = _selected.contains(id);
        final _FileKind kind = _kindOf(names.clean[index]);
        return InkWell(
          onTap: () => setState(() {
            if (selected) {
              _selected.remove(id);
            } else {
              _selected.add(id);
            }
          }),
          child: Container(
            constraints: const BoxConstraints(minHeight: 64),
            padding: const EdgeInsets.fromLTRB(16, 7, 16, 7),
            child: Row(
              children: <Widget>[
                Container(
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: kind.background(context),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(kind.icon, size: 20, color: kind.foreground),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        names.clean[index],
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: context.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        names.folder[index] == null
                            ? formatBytes((file['size'] as num).toInt())
                            : '${names.folder[index]} · '
                                  '${formatBytes((file['size'] as num).toInt())}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: context.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                _CheckCircle(selected: selected),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildBottomBar(BuildContext context) {
    final bool canSubmit = _selected.isNotEmpty && !_submitting;
    return Container(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: context.dividerColor)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (_targetOpen)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                child: _TargetMenu(
                  selected: _destination,
                  onSelected: (String value) => setState(() {
                    _destination = value;
                    _targetOpen = false;
                  }),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Row(
                children: <Widget>[
                  Expanded(
                    flex: 54,
                    child: GestureDetector(
                      onTap: () => setState(() => _targetOpen = !_targetOpen),
                      child: Container(
                        height: 48,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: _targetOpen
                                ? AppColors.primary
                                : context.dividerColor,
                            width: _targetOpen ? 1.2 : 0.8,
                          ),
                        ),
                        child: Row(
                          children: <Widget>[
                            Text(
                              '保存到：',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: context.textSecondary,
                              ),
                            ),
                            const SizedBox(width: 5),
                            Expanded(
                              child: Text(
                                _destination == 'drive'
                                    ? 'Google Drive'
                                    : '下载到手机',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: context.textPrimary,
                                ),
                              ),
                            ),
                            Icon(
                              _targetOpen
                                  ? Icons.keyboard_arrow_up_rounded
                                  : Icons.keyboard_arrow_down_rounded,
                              size: 18,
                              color: context.textSecondary,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 42,
                    child: SizedBox(
                      height: 48,
                      child: FilledButton(
                        onPressed: canSubmit ? _submit : null,
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.primary,
                          disabledBackgroundColor: AppColors.primary.withValues(
                            alpha: 0.35,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: _submitting
                            ? const Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: <Widget>[
                                  SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  ),
                                  SizedBox(width: 6),
                                  Text('提交中…', style: TextStyle(fontSize: 12)),
                                ],
                              )
                            : const Text(
                                '立即下载',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Text(
                  _error!,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildResolveState(BuildContext context) {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.error_outline_rounded,
                size: 42,
                color: context.textSecondary,
              ),
              const SizedBox(height: 12),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.6,
                  color: context.textSecondary,
                ),
              ),
              const SizedBox(height: 14),
              FilledButton(onPressed: _resolve, child: const Text('重试解析')),
            ],
          ),
        ),
      );
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SizedBox(
              width: 42,
              height: 42,
              child: CircularProgressIndicator(
                strokeWidth: 3,
                color: AppColors.primary.withValues(alpha: 0.75),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              '正在解析磁力资源…',
              style: TextStyle(fontSize: 13, color: context.textPrimary),
            ),
            const SizedBox(height: 10),
            Container(
              constraints: const BoxConstraints(maxWidth: 280),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: context.cardColorHigh,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                widget.magnet,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10.5, color: context.textSecondary),
              ),
            ),
            if (_slowResolve) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                '正在从网络节点拉取种子元数据，请稍候',
                style: TextStyle(fontSize: 11, color: context.textSecondary),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Indicator extends StatelessWidget {
  const _Indicator({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            label,
            style: TextStyle(fontSize: 12, color: context.textSecondary),
          ),
          const SizedBox(width: 5),
          Container(
            width: 18,
            height: 18,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: active ? AppColors.primary : Colors.transparent,
              border: active
                  ? null
                  : Border.all(color: context.textSecondary, width: 1.2),
            ),
            child: active
                ? const Icon(Icons.check_rounded, size: 12, color: Colors.white)
                : null,
          ),
        ],
      ),
    );
  }
}

class _CheckCircle extends StatelessWidget {
  const _CheckCircle({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 22,
      height: 22,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? AppColors.primary : Colors.transparent,
        border: selected
            ? null
            : Border.all(color: context.textSecondary, width: 1.5),
      ),
      child: selected
          ? const Icon(Icons.check_rounded, size: 14, color: Colors.white)
          : null,
    );
  }
}

class _TargetMenu extends StatelessWidget {
  const _TargetMenu({required this.selected, required this.onSelected});

  final String selected;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: context.cardColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.dividerColor, width: 0.8),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.10),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        children: <Widget>[
          _option(
            context,
            value: 'drive',
            icon: Icons.cloud_outlined,
            title: 'Google Drive',
            subtitle: '离线保存至云盘',
          ),
          if (Platform.isAndroid) ...<Widget>[
            Divider(height: 1, indent: 52, color: context.dividerColor),
            _option(
              context,
              value: 'phone',
              icon: Icons.phone_android_rounded,
              title: '下载到手机',
              subtitle: '完成后自动存入本地',
            ),
          ],
        ],
      ),
    );
  }

  Widget _option(
    BuildContext context, {
    required String value,
    required IconData icon,
    required String title,
    required String subtitle,
  }) {
    final bool active = selected == value;
    return InkWell(
      onTap: () => onSelected(value),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
        child: Row(
          children: <Widget>[
            Icon(icon, size: 21, color: AppColors.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: context.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: context.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            if (active)
              const Icon(
                Icons.check_circle_rounded,
                size: 18,
                color: AppColors.primary,
              ),
          ],
        ),
      ),
    );
  }
}

class _DisplayNames {
  const _DisplayNames({required this.clean, required this.folder});

  final List<String> clean;
  final List<String?> folder;
}

_DisplayNames _displayNames(List<MagnetJson> files) {
  final List<String> raw = <String>[
    for (final MagnetJson file in files)
      (file['name'] as String? ?? '').replaceAll('\\', '/'),
  ];
  String? commonTop;
  for (final String name in raw) {
    final List<String> parts = name.split('/');
    if (parts.length < 2) {
      commonTop = null;
      break;
    }
    commonTop ??= parts.first;
    if (parts.first != commonTop) {
      commonTop = null;
      break;
    }
  }
  final List<String> clean = <String>[];
  final List<String?> folders = <String?>[];
  for (String name in raw) {
    if (commonTop != null && name.startsWith('$commonTop/')) {
      name = name.substring(commonTop.length + 1);
    }
    final int slash = name.lastIndexOf('/');
    if (slash > 0) {
      folders.add(name.substring(0, slash));
      clean.add(name.substring(slash + 1));
    } else {
      folders.add(null);
      clean.add(name.isEmpty ? '未命名文件' : name);
    }
  }
  return _DisplayNames(clean: clean, folder: folders);
}

enum _FileKind {
  video(Icons.play_arrow_rounded, AppColors.primary),
  subtitle(Icons.subtitles_outlined, Color(0xFF3FA9A0)),
  other(Icons.insert_drive_file_outlined, AppColors.lightTextSecondary);

  const _FileKind(this.icon, this.foreground);

  final IconData icon;
  final Color foreground;

  Color background(BuildContext context) => switch (this) {
    _FileKind.video => context.softPrimary,
    _FileKind.subtitle => const Color(0xFF3FA9A0).withValues(alpha: 0.12),
    _FileKind.other =>
      context.isDark ? AppColors.darkSurfaceHigh : const Color(0xFFF0F2F7),
  };
}

_FileKind _kindOf(String name) {
  final String ext = name.contains('.')
      ? name.split('.').last.toLowerCase()
      : '';
  if (const <String>{
    'mp4',
    'mkv',
    'mov',
    'avi',
    'ts',
    'm4v',
    'webm',
    'flv',
    'wmv',
  }.contains(ext)) {
    return _FileKind.video;
  }
  if (const <String>{'srt', 'ass', 'vtt', 'ssa'}.contains(ext)) {
    return _FileKind.subtitle;
  }
  return _FileKind.other;
}

bool _isVideo(MagnetJson file) =>
    _kindOf(file['name'] as String? ?? '') == _FileKind.video;

List<MagnetJson> _files(MagnetJson job) {
  final Object? raw = job['files'];
  if (raw is! List) return <MagnetJson>[];
  return raw
      .whereType<Map<Object?, Object?>>()
      .map((Map<Object?, Object?> item) => item.cast<String, dynamic>())
      .toList();
}
