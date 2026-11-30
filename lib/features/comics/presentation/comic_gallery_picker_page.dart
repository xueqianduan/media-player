// -------------------------------------------------------------------------
// 功能：从相册选图（漫画导入）
//
// V2：相册总览 → 相册内选图。支持长按整本导入到指定话、3 列选图、
// 全选、预览、跨相册选择与部分授权提示。
// -------------------------------------------------------------------------

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:photo_manager/photo_manager.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/dialogs.dart';
import '../../../core/widgets/ui_kit.dart';

/// 长按整本导入时可选择的目标话。
class ComicGalleryChapterOption {
  const ComicGalleryChapterOption({
    required this.id,
    required this.name,
    required this.pageCount,
  });

  final String id;
  final String name;
  final int pageCount;
}

/// 相册选择结果。
class ComicGalleryPickResult {
  const ComicGalleryPickResult({
    required this.assets,
    this.chapterId,
    this.newChapterName,
    this.wholeAlbum = false,
  });

  final List<AssetEntity> assets;

  /// 长按整本导入时的目标话；为空表示当前话。
  final String? chapterId;

  /// 长按整本导入时新建的话名；为空表示不新建。
  final String? newChapterName;

  /// 是否跳过确认页（整本导入）。
  final bool wholeAlbum;
}

class ComicGalleryPickerPage extends StatefulWidget {
  const ComicGalleryPickerPage({
    super.key,
    required this.bookName,
    required this.currentChapterId,
    required this.currentChapterName,
    required this.chapters,
  });

  final String bookName;
  final String currentChapterId;
  final String currentChapterName;
  final List<ComicGalleryChapterOption> chapters;

  @override
  State<ComicGalleryPickerPage> createState() => _ComicGalleryPickerPageState();
}

class _AlbumEntry {
  const _AlbumEntry({
    required this.path,
    required this.name,
    required this.count,
  });

  final AssetPathEntity path;
  final String name;
  final int count;
}

enum _GalleryView { albums, images }

class _ChapterChoice {
  const _ChapterChoice({this.chapterId, this.createNew = false});

  final String? chapterId;
  final bool createNew;
}

class _ComicGalleryPickerPageState extends State<ComicGalleryPickerPage>
    with WidgetsBindingObserver {
  static const int _pageSize = 200;

  List<_AlbumEntry> _albums = <_AlbumEntry>[];
  AssetPathEntity? _album;
  List<AssetEntity> _assets = <AssetEntity>[];
  final Map<String, AssetEntity> _picked = <String, AssetEntity>{};
  final Map<String, int> _order = <String, int>{};
  final ScrollController _scrollController = ScrollController();

  _GalleryView _view = _GalleryView.albums;
  String? _pressedAlbumId;
  int _page = 0;
  bool _hasMore = true;
  bool _loading = true;
  bool _loadingMore = false;
  bool _denied = false;
  bool _limited = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scrollController.addListener(_maybeLoadMore);
    _loadAlbums();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scrollController
      ..removeListener(_maybeLoadMore)
      ..dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _limited) {
      _loadAlbums();
    }
  }

  void _maybeLoadMore() {
    if (_view != _GalleryView.images) return;
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.extentAfter < 600) _loadMore();
  }

  Future<void> _loadAlbums() async {
    setState(() {
      _loading = true;
      _denied = false;
      _error = null;
      _limited = false;
      _albums = <_AlbumEntry>[];
      _album = null;
      _assets = <AssetEntity>[];
      _view = _GalleryView.albums;
    });
    try {
      final PermissionState permission =
          await PhotoManager.requestPermissionExtend(
            requestOption: const PermissionRequestOption(
              androidPermission: AndroidPermission(
                type: RequestType.image,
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
      final List<AssetPathEntity> paths = await PhotoManager.getAssetPathList(
        type: RequestType.image,
        onlyAll: false,
      );
      final List<_AlbumEntry> albums = <_AlbumEntry>[];
      for (final AssetPathEntity path in paths) {
        final int count = await path.assetCountAsync;
        if (count <= 0) continue;
        albums.add(_AlbumEntry(path: path, name: path.name, count: count));
      }
      // 「所有图片」固定第一，其余保持系统顺序。
      albums.sort((_AlbumEntry a, _AlbumEntry b) {
        if (a.path.isAll) return -1;
        if (b.path.isAll) return 1;
        return 0;
      });
      if (!mounted) return;
      setState(() {
        _albums = albums;
        _limited = limited;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Future<void> _openAlbum(_AlbumEntry entry) async {
    setState(() {
      _view = _GalleryView.images;
      _album = entry.path;
      _assets = <AssetEntity>[];
      _page = 0;
      _hasMore = true;
      _loading = true;
      _loadingMore = false;
      _error = null;
    });
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
    await _loadMore();
  }

  void _backToAlbums() {
    setState(() {
      _view = _GalleryView.albums;
      _album = null;
      _assets = <AssetEntity>[];
      _loading = false;
      _loadingMore = false;
      _hasMore = true;
      _error = null;
    });
  }

  Future<void> _loadMore() async {
    final AssetPathEntity? album = _album;
    if (album == null || _loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      final List<AssetEntity> batch = await album.getAssetListPaged(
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

  int get _currentAlbumTotal {
    for (final _AlbumEntry entry in _albums) {
      if (entry.path.id == _album?.id) return entry.count;
    }
    return _assets.length;
  }

  bool get _allSelected {
    if (_assets.isEmpty) return false;
    return _assets.every((AssetEntity asset) => _picked.containsKey(asset.id));
  }

  void _toggle(AssetEntity asset) {
    setState(() {
      if (_picked.containsKey(asset.id)) {
        _picked.remove(asset.id);
        _order.remove(asset.id);
        final List<String> rest = _order.keys.toList();
        for (int i = 0; i < rest.length; i++) {
          _order[rest[i]] = i + 1;
        }
      } else {
        _picked[asset.id] = asset;
        _order[asset.id] = _picked.length;
      }
    });
  }

  List<AssetEntity> get _orderedSelection {
    final List<MapEntry<String, int>> entries = _order.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    return <AssetEntity>[
      for (final MapEntry<String, int> entry in entries)
        if (_picked[entry.key] != null) _picked[entry.key]!,
    ];
  }

  Future<void> _selectAll() async {
    if (_loading || _loadingMore) return;
    if (_allSelected) {
      setState(() {
        // 只取消当前相册的全选，保留其他相册里已选的图片。
        for (final AssetEntity asset in _assets) {
          _picked.remove(asset.id);
          _order.remove(asset.id);
        }
        final List<String> rest = _order.keys.toList();
        for (int i = 0; i < rest.length; i++) {
          _order[rest[i]] = i + 1;
        }
      });
      return;
    }
    while (_hasMore) {
      final int before = _assets.length;
      await _loadMore();
      if (!mounted) return;
      // 读图失败或没有新页时不要空转。
      if (_assets.length == before && _hasMore) break;
    }
    setState(() {
      for (final AssetEntity asset in _assets) {
        if (_picked.containsKey(asset.id)) continue;
        _picked[asset.id] = asset;
        _order[asset.id] = _picked.length;
      }
    });
  }

  void _clearSelection() {
    setState(() {
      _picked.clear();
      _order.clear();
    });
  }

  void _previewSelection() {
    final List<AssetEntity> assets = _orderedSelection;
    if (assets.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _SelectionPreviewPage(assets: assets),
      ),
    );
  }

  void _submitSelection() {
    final List<AssetEntity> assets = _orderedSelection;
    if (assets.isEmpty) return;
    Navigator.of(context).pop(
      ComicGalleryPickResult(
        assets: assets,
        chapterId: widget.currentChapterId,
      ),
    );
  }

  ComicGalleryChapterOption? _chapterOption(String? id) {
    for (final ComicGalleryChapterOption option in widget.chapters) {
      if (option.id == id) return option;
    }
    return null;
  }

  Future<void> _longPressAlbum(_AlbumEntry entry) async {
    if (_pressedAlbumId != null) return;
    setState(() => _pressedAlbumId = entry.path.id);
    final _ChapterChoice? choice = await _showChapterSheet(entry);
    if (!mounted) return;
    setState(() => _pressedAlbumId = null);
    if (choice == null) return;

    String? newName;
    if (choice.createNew) {
      final String? input = await showTextInputDialog(
        context,
        title: '新建一话',
        hintText: '例如：第 3 话',
      );
      if (!mounted) return;
      final String trimmed = input?.trim() ?? '';
      if (trimmed.isEmpty) return;
      newName = trimmed;
    }

    final List<AssetEntity>? assets = await _fetchWholeAlbum(entry);
    if (assets == null || assets.isEmpty || !mounted) return;
    Navigator.of(context).pop(
      ComicGalleryPickResult(
        assets: assets,
        chapterId: choice.chapterId,
        newChapterName: newName,
        wholeAlbum: true,
      ),
    );
  }

  Future<_ChapterChoice?> _showChapterSheet(_AlbumEntry entry) {
    String? selectedId = _chapterOption(widget.currentChapterId)?.id;
    if (selectedId == null && widget.chapters.isNotEmpty) {
      selectedId = widget.chapters.first.id;
    }
    return showModalBottomSheet<_ChapterChoice>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setSheet) {
            final ComicGalleryChapterOption? selected = _chapterOption(
              selectedId,
            );
            return SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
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
                    const SizedBox(height: 14),
                    Row(
                      children: <Widget>[
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: SizedBox(
                            width: 46,
                            height: 46,
                            child: _AlbumCover(path: entry.path, small: true),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                entry.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  color: context.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '整本共 ${entry.count} 张',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  color: context.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Text(
                      '导入到哪一话',
                      style: TextStyle(
                        fontSize: 11,
                        color: context.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 270),
                      child: ListView(
                        shrinkWrap: true,
                        children: <Widget>[
                          for (final ComicGalleryChapterOption option
                              in widget.chapters)
                            _buildChapterOption(
                              context,
                              option,
                              selectedId == option.id,
                              () => setSheet(() => selectedId = option.id),
                            ),
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(
                              Icons.add_circle_outline_rounded,
                              size: 20,
                              color: AppColors.primary,
                            ),
                            title: const Text(
                              '新建一话',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: AppColors.primary,
                              ),
                            ),
                            onTap: () => Navigator.of(
                              sheetContext,
                            ).pop(const _ChapterChoice(createNew: true)),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => Navigator.of(sheetContext).pop(),
                            child: const Text('取消'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: FilledButton(
                            onPressed: selected == null
                                ? null
                                : () => Navigator.of(
                                    sheetContext,
                                  ).pop(_ChapterChoice(chapterId: selected.id)),
                            child: Text(
                              selected == null
                                  ? '请选择一话'
                                  : '导入${selected.name}（${entry.count}）',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildChapterOption(
    BuildContext context,
    ComicGalleryChapterOption option,
    bool selected,
    VoidCallback onTap,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          decoration: BoxDecoration(
            color: selected ? context.softPrimary : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: selected ? AppColors.primary : context.dividerColor,
              width: selected ? 1.2 : 0.7,
            ),
          ),
          child: Row(
            children: <Widget>[
              Icon(
                selected
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_unchecked_rounded,
                size: 17,
                color: selected ? AppColors.primary : context.textSecondary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  option.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: selected ? AppColors.primary : context.textPrimary,
                  ),
                ),
              ),
              Text(
                '${option.pageCount} 页',
                style: TextStyle(fontSize: 10.5, color: context.textSecondary),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<List<AssetEntity>?> _fetchWholeAlbum(_AlbumEntry entry) async {
    final ValueNotifier<String> status = ValueNotifier<String>(
      '正在读取 0/${entry.count}',
    );
    final NavigatorState navigator = Navigator.of(context, rootNavigator: true);
    bool dialogOpen = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: <Widget>[
              const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: ValueListenableBuilder<String>(
                  valueListenable: status,
                  builder: (_, String value, _) => Text(value),
                ),
              ),
            ],
          ),
        ),
      ),
    ).whenComplete(() => dialogOpen = false);

    final List<AssetEntity> assets = <AssetEntity>[];
    try {
      int page = 0;
      while (true) {
        final List<AssetEntity> batch = await entry.path.getAssetListPaged(
          page: page,
          size: _pageSize,
        );
        assets.addAll(batch);
        status.value = '正在读取 ${assets.length}/${entry.count}';
        if (batch.length < _pageSize) break;
        page += 1;
      }
    } on Object catch (error) {
      if (mounted) showToast(context, '读取整本相册失败：$error');
      return null;
    } finally {
      if (dialogOpen) navigator.pop();
      status.dispose();
    }
    return assets;
  }

  @override
  Widget build(BuildContext context) {
    final int count = _picked.length;
    final bool inAlbum = _view == _GalleryView.images;
    return Scaffold(
      backgroundColor: context.appBackground,
      appBar: AppBar(
        backgroundColor: context.appBackground,
        elevation: 0,
        centerTitle: true,
        leading: IconButton(
          onPressed: inAlbum
              ? _backToAlbums
              : () => Navigator.of(context).pop(),
          icon: Icon(
            Icons.arrow_back_ios_new_rounded,
            size: 18,
            color: context.textPrimary,
          ),
        ),
        title: inAlbum
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    _album?.name ?? '相册',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 15),
                  ),
                  Text(
                    '$_currentAlbumTotal 张',
                    style: TextStyle(
                      fontSize: 10,
                      color: context.textSecondary,
                    ),
                  ),
                ],
              )
            : const Text('从相册选图', style: TextStyle(fontSize: 16)),
        actions: <Widget>[
          if (inAlbum)
            TextButton(
              onPressed: _assets.isEmpty ? null : _selectAll,
              child: Text(_allSelected ? '取消全选' : '全选'),
            )
          else
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Center(
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 96),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.primary,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    widget.currentChapterName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
      body: _buildBody(context, count),
    );
  }

  Widget _buildBody(BuildContext context, int count) {
    if (_loading && _view == _GalleryView.albums) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (_denied) {
      return EmptyState(
        icon: Icons.lock_outline_rounded,
        title: '需要图片访问权限',
        message: '用于读取本机图片，不会上传到任何服务器。',
        actionLabel: '允许访问',
        onAction: _loadAlbums,
      );
    }
    if (_error != null && _view == _GalleryView.albums) {
      return EmptyState(
        icon: Icons.error_outline_rounded,
        title: '读取相册失败',
        message: _error!,
        actionLabel: '重试',
        onAction: _loadAlbums,
      );
    }

    final bool showBar = _view == _GalleryView.images || _picked.isNotEmpty;
    return Column(
      children: <Widget>[
        if (_limited) _buildLimitedBanner(context),
        if (_view == _GalleryView.albums)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
            child: Text(
              '点击进相册选图 · 长按整本导入',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 10.5, color: context.textSecondary),
            ),
          ),
        Expanded(
          child: _view == _GalleryView.albums
              ? _buildAlbumGrid(context)
              : _buildImageGrid(context),
        ),
        if (_loadingMore && _view == _GalleryView.images)
          const LinearProgressIndicator(minHeight: 2),
        if (showBar) _buildSelectionBar(count),
      ],
    );
  }

  Widget _buildAlbumGrid(BuildContext context) {
    if (_albums.isEmpty) {
      return const EmptyState(
        icon: Icons.photo_library_outlined,
        title: '相册里还没有图片',
        message: '请先在系统相册里添加图片。',
      );
    }
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 14,
        crossAxisSpacing: 12,
        childAspectRatio: 1.05,
      ),
      itemCount: _albums.length,
      itemBuilder: (BuildContext context, int index) {
        final _AlbumEntry entry = _albums[index];
        final bool pressed = _pressedAlbumId == entry.path.id;
        final bool dim =
            _pressedAlbumId != null && _pressedAlbumId != entry.path.id;
        return Opacity(
          opacity: dim ? 0.55 : 1,
          child: Container(
            decoration: BoxDecoration(
              color: context.cardColor,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: pressed ? AppColors.primary : context.dividerColor,
                width: pressed ? 2 : 0.8,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => _openAlbum(entry),
              onLongPress: () => _longPressAlbum(entry),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        _AlbumCover(path: entry.path),
                        if (pressed)
                          Positioned(
                            top: 6,
                            right: 6,
                            child: Container(
                              width: 22,
                              height: 22,
                              decoration: const BoxDecoration(
                                color: AppColors.primary,
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.check_rounded,
                                size: 15,
                                color: Colors.white,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            entry.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: context.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '${entry.count} 张',
                          style: TextStyle(
                            fontSize: 10,
                            color: context.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildImageGrid(BuildContext context) {
    if (_loading) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (_error != null) {
      return EmptyState(
        icon: Icons.error_outline_rounded,
        title: '读取图片失败',
        message: _error!,
        actionLabel: '重试',
        onAction: () => _openAlbum(
          _AlbumEntry(
            path: _album!,
            name: _album!.name,
            count: _currentAlbumTotal,
          ),
        ),
      );
    }
    if (_assets.isEmpty) {
      return const EmptyState(
        icon: Icons.image_not_supported_outlined,
        title: '这个相册里还没有图片',
        message: '返回相册总览可以选择其他相册。',
      );
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (ScrollNotification notification) {
        if (notification.metrics.extentAfter < 600) _loadMore();
        return false;
      },
      child: GridView.builder(
        controller: _scrollController,
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisSpacing: 4,
          crossAxisSpacing: 4,
          childAspectRatio: 0.78,
        ),
        itemCount: _assets.length,
        itemBuilder: (BuildContext context, int index) {
          final AssetEntity asset = _assets[index];
          final int? order = _order[asset.id];
          return GestureDetector(
            onTap: () => _toggle(asset),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(5),
                border: Border.all(
                  color: order == null ? Colors.transparent : AppColors.primary,
                  width: 2,
                ),
              ),
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: _AssetThumb(asset: asset),
                  ),
                  if (order != null)
                    Positioned(
                      top: 4,
                      right: 4,
                      child: Container(
                        width: 20,
                        height: 20,
                        alignment: Alignment.center,
                        decoration: const BoxDecoration(
                          color: AppColors.primary,
                          shape: BoxShape.circle,
                        ),
                        child: Text(
                          '$order',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildSelectionBar(int count) {
    return Container(
      decoration: BoxDecoration(
        color: context.cardColor,
        border: Border(
          top: BorderSide(color: context.dividerColor, width: 0.8),
        ),
      ),
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.only(bottom: 6),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 12, 6),
          child: Row(
            children: <Widget>[
              TextButton(
                onPressed: count == 0 ? null : _previewSelection,
                child: const Text('预览', style: TextStyle(fontSize: 12)),
              ),
              TextButton(
                onPressed: count == 0 ? null : _clearSelection,
                child: const Text('清空', style: TextStyle(fontSize: 12)),
              ),
              const Spacer(),
              FilledButton(
                onPressed: count == 0 ? null : _submitSelection,
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  shape: const StadiumBorder(),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 11,
                  ),
                ),
                child: Text(
                  '下一步（$count）',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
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
              '当前仅能访问部分图片，可去设置允许全部。',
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
}

class _AlbumCover extends StatefulWidget {
  const _AlbumCover({required this.path, this.small = false});

  final AssetPathEntity path;
  final bool small;

  @override
  State<_AlbumCover> createState() => _AlbumCoverState();
}

class _AlbumCoverState extends State<_AlbumCover> {
  late final Future<Uint8List?> _future = _load();

  Future<Uint8List?> _load() async {
    try {
      final List<AssetEntity> assets = await widget.path.getAssetListPaged(
        page: 0,
        size: 1,
      );
      if (assets.isEmpty) return null;
      return await assets.first.thumbnailDataWithSize(
        widget.small
            ? const ThumbnailSize.square(160)
            : const ThumbnailSize.square(480),
      );
    } on Object {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: _future,
      builder: (BuildContext context, AsyncSnapshot<Uint8List?> snapshot) {
        final Uint8List? data = snapshot.data;
        if (data == null) {
          return ColoredBox(
            color: context.softPrimary,
            child: const Center(
              child: Icon(
                Icons.photo_library_outlined,
                size: 24,
                color: AppColors.primary,
              ),
            ),
          );
        }
        return Image.memory(data, fit: BoxFit.cover);
      },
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
    return widget.asset.thumbnailDataWithSize(const ThumbnailSize.square(320));
  }

  @override
  void didUpdateWidget(covariant _AssetThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 列表复用 cell 时才重新取图；单纯选中重建沿用同一个 Future，避免闪烁。
    if (oldWidget.asset.id != widget.asset.id) {
      _future = _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: _future,
      builder: (BuildContext context, AsyncSnapshot<Uint8List?> snapshot) {
        final Uint8List? data = snapshot.data;
        if (data == null) {
          return ColoredBox(
            color: context.softPrimary,
            child: const Center(
              child: Icon(
                Icons.image_outlined,
                size: 20,
                color: AppColors.primary,
              ),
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
    );
  }
}

class _SelectionPreviewPage extends StatefulWidget {
  const _SelectionPreviewPage({required this.assets});

  final List<AssetEntity> assets;

  @override
  State<_SelectionPreviewPage> createState() => _SelectionPreviewPageState();
}

class _SelectionPreviewPageState extends State<_SelectionPreviewPage> {
  final PageController _controller = PageController();
  int _index = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          children: <Widget>[
            PageView.builder(
              controller: _controller,
              itemCount: widget.assets.length,
              onPageChanged: (int index) => setState(() => _index = index),
              itemBuilder: (BuildContext context, int index) {
                return _PreviewImage(asset: widget.assets[index]);
              },
            ),
            Positioned(
              top: 4,
              left: 4,
              child: IconButton(
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(
                  Icons.close_rounded,
                  color: Colors.white,
                  size: 22,
                ),
              ),
            ),
            Positioned(
              top: 12,
              right: 16,
              child: Text(
                '${_index + 1} / ${widget.assets.length}',
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PreviewImage extends StatefulWidget {
  const _PreviewImage({required this.asset});

  final AssetEntity asset;

  @override
  State<_PreviewImage> createState() => _PreviewImageState();
}

class _PreviewImageState extends State<_PreviewImage> {
  late Future<Uint8List?> _future = _load();

  Future<Uint8List?> _load() {
    return widget.asset.thumbnailDataWithSize(const ThumbnailSize(1080, 1600));
  }

  @override
  void didUpdateWidget(covariant _PreviewImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.asset.id != widget.asset.id) _future = _load();
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: FutureBuilder<Uint8List?>(
        future: _future,
        builder: (BuildContext context, AsyncSnapshot<Uint8List?> snapshot) {
          final Uint8List? data = snapshot.data;
          if (data == null) {
            return const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white54,
              ),
            );
          }
          return Image.memory(
            data,
            fit: BoxFit.contain,
            gaplessPlayback: true,
            filterQuality: FilterQuality.low,
          );
        },
      ),
    );
  }
}
