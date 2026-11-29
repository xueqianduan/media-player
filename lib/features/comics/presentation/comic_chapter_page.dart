// -------------------------------------------------------------------------
// 功能：漫画单话的页管理
// -------------------------------------------------------------------------

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/dialogs.dart';
import '../../../core/widgets/ui_kit.dart';
import '../application/comics_controller.dart';
import '../domain/comic_models.dart';
import 'comic_actions.dart';

class ComicChapterPage extends ConsumerWidget {
  const ComicChapterPage({
    super.key,
    required this.bookId,
    required this.chapterId,
  });

  final String bookId;
  final String chapterId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ComicBook? book = comicBookById(
      ref.watch(comicsControllerProvider),
      bookId,
    );
    final ComicChapter? chapter = book?.chapterById(chapterId);

    if (book == null || chapter == null) {
      return Scaffold(
        backgroundColor: context.appBackground,
        appBar: AppBar(backgroundColor: context.appBackground),
        body: const EmptyState(
          icon: Icons.menu_book_outlined,
          title: '这一话不存在',
          message: '它可能已被删除。',
        ),
      );
    }

    return Scaffold(
      backgroundColor: context.appBackground,
      appBar: AppBar(
        backgroundColor: context.appBackground,
        elevation: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(chapter.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            Text(
              '${chapter.pages.length} 页',
              style: TextStyle(fontSize: 11, color: context.textSecondary),
            ),
          ],
        ),
        actions: <Widget>[
          IconButton(
            tooltip: '重命名',
            onPressed: () => _rename(context, ref, chapter),
            icon: const Icon(Icons.drive_file_rename_outline_rounded, size: 20),
          ),
          if (chapter.pages.isNotEmpty)
            IconButton(
              tooltip: '阅读这一话',
              onPressed: () =>
                  context.push('/comics/$bookId/read?chapter=$chapterId'),
              icon: const Icon(Icons.play_arrow_rounded, size: 24),
            ),
        ],
      ),
      body: chapter.pages.isEmpty
          ? EmptyState(
              icon: Icons.photo_library_outlined,
              title: '这一话还没有图片',
              message: '从相册选图，或从文件夹批量导入；导入前可以确认页序。',
              actionLabel: '添加图片',
              onAction: () => _import(context, ref, book, chapter),
            )
          : ReorderableListView.builder(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
              itemCount: chapter.pages.length,
              // ignore: deprecated_member_use
              onReorder: (int oldIndex, int newIndex) {
                ref
                    .read(comicsControllerProvider.notifier)
                    .reorderPages(bookId, chapterId, oldIndex, newIndex);
              },
              itemBuilder: (BuildContext context, int index) {
                final ComicPage page = chapter.pages[index];
                return _PageTile(
                  key: ValueKey<String>(page.id),
                  bookId: bookId,
                  chapterId: chapterId,
                  page: page,
                  index: index,
                );
              },
            ),
      bottomNavigationBar: SafeArea(
        top: false,
        minimum: const EdgeInsets.only(bottom: 8),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
          child: SizedBox(
            height: 44,
            child: FilledButton.icon(
              onPressed: () => _import(context, ref, book, chapter),
              icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
              label: const Text('添加图片'),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _import(
    BuildContext context,
    WidgetRef ref,
    ComicBook book,
    ComicChapter chapter,
  ) async {
    await importImagesIntoChapter(
      context,
      ref,
      bookId: book.id,
      chapterId: chapter.id,
      chapterName: chapter.name,
    );
  }

  Future<void> _rename(
    BuildContext context,
    WidgetRef ref,
    ComicChapter chapter,
  ) async {
    final String? name = await showTextInputDialog(
      context,
      title: '重命名这一话',
      initialValue: chapter.name,
    );
    if (name == null || name.trim().isEmpty) return;
    ref
        .read(comicsControllerProvider.notifier)
        .renameChapter(bookId, chapter.id, name.trim());
  }
}

class _PageTile extends ConsumerWidget {
  const _PageTile({
    super.key,
    required this.bookId,
    required this.chapterId,
    required this.page,
    required this.index,
  });

  final String bookId;
  final String chapterId;
  final ComicPage page;
  final int index;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Container(
        decoration: BoxDecoration(
          color: context.cardColor,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: context.dividerColor, width: 0.7),
        ),
        padding: const EdgeInsets.fromLTRB(8, 8, 2, 8),
        child: Row(
          children: <Widget>[
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                width: 42,
                height: 56,
                child: Image.file(
                  File(page.path),
                  fit: BoxFit.cover,
                  cacheWidth: 126,
                  errorBuilder: (_, _, _) => ColoredBox(
                    color: context.softPrimary,
                    child: const Icon(
                      Icons.broken_image_outlined,
                      size: 18,
                      color: AppColors.primary,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '第 ${index + 1} 页',
                    style: TextStyle(
                      fontSize: 11,
                      color: context.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    page.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: context.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    page.size > 0 ? formatBytes(page.size) : '大小未知',
                    style: TextStyle(
                      fontSize: 10,
                      color: context.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: '移除这一页',
              onPressed: () => _remove(context, ref),
              icon: Icon(
                Icons.close_rounded,
                size: 18,
                color: context.textSecondary,
              ),
            ),
            ReorderableDragStartListener(
              index: index,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Icon(
                  Icons.drag_handle_rounded,
                  size: 20,
                  color: context.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _remove(BuildContext context, WidgetRef ref) async {
    final bool confirmed = await showConfirmDialog(
      context,
      title: '移除第 ${index + 1} 页',
      message: '只从这一话移除，原图不会被删除。',
      confirmLabel: '移除',
      danger: true,
    );
    if (!confirmed) return;
    await ref
        .read(comicsControllerProvider.notifier)
        .removePage(bookId, chapterId, page.id);
  }
}
