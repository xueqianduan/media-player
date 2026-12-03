import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/ui_kit.dart';
import '../data/magnet_api.dart';
import 'magnet_channel.dart';
import 'magnet_connection_dialog.dart';
import 'magnet_job_detail_sheet.dart';
import 'magnet_progress.dart';
import 'magnet_task_sheet.dart';

export 'magnet_channel.dart' show magnetChannel;

List<MagnetJson> _files(MagnetJson job) =>
    (job['files'] as List<dynamic>? ?? const <dynamic>[]).cast<MagnetJson>();

String _basename(String name) => name.split('/').last;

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
    final MagnetConnection? connection = await showMagnetConnectionDialog(
      context,
      current: current,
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
      final MagnetJson? job = await showMagnetTaskSheet(
        context,
        magnet: magnet,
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
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 18),
                    child: Text(
                      '正在读取服务器设置…',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: context.textSecondary),
                    ),
                  )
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
    final double progress = magnetProgress(job);
    final String label = magnetStateLabel(job, saved: saved, saving: saving);
    return AppCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      radius: 16,
      onTap: _api == null
          ? null
          : () => showMagnetJobDetailSheet(
              context,
              api: _api!,
              job: job,
              phone: _phone,
            ),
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
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: context.textSecondary,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: context.textSecondary, fontSize: 12),
          ),
          if (state == 'downloading' || state == 'uploading') ...<Widget>[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                minHeight: 5,
                value: state == 'uploading' && job['upload_progress'] == null
                    ? (files.isEmpty
                          ? null
                          : (job['uploaded_files'] as int) / files.length)
                    : progress,
              ),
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
