// -------------------------------------------------------------------------
// 功能：图集
//
// 主要内容：
// - Chips 切换「漫画书架 / 本地相册」
// - 本地相册总览、相册内图片网格与全屏查看
// -------------------------------------------------------------------------

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:photo_manager/photo_manager.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/ui_kit.dart';
import '../../comics/presentation/comic_actions.dart';
import '../../comics/presentation/comic_shelf_view.dart';

/// 图集页：漫画与本地相册。
class GalleryPage extends ConsumerStatefulWidget {
  const GalleryPage({super.key});

  @override
  ConsumerState<GalleryPage> createState() => _GalleryPageState();
}

class _GalleryPageState extends ConsumerState<GalleryPage> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 8, 0),
          child: Row(
            children: <Widget>[
              _Chip(
                label: '漫画书架',
                selected: _tab == 0,
                onTap: () => setState(() => _tab = 0),
              ),
              const SizedBox(width: 8),
              _Chip(
                label: '本地相册',
                selected: _tab == 1,
                onTap: () => setState(() => _tab = 1),
              ),
              const Spacer(),
              if (_tab == 0)
                IconButton(
                  tooltip: '新建漫画册',
                  onPressed: () async {
                    final String? id = await promptCreateComic(context, ref);
                    if (id == null || !context.mounted) return;
                    context.push('/comics/$id/manage');
                  },
                  icon: const Icon(
                    Icons.add_rounded,
                    size: 22,
                    color: AppColors.primary,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: IndexedStack(
            index: _tab,
            children: <Widget>[
              const ComicShelfView(),
              DeviceGalleryView(active: _tab == 1),
            ],
          ),
        ),
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 13),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? context.softPrimary : context.cardColor,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected
                ? AppColors.primary.withValues(alpha: 0.18)
                : context.dividerColor,
            width: 0.8,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            color: selected ? AppColors.primary : context.textSecondary,
          ),
        ),
      ),
    );
  }
}

/// 本地相册浏览器。
class DeviceGalleryView extends StatefulWidget {
  const DeviceGalleryView({super.key, this.active = true});

  /// 只有切到「本地相册」时才申请权限，避免应用启动就弹系统框。
  final bool active;

  @override
  State<DeviceGalleryView> createState() => _DeviceGalleryViewState();
}

class _DeviceGalleryViewState extends State<DeviceGalleryView>
    with WidgetsBindingObserver {
  static const int _pageSize = 120;

  bool _loading = true;
  bool _denied = false;
  bool _limited = false;
  String? _error;
  bool _started = false;
  List<_AlbumEntry> _albums = <_AlbumEntry>[];
  AssetPathEntity? _album;
  List<AssetEntity> _assets = <AssetEntity>[];
  int _page = 0;
  bool _hasMore = true;
  bool _loadingMore = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.active) {
      _started = true;
      _loadAlbums();
    }
  }

  @override
  void didUpdateWidget(covariant DeviceGalleryView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !_started) {
      _started = true;
      _loadAlbums();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _limited) _loadAlbums();
  }

  Future<void> _loadAlbums() async {
    setState(() {
      _loading = true;
      _denied = false;
      _limited = false;
      _error = null;
      _album = null;
      _assets = <AssetEntity>[];
    });
    try {
      final PermissionState permission =
          await PhotoManager.requestPermissionExtend(
            requestOption: PermissionRequestOption(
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
      final List<AssetPathEntity> paths = await PhotoManager.getAssetPathList(
        type: RequestType.image,
        onlyAll: false,
      );
      final List<_AlbumEntry> albums = <_AlbumEntry>[];
      for (final AssetPathEntity path in paths) {
        final int count = await path.assetCountAsync;
        if (count <= 0) continue;
        final List<AssetEntity> covers = await path.getAssetListPaged(
          page: 0,
          size: 1,
        );
        albums.add(
          _AlbumEntry(
            path: path,
            name: path.name,
            count: count,
            cover: covers.isEmpty ? null : covers.first,
          ),
        );
      }
      albums.sort((_AlbumEntry a, _AlbumEntry b) {
        if (a.path.isAll) return -1;
        if (b.path.isAll) return 1;
        return b.count.compareTo(a.count);
      });
      if (!mounted) return;
      setState(() {
        _albums = albums;
        _limited = permission == PermissionState.limited;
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

  Future<void> _openAlbum(AssetPathEntity path) async {
    setState(() {
      _album = path;
      _assets = <AssetEntity>[];
      _page = 0;
      _hasMore = true;
      _loading = true;
      _loadingMore = false;
    });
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
      setState(() {
        _assets = <AssetEntity>[..._assets, ...batch];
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
        _error = '$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_started) {
      return const SizedBox.shrink();
    }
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
        icon: Icons.photo_library_outlined,
        title: '还没有获得图片权限',
        message: '授权后即可按相册浏览本机图片。',
        actionLabel: '去设置',
        onAction: () => PhotoManager.openSetting(),
      );
    }
    if (_album == null) return _buildAlbumGrid(context);
    return _buildPhotoGrid(context);
  }

  Widget _buildAlbumGrid(BuildContext context) {
    if (_albums.isEmpty) {
      return EmptyState(
        icon: Icons.photo_library_outlined,
        title: '还没有找到图片',
        message: _error ?? '当前设备没有可读取的图片相册。',
        actionLabel: '重新读取',
        onAction: _loadAlbums,
      );
    }
    return Column(
      children: <Widget>[
        if (_limited) _buildLimitedBanner(context),
        Expanded(
          child: GridView.builder(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              childAspectRatio: 0.86,
            ),
            itemCount: _albums.length,
            itemBuilder: (BuildContext context, int index) {
              final _AlbumEntry album = _albums[index];
              return GestureDetector(
                onTap: () => _openAlbum(album.path),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(14),
                        child: SizedBox.expand(
                          child: album.cover == null
                              ? ColoredBox(
                                  color: context.softPrimary,
                                  child: const Icon(
                                    Icons.photo_outlined,
                                    color: AppColors.primary,
                                  ),
                                )
                              : _AssetThumb(
                                  asset: album.cover!,
                                  size: const ThumbnailSize.square(420),
                                ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 7),
                    Text(
                      album.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: context.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${album.count} 张',
                      style: TextStyle(
                        fontSize: 10.5,
                        color: context.textSecondary,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildPhotoGrid(BuildContext context) {
    final AssetPathEntity album = _album!;
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 2, 12, 2),
          child: Row(
            children: <Widget>[
              IconButton(
                onPressed: () => setState(() {
                  _album = null;
                  _assets = <AssetEntity>[];
                }),
                icon: Icon(
                  Icons.arrow_back_ios_new_rounded,
                  size: 17,
                  color: context.textPrimary,
                ),
              ),
              Expanded(
                child: Text(
                  album.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: context.textPrimary,
                  ),
                ),
              ),
              Text(
                '${_assets.length} 张',
                style: TextStyle(fontSize: 10.5, color: context.textSecondary),
              ),
            ],
          ),
        ),
        Expanded(
          child: _assets.isEmpty && _loading
              ? const Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : NotificationListener<ScrollNotification>(
                  onNotification: (ScrollNotification notification) {
                    if (notification.metrics.extentAfter < 600) _loadMore();
                    return false;
                  },
                  child: GridView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 24),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisSpacing: 4,
                          crossAxisSpacing: 4,
                        ),
                    itemCount: _assets.length,
                    itemBuilder: (BuildContext context, int index) {
                      return GestureDetector(
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => _PhotoViewerPage(
                              assets: _assets,
                              initialIndex: index,
                            ),
                          ),
                        ),
                        child: _AssetThumb(
                          asset: _assets[index],
                          size: const ThumbnailSize.square(300),
                          radius: 6,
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
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      padding: const EdgeInsets.fromLTRB(12, 7, 6, 7),
      decoration: BoxDecoration(
        color: context.softPrimary,
        borderRadius: BorderRadius.circular(9),
      ),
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
              '当前仅能访问部分图片，可在系统设置中允许全部。',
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
              minimumSize: const Size(0, 30),
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            child: const Text('去设置', style: TextStyle(fontSize: 11)),
          ),
        ],
      ),
    );
  }
}

class _AlbumEntry {
  const _AlbumEntry({
    required this.path,
    required this.name,
    required this.count,
    this.cover,
  });

  final AssetPathEntity path;
  final String name;
  final int count;
  final AssetEntity? cover;
}

/// 按 asset id 缓存缩略图，滚动时不会重复解码。
class _AssetThumb extends StatefulWidget {
  const _AssetThumb({required this.asset, required this.size, this.radius = 0});

  final AssetEntity asset;
  final ThumbnailSize size;
  final double radius;

  @override
  State<_AssetThumb> createState() => _AssetThumbState();
}

class _AssetThumbState extends State<_AssetThumb> {
  late Future<Uint8List?> _future = _load();

  Future<Uint8List?> _load() => widget.asset.thumbnailDataWithSize(widget.size);

  @override
  void didUpdateWidget(covariant _AssetThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.asset.id != widget.asset.id) _future = _load();
  }

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.radius),
      child: FutureBuilder<Uint8List?>(
        future: _future,
        builder: (BuildContext context, AsyncSnapshot<Uint8List?> snapshot) {
          final Uint8List? data = snapshot.data;
          if (data == null) {
            return ColoredBox(color: context.softPrimary);
          }
          return Image.memory(
            data,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            filterQuality: FilterQuality.low,
          );
        },
      ),
    );
  }
}

/// 全屏看图。
class _PhotoViewerPage extends StatefulWidget {
  const _PhotoViewerPage({required this.assets, required this.initialIndex});

  final List<AssetEntity> assets;
  final int initialIndex;

  @override
  State<_PhotoViewerPage> createState() => _PhotoViewerPageState();
}

class _PhotoViewerPageState extends State<_PhotoViewerPage> {
  late final PageController _controller = PageController(
    initialPage: widget.initialIndex,
  );
  late int _index = widget.initialIndex;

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
                return FutureBuilder<File?>(
                  future: widget.assets[index].file,
                  builder:
                      (BuildContext context, AsyncSnapshot<File?> snapshot) {
                        final File? file = snapshot.data;
                        if (file == null) {
                          return const Center(
                            child: SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white54,
                              ),
                            ),
                          );
                        }
                        return InteractiveViewer(
                          maxScale: 4,
                          child: Center(
                            child: Image.file(
                              file,
                              fit: BoxFit.contain,
                              gaplessPlayback: true,
                            ),
                          ),
                        );
                      },
                );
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
                  size: 24,
                ),
              ),
            ),
            Positioned(
              top: 16,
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
