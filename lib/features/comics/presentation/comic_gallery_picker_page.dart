// -------------------------------------------------------------------------
// 功能：从相册选图（漫画导入）
//
// 支持切换系统相册、滚动分页加载全部图片，并提示「部分照片」授权。
// -------------------------------------------------------------------------

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:photo_manager/photo_manager.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/ui_kit.dart';

class ComicGalleryPickerPage extends StatefulWidget {
  const ComicGalleryPickerPage({super.key});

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

class _ComicGalleryPickerPageState extends State<ComicGalleryPickerPage>
    with WidgetsBindingObserver {
  static const int _pageSize = 200;

  List<_AlbumEntry> _albums = <_AlbumEntry>[];
  AssetPathEntity? _album;
  List<AssetEntity> _assets = <AssetEntity>[];
  final Map<String, AssetEntity> _picked = <String, AssetEntity>{};
  final Map<String, int> _order = <String, int>{};
  final ScrollController _scrollController = ScrollController();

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
    _load();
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
    // 从系统设置改完权限回来时重新读取，已选图片保留。
    if (state == AppLifecycleState.resumed && _limited) {
      _load(preferredAlbumId: _album?.id);
    }
  }

  void _maybeLoadMore() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.extentAfter < 600) {
      _loadMore();
    }
  }

  Future<void> _load({String? preferredAlbumId}) async {
    setState(() {
      _loading = true;
      _denied = false;
      _error = null;
      _limited = false;
      _albums = <_AlbumEntry>[];
      _album = null;
      _assets = <AssetEntity>[];
      _page = 0;
      _hasMore = true;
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
      // 「所有图片」固定排第一，其余保持系统顺序。
      albums.sort((_AlbumEntry a, _AlbumEntry b) {
        if (a.path.isAll) return -1;
        if (b.path.isAll) return 1;
        return 0;
      });
      if (!mounted) return;
      setState(() {
        _limited = limited;
        _albums = albums;
      });
      if (albums.isEmpty) {
        setState(() => _loading = false);
        return;
      }
      AssetPathEntity target = albums.first.path;
      for (final _AlbumEntry entry in albums) {
        if (preferredAlbumId != null && entry.path.id == preferredAlbumId) {
          target = entry.path;
          break;
        }
        if (preferredAlbumId == null && entry.path.isAll) {
          target = entry.path;
          break;
        }
      }
      await _loadAlbum(target);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Future<void> _loadAlbum(AssetPathEntity path) async {
    setState(() {
      _album = path;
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
                      final _AlbumEntry entry = _albums[index];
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
                          '${entry.count} 张',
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
      await _loadAlbum(result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final int count = _picked.length;
    return Scaffold(
      backgroundColor: context.appBackground,
      appBar: AppBar(
        backgroundColor: context.appBackground,
        elevation: 0,
        titleSpacing: 0,
        title: InkWell(
          onTap: _showAlbumSheet,
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Flexible(
                  child: Text(
                    _album?.name ?? '相册',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const Icon(Icons.arrow_drop_down_rounded, size: 22),
              ],
            ),
          ),
        ),
        actions: <Widget>[
          IconButton(
            tooltip: '刷新',
            onPressed: () => _load(preferredAlbumId: _album?.id),
            icon: const Icon(Icons.refresh_rounded, size: 20),
          ),
          TextButton(
            onPressed: count == 0
                ? null
                : () => Navigator.of(context).pop(_orderedSelection),
            child: Text(count == 0 ? '完成' : '完成（$count）'),
          ),
        ],
      ),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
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
      return EmptyState(
        icon: Icons.lock_outline_rounded,
        title: '需要图片访问权限',
        message: '用于读取本机图片，不会上传到任何服务器。',
        actionLabel: '允许访问',
        onAction: _load,
      );
    }
    if (_error != null) {
      return EmptyState(
        icon: Icons.error_outline_rounded,
        title: '读取图片失败',
        message: _error!,
        actionLabel: '重试',
        onAction: () => _load(preferredAlbumId: _album?.id),
      );
    }
    return Column(
      children: <Widget>[
        if (_limited) _buildLimitedBanner(context),
        Expanded(
          child: _assets.isEmpty
              ? const EmptyState(
                  icon: Icons.image_not_supported_outlined,
                  title: '这个相册里还没有图片',
                  message: '可以点左上角切换其他相册。',
                )
              : NotificationListener<ScrollNotification>(
                  onNotification: (ScrollNotification notification) {
                    if (notification.metrics.extentAfter < 600) {
                      _loadMore();
                    }
                    return false;
                  },
                  child: GridView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisSpacing: 6,
                          crossAxisSpacing: 6,
                        ),
                    itemCount: _assets.length,
                    itemBuilder: (BuildContext context, int index) {
                      final AssetEntity asset = _assets[index];
                      final int? order = _order[asset.id];
                      return GestureDetector(
                        onTap: () => _toggle(asset),
                        child: Stack(
                          fit: StackFit.expand,
                          children: <Widget>[
                            ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: _AssetThumb(asset: asset),
                            ),
                            if (order != null)
                              Container(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: AppColors.primary,
                                    width: 2,
                                  ),
                                  color: Colors.black.withValues(alpha: 0.18),
                                ),
                                alignment: Alignment.topRight,
                                padding: const EdgeInsets.all(5),
                                child: Container(
                                  width: 22,
                                  height: 22,
                                  alignment: Alignment.center,
                                  decoration: const BoxDecoration(
                                    color: AppColors.primary,
                                    shape: BoxShape.circle,
                                  ),
                                  child: Text(
                                    '$order',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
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
              '当前仅能访问部分图片，可切换其他相册或去设置允许全部。',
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

class _AssetThumb extends StatelessWidget {
  const _AssetThumb({required this.asset});

  final AssetEntity asset;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: asset.thumbnailDataWithSize(const ThumbnailSize.square(320)),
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
        return Image.memory(data, fit: BoxFit.cover);
      },
    );
  }
}
