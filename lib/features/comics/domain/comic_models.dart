// -------------------------------------------------------------------------
// 功能：本地漫画领域模型
//
// 主要内容：
// - 漫画册 / 章节 / 页面 / 每话进度
// - 阅读方式、图片适配与方向偏好
// - 页序的自然排序
// -------------------------------------------------------------------------

/// 阅读方式。
enum ComicReadingMode { horizontal, vertical }

extension ComicReadingModeX on ComicReadingMode {
  String get label => this == ComicReadingMode.horizontal ? '左右翻页' : '上下连续';

  static ComicReadingMode fromName(String? value) {
    return value == ComicReadingMode.vertical.name
        ? ComicReadingMode.vertical
        : ComicReadingMode.horizontal;
  }
}

/// 左右翻页时的图片适配方式。
enum ComicFitMode { page, width }

extension ComicFitModeX on ComicFitMode {
  String get label => this == ComicFitMode.width ? '适宽' : '整页';

  static ComicFitMode fromName(String? value) {
    return value == ComicFitMode.width.name
        ? ComicFitMode.width
        : ComicFitMode.page;
  }
}

/// 阅读页的方向偏好。
enum ComicOrientationMode { system, portrait, landscape }

extension ComicOrientationModeX on ComicOrientationMode {
  String get label {
    switch (this) {
      case ComicOrientationMode.system:
        return '跟随系统';
      case ComicOrientationMode.portrait:
        return '竖屏';
      case ComicOrientationMode.landscape:
        return '横屏';
    }
  }

  static ComicOrientationMode fromName(String? value) {
    for (final ComicOrientationMode mode in ComicOrientationMode.values) {
      if (mode.name == value) return mode;
    }
    return ComicOrientationMode.system;
  }
}

/// 一页图片。导入时复制到应用私有目录，[path] 可直接给 `Image.file`。
class ComicPage {
  const ComicPage({
    required this.id,
    required this.name,
    required this.path,
    required this.width,
    required this.height,
    this.size = 0,
    this.sourceKey = '',
  });

  final String id;
  final String name;
  final String path;
  final int width;
  final int height;
  final int size;

  /// 来源标识（相册资源 id 或文档 URI），用于同一话内去重。
  final String sourceKey;

  /// 宽高比；读取失败时按竖版常见比例兜底。
  double get aspectRatio {
    if (width > 0 && height > 0) return width / height;
    return 0.7;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'path': path,
    'width': width,
    'height': height,
    'size': size,
    'sourceKey': sourceKey,
  };

  static ComicPage? fromJson(Object? value) {
    if (value is! Map) return null;
    final Map<String, dynamic> json = Map<String, dynamic>.from(value);
    final String id = '${json['id'] ?? ''}';
    final String path = '${json['path'] ?? ''}';
    if (id.isEmpty || path.isEmpty) return null;
    return ComicPage(
      id: id,
      name: '${json['name'] ?? '未命名页'}',
      path: path,
      width: (json['width'] as num?)?.toInt() ?? 0,
      height: (json['height'] as num?)?.toInt() ?? 0,
      size: (json['size'] as num?)?.toInt() ?? 0,
      sourceKey: '${json['sourceKey'] ?? ''}',
    );
  }
}

/// 一话的续读位置。
class ComicChapterProgress {
  const ComicChapterProgress({
    this.pageId,
    this.pageIndex = 0,
    this.offset = 0,
    this.updatedAt,
  });

  final String? pageId;
  final int pageIndex;

  /// 长图页内的相对位置（0–1）。
  final double offset;
  final DateTime? updatedAt;

  bool get hasProgress => pageId != null;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'pageId': pageId,
    'pageIndex': pageIndex,
    'offset': offset,
    'updatedAt': updatedAt?.toIso8601String(),
  };

  static ComicChapterProgress fromJson(Object? value) {
    if (value is! Map) return const ComicChapterProgress();
    final Map<String, dynamic> json = Map<String, dynamic>.from(value);
    return ComicChapterProgress(
      pageId: json['pageId'] as String?,
      pageIndex: (json['pageIndex'] as num?)?.toInt() ?? 0,
      offset: ((json['offset'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0),
      updatedAt: DateTime.tryParse('${json['updatedAt']}'),
    );
  }
}

/// 漫画的一话。
class ComicChapter {
  const ComicChapter({
    required this.id,
    required this.name,
    required this.pages,
    this.progress = const ComicChapterProgress(),
  });

  final String id;
  final String name;
  final List<ComicPage> pages;
  final ComicChapterProgress progress;

  int pageIndexById(String? pageId) {
    if (pageId == null) return -1;
    for (int i = 0; i < pages.length; i++) {
      if (pages[i].id == pageId) return i;
    }
    return -1;
  }

  ComicChapter copyWith({
    String? name,
    List<ComicPage>? pages,
    ComicChapterProgress? progress,
  }) {
    return ComicChapter(
      id: id,
      name: name ?? this.name,
      pages: pages ?? this.pages,
      progress: progress ?? this.progress,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'pages': pages.map((ComicPage page) => page.toJson()).toList(),
    'progress': progress.toJson(),
  };

  static ComicChapter? fromJson(Object? value) {
    if (value is! Map) return null;
    final Map<String, dynamic> json = Map<String, dynamic>.from(value);
    final String id = '${json['id'] ?? ''}';
    if (id.isEmpty) return null;
    final List<ComicPage> pages = <ComicPage>[];
    final Object? rows = json['pages'];
    if (rows is List) {
      for (final Object? row in rows) {
        final ComicPage? page = ComicPage.fromJson(row);
        if (page != null) pages.add(page);
      }
    }
    return ComicChapter(
      id: id,
      name: '${json['name'] ?? '未命名话'}',
      pages: pages,
      progress: ComicChapterProgress.fromJson(json['progress']),
    );
  }
}

/// 一本漫画册。
class ComicBook {
  const ComicBook({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.updatedAt,
    required this.chapters,
    this.lastChapterId,
    this.lastReadAt,
    this.readingMode = ComicReadingMode.horizontal,
    this.fitMode = ComicFitMode.page,
    this.orientation = ComicOrientationMode.system,
  });

  final String id;
  final String name;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<ComicChapter> chapters;

  /// 最后打开的有效章节。
  final String? lastChapterId;
  final DateTime? lastReadAt;
  final ComicReadingMode readingMode;
  final ComicFitMode fitMode;
  final ComicOrientationMode orientation;

  int get chapterCount => chapters.length;
  int get totalPages => chapters.fold<int>(
    0,
    (int sum, ComicChapter item) => sum + item.pages.length,
  );

  ComicChapter? chapterById(String? id) {
    if (id == null) return null;
    for (final ComicChapter chapter in chapters) {
      if (chapter.id == id) return chapter;
    }
    return null;
  }

  int chapterIndexById(String? id) {
    for (int i = 0; i < chapters.length; i++) {
      if (chapters[i].id == id) return i;
    }
    return -1;
  }

  /// 第一话按页序的第一张可读图片，用作封面。
  String? get coverPath {
    for (final ComicChapter chapter in chapters) {
      if (chapter.pages.isNotEmpty) return chapter.pages.first.path;
    }
    return null;
  }

  /// 从书架进入时打开的章节：最后读过且仍有页面，其次第一话。
  ComicChapter? get resumeChapter {
    final ComicChapter? last = chapterById(lastChapterId);
    if (last != null && last.pages.isNotEmpty) return last;
    for (final ComicChapter chapter in chapters) {
      if (chapter.pages.isNotEmpty) return chapter;
    }
    return chapters.isEmpty ? null : chapters.first;
  }

  /// 书架副标题：阅读位置或话数。
  String get shelfSubtitle {
    final ComicChapter? chapter = resumeChapter;
    if (chapter == null) return '还没有章节';
    final int index = chapterIndexById(chapter.id);
    final ComicChapterProgress progress = chapter.progress;
    if (!progress.hasProgress || chapter.pages.isEmpty) {
      return '${chapters.length} 话 · 从第 ${index + 1} 话开始';
    }
    int pageIndex = chapter.pageIndexById(progress.pageId);
    if (pageIndex < 0) pageIndex = progress.pageIndex;
    pageIndex = pageIndex.clamp(0, chapter.pages.length - 1);
    return '第 ${index + 1} 话 · 第 ${pageIndex + 1}／${chapter.pages.length} 页 · 共 ${chapters.length} 话';
  }

  ComicBook copyWith({
    String? name,
    DateTime? updatedAt,
    List<ComicChapter>? chapters,
    String? lastChapterId,
    DateTime? lastReadAt,
    ComicReadingMode? readingMode,
    ComicFitMode? fitMode,
    ComicOrientationMode? orientation,
    bool clearLastChapter = false,
  }) {
    return ComicBook(
      id: id,
      name: name ?? this.name,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      chapters: chapters ?? this.chapters,
      lastChapterId: clearLastChapter
          ? null
          : (lastChapterId ?? this.lastChapterId),
      lastReadAt: lastReadAt ?? this.lastReadAt,
      readingMode: readingMode ?? this.readingMode,
      fitMode: fitMode ?? this.fitMode,
      orientation: orientation ?? this.orientation,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'chapters': chapters
        .map((ComicChapter chapter) => chapter.toJson())
        .toList(),
    'lastChapterId': lastChapterId,
    'lastReadAt': lastReadAt?.toIso8601String(),
    'readingMode': readingMode.name,
    'fitMode': fitMode.name,
    'orientation': orientation.name,
  };

  static ComicBook? fromJson(Object? value) {
    if (value is! Map) return null;
    final Map<String, dynamic> json = Map<String, dynamic>.from(value);
    final String id = '${json['id'] ?? ''}';
    if (id.isEmpty) return null;
    final List<ComicChapter> chapters = <ComicChapter>[];
    final Object? rows = json['chapters'];
    if (rows is List) {
      for (final Object? row in rows) {
        final ComicChapter? chapter = ComicChapter.fromJson(row);
        if (chapter != null) chapters.add(chapter);
      }
    }
    final DateTime now = DateTime.now();
    return ComicBook(
      id: id,
      name: '${json['name'] ?? '未命名漫画'}',
      createdAt: DateTime.tryParse('${json['createdAt']}') ?? now,
      updatedAt: DateTime.tryParse('${json['updatedAt']}') ?? now,
      chapters: chapters,
      lastChapterId: json['lastChapterId'] as String?,
      lastReadAt: DateTime.tryParse('${json['lastReadAt']}'),
      readingMode: ComicReadingModeX.fromName(json['readingMode'] as String?),
      fitMode: ComicFitModeX.fromName(json['fitMode'] as String?),
      orientation: ComicOrientationModeX.fromName(
        json['orientation'] as String?,
      ),
    );
  }
}

/// 书架排序：最近读过的在前，未读的按添加时间倒序。
int compareComicShelf(ComicBook a, ComicBook b) {
  final DateTime? readA = a.lastReadAt;
  final DateTime? readB = b.lastReadAt;
  if (readA != null && readB != null) return readB.compareTo(readA);
  if (readA != null) return -1;
  if (readB != null) return 1;
  return b.createdAt.compareTo(a.createdAt);
}

/// 自然排序：`1.jpg、2.jpg、10.jpg` 按数字大小排列。
int compareNaturalName(String a, String b) {
  final RegExp pattern = RegExp(r'(\d+|\D+)');
  final List<String> partsA = pattern
      .allMatches(a.toLowerCase())
      .map((RegExpMatch match) => match.group(0)!)
      .toList();
  final List<String> partsB = pattern
      .allMatches(b.toLowerCase())
      .map((RegExpMatch match) => match.group(0)!)
      .toList();
  final int length = partsA.length < partsB.length
      ? partsA.length
      : partsB.length;
  for (int i = 0; i < length; i++) {
    final String partA = partsA[i];
    final String partB = partsB[i];
    final int? numberA = int.tryParse(partA);
    final int? numberB = int.tryParse(partB);
    if (numberA != null && numberB != null) {
      final int result = numberA.compareTo(numberB);
      if (result != 0) return result;
      continue;
    }
    final int result = partA.compareTo(partB);
    if (result != 0) return result;
  }
  return partsA.length.compareTo(partsB.length);
}
