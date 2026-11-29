// -------------------------------------------------------------------------
// 功能：漫画书架（嵌入「本地」页的漫画分区）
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

class ComicShelfView extends ConsumerWidget {
  const ComicShelfView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final List<ComicBook> books = List<ComicBook>.of(
      ref.watch(comicsControllerProvider),
    )..sort(compareComicShelf);

    if (books.isEmpty) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 36),
            child: EmptyState(
              icon: Icons.auto_stories_outlined,
              title: '还没有漫画',
              message: '新建一册，把相册或文件夹里的图片按话整理进来。',
              actionLabel: '新建漫画册',
              onAction: () => _createBook(context, ref),
            ),
          ),
        ],
      );
    }

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = constraints.maxWidth;
        final int columns = width >= 1000
            ? 6
            : width >= 760
            ? 5
            : width >= 520
            ? 4
            : 2;
        return GridView.builder(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisSpacing: 14,
            crossAxisSpacing: 12,
            childAspectRatio: 0.62,
          ),
          itemCount: books.length,
          itemBuilder: (BuildContext context, int index) {
            return _ComicCard(book: books[index]);
          },
        );
      },
    );
  }

  static Future<void> _createBook(BuildContext context, WidgetRef ref) async {
    final String? id = await promptCreateComic(context, ref);
    if (id == null || !context.mounted) return;
    context.push('/comics/$id/manage');
  }
}

class _ComicCard extends ConsumerWidget {
  const _ComicCard({required this.book});

  final ComicBook book;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final String? cover = book.coverPath;
    final ComicChapter? resume = book.resumeChapter;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (resume == null || resume.pages.isEmpty) {
          showToast(context, '这本漫画还没有图片，先添加一话');
          context.push('/comics/${book.id}/manage');
          return;
        }
        context.push('/comics/${book.id}/read?chapter=${resume.id}');
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: cover == null
                      ? _coverPlaceholder(context)
                      : Image.file(
                          File(cover),
                          fit: BoxFit.cover,
                          cacheWidth: 480,
                          errorBuilder: (_, _, _) => _coverPlaceholder(context),
                        ),
                ),
                if (cover != null)
                  DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      gradient: const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: <Color>[Colors.transparent, Color(0x66000000)],
                        stops: <double>[0.7, 1],
                      ),
                    ),
                  ),
                Positioned(
                  top: 4,
                  right: 4,
                  child: Material(
                    color: Colors.black.withValues(alpha: 0.32),
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => _showMenu(context, ref),
                      child: const Padding(
                        padding: EdgeInsets.all(6),
                        child: Icon(
                          Icons.more_vert_rounded,
                          size: 16,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            book.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: context.textPrimary,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            book.shelfSubtitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10.5, color: context.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _coverPlaceholder(BuildContext context) {
    return ColoredBox(
      color: context.softPrimary,
      child: const Center(
        child: Icon(
          Icons.auto_stories_rounded,
          size: 34,
          color: AppColors.primary,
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
            SheetHeader(title: book.name),
            SheetActionTile(
              icon: Icons.menu_book_outlined,
              label: '管理章节',
              onTap: () {
                Navigator.of(sheetContext).pop();
                context.push('/comics/${book.id}/manage');
              },
            ),
            SheetActionTile(
              icon: Icons.drive_file_rename_outline_rounded,
              label: '重命名',
              onTap: () async {
                Navigator.of(sheetContext).pop();
                final String? name = await showTextInputDialog(
                  context,
                  title: '重命名漫画册',
                  initialValue: book.name,
                );
                if (name == null || name.trim().isEmpty) return;
                ref
                    .read(comicsControllerProvider.notifier)
                    .renameBook(book.id, name.trim());
              },
            ),
            SheetActionTile(
              icon: Icons.delete_outline_rounded,
              label: '删除漫画册',
              danger: true,
              onTap: () async {
                Navigator.of(sheetContext).pop();
                final bool confirmed = await showConfirmDialog(
                  context,
                  title: '删除「${book.name}」',
                  message: '只删除应用内的漫画记录和导入的副本，原图不会被删除。',
                  confirmLabel: '删除',
                  danger: true,
                );
                if (!confirmed) return;
                await ref
                    .read(comicsControllerProvider.notifier)
                    .deleteBook(book.id);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
