// -------------------------------------------------------------------------
// 功能：选择文件（P02）
//
// 主要内容：
// - 六类文件入口：视频 / 应用 / 文档 / 图片 / 音频 / 其他
// - 媒体类支持「全部文件 / 文件夹」两种浏览方式（photo_manager）
// - 非媒体类通过系统文件选择器添加
// - 跨类型跨文件夹的全局多选、已选清单与底部操作栏
// -------------------------------------------------------------------------

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:photo_manager/photo_manager.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/ui_kit.dart';
import '../domain/transfer_models.dart';

/// 文件夹条目：用于「文件夹」浏览层。
class _FolderEntry {
  const _FolderEntry({
    required this.path,
    required this.name,
    required this.count,
  });

  final AssetPathEntity path;
  final String name;
  final int count;
}

class SelectFilesPage extends StatefulWidget {
  const SelectFilesPage({
    super.key,
    this.initialFiles = const <TransferFile>[],
    this.fromPlayer = false,
  });

  /// 从视频分享入口带进来的预选文件。
  final List<TransferFile> initialFiles;

  /// 由播放控制台发起：首屏直接进入确认态，完成后沿路由栈返回播放器。
  final bool fromPlayer;

  @override
  State<SelectFilesPage> createState() => _SelectFilesPageState();
}

class _SelectFilesPageState extends State<SelectFilesPage>
    with WidgetsBindingObserver {
  TransferFileType _type = TransferFileType.video;
  bool _folderMode = false;

  AssetPathEntity? _folder;
  List<_FolderEntry> _folders = <_FolderEntry>[];
  List<_FolderEntry> _albums = <_FolderEntry>[];
  AssetPathEntity? _album;
  List<AssetEntity> _assets = <AssetEntity>[];
  final Map<String, int> _sizes = <String, int>{};

  static const int _pageSize = 200;
  int _page = 0;
  bool _hasMore = true;
  bool _loadingMore = false;

  bool _loading = false;
  bool _denied = false;
  bool _limited = false;
  String? _error;

  final Map<String, TransferFile> _selected = <String, TransferFile>{};
  final Set<String> _resolving = <String>{};
  bool _showSelected = false;
  bool _validating = false;
  String? _selectionError;

  bool get _shareMode => widget.fromPlayer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    for (final TransferFile file in widget.initialFiles) {
      _selected[file.id] = file;
    }
    if (_shareMode) {
      // 分享首屏直接展示已选清单，不再请求相册权限或加载列表。
      _showSelected = true;
      _resolveInitialSizes();
    } else {
      _load();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 从系统设置改完权限回来时重新读取，已选文件保留。
    if (state == AppLifecycleState.resumed && _limited) {
      _load(preferredAlbumId: _album?.id);
    }
  }

  // ---------------------------------------------------------------- 数据加载

  Future<void> _load({String? preferredAlbumId}) async {
    setState(() {
      _loading = true;
      _error = null;
      _denied = false;
      _limited = false;
      _folder = null;
      _folders = <_FolderEntry>[];
      _albums = <_FolderEntry>[];
      _album = null;
      _assets = <AssetEntity>[];
      _page = 0;
      _hasMore = true;
      _loadingMore = false;
    });

    if (!_type.supportsFolders) {
      setState(() => _loading = false);
      return;
    }

    try {
      final PermissionState permission =
          await PhotoManager.requestPermissionExtend(
            requestOption: PermissionRequestOption(
              androidPermission: AndroidPermission(
                type: _requestType,
                mediaLocation: false,
              ),
            ),
          );
      if (!permission.hasAccess) {
        if (!mounted) return;
        setState(() {
          _loading = false;
          _denied = true;
        });
        return;
      }
      final bool limited = permission == PermissionState.limited;

      if (_folderMode) {
        final List<AssetPathEntity> paths = await PhotoManager.getAssetPathList(
          type: _requestType,
          onlyAll: false,
        );
        final List<_FolderEntry> folders = <_FolderEntry>[];
        for (final AssetPathEntity path in paths) {
          final int count = await path.assetCountAsync;
          if (count <= 0) continue;
          folders.add(_FolderEntry(path: path, name: path.name, count: count));
        }
        if (!mounted) return;
        setState(() {
          _folders = folders;
          _limited = limited;
          _loading = false;
        });
        return;
      }

      final List<AssetPathEntity> paths = await PhotoManager.getAssetPathList(
        type: _requestType,
        onlyAll: false,
      );
      final List<_FolderEntry> albums = <_FolderEntry>[];
      for (final AssetPathEntity path in paths) {
        final int count = await path.assetCountAsync;
        if (count <= 0) continue;
        albums.add(_FolderEntry(path: path, name: path.name, count: count));
      }
      // 「所有文件」固定排第一，其余保持系统顺序。
      albums.sort((_FolderEntry a, _FolderEntry b) {
        if (a.path.isAll) return -1;
        if (b.path.isAll) return 1;
        return 0;
      });
      if (!mounted) return;
      setState(() {
        _albums = albums;
        _limited = limited;
      });
      if (albums.isEmpty) {
        setState(() => _loading = false);
        return;
      }
      AssetPathEntity target = albums.first.path;
      for (final _FolderEntry entry in albums) {
        if (preferredAlbumId != null && entry.path.id == preferredAlbumId) {
          target = entry.path;
          break;
        }
        if (preferredAlbumId == null && entry.path.isAll) {
          target = entry.path;
          break;
        }
      }
      await _loadAssets(target);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  RequestType get _requestType {
    switch (_type) {
      case TransferFileType.image:
        return RequestType.image;
      case TransferFileType.audio:
        return RequestType.audio;
      default:
        return RequestType.video;
    }
  }

  Future<void> _loadAssets(AssetPathEntity path, {bool reset = true}) async {
    if (reset) {
      setState(() {
        _album = path;
        _assets = <AssetEntity>[];
        _page = 0;
        _hasMore = true;
        _loading = true;
        _loadingMore = false;
        _error = null;
      });
    }
    await _loadMore();
  }

  Future<void> _loadMore() async {
    final AssetPathEntity? path = _album;
    if (path == null || _loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      final List<AssetEntity> batch = await path.getAssetListPaged(
        page: _page,
        size: _pageSize,
      );
      if (!mounted) return;
      final Set<String> existing = <String>{
        for (final AssetEntity asset in _assets) asset.id,
      };
      final List<AssetEntity> fresh = batch
          .where((AssetEntity asset) => !existing.contains(asset.id))
          .toList();
      setState(() {
        _assets = <AssetEntity>[..._assets, ...fresh];
        _page += 1;
        _hasMore = batch.length >= _pageSize;
        _loading = false;
        _loadingMore = false;
      });
      _resolveSizes(fresh);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _hasMore = false;
        if (_assets.isEmpty) _error = '$error';
      });
    }
  }

  /// 文件大小需要读实际文件，异步补齐，避免卡住列表首帧。
  Future<void> _resolveSizes(List<AssetEntity> assets) async {
    for (final AssetEntity asset in assets) {
      if (_sizes.containsKey(asset.id)) continue;
      try {
        final int size = await _assetSize(asset);
        if (!mounted) return;
        setState(() => _sizes[asset.id] = size);
      } on Object {
        // 读取失败按 0 处理，不阻塞选择。
      }
    }
  }

  Future<int> _assetSize(AssetEntity asset) async {
    final File? file = await asset.file;
    if (file == null) return 0;
    try {
      return await file.length();
    } on Object {
      return 0;
    }
  }

  // ------------------------------------------------------- 分享文件解析与校验

  /// 预选文件可能只有媒体库记录的定位信息，异步补齐可读路径与真实大小。
  void _resolveInitialSizes() {
    for (final TransferFile file in _selected.values.toList()) {
      if (file.size > 0) continue;
      _resolving.add(file.id);
      unawaited(_fillSize(file));
    }
  }

  Future<void> _fillSize(TransferFile file) async {
    TransferFile resolved = file;
    try {
      resolved = await _resolveTransferFile(file);
    } on Object {
      // 保留原记录，点「下一步」时给出具体原因。
    }
    if (!mounted) return;
    setState(() {
      _resolving.remove(file.id);
      if (_selected.containsKey(file.id)) _selected[file.id] = resolved;
    });
  }

  /// 把媒体记录解析成 Android 能直接读取的路径，并补齐大小。
  Future<TransferFile> _resolveTransferFile(TransferFile file) async {
    final String path = file.path;
    if (path.startsWith('/')) {
      final File local = File(path);
      if (await local.exists()) {
        final int size = file.size > 0 ? file.size : await local.length();
        return file.copyWith(path: path, size: size);
      }
    }

    final AssetEntity? asset = await _assetFor(file.id);
    if (asset != null) {
      try {
        final File? local = await asset.file.timeout(
          const Duration(seconds: 8),
        );
        if (local != null && await local.exists()) {
          final int size = await local.length();
          return file.copyWith(path: local.path, size: size);
        }
      } on Object {
        // 权限被撤回或资源已删除，交给下面统一报错。
      }
    }

    // content:// 由原生 ContentResolver 读取，Dart 侧无法直接判断。
    if (path.startsWith('content://') || path.startsWith('file://')) {
      return file;
    }
    throw StateError('文件已不可访问：${file.name}');
  }

  Future<AssetEntity?> _assetFor(String id) async {
    if (id.isEmpty) return null;
    try {
      return await AssetEntity.fromId(id).timeout(const Duration(seconds: 6));
    } on Object {
      return null;
    }
  }

  String _sizeLabel(TransferFile file) {
    if (_resolving.contains(file.id)) return '正在读取大小…';
    if (file.size <= 0) return '大小未知';
    return formatBytes(file.size);
  }

  String _describeError(Object error) {
    if (error is StateError) return error.message.toString();
    return '$error';
  }

  // ------------------------------------------------------------------ 选择

  Future<void> _toggleAsset(AssetEntity asset) async {
    final String id = asset.id;
    if (_selected.containsKey(id)) {
      setState(() => _selected.remove(id));
      return;
    }
    final int size = _sizes[id] ?? await _assetSize(asset);
    final String path = await _assetPath(asset);
    if (!mounted) return;
    setState(() {
      _sizes[id] = size;
      _selected[id] = TransferFile(
        id: id,
        path: path,
        name: asset.title ?? '未命名文件',
        size: size,
        type: _type,
        source: _folder?.name ?? _album?.name ?? '相册',
      );
    });
  }

  Future<String> _assetPath(AssetEntity asset) async {
    final File? file = await asset.file;
    return file?.path ?? '';
  }

  /// 全选范围：全部模式为当前类型全部结果，文件夹模式为当前文件夹。
  bool get _allSelected {
    if (_assets.isEmpty) return false;
    return _assets.every(
      (AssetEntity asset) => _selected.containsKey(asset.id),
    );
  }

  Future<void> _toggleSelectAll() async {
    if (_allSelected) {
      setState(() {
        for (final AssetEntity asset in _assets) {
          _selected.remove(asset.id);
        }
      });
      return;
    }
    for (final AssetEntity asset in _assets) {
      if (_selected.containsKey(asset.id)) continue;
      final int size = _sizes[asset.id] ?? await _assetSize(asset);
      final String path = await _assetPath(asset);
      if (!mounted) return;
      setState(() {
        _sizes[asset.id] = size;
        _selected[asset.id] = TransferFile(
          id: asset.id,
          path: path,
          name: asset.title ?? '未命名文件',
          size: size,
          type: _type,
          source: _folder?.name ?? _album?.name ?? '相册',
        );
      });
    }
  }

  Future<void> _pickFromSystem() async {
    final List<PlatformFile> picked = await FilePicker.pickFiles(
      dialogTitle: '选择${_type.label}',
      type: _type == TransferFileType.other ? FileType.any : FileType.custom,
      allowedExtensions: _extensions,
    );
    if (picked.isEmpty || !mounted) return;

    final List<TransferFile> added = <TransferFile>[];
    for (final PlatformFile file in picked) {
      final String path = file.path ?? file.uri.toString();
      if (path.isEmpty) continue;
      int size = 0;
      try {
        size = await file.length();
      } on Object {
        size = 0;
      }
      added.add(
        TransferFile(
          id: path,
          path: path,
          name: file.name,
          size: size,
          type: _type,
          source: '系统选择器',
        ),
      );
    }
    if (!mounted) return;
    setState(() {
      for (final TransferFile file in added) {
        _selected[file.id] = file;
      }
    });
  }

  List<String>? get _extensions {
    switch (_type) {
      case TransferFileType.app:
        return <String>['apk'];
      case TransferFileType.document:
        return <String>[
          'pdf',
          'doc',
          'docx',
          'xls',
          'xlsx',
          'ppt',
          'pptx',
          'txt',
          'md',
          'zip',
          'rar',
          '7z',
        ];
      default:
        return null;
    }
  }

  // ------------------------------------------------------------------ 构建

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.appBackground,
      body: SafeArea(
        child: Column(
          children: <Widget>[
            _buildHeader(context),
            if (!_shareMode) ...<Widget>[
              _buildTabs(context),
              if (_type.supportsFolders && _folder == null) ...<Widget>[
                _buildFolderSwitch(context),
                if (!_folderMode) _buildAlbumRow(context),
              ],
            ],
            Expanded(
              child: _shareMode
                  ? _buildShareConfirm(context)
                  : _buildBody(context),
            ),
            if (_selectionError != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                child: Text(
                  _selectionError!,
                  style: const TextStyle(
                    color: Color(0xFFE24B4A),
                    fontSize: 11.5,
                  ),
                ),
              ),
            if (_showSelected && !_shareMode) _buildSelectedPanel(context),
            _buildBottomBar(context),
          ],
        ),
      ),
    );
  }

  /// 分享确认态：只展示本次要发送的视频与大小，不再展示相册浏览。
  Widget _buildShareConfirm(BuildContext context) {
    final List<TransferFile> files = _selected.values.toList();
    if (files.isEmpty) {
      return Center(
        child: Text(
          '没有要发送的视频',
          style: TextStyle(fontSize: 12.5, color: context.textSecondary),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
      children: <Widget>[
        Text(
          '将发送原始视频文件',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: context.textPrimary,
          ),
        ),
        const SizedBox(height: 5),
        Text(
          '文件内的音轨和字幕随文件一起保留。对方需要打开 LumiPlayer 并出示接收码。',
          style: TextStyle(
            fontSize: 11.5,
            height: 1.6,
            color: context.textSecondary,
          ),
        ),
        const SizedBox(height: 16),
        for (final TransferFile file in files) ...<Widget>[
          AppCard(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: <Widget>[
                Container(
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: context.softPrimary,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(
                    Icons.movie_rounded,
                    size: 20,
                    color: AppColors.primary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        file.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: context.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${_sizeLabel(file)} · ${file.source}',
                        style: TextStyle(
                          fontSize: 11,
                          color: context.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
        ],
      ],
    );
  }

  Widget _buildHeader(BuildContext context) {
    final bool inFolder = _folder != null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 6, 12, 2),
      child: Row(
        children: <Widget>[
          IconButton(
            onPressed: () {
              if (inFolder) {
                setState(() {
                  _folder = null;
                  _assets = <AssetEntity>[];
                });
                _load();
              } else {
                context.pop();
              }
            },
            icon: Icon(
              Icons.arrow_back_ios_new_rounded,
              size: 18,
              color: context.textPrimary,
            ),
          ),
          Expanded(
            child: Text(
              inFolder ? _folder!.name : (_shareMode ? '发送视频' : '选择文件'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: context.textPrimary,
              ),
            ),
          ),
          if (!_shareMode &&
              _assets.isNotEmpty &&
              !(_folderMode && _folder == null))
            TextButton(
              onPressed: _toggleSelectAll,
              child: Text(_allSelected ? '取消全选' : '全选'),
            ),
        ],
      ),
    );
  }

  Widget _buildTabs(BuildContext context) {
    return SizedBox(
      height: 34,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: TransferFileType.values.length,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (BuildContext context, int index) {
          final TransferFileType type = TransferFileType.values[index];
          final bool selected = type == _type;
          return GestureDetector(
            onTap: () {
              if (type == _type) return;
              setState(() {
                _type = type;
                _folderMode = false;
                _folder = null;
              });
              _load();
            },
            child: Container(
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: selected ? context.softPrimary : Colors.transparent,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Text(
                type.label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? AppColors.primary : context.textSecondary,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// 媒体类型的「全部文件 / 文件夹」切换。
  Widget _buildFolderSwitch(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Container(
        height: 38,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: context.cardColor,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: context.dividerColor, width: 0.8),
        ),
        child: Row(
          children: <Widget>[
            _SegmentButton(
              label: '全部文件',
              selected: !_folderMode,
              onTap: () {
                if (!_folderMode) return;
                setState(() => _folderMode = false);
                _load();
              },
            ),
            _SegmentButton(
              label: '文件夹',
              selected: _folderMode,
              onTap: () {
                if (_folderMode) return;
                setState(() => _folderMode = true);
                _load();
              },
            ),
          ],
        ),
      ),
    );
  }

  /// 当前媒体类型的相册切换入口。
  Widget _buildAlbumRow(BuildContext context) {
    int total = _assets.length;
    for (final _FolderEntry entry in _albums) {
      if (entry.path.id == _album?.id) {
        total = entry.count;
        break;
      }
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: GestureDetector(
        onTap: _showAlbumSheet,
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: context.cardColor,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: context.dividerColor, width: 0.8),
          ),
          child: Row(
            children: <Widget>[
              const Icon(
                Icons.photo_library_outlined,
                size: 16,
                color: AppColors.primary,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  _album?.name ?? '所有${_type.label}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: context.textPrimary,
                  ),
                ),
              ),
              Text(
                '$total 个${_type.label}',
                style: TextStyle(fontSize: 10.5, color: context.textSecondary),
              ),
              Icon(
                Icons.arrow_drop_down_rounded,
                size: 20,
                color: context.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showAlbumSheet() async {
    if (_albums.isEmpty) return;
    final AssetPathEntity? result = await showModalBottomSheet<AssetPathEntity>(
      context: context,
      builder: (BuildContext sheetContext) {
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.6,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const SheetHeader(title: '选择相册'),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: _albums.length,
                    itemBuilder: (BuildContext context, int index) {
                      final _FolderEntry entry = _albums[index];
                      final bool selected = entry.path.id == _album?.id;
                      return ListTile(
                        dense: true,
                        leading: Icon(
                          entry.path.isAll
                              ? Icons.photo_library_rounded
                              : Icons.folder_rounded,
                          size: 20,
                          color: selected
                              ? AppColors.primary
                              : context.textSecondary,
                        ),
                        title: Text(
                          entry.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            color: selected
                                ? AppColors.primary
                                : context.textPrimary,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                        subtitle: Text(
                          '${entry.count} 个${_type.label}',
                          style: TextStyle(
                            fontSize: 10.5,
                            color: context.textSecondary,
                          ),
                        ),
                        trailing: selected
                            ? const Icon(
                                Icons.check_rounded,
                                size: 18,
                                color: AppColors.primary,
                              )
                            : null,
                        onTap: () => Navigator.of(sheetContext).pop(entry.path),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 6),
              ],
            ),
          ),
        );
      },
    );
    if (result != null && result.id != _album?.id) {
      await _loadAssets(result);
    }
  }

  Widget _buildBody(BuildContext context) {
    if (!_limited) return _buildContent(context);
    return Column(
      children: <Widget>[
        _buildLimitedBanner(context),
        Expanded(child: _buildContent(context)),
      ],
    );
  }

  Widget _buildLimitedBanner(BuildContext context) {
    return Container(
      color: context.softPrimary,
      padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
      child: Row(
        children: <Widget>[
          const Icon(
            Icons.lock_outline_rounded,
            size: 14,
            color: AppColors.primary,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '当前仅能访问部分${_type.label}，可切换其他相册或去设置允许全部。',
              style: TextStyle(
                fontSize: 10.5,
                height: 1.4,
                color: context.textSecondary,
              ),
            ),
          ),
          TextButton(
            onPressed: () => PhotoManager.openSetting(),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 32),
            ),
            child: const Text('去设置', style: TextStyle(fontSize: 11)),
          ),
        ],
      ),
    );
  }

  Widget _buildContent(BuildContext context) {
    if (_loading) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (_denied) {
      return _StateView(
        icon: Icons.lock_outline_rounded,
        title: '需要${_type.label}访问权限',
        subtitle: '用于读取本机${_type.label}，不会上传到任何服务器',
        actionLabel: '允许访问',
        onAction: _load,
      );
    }
    if (_error != null) {
      return _StateView(
        icon: Icons.cloud_off_rounded,
        title: '读取失败',
        subtitle: _error!,
        actionLabel: '重试',
        onAction: _load,
      );
    }
    if (!_type.supportsFolders) {
      return _StateView(
        icon: Icons.folder_open_rounded,
        title: '从系统选择器添加${_type.label}',
        subtitle: '应用无法直接枚举这类文件，请通过系统文件选择器授权',
        actionLabel: '选择${_type.label}',
        onAction: _pickFromSystem,
      );
    }
    if (_folderMode && _folder == null) {
      if (_folders.isEmpty) {
        return const _StateView(
          icon: Icons.folder_off_outlined,
          title: '没有找到文件夹',
          subtitle: '当前类型下还没有可浏览的文件夹',
        );
      }
      return ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        itemCount: _folders.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (BuildContext context, int index) {
          final _FolderEntry folder = _folders[index];
          return AppCard(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            onTap: () async {
              setState(() => _loading = true);
              await _loadAssets(folder.path);
              if (!mounted) return;
              setState(() => _folder = folder.path);
            },
            child: Row(
              children: <Widget>[
                Icon(
                  Icons.folder_rounded,
                  size: 26,
                  color: AppColors.primary.withValues(alpha: 0.75),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        folder.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: context.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${folder.count} 个${_type.label}',
                        style: TextStyle(
                          fontSize: 10.5,
                          color: context.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: context.textSecondary,
                ),
              ],
            ),
          );
        },
      );
    }
    if (_assets.isEmpty) {
      return _StateView(
        icon: Icons.inbox_rounded,
        title: '没有${_type.label}',
        subtitle: '当前范围内没有可发送的${_type.label}',
        actionLabel: '用系统选择器添加',
        onAction: _pickFromSystem,
      );
    }
    return Column(
      children: <Widget>[
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: (ScrollNotification notification) {
              if (notification.metrics.extentAfter < 600) _loadMore();
              return false;
            },
            child: ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              itemCount: _assets.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (BuildContext context, int index) {
                final AssetEntity asset = _assets[index];
                final bool selected = _selected.containsKey(asset.id);
                return AppCard(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  onTap: () => _toggleAsset(asset),
                  child: Row(
                    children: <Widget>[
                      _AssetThumb(asset: asset),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              asset.title ?? '未命名文件',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: context.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              _subtitleFor(asset),
                              style: TextStyle(
                                fontSize: 10.5,
                                color: context.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      _CheckMark(selected: selected),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
        if (_loadingMore) const LinearProgressIndicator(minHeight: 2),
      ],
    );
  }

  String _subtitleFor(AssetEntity asset) {
    final int? size = _sizes[asset.id];
    final String sizeText = size == null ? '读取中…' : formatBytes(size);
    if (_type == TransferFileType.video && asset.duration > 0) {
      return '${formatDuration(asset.duration * 1000)} · $sizeText';
    }
    return sizeText;
  }

  Widget _buildSelectedPanel(BuildContext context) {
    final List<TransferFile> files = _selected.values.toList();
    return Container(
      constraints: const BoxConstraints(maxHeight: 220),
      decoration: BoxDecoration(
        color: context.cardColor,
        border: Border(
          top: BorderSide(color: context.dividerColor, width: 0.8),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 8, 4),
            child: Row(
              children: <Widget>[
                Text(
                  '已选文件（${files.length}）',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: context.textPrimary,
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: files.isEmpty
                      ? null
                      : () => setState(_selected.clear),
                  child: const Text('清除全部', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
          ),
          Flexible(
            child: ListView.separated(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              itemCount: files.length,
              separatorBuilder: (_, _) => const SizedBox(height: 6),
              itemBuilder: (BuildContext context, int index) {
                final TransferFile file = files[index];
                return Row(
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            file.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: context.textPrimary,
                            ),
                          ),
                          Text(
                            _sizeLabel(file),
                            style: TextStyle(
                              fontSize: 10,
                              color: context.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: () =>
                          setState(() => _selected.remove(file.id)),
                      visualDensity: VisualDensity.compact,
                      icon: Icon(
                        Icons.close_rounded,
                        size: 16,
                        color: context.textSecondary,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomBar(BuildContext context) {
    final int count = _selected.length;
    final bool ready = count > 0 && _resolving.isEmpty && !_validating;
    final String summary = _shareMode
        ? (count == 0 ? '没有可发送的视频' : '将发送 $count 个视频')
        : '已选 $count 项';
    return Container(
      decoration: BoxDecoration(
        color: context.cardColor,
        border: Border(
          top: BorderSide(color: context.dividerColor, width: 0.8),
        ),
      ),
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.only(bottom: 8),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
          child: Row(
            children: <Widget>[
              if (_shareMode)
                Expanded(
                  child: Text(
                    summary,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: count == 0
                          ? context.textSecondary
                          : AppColors.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                )
              else
                GestureDetector(
                  onTap: count == 0
                      ? null
                      : () => setState(() => _showSelected = !_showSelected),
                  behavior: HitTestBehavior.opaque,
                  child: Row(
                    children: <Widget>[
                      Text(
                        summary,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: count == 0
                              ? context.textSecondary
                              : AppColors.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Icon(
                        _showSelected
                            ? Icons.keyboard_arrow_down_rounded
                            : Icons.keyboard_arrow_up_rounded,
                        size: 18,
                        color: count == 0
                            ? context.textSecondary
                            : AppColors.primary,
                      ),
                    ],
                  ),
                ),
              const SizedBox(width: 12),
              Expanded(
                child: SizedBox(
                  height: 42,
                  child: FilledButton(
                    onPressed: ready ? _next : null,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: Text(
                      _validating ? '检查中…' : '下一步',
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 进入扫码前核对每个文件：存在、可读、大小已知，并冻结本次清单。
  Future<void> _next() async {
    if (_selected.isEmpty || _validating) return;
    setState(() {
      _validating = true;
      _selectionError = null;
    });

    final List<TransferFile> validated = <TransferFile>[];
    try {
      for (final TransferFile file in _selected.values) {
        final TransferFile resolved = await _resolveTransferFile(file);
        final bool uri =
            resolved.path.startsWith('content://') ||
            resolved.path.startsWith('file://');
        int size = resolved.size;
        if (size <= 0 && !uri && resolved.path.startsWith('/')) {
          size = await File(resolved.path).length();
        }
        if (size <= 0) throw StateError('无法读取文件大小：${file.name}');
        validated.add(resolved.copyWith(size: size));
      }
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _validating = false;
        _selectionError = _describeError(error);
      });
      return;
    }
    if (!mounted) return;
    setState(() => _validating = false);

    final bool? backToPlayer = await context.push<bool>(
      '/transfer/scan',
      extra: TransferSendRequest(
        files: validated,
        fromPlayer: widget.fromPlayer,
      ),
    );
    if (!mounted) return;
    if (backToPlayer == true) {
      context.pop();
      return;
    }
    // 从扫码或任务页返回时保留清单，方便修改后重新发送。
  }
}

class _SegmentButton extends StatelessWidget {
  const _SegmentButton({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? context.softPrimary : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(
                selected ? Icons.list_rounded : Icons.folder_outlined,
                size: 14,
                color: selected ? AppColors.primary : context.textSecondary,
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? AppColors.primary : context.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AssetThumb extends StatefulWidget {
  const _AssetThumb({required this.asset});

  final AssetEntity asset;

  @override
  State<_AssetThumb> createState() => _AssetThumbState();
}

class _AssetThumbState extends State<_AssetThumb> {
  late Future<Uint8List?> _future = _load();

  Future<Uint8List?> _load() {
    return widget.asset.thumbnailDataWithSize(const ThumbnailSize.square(120));
  }

  @override
  void didUpdateWidget(covariant _AssetThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.asset.id != widget.asset.id) {
      _future = _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: 42,
        height: 42,
        child: FutureBuilder<Uint8List?>(
          future: _future,
          builder: (BuildContext context, AsyncSnapshot<Uint8List?> snapshot) {
            final Uint8List? data = snapshot.data;
            if (data == null) {
              return Container(
                color: context.softPrimary,
                child: const Icon(
                  Icons.movie_creation_outlined,
                  size: 18,
                  color: AppColors.primary,
                ),
              );
            }
            return Image.memory(
              data,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              filterQuality: FilterQuality.low,
            );
          },
        ),
      ),
    );
  }
}

class _CheckMark extends StatelessWidget {
  const _CheckMark({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 20,
      height: 20,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? AppColors.primary : Colors.transparent,
        border: Border.all(
          color: selected ? AppColors.primary : context.dividerColor,
          width: 1.4,
        ),
      ),
      child: selected
          ? const Icon(Icons.check_rounded, size: 13, color: Colors.white)
          : null,
    );
  }
}

class _StateView extends StatelessWidget {
  const _StateView({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              icon,
              size: 40,
              color: context.textSecondary.withValues(alpha: 0.55),
            ),
            const SizedBox(height: 14),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: context.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11.5,
                height: 1.6,
                color: context.textSecondary,
              ),
            ),
            if (actionLabel != null) ...<Widget>[
              const SizedBox(height: 16),
              OutlinedButton(onPressed: onAction, child: Text(actionLabel!)),
            ],
          ],
        ),
      ),
    );
  }
}
