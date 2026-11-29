// -------------------------------------------------------------------------
// 功能：漫画册存储
//
// 使用 LocalDatabase 里独立的 `comics` 表保存整本漫画（章节、页序、进度、阅读设置）。
// 旧版本没有该表时读成空书架。
// -------------------------------------------------------------------------

import '../../../core/database/local_database.dart';
import '../domain/comic_models.dart';

class ComicRepository {
  const ComicRepository(this._database);

  final LocalDatabase _database;

  static const String table = 'comics';

  List<ComicBook> load() {
    final List<ComicBook> books = <ComicBook>[];
    for (final Object? row in _database.readList(table)) {
      final ComicBook? book = ComicBook.fromJson(row);
      if (book != null) books.add(book);
    }
    return books;
  }

  Future<void> save(List<ComicBook> books) async {
    _database.writeTable(
      table,
      books.map((ComicBook book) => book.toJson()).toList(),
    );
    await _database.flush();
  }
}
