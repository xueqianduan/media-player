// -------------------------------------------------------------------------
// 功能：漫画书架控制器
//
// 负责建册、章节与页序编辑、阅读设置和每话进度，并异步落盘。
// -------------------------------------------------------------------------

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../app/providers.dart';
import '../data/comic_repository.dart';
import '../data/comic_storage.dart';
import '../domain/comic_models.dart';

final Provider<ComicRepository> comicRepositoryProvider =
    Provider<ComicRepository>(
      (Ref ref) => ComicRepository(ref.watch(databaseProvider)),
    );

final Provider<ComicStorage> comicStorageProvider = Provider<ComicStorage>(
  (Ref ref) => ComicStorage(),
);

class ComicsController extends Notifier<List<ComicBook>> {
  static const Uuid _uuid = Uuid();

  @override
  List<ComicBook> build() => ref.read(comicRepositoryProvider).load();

  ComicBook? bookById(String? id) {
    if (id == null) return null;
    for (final ComicBook book in state) {
      if (book.id == id) return book;
    }
    return null;
  }

  List<ComicBook> get sorted {
    final List<ComicBook> books = List<ComicBook>.of(state);
    books.sort(compareComicShelf);
    return books;
  }

  void _commit(List<ComicBook> books) {
    state = List<ComicBook>.unmodifiable(books);
    unawaited(ref.read(comicRepositoryProvider).save(books));
  }

  void _replace(ComicBook book) {
    final List<ComicBook> next = state
        .map((ComicBook item) => item.id == book.id ? book : item)
        .toList();
    _commit(next);
  }

  // ---------------------------------------------------------------- 漫画册

  String? createBook(String name) {
    final String trimmed = name.trim();
    if (trimmed.isEmpty) return null;
    final DateTime now = DateTime.now();
    final ComicBook book = ComicBook(
      id: _uuid.v4(),
      name: trimmed,
      createdAt: now,
      updatedAt: now,
      chapters: const <ComicChapter>[],
    );
    _commit(<ComicBook>[...state, book]);
    return book.id;
  }

  void renameBook(String bookId, String name) {
    final ComicBook? book = bookById(bookId);
    final String trimmed = name.trim();
    if (book == null || trimmed.isEmpty) return;
    _replace(book.copyWith(name: trimmed, updatedAt: DateTime.now()));
  }

  Future<void> deleteBook(String bookId) async {
    final ComicBook? book = bookById(bookId);
    if (book == null) return;
    _commit(state.where((ComicBook item) => item.id != bookId).toList());
    try {
      await ref.read(comicStorageProvider).deleteBookFiles(bookId);
    } on Object {
      // 文件清理失败不影响书架记录已经移除。
    }
  }

  // ---------------------------------------------------------------- 章节

  String? addChapter(String bookId, String name) {
    final ComicBook? book = bookById(bookId);
    if (book == null) return null;
    final String trimmed = name.trim();
    if (trimmed.isEmpty) return null;
    final ComicChapter chapter = ComicChapter(
      id: _uuid.v4(),
      name: trimmed,
      pages: const <ComicPage>[],
    );
    _replace(
      book.copyWith(
        chapters: <ComicChapter>[...book.chapters, chapter],
        updatedAt: DateTime.now(),
      ),
    );
    return chapter.id;
  }

  void renameChapter(String bookId, String chapterId, String name) {
    final ComicBook? book = bookById(bookId);
    final String trimmed = name.trim();
    if (book == null || trimmed.isEmpty) return;
    _replace(
      book.copyWith(
        chapters: book.chapters
            .map(
              (ComicChapter chapter) => chapter.id == chapterId
                  ? chapter.copyWith(name: trimmed)
                  : chapter,
            )
            .toList(),
        updatedAt: DateTime.now(),
      ),
    );
  }

  Future<void> deleteChapter(String bookId, String chapterId) async {
    final ComicBook? book = bookById(bookId);
    if (book == null) return;
    final List<ComicChapter> chapters = book.chapters
        .where((ComicChapter chapter) => chapter.id != chapterId)
        .toList();
    final bool wasLast = book.lastChapterId == chapterId;
    _replace(
      book.copyWith(
        chapters: chapters,
        clearLastChapter: wasLast && chapters.isEmpty,
        lastChapterId: wasLast && chapters.isNotEmpty
            ? chapters.first.id
            : null,
        updatedAt: DateTime.now(),
      ),
    );
    try {
      await ref
          .read(comicStorageProvider)
          .deleteChapterFiles(bookId: bookId, chapterId: chapterId);
    } on Object {
      // 同上：记录已移除，残留文件留待后续清理。
    }
  }

  void reorderChapters(String bookId, int oldIndex, int newIndex) {
    final ComicBook? book = bookById(bookId);
    if (book == null) return;
    if (oldIndex < 0 || oldIndex >= book.chapters.length) return;
    int target = newIndex;
    if (target > oldIndex) target -= 1;
    target = target.clamp(0, book.chapters.length - 1);
    if (target == oldIndex) return;
    final List<ComicChapter> chapters = List<ComicChapter>.of(book.chapters);
    final ComicChapter moved = chapters.removeAt(oldIndex);
    chapters.insert(target, moved);
    _replace(book.copyWith(chapters: chapters, updatedAt: DateTime.now()));
  }

  // ---------------------------------------------------------------- 页面

  int addPages(String bookId, String chapterId, List<ComicPage> pages) {
    if (pages.isEmpty) return 0;
    final ComicBook? book = bookById(bookId);
    final ComicChapter? chapter = book?.chapterById(chapterId);
    if (book == null || chapter == null) return 0;
    final List<ComicPage> merged = List<ComicPage>.of(chapter.pages);
    final Set<String> keys = <String>{
      for (final ComicPage page in chapter.pages)
        if (page.sourceKey.isNotEmpty) page.sourceKey,
    };
    int added = 0;
    for (final ComicPage page in pages) {
      // 同一话内按来源去重；来自不同目录的同名图片仍然分别保留。
      if (page.sourceKey.isNotEmpty && keys.contains(page.sourceKey)) {
        continue;
      }
      if (page.sourceKey.isNotEmpty) keys.add(page.sourceKey);
      merged.add(page);
      added += 1;
    }
    if (added == 0) return 0;
    _replace(
      book.copyWith(
        chapters: book.chapters
            .map(
              (ComicChapter item) =>
                  item.id == chapterId ? item.copyWith(pages: merged) : item,
            )
            .toList(),
        updatedAt: DateTime.now(),
      ),
    );
    return added;
  }

  Future<void> removePage(
    String bookId,
    String chapterId,
    String pageId,
  ) async {
    final ComicBook? book = bookById(bookId);
    final ComicChapter? chapter = book?.chapterById(chapterId);
    if (book == null || chapter == null) return;
    final ComicPage? page = comicPageById(chapter, pageId);
    if (page == null) return;
    final List<ComicPage> pages = chapter.pages
        .where((ComicPage item) => item.id != pageId)
        .toList();
    ComicChapterProgress progress = chapter.progress;
    if (progress.pageId == pageId) {
      progress = ComicChapterProgress(
        pageIndex: progress.pageIndex.clamp(
          0,
          pages.isEmpty ? 0 : pages.length - 1,
        ),
        updatedAt: progress.updatedAt,
      );
    }
    _replace(
      book.copyWith(
        chapters: book.chapters
            .map(
              (ComicChapter item) => item.id == chapterId
                  ? item.copyWith(pages: pages, progress: progress)
                  : item,
            )
            .toList(),
        updatedAt: DateTime.now(),
      ),
    );
    try {
      await ref.read(comicStorageProvider).deletePageFile(page.path);
    } on Object {
      // 单页副本删除失败不阻塞界面。
    }
  }

  void reorderPages(
    String bookId,
    String chapterId,
    int oldIndex,
    int newIndex,
  ) {
    final ComicBook? book = bookById(bookId);
    final ComicChapter? chapter = book?.chapterById(chapterId);
    if (book == null || chapter == null) return;
    if (oldIndex < 0 || oldIndex >= chapter.pages.length) return;
    int target = newIndex;
    if (target > oldIndex) target -= 1;
    target = target.clamp(0, chapter.pages.length - 1);
    if (target == oldIndex) return;
    final List<ComicPage> pages = List<ComicPage>.of(chapter.pages);
    final ComicPage moved = pages.removeAt(oldIndex);
    pages.insert(target, moved);
    _replace(
      book.copyWith(
        chapters: book.chapters
            .map(
              (ComicChapter item) =>
                  item.id == chapterId ? item.copyWith(pages: pages) : item,
            )
            .toList(),
        updatedAt: DateTime.now(),
      ),
    );
  }

  // ---------------------------------------------------------------- 阅读

  void markChapterOpened(String bookId, String chapterId) {
    final ComicBook? book = bookById(bookId);
    if (book == null || book.chapterById(chapterId) == null) return;
    _replace(
      book.copyWith(lastChapterId: chapterId, lastReadAt: DateTime.now()),
    );
  }

  void saveProgress({
    required String bookId,
    required String chapterId,
    required String pageId,
    required int pageIndex,
    required double offset,
  }) {
    final ComicBook? book = bookById(bookId);
    final ComicChapter? chapter = book?.chapterById(chapterId);
    if (book == null || chapter == null || chapter.pages.isEmpty) return;
    final int found = chapter.pageIndexById(pageId);
    final int index = found >= 0
        ? found
        : pageIndex.clamp(0, chapter.pages.length - 1);
    final ComicChapterProgress progress = ComicChapterProgress(
      pageId: chapter.pages[index].id,
      pageIndex: index,
      offset: offset.clamp(0.0, 1.0),
      updatedAt: DateTime.now(),
    );
    _replace(
      book.copyWith(
        chapters: book.chapters
            .map(
              (ComicChapter item) => item.id == chapterId
                  ? item.copyWith(progress: progress)
                  : item,
            )
            .toList(),
        lastChapterId: chapterId,
        lastReadAt: DateTime.now(),
      ),
    );
  }

  void setReadingMode(String bookId, ComicReadingMode mode) {
    final ComicBook? book = bookById(bookId);
    if (book == null || book.readingMode == mode) return;
    _replace(book.copyWith(readingMode: mode, updatedAt: DateTime.now()));
  }

  void setFitMode(String bookId, ComicFitMode mode) {
    final ComicBook? book = bookById(bookId);
    if (book == null || book.fitMode == mode) return;
    _replace(book.copyWith(fitMode: mode, updatedAt: DateTime.now()));
  }

  void setOrientation(String bookId, ComicOrientationMode mode) {
    final ComicBook? book = bookById(bookId);
    if (book == null || book.orientation == mode) return;
    _replace(book.copyWith(orientation: mode, updatedAt: DateTime.now()));
  }
}

final NotifierProvider<ComicsController, List<ComicBook>>
comicsControllerProvider = NotifierProvider<ComicsController, List<ComicBook>>(
  ComicsController.new,
);

ComicPage? comicPageById(ComicChapter chapter, String pageId) {
  for (final ComicPage page in chapter.pages) {
    if (page.id == pageId) return page;
  }
  return null;
}

/// 从书架快照里按 id 找一本漫画。
ComicBook? comicBookById(List<ComicBook> books, String? id) {
  if (id == null) return null;
  for (final ComicBook book in books) {
    if (book.id == id) return book;
  }
  return null;
}
