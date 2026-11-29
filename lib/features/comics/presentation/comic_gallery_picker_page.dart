// -------------------------------------------------------------------------
// 功能：从相册选图（漫画导入）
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

class _ComicGalleryPickerPageState extends State<ComicGalleryPickerPage> {
  List<AssetEntity> _assets = <AssetEntity>[];
  final Map<String, int> _selected = <String, int>{};
  bool _loading = true;
  bool _denied = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _denied = false;
      _error = null;
    });
    try {
      final PermissionState permission =
          await PhotoManager.requestPermissionExtend();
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
        onlyAll: true,
      );
      final List<AssetEntity> assets = paths.isEmpty
          ? <AssetEntity>[]
          : await paths.first.getAssetListPaged(page: 0, size: 300);
      if (!mounted) return;
      setState(() {
        _assets = assets;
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

  void _toggle(AssetEntity asset) {
    setState(() {
      if (_selected.containsKey(asset.id)) {
        _selected.remove(asset.id);
        final List<String> rest = _selected.keys.toList();
        for (int i = 0; i < rest.length; i++) {
          _selected[rest[i]] = i + 1;
        }
      } else {
        _selected[asset.id] = _selected.length + 1;
      }
    });
  }

  List<AssetEntity> get _orderedSelection {
    final List<MapEntry<String, int>> entries = _selected.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    final Map<String, AssetEntity> byId = <String, AssetEntity>{
      for (final AssetEntity asset in _assets) asset.id: asset,
    };
    return <AssetEntity>[
      for (final MapEntry<String, int> entry in entries)
        if (byId[entry.key] != null) byId[entry.key]!,
    ];
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.appBackground,
      appBar: AppBar(
        backgroundColor: context.appBackground,
        elevation: 0,
        title: const Text('从相册选图'),
        actions: <Widget>[
          TextButton(
            onPressed: _selected.isEmpty
                ? null
                : () => Navigator.of(context).pop(_orderedSelection),
            child: Text(_selected.isEmpty ? '完成' : '完成（${_selected.length}）'),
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
        onAction: _load,
      );
    }
    if (_assets.isEmpty) {
      return const EmptyState(
        icon: Icons.image_not_supported_outlined,
        title: '相册里还没有图片',
        message: '可以改用「从文件夹选择图片」导入。',
      );
    }
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: 6,
        crossAxisSpacing: 6,
      ),
      itemCount: _assets.length,
      itemBuilder: (BuildContext context, int index) {
        final AssetEntity asset = _assets[index];
        final int? order = _selected[asset.id];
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
                    border: Border.all(color: AppColors.primary, width: 2),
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
