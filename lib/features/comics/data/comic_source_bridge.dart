// -------------------------------------------------------------------------
// 功能：漫画来源桥接（Android）
//
// - 选择图片文件夹并列出其中的直属图片
// - 把选中的文档流式复制到应用私有目录
// -------------------------------------------------------------------------

import 'package:flutter/services.dart';

/// 文件夹里的一张图片。
class ComicDirectoryImage {
  const ComicDirectoryImage({
    required this.uri,
    required this.name,
    required this.size,
  });

  final String uri;
  final String name;
  final int size;
}

/// 一次文件夹选择的结果。
class ComicDirectoryResult {
  const ComicDirectoryResult({required this.name, required this.images});

  final String name;
  final List<ComicDirectoryImage> images;
}

class ComicSourceBridge {
  const ComicSourceBridge();

  static const MethodChannel _channel = MethodChannel('lumiplayer/comics');

  /// 选择目录并返回直属图片；用户取消时返回 null。
  Future<ComicDirectoryResult?> pickDirectory() async {
    final Map<Object?, Object?>? data = await _channel
        .invokeMethod<Map<Object?, Object?>>('pickDirectory');
    if (data == null) return null;
    final List<ComicDirectoryImage> images = <ComicDirectoryImage>[];
    final Object? rows = data['images'];
    if (rows is List) {
      for (final Object? row in rows) {
        if (row is! Map) continue;
        final String uri = '${row['uri'] ?? ''}';
        final String name = '${row['name'] ?? ''}';
        if (uri.isEmpty || name.isEmpty) continue;
        images.add(
          ComicDirectoryImage(
            uri: uri,
            name: name,
            size: (row['size'] as num?)?.toInt() ?? 0,
          ),
        );
      }
    }
    return ComicDirectoryResult(
      name: '${data['name'] ?? '所选文件夹'}',
      images: images,
    );
  }

  /// 把文档 URI 复制到本地路径，返回实际字节数。
  Future<int> copyDocument({
    required String uri,
    required String destPath,
  }) async {
    final int? size = await _channel.invokeMethod<int>('copyDocument', {
      'uri': uri,
      'destPath': destPath,
    });
    return size ?? 0;
  }
}
