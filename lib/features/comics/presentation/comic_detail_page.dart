// -------------------------------------------------------------------------
// 功能：漫画详情（全部章节）
//
// 从书架进入后先展示整本信息与所有话，点某一话再进入阅读器。
// -------------------------------------------------------------------------

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/ui_kit.dart';
import '../application/comics_controller.dart';
import '../domain/comic_models.dart';
import 'comic_actions.dart';

class ComicDetailPage extends ConsumerWidget {
  const ComicDetailPage({super.key, required this.bookId});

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

    final ComicChapter? resume = book.resumeChapter;
    final bool hasPages = resume != null && resume.pages.isNotEmpty;
    final ComicChapter? firstChapter = book.chapters.isEmpty
        ? null
        : book.chapters.first;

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
            tooltip: '管理章节',
            onPressed: () => context.push('/comics/${book.id}/manage'),
            icon: const Icon(Icons.tune_rounded, size: 20),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
        children: <Widget>[
          _DetailHeader(
            book: book,
            hasPages: hasPages,
            addLabel: firstChapter == null ? '添加一话' : '添加图片',
            onRead: hasPages
                ? () => context.push(
                    '/comics/${book.id}/read?chapter=${resume.id}',
                  )
                : null,
            onAdd: firstChapter == null
                ? () => _addChapter(context, ref, book)
                : () => context.push(
                    '/comics/${book.id}/chapter/${firstChapter.id}',
                  ),
          ),
          const SizedBox(height: 18),
          Row(
            children: <Widget>[
              Text(
                '全部章节',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: context.textPrimary,
                ),
              ),
              const Spacer(),
              Text(
                '${book.chapters.length} 话',
                style: TextStyle(fontSize: 11, color: context.textSecondary),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (book.chapters.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 20),
              child: EmptyState(
                icon: Icons.menu_book_outlined,
                title: '还没有章节',
                message: '先添加一话，再给这一话导入图片。',
                actionLabel: '添加一话',
                onAction: () => _addChapter(context, ref, book),
              ),
            )
          else
            for (int i = 0; i < book.chapters.length; i++)
              _ChapterRow(bookId: book.id, chapter: book.chapters[i], index: i),
        ],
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
}

class _DetailHeader extends StatelessWidget {
  const _DetailHeader({
    required this.book,
    required this.hasPages,
    required this.addLabel,
    required this.onRead,
    required this.onAdd,
  });

  final ComicBook book;
  final bool hasPages;
  final String addLabel;
  final VoidCallback? onRead;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final String? cover = book.coverPath;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.cardColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.dividerColor, width: 0.8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: 84,
              height: 112,
              child: cover == null
                  ? ColoredBox(
                      color: context.softPrimary,
                      child: const Icon(
                        Icons.auto_stories_rounded,
                        size: 28,
                        color: AppColors.primary,
                      ),
                    )
                  : Image.file(
                      File(cover),
                      fit: BoxFit.cover,
                      cacheWidth: 320,
                      errorBuilder: (_, _, _) => ColoredBox(
                        color: context.softPrimary,
                        child: const Icon(
                          Icons.broken_image_outlined,
                          size: 24,
                          color: AppColors.primary,
                        ),
                      ),
                    ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  book.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: context.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  book.shelfSubtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.5,
                    color: context.textSecondary,
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  height: 36,
                  child: FilledButton.icon(
                    onPressed: hasPages ? onRead : onAdd,
                    icon: Icon(
                      hasPages ? Icons.play_arrow_rounded : Icons.add_rounded,
                      size: 18,
                    ),
                    label: Text(
                      hasPages ? '继续阅读' : addLabel,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ChapterRow extends StatelessWidget {
  const _ChapterRow({
    required this.bookId,
    required this.chapter,
    required this.index,
  });

  final String bookId;
  final ComicChapter chapter;
  final int index;

  @override
  Widget build(BuildContext context) {
    final bool readable = chapter.pages.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: context.cardColor,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            if (readable) {
              context.push('/comics/$bookId/read?chapter=${chapter.id}');
            } else {
              context.push('/comics/$bookId/chapter/${chapter.id}');
            }
          },
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
            child: Row(
              children: <Widget>[
                Container(
                  width: 34,
                  height: 34,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: readable
                        ? context.softPrimary
                        : context.dividerColor.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Text(
                    '${index + 1}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: readable
                          ? AppColors.primary
                          : context.textSecondary,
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
                        _subtitle(),
                        style: TextStyle(
                          fontSize: 10.5,
                          color: context.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '管理这一话',
                  onPressed: () =>
                      context.push('/comics/$bookId/chapter/${chapter.id}'),
                  icon: Icon(
                    Icons.edit_note_rounded,
                    size: 20,
                    color: context.textSecondary,
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: context.textSecondary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _subtitle() {
    if (chapter.pages.isEmpty) return '还没有图片 · 点右侧进入添加';
    final ComicChapterProgress progress = chapter.progress;
    if (progress.hasProgress) {
      int page = chapter.pageIndexById(progress.pageId);
      if (page < 0) page = progress.pageIndex;
      page = page.clamp(0, chapter.pages.length - 1);
      return '${chapter.pages.length} 页 · 上次第 ${page + 1} 页';
    }
    return '${chapter.pages.length} 页 · 未读';
  }
}
