// -------------------------------------------------------------------------
// 功能：漫画阅读器
//
// 支持左右翻页 / 上下连续、适宽与整页、双指放大、页码跳转、目录切话、
// 每话独立续读与横竖屏重排。
// -------------------------------------------------------------------------

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/widgets/ui_kit.dart';
import '../../settings/application/settings_controller.dart';
import '../application/comics_controller.dart';
import '../domain/comic_models.dart';
import '../domain/comic_reader_theme.dart';

class ComicReaderPage extends ConsumerStatefulWidget {
  const ComicReaderPage({super.key, required this.bookId, this.chapterId});

  final String bookId;
  final String? chapterId;

  @override
  ConsumerState<ComicReaderPage> createState() => _ComicReaderPageState();
}

class _ComicReaderPageState extends ConsumerState<ComicReaderPage>
    with WidgetsBindingObserver {
  late final ComicsController _controller;
  late ComicBook? _book;
  ComicChapter? _chapter;
  int _index = 0;
  double _offset = 0;
  bool _controlsVisible = false;
  Timer? _saveTimer;
  bool _switching = false;
  ComicReaderTheme _readerTheme = ComicReaderTheme.cloudWhite;
  double _viewportHeight = 0;

  /// 竖屏手势：只认单指、以纵向为主、超过小阈值的主动拖动。
  int _activePointers = 0;
  double _dragAccum = 0;
  bool _gestureConsumed = false;
  Offset? _pressStart;
  DateTime? _pressAt;
  bool _pressMoved = false;

  ComicReaderPalette get _palette => _readerTheme.palette;

  PageController? _pageController;
  ScrollController? _verticalController;
  final Map<String, ScrollController> _longControllers =
      <String, ScrollController>{};
  String? _restoredLongPageId;
  double _verticalWidth = 0;
  double _horizontalWidth = 0;
  bool _railOpenCache = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = ref.read(comicsControllerProvider.notifier);
    _readerTheme = ComicReaderThemeX.parse(
      ref.read(settingsControllerProvider).comicReaderTheme,
    );
    _book = _controller.bookById(widget.bookId);
    final ComicBook? book = _book;
    if (book != null) {
      final ComicChapter? target =
          book.chapterById(widget.chapterId) ?? book.resumeChapter;
      _chapter = target;
      if (target != null && target.pages.isNotEmpty) {
        final ComicChapterProgress progress = target.progress;
        int index = target.pageIndexById(progress.pageId);
        if (index < 0) index = progress.pageIndex;
        _index = index.clamp(0, target.pages.length - 1);
        _offset = progress.offset;
        _controller.markChapterOpened(book.id, target.id);
      }
      _applyOrientation(book.orientation);
      _buildPageController();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _saveTimer?.cancel();
    _saveNow();
    _pageController?.dispose();
    _verticalController?.dispose();
    for (final ScrollController controller in _longControllers.values) {
      controller.dispose();
    }
    unawaited(
      SystemChrome.setPreferredOrientations(const <DeviceOrientation>[
        DeviceOrientation.portraitUp,
      ]),
    );
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _saveNow();
    }
  }

  void _buildPageController() {
    _disposeLater(_pageController);
    _pageController = PageController(initialPage: _index);
    _restoredLongPageId = null;
  }

  void _disposeLongControllers() {
    for (final ScrollController controller in _longControllers.values) {
      _disposeLater(controller);
    }
    _longControllers.clear();
    _restoredLongPageId = null;
  }

  /// 控制器可能还挂在当前帧的列表上，等这一帧结束再释放。
  void _disposeLater(ChangeNotifier? target) {
    if (target == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => target.dispose());
  }

  ScrollController _longControllerFor(ComicPage page) {
    return _longControllers.putIfAbsent(page.id, () => ScrollController());
  }

  // ---------------------------------------------------------------- 进度

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 350), _saveNow);
  }

  void _saveNow() {
    final ComicChapter? chapter = _chapter;
    final ComicBook? book = _book;
    if (chapter == null || book == null || chapter.pages.isEmpty) return;
    final int index = _index.clamp(0, chapter.pages.length - 1);
    _controller.saveProgress(
      bookId: book.id,
      chapterId: chapter.id,
      pageId: chapter.pages[index].id,
      pageIndex: index,
      offset: _offset,
    );
  }

  // ---------------------------------------------------------------- 阅读

  void _setIndex(int value, {double offset = 0}) {
    final ComicChapter? chapter = _chapter;
    if (chapter == null || chapter.pages.isEmpty) return;
    final int index = value.clamp(0, chapter.pages.length - 1);
    if (index == _index && offset == _offset) return;
    setState(() {
      _index = index;
      _offset = offset.clamp(0.0, 1.0);
    });
    _scheduleSave();
  }

  void _goToPage(int index) {
    final ComicChapter? chapter = _chapter;
    if (chapter == null || chapter.pages.isEmpty) return;
    final int target = index.clamp(0, chapter.pages.length - 1);
    setState(() {
      _index = target;
      _offset = 0;
    });
    if (_book?.readingMode == ComicReadingMode.horizontal) {
      final PageController? controller = _pageController;
      if (controller != null && controller.hasClients) {
        controller.jumpToPage(target);
      } else {
        _buildPageController();
      }
    } else {
      final ScrollController? controller = _verticalController;
      if (controller != null && controller.hasClients) {
        controller.jumpTo(_verticalOffsetFor(target, offset: 0));
      }
    }
    _scheduleSave();
  }

  Future<void> _switchChapter(String? chapterId) async {
    if (_switching) return;
    final ComicBook? book = _controller.bookById(widget.bookId);
    if (book == null) return;
    final ComicChapter? target =
        book.chapterById(chapterId) ?? book.resumeChapter;
    if (target == null) return;
    if (target.pages.isEmpty) {
      showToast(context, '「${target.name}」还没有图片');
      return;
    }
    _saveNow();
    _switching = true;
    final ComicChapterProgress progress = target.progress;
    int index = target.pageIndexById(progress.pageId);
    if (index < 0) index = progress.pageIndex;
    _controller.markChapterOpened(book.id, target.id);
    setState(() {
      _book = book;
      _chapter = target;
      _index = index.clamp(0, target.pages.length - 1);
      _offset = progress.offset;
    });
    _disposeLater(_verticalController);
    _verticalController = null;
    _disposeLongControllers();
    _buildPageController();
    // 兜底：万一某个平台仍复用了旧的滚动位置，帧后把左右翻页校准到当前话的页码。
    final String targetChapterId = target.id;
    final int targetIndex = _index;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _chapter?.id != targetChapterId) return;
      final PageController? controller = _pageController;
      if (controller == null || !controller.hasClients) return;
      final double page = controller.page ?? targetIndex.toDouble();
      if (page.round() != targetIndex) controller.jumpToPage(targetIndex);
    });
    _switching = false;
  }

  void _previousChapter() {
    final ComicBook? book = _book;
    final ComicChapter? chapter = _chapter;
    if (book == null || chapter == null) return;
    final int index = book.chapterIndexById(chapter.id);
    if (index <= 0) return;
    _switchChapter(book.chapters[index - 1].id);
  }

  void _nextChapter() {
    final ComicBook? book = _book;
    final ComicChapter? chapter = _chapter;
    if (book == null || chapter == null) return;
    final int index = book.chapterIndexById(chapter.id);
    if (index < 0 || index >= book.chapters.length - 1) return;
    _switchChapter(book.chapters[index + 1].id);
  }

  bool get _hasPreviousChapter {
    final ComicBook? book = _book;
    final ComicChapter? chapter = _chapter;
    if (book == null || chapter == null) return false;
    return book.chapterIndexById(chapter.id) > 0;
  }

  bool get _hasNextChapter {
    final ComicBook? book = _book;
    final ComicChapter? chapter = _chapter;
    if (book == null || chapter == null) return false;
    final int index = book.chapterIndexById(chapter.id);
    return index >= 0 && index < book.chapters.length - 1;
  }

  void _setReadingMode(ComicReadingMode mode) {
    final ComicBook? book = _book;
    if (book == null || book.readingMode == mode) return;
    _saveNow();
    _controller.setReadingMode(book.id, mode);
    setState(() => _book = book.copyWith(readingMode: mode));
    _disposeLater(_verticalController);
    _verticalController = null;
    _disposeLongControllers();
    _buildPageController();
  }

  void _setFitMode(ComicFitMode mode) {
    final ComicBook? book = _book;
    if (book == null || book.fitMode == mode) return;
    _controller.setFitMode(book.id, mode);
    setState(() => _book = book.copyWith(fitMode: mode));
    _buildPageController();
  }

  Future<void> _setOrientation(ComicOrientationMode mode) async {
    final ComicBook? book = _book;
    if (book == null) return;
    _controller.setOrientation(book.id, mode);
    setState(() => _book = book.copyWith(orientation: mode));
    await _applyOrientation(mode);
  }

  Future<void> _applyOrientation(ComicOrientationMode mode) async {
    switch (mode) {
      case ComicOrientationMode.system:
        await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      case ComicOrientationMode.portrait:
        await SystemChrome.setPreferredOrientations(const <DeviceOrientation>[
          DeviceOrientation.portraitUp,
        ]);
      case ComicOrientationMode.landscape:
        await SystemChrome.setPreferredOrientations(const <DeviceOrientation>[
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
    }
  }

  // ---------------------------------------------------------------- 布局

  double _pageHeight(double width, ComicPage page) => width / page.aspectRatio;

  double _verticalOffsetFor(int index, {double? offset}) {
    final ComicChapter? chapter = _chapter;
    if (chapter == null || _verticalWidth <= 0) return 0;
    final double fraction = (offset ?? _offset).clamp(0.0, 1.0);
    double value = 0;
    for (int i = 0; i < index && i < chapter.pages.length; i++) {
      value += _pageHeight(_verticalWidth, chapter.pages[i]);
    }
    if (index < chapter.pages.length) {
      value += _pageHeight(_verticalWidth, chapter.pages[index]) * fraction;
    }
    return value;
  }

  void _syncVerticalProgress(ScrollMetrics metrics) {
    final ComicChapter? chapter = _chapter;
    if (chapter == null || chapter.pages.isEmpty) return;
    double start = 0;
    int index = 0;
    double offset = 0;
    for (int i = 0; i < chapter.pages.length; i++) {
      final double height = _pageHeight(_verticalWidth, chapter.pages[i]);
      if (metrics.pixels < start + height || i == chapter.pages.length - 1) {
        index = i;
        offset = height <= 0 ? 0 : (metrics.pixels - start) / height;
        break;
      }
      start += height;
    }
    offset = offset.clamp(0.0, 1.0);
    if (index != _index || (offset - _offset).abs() > 0.01) {
      if (index != _index) {
        setState(() {
          _index = index;
          _offset = offset;
        });
      } else {
        _offset = offset;
      }
      _scheduleSave();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ComicBook? book = _book;
    final ComicChapter? chapter = _chapter;
    if (book == null || chapter == null) {
      return Scaffold(
        backgroundColor: _palette.canvas,
        appBar: AppBar(
          backgroundColor: _palette.canvas,
          foregroundColor: _palette.textPrimary,
        ),
        body: const EmptyState(
          icon: Icons.menu_book_outlined,
          title: '没有可读的章节',
          message: '请回到书架，先添加一话并导入图片。',
        ),
      );
    }
    if (chapter.pages.isEmpty) {
      return Scaffold(
        backgroundColor: _palette.canvas,
        appBar: AppBar(
          backgroundColor: _palette.canvas,
          foregroundColor: _palette.textPrimary,
        ),
        body: EmptyState(
          icon: Icons.photo_library_outlined,
          title: '「${chapter.name}」还没有图片',
          message: '回到章节管理添加图片后再阅读。',
          actionLabel: '管理这一话',
          onAction: () {
            context.pushReplacement('/comics/${book.id}/chapter/${chapter.id}');
          },
        ),
      );
    }

    final Size size = MediaQuery.sizeOf(context);
    final bool landscape = size.width > size.height;
    _viewportHeight = size.height - MediaQuery.paddingOf(context).vertical;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: _palette.isDark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
      child: Scaffold(
        backgroundColor: _palette.canvas,
        body: SafeArea(
          child: landscape
              ? _buildLandscape(context, book, chapter)
              : _buildPortrait(context, book, chapter),
        ),
      ),
    );
  }

  Widget _buildPortrait(
    BuildContext context,
    ComicBook book,
    ComicChapter chapter,
  ) {
    return Column(
      children: <Widget>[
        Expanded(
          child: Stack(
            children: <Widget>[
              Positioned.fill(child: _buildReader(context)),
              if (_controlsVisible)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: _buildOverlayTopBar(book, chapter),
                ),
              if (!_controlsVisible)
                Positioned(
                  right: 12,
                  bottom: 14,
                  child: _buildBadge(landscape: false),
                ),
            ],
          ),
        ),
        if (_controlsVisible) _buildPortraitBottomBar(book, chapter),
      ],
    );
  }

  Widget _buildLandscape(
    BuildContext context,
    ComicBook book,
    ComicChapter chapter,
  ) {
    final bool railOpen = _controlsVisible;
    if (_railOpenCache != railOpen) {
      _railOpenCache = railOpen;
      _restoredLongPageId = null;
    }
    return Row(
      children: <Widget>[
        Expanded(
          child: Stack(
            children: <Widget>[
              Positioned.fill(child: _buildReader(context)),
              if (!railOpen)
                Positioned(
                  right: 12,
                  bottom: 14,
                  child: _buildBadge(landscape: true),
                ),
            ],
          ),
        ),
        if (railOpen)
          SizedBox(
            width: _railWidth(context),
            child: _buildSideRail(book, chapter),
          ),
      ],
    );
  }

  double _railWidth(BuildContext context) {
    return (MediaQuery.sizeOf(context).width * 0.18).clamp(96.0, 168.0);
  }

  Widget _buildOverlayTopBar(ComicBook book, ComicChapter chapter) {
    return Container(
      padding: const EdgeInsets.fromLTRB(4, 4, 8, 14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            Colors.black.withValues(alpha: 0.42),
            Colors.transparent,
          ],
        ),
      ),
      child: Row(
        children: <Widget>[
          _overlayButton(
            icon: Icons.arrow_back_ios_new_rounded,
            onTap: () => context.pop(),
          ),
          const SizedBox(width: 2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Text(
                  chapter.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    shadows: <Shadow>[
                      Shadow(color: Colors.black45, blurRadius: 4),
                    ],
                  ),
                ),
                Text(
                  book.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 10,
                    shadows: <Shadow>[
                      Shadow(color: Colors.black45, blurRadius: 4),
                    ],
                  ),
                ),
              ],
            ),
          ),
          _overlayPageChip(chapter),
          const SizedBox(width: 2),
          _overlayButton(
            icon: Icons.tune_rounded,
            onTap: () => _showSettings(book),
          ),
        ],
      ),
    );
  }

  Widget _overlayButton({required IconData icon, required VoidCallback onTap}) {
    return Material(
      color: _palette.overlayButton,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Icon(icon, size: 18, color: _palette.overlayText),
        ),
      ),
    );
  }

  Widget _overlayPageChip(ComicChapter chapter) {
    return Material(
      color: _palette.overlayButton,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _showPageJump(chapter),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Text(
            '${_index + 1}/${chapter.pages.length}',
            style: TextStyle(
              color: _palette.overlayText,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBadge({required bool landscape}) {
    final ComicChapter? chapter = _chapter;
    final ComicBook? book = _book;
    if (chapter == null || book == null) return const SizedBox.shrink();
    final int chapterIndex = book.chapterIndexById(chapter.id);
    final String chapterLabel = '第 ${chapterIndex + 1} 话';
    String text;
    if (!landscape &&
        book.readingMode == ComicReadingMode.vertical &&
        !_isShortChapter) {
      final int percent = (((_index + _offset) / chapter.pages.length) * 100)
          .round()
          .clamp(0, 100);
      text = '$chapterLabel · $percent%';
    } else {
      text = '$chapterLabel · ${_index + 1} / ${chapter.pages.length} 页';
    }
    return IgnorePointer(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: _palette.badgeBackground,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Text(
          text,
          style: TextStyle(
            color: _palette.badgeText,
            fontSize: 10.5,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    );
  }

  bool get _isShortChapter {
    final ComicChapter? chapter = _chapter;
    if (chapter == null || _verticalWidth <= 0 || _viewportHeight <= 0) {
      return false;
    }
    double total = 0;
    for (final ComicPage page in chapter.pages) {
      total += _pageHeight(_verticalWidth, page);
    }
    return total <= _viewportHeight;
  }

  Widget _buildReader(BuildContext context) {
    final Size size = MediaQuery.sizeOf(context);
    final bool railOpen = size.width > size.height && _controlsVisible;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (PointerDownEvent event) {
        _activePointers += 1;
        if (_activePointers == 1) {
          _dragAccum = 0;
          _gestureConsumed = false;
          _pressStart = event.position;
          _pressAt = DateTime.now();
          _pressMoved = false;
        } else {
          _gestureConsumed = false;
          _pressMoved = true;
        }
      },
      onPointerMove: (PointerMoveEvent event) {
        if (_pressStart != null &&
            (event.position - _pressStart!).distance > 10) {
          _pressMoved = true;
        }
        if (_activePointers != 1 || _gestureConsumed) return;
        final Offset delta = event.delta;
        if (delta.dy.abs() <= delta.dx.abs()) return;
        _dragAccum += delta.dy;
        if (!_controlsVisible && _dragAccum > 26) {
          _gestureConsumed = true;
        } else if (_controlsVisible && _dragAccum < -26) {
          _gestureConsumed = true;
        }
      },
      onPointerUp: (PointerUpEvent event) {
        final DateTime? startedAt = _pressAt;
        final bool tap =
            !_pressMoved &&
            startedAt != null &&
            DateTime.now().difference(startedAt).inMilliseconds < 400;
        _endPointer(tap: tap);
      },
      onPointerCancel: (PointerCancelEvent event) => _endPointer(),
      child: _book!.readingMode == ComicReadingMode.horizontal
          ? _buildHorizontalReader(forceContain: railOpen)
          : _buildVerticalReader(),
    );
  }

  void _endPointer({bool tap = false}) {
    if (_activePointers > 0) _activePointers -= 1;
    if (_activePointers > 0) return;
    final bool consumed = _gestureConsumed;
    _gestureConsumed = false;
    _dragAccum = 0;
    _pressStart = null;
    _pressAt = null;
    _pressMoved = false;
    if (!consumed && !tap) return;
    if (!mounted) return;
    setState(() => _controlsVisible = !_controlsVisible);
  }

  Widget _buildHorizontalReader({required bool forceContain}) {
    final ComicChapter chapter = _chapter!;
    final PageController controller = _pageController ??= PageController(
      initialPage: _index,
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = constraints.maxWidth;
        if (_horizontalWidth != width) {
          final bool firstLayout = _horizontalWidth == 0;
          _horizontalWidth = width;
          if (!firstLayout && _offset > 0) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              final ComicPage page = chapter.pages[_index];
              final ScrollController? target = _longControllers[page.id];
              if (target == null || !target.hasClients) return;
              final double max = target.position.maxScrollExtent;
              if (max > 0) {
                target.jumpTo((max * _offset).clamp(0.0, max));
              }
            });
          }
        }
        return PageView.builder(
          // 换话时必须换 key：PageView 复用 element 时会 absorb 旧的
          // ScrollPosition，新 controller 的 initialPage 会被忽略，
          // 导致新话从上一话的页码开始，而 _index 已经是新话的页码。
          key: ValueKey<String>(
            'h|${chapter.id}|${_book?.fitMode.name ?? 'contain'}',
          ),
          controller: controller,
          itemCount: chapter.pages.length,
          onPageChanged: (int index) {
            _setIndex(index);
            _restoredLongPageId = null;
            if (_book?.fitMode == ComicFitMode.width) {
              final ComicPage page = chapter.pages[index];
              WidgetsBinding.instance.addPostFrameCallback((_) {
                final ScrollController? controller = _longControllers[page.id];
                if (controller != null && controller.hasClients) {
                  controller.jumpTo(0);
                }
              });
            }
          },
          itemBuilder: (BuildContext context, int index) {
            return _buildHorizontalPage(
              chapter.pages[index],
              index,
              forceContain: forceContain,
            );
          },
        );
      },
    );
  }

  Widget _buildHorizontalPage(
    ComicPage page,
    int index, {
    required bool forceContain,
  }) {
    final bool fitWidth = _book?.fitMode == ComicFitMode.width && !forceContain;
    final Widget image = Image.file(
      File(page.path),
      fit: fitWidth ? BoxFit.fitWidth : BoxFit.contain,
      width: fitWidth ? double.infinity : null,
      alignment: Alignment.topCenter,
      errorBuilder: (_, _, _) => _buildBrokenPage(index),
    );
    if (fitWidth) {
      final ScrollController controller = _longControllerFor(page);
      if (index == _index && _offset > 0 && _restoredLongPageId != page.id) {
        _restoredLongPageId = page.id;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _index != index) return;
          if (!controller.hasClients) return;
          final double max = controller.position.maxScrollExtent;
          if (max > 0) {
            controller.jumpTo((max * _offset).clamp(0.0, max));
          }
        });
      }
      return NotificationListener<ScrollNotification>(
        onNotification: (ScrollNotification notification) {
          if (index != _index) return false;
          if (notification.depth != 0) return false;
          final ScrollMetrics metrics = notification.metrics;
          final double max = metrics.maxScrollExtent;
          final double value = max <= 0 ? 0 : metrics.pixels / max;
          if ((value - _offset).abs() > 0.01) {
            _offset = value.clamp(0.0, 1.0);
            _scheduleSave();
          }
          return false;
        },
        child: SingleChildScrollView(controller: controller, child: image),
      );
    }
    // 控制台展开时不要套 InteractiveViewer：它的平移手势会抢走横向滑动，
    // 导致无法翻页。纯图片交给 PageView，页码照常更新到底栏/右栏。
    if (forceContain || _controlsVisible) {
      return Center(child: image);
    }
    return InteractiveViewer(
      minScale: 1,
      maxScale: 4,
      child: Center(child: image),
    );
  }

  Widget _buildVerticalReader() {
    final ComicChapter chapter = _chapter!;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = constraints.maxWidth;
        if (_verticalController == null) {
          _verticalWidth = width;
          _verticalController = ScrollController(
            initialScrollOffset: _verticalOffsetFor(_index),
          );
        } else if ((_verticalWidth - width).abs() > 1) {
          _verticalWidth = width;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            final ScrollController? controller = _verticalController;
            if (!mounted || controller == null || !controller.hasClients) {
              return;
            }
            final double target = _verticalOffsetFor(
              _index,
            ).clamp(0.0, controller.position.maxScrollExtent);
            controller.jumpTo(target);
          });
        }
        return NotificationListener<ScrollNotification>(
          onNotification: (ScrollNotification notification) {
            if (notification.depth != 0) return false;
            _syncVerticalProgress(notification.metrics);
            return false;
          },
          child: ListView.builder(
            // 与 PageView 同理：换话时重建滚动位置，initialScrollOffset 才生效。
            key: ValueKey<String>('v|${chapter.id}'),
            controller: _verticalController,
            padding: EdgeInsets.zero,
            itemCount: chapter.pages.length,
            itemBuilder: (BuildContext context, int index) {
              final ComicPage page = chapter.pages[index];
              return SizedBox(
                height: _pageHeight(width, page),
                child: Image.file(
                  File(page.path),
                  width: width,
                  fit: BoxFit.fitWidth,
                  alignment: Alignment.topCenter,
                  errorBuilder: (_, _, _) => _buildBrokenPage(index),
                ),
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildBrokenPage(int index) {
    final int total = _chapter?.pages.length ?? 0;
    final bool canSkip = index < total - 1;
    final ComicReaderPalette palette = _palette;
    return ColoredBox(
      color: palette.canvas,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.broken_image_outlined,
              color: palette.textSecondary,
              size: 36,
            ),
            const SizedBox(height: 8),
            Text(
              '第 ${index + 1} 页无法读取',
              style: TextStyle(color: palette.textSecondary, fontSize: 12),
            ),
            if (canSkip)
              TextButton(
                onPressed: () => _goToPage(index + 1),
                child: Text(
                  '跳过这一页',
                  style: TextStyle(color: palette.highlight, fontSize: 12),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildPortraitBottomBar(ComicBook book, ComicChapter chapter) {
    final ComicReaderPalette palette = _palette;
    final bool horizontal = book.readingMode == ComicReadingMode.horizontal;
    return Container(
      color: palette.bar,
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (horizontal) ...<Widget>[
            Row(
              children: <Widget>[
                _squareButton(
                  icon: Icons.chevron_left_rounded,
                  enabled: _index > 0,
                  onTap: () => _goToPage(_index - 1),
                ),
                const SizedBox(width: 8),
                Expanded(child: _pageChip(chapter)),
                const SizedBox(width: 8),
                _squareButton(
                  icon: Icons.chevron_right_rounded,
                  enabled: _index < chapter.pages.length - 1,
                  onTap: () => _goToPage(_index + 1),
                ),
              ],
            ),
            const SizedBox(height: 6),
          ],
          Row(
            children: <Widget>[
              _barButton(
                '上一话',
                enabled: _hasPreviousChapter,
                onTap: _previousChapter,
              ),
              const SizedBox(width: 8),
              _barButton(
                '目录',
                enabled: true,
                onTap: () => _showChapters(book),
                emphasize: true,
              ),
              const SizedBox(width: 8),
              _barButton('下一话', enabled: _hasNextChapter, onTap: _nextChapter),
            ],
          ),
        ],
      ),
    );
  }

  Widget _squareButton({
    required IconData icon,
    required bool enabled,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: enabled ? onTap : null,
      child: Container(
        width: 50,
        height: 38,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: enabled ? _palette.button : _palette.disabledButton,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Icon(
          icon,
          size: 24,
          color: enabled ? _palette.textPrimary : _palette.disabledText,
        ),
      ),
    );
  }

  Widget _pageChip(ComicChapter chapter) {
    return GestureDetector(
      onTap: () => _showPageJump(chapter),
      child: Container(
        height: 38,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: _palette.button,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Text(
          '${_index + 1} / ${chapter.pages.length}',
          style: TextStyle(
            color: _palette.textPrimary,
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _barButton(
    String label, {
    required bool enabled,
    required VoidCallback onTap,
    bool emphasize = false,
  }) {
    final Color background = !enabled
        ? _palette.disabledButton
        : (emphasize ? _palette.accent : _palette.button);
    final Color foreground = !enabled
        ? _palette.disabledText
        : (emphasize ? _palette.accentText : _palette.textPrimary);
    return Expanded(
      child: GestureDetector(
        onTap: enabled ? onTap : null,
        child: Container(
          height: 38,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: foreground,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSideRail(ComicBook book, ComicChapter chapter) {
    final ComicReaderPalette palette = _palette;
    return Container(
      color: palette.panel,
      padding: const EdgeInsets.fromLTRB(8, 6, 9, 8),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                _railIcon(
                  Icons.arrow_back_ios_new_rounded,
                  () => context.pop(),
                ),
                const Spacer(),
                _railIcon(Icons.tune_rounded, () => _showSettings(book)),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              chapter.name,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: palette.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              book.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: palette.textSecondary, fontSize: 10),
            ),
            const SizedBox(height: 10),
            GestureDetector(
              onTap: () => _showPageJump(chapter),
              child: Container(
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: palette.button,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '${_index + 1} / ${chapter.pages.length}',
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            _railButton(
              '上一话',
              enabled: _hasPreviousChapter,
              onTap: _previousChapter,
            ),
            const SizedBox(height: 6),
            _railButton(
              '目录',
              enabled: true,
              onTap: () => _showChapters(book),
              emphasize: true,
            ),
            const SizedBox(height: 6),
            _railButton('下一话', enabled: _hasNextChapter, onTap: _nextChapter),
          ],
        ),
      ),
    );
  }

  Widget _railIcon(IconData icon, VoidCallback onTap) {
    return Material(
      color: _palette.button,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(7),
          child: Icon(icon, size: 17, color: _palette.textPrimary),
        ),
      ),
    );
  }

  Widget _railButton(
    String label, {
    required bool enabled,
    required VoidCallback onTap,
    bool emphasize = false,
  }) {
    final Color background = !enabled
        ? _palette.disabledButton
        : (emphasize ? _palette.accent : _palette.button);
    final Color foreground = !enabled
        ? _palette.disabledText
        : (emphasize ? _palette.accentText : _palette.textPrimary);
    return GestureDetector(
      onTap: enabled ? onTap : null,
      child: Container(
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: foreground,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------- 面板

  Widget _sheetHeader(ComicReaderPalette palette, String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Center(
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: palette.divider,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            title,
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showChapters(ComicBook book) async {
    final ComicReaderPalette palette = _palette;
    final ComicBook latest = _controller.bookById(book.id) ?? book;
    final String? result = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: palette.panel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (BuildContext sheetContext) {
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.6,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _sheetHeader(palette, '章节目录'),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: latest.chapters.length,
                    itemBuilder: (BuildContext context, int index) {
                      final ComicChapter chapter = latest.chapters[index];
                      final bool current = chapter.id == _chapter?.id;
                      return ListTile(
                        dense: true,
                        title: Text(
                          chapter.name,
                          style: TextStyle(
                            fontSize: 13,
                            color: current
                                ? palette.highlight
                                : palette.textPrimary,
                            fontWeight: current
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                        subtitle: Text(
                          '${chapter.pages.length} 页',
                          style: TextStyle(
                            fontSize: 10.5,
                            color: palette.textSecondary,
                          ),
                        ),
                        trailing: current
                            ? Icon(
                                Icons.play_arrow_rounded,
                                size: 18,
                                color: palette.highlight,
                              )
                            : null,
                        onTap: () => Navigator.of(sheetContext).pop(chapter.id),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 6),
              ],
            ),
          ),
        );
      },
    );
    if (result != null && mounted) await _switchChapter(result);
  }

  Future<void> _showPageJump(ComicChapter chapter) async {
    final ComicReaderPalette palette = _palette;
    final int total = chapter.pages.length;
    int value = _index;
    final int? result = await showDialog<int>(
      context: context,
      builder: (BuildContext dialogContext) {
        return Dialog(
          backgroundColor: palette.panel,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter setLocal) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '跳转到页码',
                      style: TextStyle(
                        color: palette.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      '第 ${value + 1} 页 / 共 $total 页',
                      style: TextStyle(
                        color: palette.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                    if (total > 1)
                      SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          activeTrackColor: palette.highlight,
                          inactiveTrackColor: palette.divider,
                          thumbColor: palette.highlight,
                          overlayColor: palette.highlight.withValues(
                            alpha: 0.12,
                          ),
                        ),
                        child: Slider(
                          value: value.toDouble().clamp(
                            0,
                            (total - 1).toDouble(),
                          ),
                          min: 0,
                          max: (total - 1).toDouble(),
                          divisions: total - 1,
                          onChanged: (double next) =>
                              setLocal(() => value = next.round()),
                        ),
                      ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: <Widget>[
                        TextButton(
                          onPressed: () => Navigator.of(dialogContext).pop(),
                          child: Text(
                            '取消',
                            style: TextStyle(color: palette.textSecondary),
                          ),
                        ),
                        const SizedBox(width: 6),
                        GestureDetector(
                          onTap: () => Navigator.of(dialogContext).pop(value),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 9,
                            ),
                            decoration: BoxDecoration(
                              color: palette.accent,
                              borderRadius: BorderRadius.circular(9),
                            ),
                            child: Text(
                              '跳转',
                              style: TextStyle(
                                color: palette.accentText,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
    if (result != null && mounted) _goToPage(result);
  }

  void _setTheme(ComicReaderTheme theme) {
    if (_readerTheme == theme) return;
    setState(() => _readerTheme = theme);
    ref
        .read(settingsControllerProvider.notifier)
        .setComicReaderTheme(theme.name);
  }

  Future<void> _showSettings(ComicBook book) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setSheetState) {
            final ComicBook current = _book ?? book;
            final ComicReaderPalette palette = _palette;
            Widget option(String label, bool selected, VoidCallback onTap) {
              return GestureDetector(
                onTap: onTap,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: selected ? palette.accent : palette.button,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 12,
                      color: selected
                          ? palette.accentText
                          : palette.textPrimary,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ),
              );
            }

            Widget themeCard(ComicReaderTheme theme) {
              final ComicReaderPalette preview = theme.palette;
              final bool selected = _readerTheme == theme;
              return GestureDetector(
                onTap: () {
                  _setTheme(theme);
                  setSheetState(() {});
                },
                child: Container(
                  width: 136,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: selected ? preview.accent : preview.button,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: selected ? preview.highlight : preview.divider,
                      width: selected ? 1.4 : 0.8,
                    ),
                  ),
                  child: Row(
                    children: <Widget>[
                      Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: theme.swatch,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: preview.divider),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          theme.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: selected
                                ? preview.accentText
                                : preview.textPrimary,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                      ),
                      if (selected)
                        Icon(
                          Icons.check_rounded,
                          size: 15,
                          color: preview.accentText,
                        ),
                    ],
                  ),
                ),
              );
            }

            return Container(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.82,
              ),
              decoration: BoxDecoration(
                color: palette.panel,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(18),
                ),
              ),
              child: SafeArea(
                top: false,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      _sheetHeader(palette, '阅读设置'),
                      Text(
                        '阅读主题',
                        style: TextStyle(
                          color: palette.textSecondary,
                          fontSize: 11,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: <Widget>[
                          for (final ComicReaderTheme theme
                              in ComicReaderTheme.values)
                            themeCard(theme),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Text(
                        '阅读方式',
                        style: TextStyle(
                          color: palette.textSecondary,
                          fontSize: 11,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        children: <Widget>[
                          for (final ComicReadingMode mode
                              in ComicReadingMode.values)
                            option(mode.label, current.readingMode == mode, () {
                              _setReadingMode(mode);
                              setSheetState(() {});
                            }),
                        ],
                      ),
                      if (current.readingMode ==
                          ComicReadingMode.horizontal) ...<Widget>[
                        const SizedBox(height: 14),
                        Text(
                          '图片适配',
                          style: TextStyle(
                            color: palette.textSecondary,
                            fontSize: 11,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          children: <Widget>[
                            for (final ComicFitMode mode in ComicFitMode.values)
                              option(mode.label, current.fitMode == mode, () {
                                _setFitMode(mode);
                                setSheetState(() {});
                              }),
                          ],
                        ),
                      ],
                      const SizedBox(height: 14),
                      Text(
                        '屏幕方向',
                        style: TextStyle(
                          color: palette.textSecondary,
                          fontSize: 11,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        children: <Widget>[
                          for (final ComicOrientationMode mode
                              in ComicOrientationMode.values)
                            option(mode.label, current.orientation == mode, () {
                              unawaited(_setOrientation(mode));
                              setSheetState(() {});
                            }),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Text(
                        '提示：竖屏向下轻拉可唤出控制台，向上继续阅读会收起；横屏点画面开合右栏。',
                        style: TextStyle(
                          color: palette.textSecondary,
                          fontSize: 10.5,
                          height: 1.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
