// -------------------------------------------------------------------------
// 功能：漫画图片导入与本地存储
//
// 导入时把图片复制到应用私有目录：源图保持不动，阅读时不再依赖原目录授权。
// -------------------------------------------------------------------------

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../domain/comic_models.dart';

/// 一批待导入的图片（相册资源或临时复制的文件）。
class ComicImportFile {
  const ComicImportFile({
    required this.path,
    required this.name,
    this.size = 0,
    this.width = 0,
    this.height = 0,
    this.sourceKey = '',
  });

  final String path;
  final String name;
  final int size;
  final int width;
  final int height;

  /// 相册资源 id 或文档 URI，导入后用于同一话内去重。
  final String sourceKey;

  ComicImportFile copyWith({String? name}) => ComicImportFile(
    path: path,
    name: name ?? this.name,
    size: size,
    width: width,
    height: height,
    sourceKey: sourceKey,
  );
}

class ComicStorage {
  ComicStorage();

  static const Uuid _uuid = Uuid();

  Future<Directory> _root() async {
    final Directory support = await getApplicationSupportDirectory();
    final Directory root = Directory('${support.path}/comics');
    if (!await root.exists()) await root.create(recursive: true);
    return root;
  }

  /// 文件夹导入的临时目录：确认后才移动到正式目录，取消时整体清理。
  Future<Directory> createStagingDirectory() async {
    final Directory root = await _root();
    final Directory staging = Directory('${root.path}/_staging/${_uuid.v4()}');
    await staging.create(recursive: true);
    return staging;
  }

  String bookDirectoryPath(Directory root, String bookId) =>
      '${root.path}/$bookId';

  /// 把一批图片复制到指定漫画册/章节，返回带尺寸的页面记录。
  Future<List<ComicPage>> importFiles({
    required String bookId,
    required String chapterId,
    required List<ComicImportFile> files,
  }) async {
    if (files.isEmpty) return const <ComicPage>[];
    final Directory root = await _root();
    final Directory target = Directory('${root.path}/$bookId/$chapterId');
    if (!await target.exists()) await target.create(recursive: true);

    final List<ComicPage> pages = <ComicPage>[];
    final List<File> created = <File>[];
    try {
      for (final ComicImportFile file in files) {
        final String extension = _extensionOf(file.name);
        final String id = _uuid.v4();
        final File source = File(file.path);
        if (!await source.exists()) continue;
        final File dest = File('${target.path}/$id$extension');
        await source.copy(dest.path);
        created.add(dest);
        final int size = await dest.length();
        final _ImageSize dimensions = file.width > 0 && file.height > 0
            ? _ImageSize(file.width, file.height)
            : await _readImageSize(dest);
        pages.add(
          ComicPage(
            id: id,
            name: file.name,
            path: dest.path,
            width: dimensions.width,
            height: dimensions.height,
            size: size > 0 ? size : file.size,
            sourceKey: file.sourceKey,
          ),
        );
      }
    } on Object {
      // 中途失败时清理这一批已复制的副本，原图不受影响。
      for (final File file in created) {
        try {
          if (await file.exists()) await file.delete();
        } on Object {
          // 清理失败不覆盖原始错误。
        }
      }
      rethrow;
    }
    return pages;
  }

  Future<void> deleteBookFiles(String bookId) async {
    final Directory root = await _root();
    final Directory dir = Directory('${root.path}/$bookId');
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  Future<void> deleteChapterFiles({
    required String bookId,
    required String chapterId,
  }) async {
    final Directory root = await _root();
    final Directory dir = Directory('${root.path}/$bookId/$chapterId');
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  Future<void> deletePageFile(String path) async {
    final File file = File(path);
    if (await file.exists()) await file.delete();
  }

  Future<void> deleteStagingDirectory(String path) async {
    final Directory dir = Directory(path);
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  /// 只读图片头解析宽高，避免整图解码。
  static Future<_ImageSize> _readImageSize(File file) async {
    Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } on Object {
      return const _ImageSize(0, 0);
    }
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      return _ImageSize(descriptor.width, descriptor.height);
    } on Object {
      return const _ImageSize(0, 0);
    } finally {
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  static String _extensionOf(String name) {
    final int index = name.lastIndexOf('.');
    if (index < 0 || index == name.length - 1) return '.jpg';
    final String value = name.substring(index).toLowerCase();
    if (value.length > 6) return '.jpg';
    return value;
  }
}

class _ImageSize {
  const _ImageSize(this.width, this.height);

  final int width;
  final int height;
}
