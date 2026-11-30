// -------------------------------------------------------------------------
// 功能：漫画导入与建册动作
//
// 相册：应用内多选 → 确认页调序 → 复制进漫画目录
// 文件夹：系统目录选择 → 暂存复制 → 确认页调序 → 归入当前话
// -------------------------------------------------------------------------

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photo_manager/photo_manager.dart';

import '../../../core/widgets/dialogs.dart';
import '../../../core/widgets/ui_kit.dart';
import '../application/comics_controller.dart';
import '../data/comic_source_bridge.dart';
import '../data/comic_storage.dart';
import '../domain/comic_models.dart';
import 'comic_gallery_picker_page.dart';
import 'comic_import_confirm_page.dart';

final Provider<ComicSourceBridge> comicSourceBridgeProvider =
    Provider<ComicSourceBridge>((Ref ref) => const ComicSourceBridge());

enum _ImportSource { gallery, directory }

class _PickedBatch {
  const _PickedBatch({
    required this.files,
    this.stagingPath,
    this.chapterId,
    this.newChapterName,
    this.skipConfirm = false,
  });

  final List<ComicImportFile> files;
  final String? stagingPath;

  /// 长按整本导入指定的目标话；为空表示当前话。
  final String? chapterId;

  /// 长按整本导入时新建的话名。
  final String? newChapterName;

  /// 整本导入跳过确认页。
  final bool skipConfirm;
}

/// 新建漫画册并返回 id。
Future<String?> promptCreateComic(BuildContext context, WidgetRef ref) async {
  final String? name = await showTextInputDialog(
    context,
    title: '新建漫画册',
    hintText: '例如：星空漫画',
  );
  if (name == null || name.trim().isEmpty) return null;
  return ref.read(comicsControllerProvider.notifier).createBook(name.trim());
}

/// 添加一话并返回 id。
Future<String?> promptAddChapter(
  BuildContext context,
  WidgetRef ref,
  String bookId, {
  int? suggestedIndex,
}) async {
  final ComicBook? book = ref
      .read(comicsControllerProvider.notifier)
      .bookById(bookId);
  if (book == null) return null;
  final int number = suggestedIndex ?? book.chapters.length + 1;
  final String? name = await showTextInputDialog(
    context,
    title: '添加一话',
    initialValue: '第 $number 话',
    hintText: '例如：第 1 话',
  );
  if (name == null || name.trim().isEmpty) return null;
  return ref
      .read(comicsControllerProvider.notifier)
      .addChapter(bookId, name.trim());
}

/// 给指定话导入图片，返回新增页数。
Future<int> importImagesIntoChapter(
  BuildContext context,
  WidgetRef ref, {
  required String bookId,
  required String chapterId,
  required String chapterName,
}) async {
  if (!context.mounted) return 0;
  final _ImportSource? source = await showModalBottomSheet<_ImportSource>(
    context: context,
    builder: (BuildContext sheetContext) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const SheetHeader(title: '添加图片', subtitle: '原图保留在原来的位置'),
          SheetActionTile(
            icon: Icons.photo_library_outlined,
            label: '从相册选图',
            onTap: () => Navigator.of(sheetContext).pop(_ImportSource.gallery),
          ),
          SheetActionTile(
            icon: Icons.folder_open_rounded,
            label: '从文件夹选择图片',
            onTap: () =>
                Navigator.of(sheetContext).pop(_ImportSource.directory),
          ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
  if (source == null || !context.mounted) return 0;

  _PickedBatch? batch;
  if (source == _ImportSource.gallery) {
    final ComicGalleryPickResult? result = await _pickFromGallery(
      context,
      ref,
      bookId: bookId,
      chapterId: chapterId,
      chapterName: chapterName,
    );
    if (result == null || result.assets.isEmpty || !context.mounted) return 0;
    final List<ComicImportFile> files = await _filesFromAssets(
      context,
      result.assets,
    );
    if (files.isEmpty) return 0;
    batch = _PickedBatch(
      files: files,
      chapterId: result.chapterId,
      newChapterName: result.newChapterName,
      skipConfirm: result.wholeAlbum,
    );
  } else {
    batch = await _pickFromDirectory(context, ref);
  }
  if (batch == null || batch.files.isEmpty) return 0;
  final _PickedBatch picked = batch;
  if (!context.mounted) return 0;

  // 目标话：默认当前话；长按整本导入可指定其他话或新建。
  String targetChapterId = chapterId;
  String targetChapterName = chapterName;
  if (picked.newChapterName != null) {
    targetChapterName = picked.newChapterName!;
  } else if (picked.chapterId != null && picked.chapterId != chapterId) {
    targetChapterId = picked.chapterId!;
    final ComicBook? book = ref
        .read(comicsControllerProvider.notifier)
        .bookById(bookId);
    targetChapterName = book?.chapterById(targetChapterId)?.name ?? '所选话';
  }

  List<ComicImportFile>? ordered;
  if (!picked.skipConfirm) {
    ordered = await Navigator.of(context).push<List<ComicImportFile>>(
      MaterialPageRoute<List<ComicImportFile>>(
        builder: (_) => ComicImportConfirmPage(
          files: picked.files,
          title: targetChapterName,
        ),
      ),
    );
    if (ordered == null || ordered.isEmpty) {
      await _cleanStaging(ref, picked.stagingPath);
      return 0;
    }
    if (!context.mounted) {
      await _cleanStaging(ref, picked.stagingPath);
      return 0;
    }
  }
  final List<ComicImportFile> filesToImport = ordered ?? picked.files;
  if (filesToImport.isEmpty) return 0;

  try {
    if (picked.newChapterName != null) {
      final String? created = ref
          .read(comicsControllerProvider.notifier)
          .addChapter(bookId, picked.newChapterName!);
      if (created == null) {
        if (context.mounted) showToast(context, '新建一话失败');
        return 0;
      }
      targetChapterId = created;
    }
    final List<ComicPage> pages = await _withProgress<List<ComicPage>>(
      context,
      '正在导入 ${filesToImport.length} 张图片…',
      () => ref
          .read(comicStorageProvider)
          .importFiles(
            bookId: bookId,
            chapterId: targetChapterId,
            files: filesToImport,
          ),
    );
    if (pages.isEmpty) {
      if (context.mounted) showToast(context, '没有导入成功的图片');
      return 0;
    }
    final int added = ref
        .read(comicsControllerProvider.notifier)
        .addPages(bookId, targetChapterId, pages);
    if (context.mounted) {
      final bool otherChapter = targetChapterId != chapterId;
      showToast(
        context,
        added > 0
            ? (otherChapter
                  ? '已加入「$targetChapterName」$added 页'
                  : '已加入 $added 页')
            : '这些图片已经在「$targetChapterName」中',
      );
    }
    return added;
  } on Object catch (error) {
    if (context.mounted) showToast(context, '导入失败：$error');
    return 0;
  } finally {
    await _cleanStaging(ref, picked.stagingPath);
  }
}

Future<void> _cleanStaging(WidgetRef ref, String? path) async {
  if (path == null) return;
  await ref.read(comicStorageProvider).deleteStagingDirectory(path);
}

Future<ComicGalleryPickResult?> _pickFromGallery(
  BuildContext context,
  WidgetRef ref, {
  required String bookId,
  required String chapterId,
  required String chapterName,
}) async {
  final ComicBook? book = ref
      .read(comicsControllerProvider.notifier)
      .bookById(bookId);
  if (book == null) return null;
  final List<ComicGalleryChapterOption> chapters = <ComicGalleryChapterOption>[
    for (final ComicChapter chapter in book.chapters)
      ComicGalleryChapterOption(
        id: chapter.id,
        name: chapter.name,
        pageCount: chapter.pages.length,
      ),
  ];
  return Navigator.of(context).push<ComicGalleryPickResult>(
    MaterialPageRoute<ComicGalleryPickResult>(
      builder: (_) => ComicGalleryPickerPage(
        bookName: book.name,
        currentChapterId: chapterId,
        currentChapterName: chapterName,
        chapters: chapters,
      ),
    ),
  );
}

Future<List<ComicImportFile>> _filesFromAssets(
  BuildContext context,
  List<AssetEntity> assets,
) async {
  final List<ComicImportFile> files = <ComicImportFile>[];
  int failed = 0;
  for (final AssetEntity asset in assets) {
    try {
      final File? file = await asset.file;
      if (file == null || !await file.exists()) {
        failed += 1;
        continue;
      }
      files.add(
        ComicImportFile(
          path: file.path,
          name: asset.title ?? '未命名图片',
          size: await file.length(),
          sourceKey: asset.id,
        ),
      );
    } on Object {
      failed += 1;
    }
  }
  if (failed > 0 && context.mounted) {
    showToast(context, '$failed 张图片无法读取，已跳过');
  }
  return files;
}

Future<_PickedBatch?> _pickFromDirectory(
  BuildContext context,
  WidgetRef ref,
) async {
  final ComicSourceBridge bridge = ref.read(comicSourceBridgeProvider);
  ComicDirectoryResult? result;
  try {
    result = await bridge.pickDirectory();
  } on Object catch (error) {
    if (context.mounted) showToast(context, '无法读取文件夹：$error');
    return null;
  }
  if (result == null) return null;
  if (result.images.isEmpty) {
    if (context.mounted) {
      showToast(context, '「${result.name}」里没有直属图片，请进入存放图片的子目录再选');
    }
    return null;
  }
  if (!context.mounted) return null;

  final ComicStorage storage = ref.read(comicStorageProvider);
  final Directory staging = await storage.createStagingDirectory();
  if (!context.mounted) return null;
  final ValueNotifier<String> status = ValueNotifier<String>(
    '正在复制 0/${result.images.length}',
  );
  final navigator = Navigator.of(context, rootNavigator: true);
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
  );

  final List<ComicImportFile> files = <ComicImportFile>[];
  final List<String> failed = <String>[];
  try {
    for (int i = 0; i < result.images.length; i++) {
      final ComicDirectoryImage image = result.images[i];
      final String extension = _extensionOf(image.name);
      final String dest = '${staging.path}/$i$extension';
      try {
        final int size = await bridge.copyDocument(
          uri: image.uri,
          destPath: dest,
        );
        files.add(
          ComicImportFile(
            path: dest,
            name: image.name,
            size: size,
            sourceKey: image.uri,
          ),
        );
      } on Object {
        failed.add(image.name);
      }
      status.value = '正在复制 ${i + 1}/${result.images.length}';
    }
  } finally {
    navigator.pop();
    status.dispose();
  }

  if (failed.isNotEmpty && context.mounted) {
    showToast(context, '${failed.length} 张图片复制失败，已跳过');
  }
  if (files.isEmpty) {
    await storage.deleteStagingDirectory(staging.path);
    if (context.mounted) showToast(context, '所选文件夹里没有可导入的图片');
    return null;
  }
  return _PickedBatch(files: files, stagingPath: staging.path);
}

String _extensionOf(String name) {
  final int index = name.lastIndexOf('.');
  if (index < 0 || index == name.length - 1) return '.jpg';
  final String value = name.substring(index).toLowerCase();
  return value.length > 6 ? '.jpg' : value;
}

Future<T> _withProgress<T>(
  BuildContext context,
  String message,
  Future<T> Function() task,
) async {
  final NavigatorState navigator = Navigator.of(context, rootNavigator: true);
  bool dialogOpen = true;
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => AlertDialog(
      content: Row(
        children: <Widget>[
          const SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 14),
          Expanded(child: Text(message)),
        ],
      ),
    ),
  ).whenComplete(() => dialogOpen = false);
  try {
    return await task();
  } finally {
    if (dialogOpen) navigator.pop();
  }
}
