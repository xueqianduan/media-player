import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/ui_kit.dart';
import '../data/magnet_api.dart';

const MethodChannel magnetChannel = MethodChannel('lumiplayer/magnet');

List<MagnetJson> _files(MagnetJson job) =>
    (job['files'] as List<dynamic>? ?? const <dynamic>[]).cast<MagnetJson>();

String _size(num? bytes) {
  if (bytes == null) return '大小待解析';
  if (bytes >= 1073741824) {
    return '${(bytes / 1073741824).toStringAsFixed(2)} GB';
  }
  if (bytes >= 1048576) return '${(bytes / 1048576).toStringAsFixed(1)} MB';
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '$bytes B';
}

String _basename(String name) => name.split('/').last;

bool _video(MagnetJson file) => RegExp(
  r'\.(mp4|mkv|webm|mov|avi|ts|m4v|flv|wmv|mpeg|mpg)$',
  caseSensitive: false,
).hasMatch(file['name'] as String);

class MagnetPage extends StatefulWidget {
  const MagnetPage({
    super.key,
    this.embedded = false,
    this.active = true,
    this.initialMagnet,
  });

  final bool embedded;
  final bool active;
  final String? initialMagnet;

  @override
  State<MagnetPage> createState() => _MagnetPageState();
}

class _MagnetPageState extends State<MagnetPage> with WidgetsBindingObserver {
  final TextEditingController _link = TextEditingController();
  final Set<String> _startedPhone = <String>{};
  final Map<String, MagnetJson> _phone = <String, MagnetJson>{};
  MagnetApi? _api;
  Timer? _timer;
  List<MagnetJson> _jobs = <MagnetJson>[];
  String? _error;
  String? _saveError;
  bool _loading = true;
  bool _polling = false;
  bool _sheetOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_restore()));
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (widget.active &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(_refresh());
      }
    });
  }

  @override
  void didUpdateWidget(MagnetPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) unawaited(_refresh());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (widget.active && state == AppLifecycleState.resumed) {
      unawaited(_refresh());
    }
  }

  Future<void> _restore() async {
    try {
      final MagnetConnection? connection = await MagnetConnection.read();
      if (!mounted) return;
      setState(() {
        _api = connection == null ? null : MagnetApi(connection);
        _loading = false;
      });
      if (widget.active) unawaited(_refresh());
      final String? initial = widget.initialMagnet;
      if (initial != null) {
        _link.text = initial;
        await _preview();
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = error.toString();
        });
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _link.dispose();
    _api?.close();
    super.dispose();
  }

  Future<bool> _configure() async {
    final MagnetConnection? current = _api?.connection;
    final MagnetConnection? connection = await showDialog<MagnetConnection>(
      context: context,
      builder: (_) => _ConnectionDialog(current: current),
    );
    if (!mounted || connection == null) return false;
    await connection.save();
    if (!mounted) return false;
    _api?.close();
    setState(() {
      _api = MagnetApi(connection);
      _jobs = <MagnetJson>[];
      _error = null;
      _saveError = null;
      _startedPhone.clear();
      _phone.clear();
    });
    unawaited(_refresh());
    return true;
  }

  Future<void> _refresh() async {
    final MagnetApi? api = _api;
    if (!mounted || api == null || _polling) return;
    _polling = true;
    try {
      final List<MagnetJson> jobs = await api.jobs();
      if (!mounted || api != _api) return;
      setState(() {
        _jobs = jobs;
        _error = null;
      });
      if (!Platform.isAndroid) return;
      for (final MagnetJson job in jobs) {
        if (job['destination'] != 'phone' || job['state'] != 'completed') {
          continue;
        }
        final String id = job['id'] as String;
        for (final MagnetJson file in _files(job)) {
          if (!mounted || api != _api) return;
          final String key = '$id:${file['index']}';
          final Map<dynamic, dynamic>? result = await magnetChannel
              .invokeMapMethod<dynamic, dynamic>('status', <String, String>{
                'key': key,
              });
          if (!mounted || api != _api) return;
          if (result != null) {
            setState(() => _phone[key] = Map<String, dynamic>.from(result));
          }
        }
        final bool foreground =
            WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
        if (widget.active && foreground && _startedPhone.add(id)) {
          final bool tracked =
              await magnetChannel.invokeMethod<bool>('hasJob', <String, String>{
                'id': id,
              }) ??
              false;
          if (mounted && api == _api && tracked) {
            await _saveToPhone(job, retry: false);
          }
        }
      }
    } catch (error) {
      if (mounted && api == _api) setState(() => _error = error.toString());
    } finally {
      _polling = false;
    }
  }

  Future<void> _saveToPhone(MagnetJson job, {required bool retry}) async {
    final MagnetApi? api = _api;
    if (api == null || !Platform.isAndroid) return;
    final String id = job['id'] as String;
    try {
      for (final MagnetJson file in _files(job)) {
        final int index = file['index'] as int;
        final String key = '$id:$index';
        if (!retry && _phone.containsKey(key)) continue;
        final Map<dynamic, dynamic>? result = await magnetChannel
            .invokeMapMethod<dynamic, dynamic>('enqueue', <String, String>{
              'key': key,
              'url': api.fileUrl(id, index).toString(),
              'token': api.connection.token,
              'name': file['name'] as String,
            });
        if (!mounted || api != _api) return;
        if (result != null) {
          setState(() => _phone[key] = Map<String, dynamic>.from(result));
        }
      }
      if (mounted && api == _api) setState(() => _saveError = null);
    } on PlatformException catch (error) {
      if (mounted) setState(() => _saveError = error.message ?? '无法保存到手机');
    }
  }

  Future<void> _paste() async {
    final String? magnet = magnetIn(
      (await Clipboard.getData(Clipboard.kTextPlain))?.text,
    );
    if (!mounted) return;
    if (magnet == null) {
      setState(() => _error = '剪贴板里没有磁力链接');
      return;
    }
    _link.text = magnet;
    await _preview();
  }

  Future<void> _preview() async {
    final String? magnet = magnetIn(_link.text);
    if (magnet == null) {
      setState(() => _error = '请粘贴 magnet: 开头的链接');
      return;
    }
    if (_sheetOpen) return;
    _sheetOpen = true;
    try {
      if (_api == null && !await _configure()) return;
      if (!mounted || _api == null) return;
      final MagnetJson? job = await showModalBottomSheet<MagnetJson>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => FractionallySizedBox(
          heightFactor: .88,
          child: _PreviewSheet(api: _api!, magnet: magnet),
        ),
      );
      if (!mounted || job == null) return;
      if (Platform.isAndroid && job['destination'] == 'phone') {
        await magnetChannel.invokeMethod<void>('trackJob', <String, String>{
          'id': job['id'] as String,
        });
        if (!mounted) return;
      }
      _link.clear();
      setState(
        () => _jobs = <MagnetJson>[
          job,
          ..._jobs.where((item) => item['id'] != job['id']),
        ],
      );
      await _refresh();
    } finally {
      _sheetOpen = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final IconButton settings = IconButton(
      tooltip: '服务器设置',
      onPressed: _loading ? null : _configure,
      icon: const Icon(Icons.settings_outlined),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (!widget.embedded)
          PageHeader(
            title: '磁力任务',
            leading: const BackButton(),
            actions: <Widget>[settings],
          ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: <Widget>[
                if (widget.embedded)
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          '磁力任务',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      settings,
                    ],
                  ),
                TextField(
                  controller: _link,
                  minLines: 1,
                  maxLines: 3,
                  decoration: InputDecoration(
                    hintText: '粘贴磁力链接',
                    prefixIcon: const Icon(Icons.link_rounded),
                    suffixIcon: IconButton(
                      tooltip: '从剪贴板添加',
                      onPressed: _loading ? null : _paste,
                      icon: const Icon(Icons.content_paste_rounded),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                FilledButton.icon(
                  onPressed: _loading ? null : _preview,
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('添加任务'),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                if (_saveError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      _saveError!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                const SizedBox(height: 16),
                if (_loading)
                  const LinearProgressIndicator()
                else if (_jobs.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Text(
                      _api == null ? '添加任务前先设置磁力服务器' : '暂无任务',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: context.textSecondary),
                    ),
                  )
                else
                  for (final MagnetJson job in _jobs)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _taskCard(job),
                    ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _taskCard(MagnetJson job) {
    final String id = job['id'] as String;
    final String state = job['state'] as String;
    final bool phone = job['destination'] == 'phone';
    final List<MagnetJson> files = _files(job);
    final List<MagnetJson?> saves = <MagnetJson?>[
      for (final MagnetJson file in files) _phone['$id:${file['index']}'],
    ];
    final int saved = saves
        .where((MagnetJson? item) => item?['state'] == 'saved')
        .length;
    final bool saving = saves.any(
      (MagnetJson? item) => item?['state'] == 'saving',
    );
    final double progress = ((job['download_progress'] as num?) ?? 0)
        .clamp(0, 1)
        .toDouble();
    final String label = switch (state) {
      'queued' => '排队中',
      'downloading' => 'VPS 下载 ${(progress * 100).toStringAsFixed(0)}%',
      'uploading' => '正在上传并校验 ${job['uploaded_files']}/${files.length}',
      'failed' => '任务失败',
      'completed' when !phone => 'Drive 上传完成 · 已校验 ${files.length} 个文件',
      'completed' when files.isNotEmpty && saved == files.length =>
        '已保存到手机 · ${files.length} 个文件',
      'completed' when saving => '正在保存到手机 · $saved/${files.length}',
      'completed' => 'VPS 下载完成 · 等待保存到手机',
      _ => state,
    };
    return AppCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                phone ? Icons.phone_android_rounded : Icons.cloud_done_outlined,
                color: AppColors.primary,
                size: 21,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  job['title'] as String? ??
                      (job['info_hash'] as String? ?? id).substring(0, 8),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            label,
            style: TextStyle(color: context.textSecondary, fontSize: 12),
          ),
          if (state == 'downloading' || state == 'uploading') ...<Widget>[
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: state == 'downloading'
                  ? progress
                  : files.isEmpty
                  ? null
                  : (job['uploaded_files'] as int) / files.length,
            ),
          ],
          if (job['error'] is String)
            Text(
              job['error'] as String,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Theme.of(context).colorScheme.error,
                fontSize: 12,
              ),
            ),
          if (state == 'completed' && phone && saved < files.length && !saving)
            TextButton.icon(
              onPressed: () => _saveToPhone(job, retry: true),
              icon: const Icon(Icons.download_outlined),
              label: const Text('保存到手机'),
            ),
          if (state == 'completed' && !phone && files.isNotEmpty)
            Text(
              _basename(files.first['name'] as String),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: context.textSecondary, fontSize: 12),
            ),
        ],
      ),
    );
  }
}

class _ConnectionDialog extends StatefulWidget {
  const _ConnectionDialog({this.current});
  final MagnetConnection? current;

  @override
  State<_ConnectionDialog> createState() => _ConnectionDialogState();
}

class _ConnectionDialogState extends State<_ConnectionDialog> {
  late final TextEditingController _address;
  late final TextEditingController _token;
  String? _error;

  @override
  void initState() {
    super.initState();
    _address = TextEditingController(
      text: widget.current?.origin.toString() ?? defaultMagnetServer,
    );
    _token = TextEditingController(text: widget.current?.token);
  }

  @override
  void dispose() {
    _address.dispose();
    _token.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('磁力服务器'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          TextField(
            controller: _address,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(labelText: 'HTTPS 地址'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _token,
            keyboardType: TextInputType.text,
            obscureText: false,
            autocorrect: false,
            enableSuggestions: true,
            enableInteractiveSelection: true,
            textCapitalization: TextCapitalization.none,
            minLines: 1,
            maxLines: 2,
            decoration: InputDecoration(labelText: '访问令牌', errorText: _error),
          ),
        ],
      ),
    ),
    actions: <Widget>[
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () {
          try {
            Navigator.pop(
              context,
              MagnetConnection(_address.text, _token.text),
            );
          } catch (error) {
            setState(() => _error = error.toString());
          }
        },
        child: const Text('保存'),
      ),
    ],
  );
}

class _PreviewSheet extends StatefulWidget {
  const _PreviewSheet({required this.api, required this.magnet});
  final MagnetApi api;
  final String magnet;

  @override
  State<_PreviewSheet> createState() => _PreviewSheetState();
}

class _PreviewSheetState extends State<_PreviewSheet> {
  MagnetJson? _manifest;
  Set<int> _selected = <int>{};
  String _destination = 'drive';
  String? _error;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    unawaited(_resolve());
  }

  Future<void> _resolve() async {
    try {
      setState(() => _error = null);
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
      final List<MagnetJson> videos = files.where(_video).toList();
      setState(() {
        _manifest = manifest;
        _selected = (videos.isEmpty ? files : videos)
            .map((MagnetJson file) => file['index'] as int)
            .toSet();
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  Future<void> _submit() async {
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final MagnetJson job = await widget.api.submit(
        _manifest!['id'] as String,
        _selected,
        _destination,
      );
      if (mounted) Navigator.pop(context, job);
    } catch (error) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _error = error.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final List<MagnetJson> files = _manifest == null
        ? <MagnetJson>[]
        : _files(_manifest!);
    final int selectedBytes = files
        .where((MagnetJson file) => _selected.contains(file['index']))
        .fold<int>(
          0,
          (int count, MagnetJson file) => count + (file['size'] as int),
        );
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    '添加磁力任务',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            if (_manifest != null) ...<Widget>[
              Text(
                _manifest!['title'] as String,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '已选 ${_selected.length}/${files.length} · ${_size(selectedBytes)}',
                      style: TextStyle(
                        color: context.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  if (files.any(_video))
                    TextButton(
                      onPressed: () => setState(
                        () => _selected = files
                            .where(_video)
                            .map((MagnetJson file) => file['index'] as int)
                            .toSet(),
                      ),
                      child: const Text('仅视频'),
                    ),
                  TextButton(
                    onPressed: () => setState(
                      () => _selected = _selected.length == files.length
                          ? <int>{}
                          : files
                                .map((MagnetJson file) => file['index'] as int)
                                .toSet(),
                    ),
                    child: Text(_selected.length == files.length ? '清空' : '全选'),
                  ),
                ],
              ),
            ],
            Expanded(
              child: _manifest == null
                  ? Center(
                      child: _error == null
                          ? const Column(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                CircularProgressIndicator(),
                                SizedBox(height: 16),
                                Text('VPS 正在解析磁力资源'),
                              ],
                            )
                          : Column(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Text(_error!, textAlign: TextAlign.center),
                                TextButton(
                                  onPressed: _resolve,
                                  child: const Text('重试解析'),
                                ),
                              ],
                            ),
                    )
                  : ListView.builder(
                      itemCount: files.length,
                      itemBuilder: (_, int index) {
                        final MagnetJson file = files[index];
                        final int id = file['index'] as int;
                        return CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          secondary: Icon(
                            _video(file)
                                ? Icons.video_file_outlined
                                : Icons.insert_drive_file_outlined,
                            color: AppColors.primary,
                          ),
                          title: Text(
                            file['name'] as String,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(_size(file['size'] as int)),
                          value: _selected.contains(id),
                          onChanged: (bool? checked) => setState(() {
                            if (checked == true) {
                              _selected.add(id);
                            } else {
                              _selected.remove(id);
                            }
                          }),
                        );
                      },
                    ),
            ),
            if (_manifest != null) ...<Widget>[
              if (Platform.isAndroid)
                SegmentedButton<String>(
                  segments: const <ButtonSegment<String>>[
                    ButtonSegment<String>(
                      value: 'phone',
                      label: Text('下载到手机'),
                      icon: Icon(Icons.phone_android),
                    ),
                    ButtonSegment<String>(
                      value: 'drive',
                      label: Text('Google Drive'),
                      icon: Icon(Icons.cloud_outlined),
                    ),
                  ],
                  selected: <String>{_destination},
                  onSelectionChanged: _submitting
                      ? null
                      : (Set<String> values) =>
                            setState(() => _destination = values.single),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              const SizedBox(height: 10),
              FilledButton(
                onPressed: _selected.isEmpty || _submitting ? null : _submit,
                child: Text(_submitting ? '正在提交…' : '开始下载'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
