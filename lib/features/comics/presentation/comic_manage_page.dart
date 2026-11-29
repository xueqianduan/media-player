// -------------------------------------------------------------------------
// 功能：漫画章节管理
// -------------------------------------------------------------------------

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/dialogs.dart';
import '../../../core/widgets/ui_kit.dart';
import '../application/comics_controller.dart';
import '../domain/comic_models.dart';
import 'comic_actions.dart';

class ComicManagePage extends ConsumerWidget {
  const ComicManagePage({super.key, required this.bookId});

  final String bookId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ComicBook? book = comicBookById(
      ref.watch(comicsControllerProvider),
      bookId,
    );

    if (book == null) {
      return Scaffold(
        backgroundColor: context.appBackground,
        appBar: AppBar(backgroundColor: context.appBackground),
        body: const EmptyState(
          icon: Icons.menu_book_outlined,
          title: '漫画册不存在',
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
            Text(book.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            Text(
              '${book.chapterCount} 话 · ${book.totalPages} 页',
              style: TextStyle(fontSize: 11, color: context.textSecondary),
            ),
          ],
        ),
        actions: <Widget>[
          IconButton(
            tooltip: '重命名',
            onPressed: () => _rename(context, ref, book),
            icon: const Icon(Icons.drive_file_rename_outline_rounded, size: 20),
          ),
          IconButton(
            tooltip: '删除漫画册',
            onPressed: () => _delete(context, ref, book),
            icon: const Icon(Icons.delete_outline_rounded, size: 20),
          ),
        ],
      ),
      body: book.chapters.isEmpty
          ? EmptyState(
              icon: Icons.menu_book_outlined,
              title: '还没有章节',
              message: '先添加一话，再给这一话添加图片。',
              actionLabel: '添加一话',
              onAction: () => _addChapter(context, ref, book),
            )
          : ReorderableListView.builder(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
              itemCount: book.chapters.length,
              // ignore: deprecated_member_use
              onReorder: (int oldIndex, int newIndex) {
                ref
                    .read(comicsControllerProvider.notifier)
                    .reorderChapters(book.id, oldIndex, newIndex);
              },
              itemBuilder: (BuildContext context, int index) {
                final ComicChapter chapter = book.chapters[index];
                return _ChapterTile(
                  key: ValueKey<String>(chapter.id),
                  bookId: book.id,
                  index: index,
                  chapter: chapter,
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
              onPressed: () => _addChapter(context, ref, book),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('添加一话'),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _addChapter(
    BuildContext context,
    WidgetRef ref,
    ComicBook book,
  ) async {
    final String? id = await promptAddChapter(context, ref, book.id);
    if (id == null || !context.mounted) return;
    context.push('/comics/${book.id}/chapter/$id');
  }

  Future<void> _rename(
    BuildContext context,
    WidgetRef ref,
    ComicBook book,
  ) async {
    final String? name = await showTextInputDialog(
      context,
      title: '重命名漫画册',
      initialValue: book.name,
    );
    if (name == null || name.trim().isEmpty) return;
    ref
        .read(comicsControllerProvider.notifier)
        .renameBook(book.id, name.trim());
  }

  Future<void> _delete(
    BuildContext context,
    WidgetRef ref,
    ComicBook book,
  ) async {
    final bool confirmed = await showConfirmDialog(
      context,
      title: '删除「${book.name}」',
      message: '只删除应用内的漫画记录和导入的副本，原图不会被删除。',
      confirmLabel: '删除',
      danger: true,
    );
    if (!confirmed || !context.mounted) return;
    await ref.read(comicsControllerProvider.notifier).deleteBook(book.id);
    if (context.mounted) context.pop();
  }
}

class _ChapterTile extends ConsumerWidget {
  const _ChapterTile({
    super.key,
    required this.bookId,
    required this.index,
    required this.chapter,
  });

  final String bookId;
  final int index;
  final ComicChapter chapter;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ComicPage? cover = chapter.pages.isEmpty ? null : chapter.pages.first;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: context.cardColor,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => context.push('/comics/$bookId/chapter/${chapter.id}'),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 4, 10),
            child: Row(
              children: <Widget>[
                ClipRRect(
                  borderRadius: BorderRadius.circular(7),
                  child: SizedBox(
                    width: 40,
                    height: 54,
                    child: cover == null
                        ? ColoredBox(
                            color: context.softPrimary,
                            child: const Icon(
                              Icons.photo_outlined,
                              size: 18,
                              color: AppColors.primary,
                            ),
                          )
                        : Image.file(
                            File(cover.path),
                            fit: BoxFit.cover,
                            cacheWidth: 120,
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
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        chapter.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: context.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        chapter.pages.isEmpty
                            ? '还没有图片'
                            : '${chapter.pages.length} 页',
                        style: TextStyle(
                          fontSize: 11,
                          color: context.textSecondary,
                        ),
                      ),
                    ],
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
                IconButton(
                  tooltip: '更多',
                  onPressed: () => _showMenu(context, ref),
                  icon: Icon(
                    Icons.more_horiz_rounded,
                    size: 20,
                    color: context.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showMenu(BuildContext context, WidgetRef ref) async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SheetHeader(title: chapter.name),
            SheetActionTile(
              icon: Icons.image_outlined,
              label: '管理图片',
              onTap: () {
                Navigator.of(sheetContext).pop();
                context.push('/comics/$bookId/chapter/${chapter.id}');
              },
            ),
            SheetActionTile(
              icon: Icons.drive_file_rename_outline_rounded,
              label: '重命名',
              onTap: () async {
                Navigator.of(sheetContext).pop();
                final String? name = await showTextInputDialog(
                  context,
                  title: '重命名这一话',
                  initialValue: chapter.name,
                );
                if (name == null || name.trim().isEmpty) return;
                ref
                    .read(comicsControllerProvider.notifier)
                    .renameChapter(bookId, chapter.id, name.trim());
              },
            ),
            SheetActionTile(
              icon: Icons.delete_outline_rounded,
              label: '删除这一话',
              danger: true,
              onTap: () async {
                Navigator.of(sheetContext).pop();
                final bool confirmed = await showConfirmDialog(
                  context,
                  title: '删除「${chapter.name}」',
                  message: '这一话的页序和续读记录会一起删除，原图不会被删除。',
                  confirmLabel: '删除',
                  danger: true,
                );
                if (!confirmed) return;
                await ref
                    .read(comicsControllerProvider.notifier)
                    .deleteChapter(bookId, chapter.id);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
