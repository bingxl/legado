import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../../core/widgets/cached_reader_image.dart';
import '../pagination.dart';
import '../reader_controller.dart';
import '../reader_style.dart';
import '../tap_zone.dart';
import 'reader_page_content.dart';

/// 跨进还没分页好的邻章时先铺的一页（原版 `TextPage(title).format()` 的加载页）。
///
/// 有了它，滚到章界就不会「停住等正文」：和原版一样先滚进去，正文到了再换成真实
/// 分页。没有它只能在边界上刹车 —— 手感是「卡一下、还得再拖一次」。
const PageSlice _loadingPage = PageSlice(
  index: 0,
  blocks: [
    PageBlock(
      paragraphIndex: 0,
      text: '正在加载…',
      endsParagraph: false,
      offset: 0,
    ),
  ],
  startOffset: 0,
);

/// 滚动模式：逐条对齐原版 `ScrollPageDelegate` + `ContentTextView` 的滚动模型。
///
/// 原版没有列表控件，滚动状态只有两个量：
///   - `pageIndex`：当前页在章内的下标；
///   - `pageOffset`：当前页顶相对**版心顶端**的偏移，范围 `(-本页高度, 0]`。
///
/// 而「页高」不是版心高：`TextPage.height` 是排版累积出的内容高度（`durY`），满页
/// 也常略低于版心，章末那页更矮。原版 `drawPage` 把当前页、下一页、下下页按**各自
/// 的页高**首尾相接画出来，滚动补偿量也用正在离开/正在进入的那一页的页高：
///
///   - 章内换页：`offset += 旧页高`（前进）/ `offset -= 新页高`（后退）；
///   - 跨章前进：`offset += 上一章末页高`，新章首页顶紧贴旧页底 —— 无缝；
///   - 跨章后退：`offset -= 上一章末页高`（此时它已经是新当前页）。
///
/// 也就是说**跨章与跨页在原版里是同一件事**，没有任何「衔接页」补丁。要让这个公式
/// 成立，唯一的条件是邻章的整章分页已经算好 —— 原版靠常驻 `prevTextChapter` /
/// `nextTextChapter` 满足它，这里靠 [ReaderController.chapterPages] 预取 + 记忆化。
///
/// 换章时序也照原版：`ReadBook.moveToNextChapter` 是**同步**把 `curTextChapter`
/// 换成 `nextTextChapter` 的（`upContentInPlace = false` 时连视图刷新都不做），
/// 只有邻章还没加载时才异步补。所以这里也是「视图先换画面、controller 跟随」，
/// 由 [_requestFollow] 把 controller 的当前章搬过来（不改视图落点）。上一版反过来
/// ——等 controller 提交完才允许跨章——表现就是越过章界后立刻往回拖会卡住不动。
class ReaderScrollView extends StatefulWidget {
  const ReaderScrollView({
    super.key,
    required this.controller,
    required this.style,
    required this.menuVisible,
    required this.onTapCenter,
    this.onBoundary,
    this.footerTrailingInset = 0,
    this.onImageDoubleTap,
    this.localImagePath,
    this.imageTransform,
    this.imageSourceHeaders,
  });

  final ReaderController controller;
  final ReaderStyle style;
  final bool menuVisible;
  final VoidCallback onTapCenter;

  /// 到全书第一章开头 / 最后一章末尾还继续拖时回调（1=向后，-1=向前）。
  final ValueChanged<int>? onBoundary;

  /// 页脚右端预留宽度：右下角进度角标取代了页脚页码（见 [ReaderPageContent.footerTrailingInset]）。
  final double footerTrailingInset;

  /// 双击正文插图：打开全屏看图。
  final ValueChanged<String>? onImageDoubleTap;

  /// 插图本地缓存路径查询（ReaderController.imagePathOf）。
  final LocalImagePathResolver? localImagePath;

  /// 插图的像素变换查询（ReaderController.planOf）。
  final ImageTransformResolver? imageTransform;

  /// 插图的书源层请求头（ReaderController.imageHeadersOf）。
  final Map<String, String> Function(String url)? imageSourceHeaders;

  @override
  State<ReaderScrollView> createState() => ReaderScrollViewState();
}

class ReaderScrollViewState extends State<ReaderScrollView>
    with TickerProviderStateMixin {
  // ------------------------------------------------------------ 滚动真值

  /// 正在展示的章号与分页。
  ///
  /// 可以领先于 controller：跨过章界的那一帧视图就换成邻章分页了，controller 要等
  /// 一次异步提交才跟上（见 [_requestFollow]）。领先期间以视图为准。
  int _chapter = 0;
  List<PageSlice> _pages = const [];
  int _pageCount = 0;
  String _title = '';
  int _pageIndex = 0;

  /// 当前页顶相对版心顶的偏移（原版 `pageOffset`），恒在 `[-_curHeight, 0]`。
  double _offset = 0;

  /// 版心高度（`ReaderStyle.contentSize(viewport).height`）。
  ///
  /// 原版 `ChapterProvider.visibleHeight` 就是这个值：视口扣掉页边距与页脚。
  /// 页内偏移、页高上限、末尾页的极限位置全部以它为准。
  double _h = 0;

  /// 当前窗口是「还没分页好的邻章」的占位加载页。
  ///
  /// 只有这一种状态会拒绝继续跨章（再往下就是更远的章，连正文都还没发请求）。
  bool _placeholder = false;

  /// 视图最后一次向 controller 请求过的章号。
  ///
  /// 用来区分 controller 那次广播是「自己跨章的回声」（保留视图落点）还是
  /// 「外面发起的换章」（菜单 / 目录 / 朗读 / 进度条 → 采纳它的页码）。
  int? _requestedChapter;

  /// 邻章的整章分页，跨章时直接顶上，画面不跳。
  ChapterPages? _prevPages;
  ChapterPages? _nextPages;
  final Set<(int, int)> _edgePending = {};

  /// 渲染过的页 Widget 实例。滚动时每帧都要重建 `Stack`，但页内容只要拿到
  /// 同一个实例，Flutter 就会跳过子树更新 —— 否则每帧重排整页文字。
  final Map<String, Widget> _pageCache = {};

  /// 页实例缓存上限：跨章时**不**清空（跨章那一帧「原来的下一页」就是「现在的
  /// 当前页」，键不变才能不重建子树），改为按插入序淘汰。24 ≈ 三章的可见页。
  static const int _maxCachedPageWidgets = 24;

  /// 一次 `_scrollBy` 最多归一化几次（正常手势每帧只跨 0~1 页）。
  static const int _maxHops = 16;

  // ------------------------------------------------------------ 手势与动画

  final ReaderTapTracker _tap = ReaderTapTracker();

  /// 正文刚刚还在滚动（拖动 / 惯性 / 翻页动画）。
  ///
  /// 原版 `ScrollPageDelegate.abortAnim` 只在「按下时还在滚」这一种情况下让
  /// 这一下按下作废（只负责把内容按住，不弹菜单）。150ms 内都算「刚滚过」。
  bool _gliding = false;
  Timer? _glideTimer;

  Ticker? _ticker;
  ClampingScrollSimulation? _sim;
  double _simX = 0;

  AnimationController? _anim;
  static const Curve _animCurve = Curves.easeOutCubic;
  double _animTotal = 0;
  double _animLast = 0;

  /// 边界提示的节流：一次长拖会连续触发几十次「到底了」。
  DateTime _boundaryAt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    _adoptFromController();
    widget.controller.addListener(_onControllerChanged);
    // 首帧之后再预取邻章：`chapterPages` 依赖控制器已拿到版心尺寸。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_prefetch());
    });
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _glideTimer?.cancel();
    _ticker?.dispose();
    _anim?.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------ 页高

  /// 一页的实际高度（原版 `textPage.height`）。
  ///
  /// `PageSlice.height` 是分页阶段算出的内容高度；为 0 表示拿不到（测试里手写的
  /// 页），此时回落到版心高。上限夹版心：内容永远不会比版心更高。
  double _heightOf(PageSlice page) {
    final h = page.height;
    if (h <= 0) return _h;
    return h > _h ? _h : h;
  }

  double get _curHeight => _pages.isEmpty ? _h : _heightOf(_pages[_pageIndex]);

  // ------------------------------------------------------------ 采纳 controller 状态

  /// 把 controller 的当前章完整采纳为视图状态（外部换章：菜单 / 目录 / 朗读）。
  void _adoptFromController() {
    final controller = widget.controller;
    _chapter = controller.chapterIndex;
    _pages = controller.pages;
    _pageCount = _pages.length;
    _title = controller.chapterTitle;
    _placeholder = false;
    _requestedChapter = null;
    _pageIndex = controller.pageIndex.clamp(0, math.max(0, _pageCount - 1));
    _offset = 0;
    _pageCache.clear();
    _prevPages = null;
    _nextPages = null;
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final controller = widget.controller;
    // 正文没到（章号仍是旧的）时内容还是上一章的：此刻采纳会把画面拉回旧章，
    // 也正是「换章先跳到旧页码」的来源。等数据到齐那一次广播再换。
    if (controller.chapterLoading) return;

    if (controller.chapterIndex == _chapter) {
      // controller 跟上了：既可能是「自己跨章的回声」，也可能是同章重排
      // （改字号 / 转屏），还可能是跳页。三者的落点处置不同，用 `_requestedChapter`
      // 区分 —— 只有「视图自己跨过去的那一章」才把视图页码写回去。
      final echo = _requestedChapter == _chapter;
      _requestedChapter = null;
      _adoptControllerPages(echo: echo);
    } else if (_requestedChapter != null &&
        controller.chapterIndex == _requestedChapter) {
      // 请求的那一章落地了，但视图又滚走了：重新对齐一次请求就行，
      // 落点仍以视图为准（`_loadToken` 会丢弃被取代的那次加载）。
      _requestedChapter = null;
      _requestFollow();
    } else {
      // 停在一个视图既没在显示、也没请求过的章：外面发起的换章（菜单 / 目录 /
      // 朗读），或者视图还压着别的请求 —— 都以 controller 为准。
      _adoptFromController();
      unawaited(_prefetch());
    }
    setState(() {});
  }

  /// controller 落在视图这一章上：换用它的分页实例，但**保留视图落点**。
  ///
  /// `paginate` 是纯函数，邻章预分页与 controller 提交的分页逐块一致，所以只要
  /// 「页数 + 当前页首字符偏移」对得上就说明是同一份版面，页码与页内偏移都不用动。
  /// 对不上（占位加载页、改了字号、转屏）才回落到 controller 的页码。
  ///
  /// [echo] 为 true 表示「这次提交是视图自己跨章的回声」：视图领先于 controller，
  /// 提交后要把视图页码写回去。为 false（跳页 / 同章重排 / 外面换章）时**绝不能**
  /// 写回 —— 那会把 controller 刚设好的页码用视图的旧值覆盖掉（菜单跳页会失效）。
  void _adoptControllerPages({required bool echo}) {
    final controller = widget.controller;
    final pages = controller.pages;
    final wasPlaceholder = _placeholder;
    _placeholder = false;
    if (pages.isEmpty) {
      // 空章（被屏蔽 / 无正文）：保留原样，提示由 ReaderPage 负责。
      return;
    }
    final keep =
        !wasPlaceholder &&
        _pageCount == pages.length &&
        _pageIndex < pages.length &&
        pages[_pageIndex].startOffset == _pages[_pageIndex].startOffset;
    _pages = pages;
    _pageCount = pages.length;
    _title = controller.chapterTitle;
    if (keep) {
      if (_h > 0) _offset = _offset.clamp(-_curHeight, 0.0);
    } else {
      _pageIndex = controller.pageIndex.clamp(0, math.max(0, _pageCount - 1));
      // 占位加载页或重排：旧的页内偏移没有意义（原版改排版也 resetPageOffset）。
      _offset = 0;
    }
    // 同一份版面（`keep`）不重建页子树：这是跨章提交那一帧，重建三页文字会掉帧，
    // 而邻章插图的磁盘路径已经能通过 `imagePathOf` 借到，不会退化成走网络。
    if (!keep) _pageCache.clear();
    if (echo) _noteScrollPage();
    unawaited(_prefetch());
  }

  /// 让 controller 的「当前章」搬到视图正在显示的这一章（原版同步换 `curTextChapter`）。
  ///
  /// 每次跨章都无条件报一次：视图来回跨章时 controller 里可能还压着上一次的请求
  /// （`chapterLoading`），只报「章号不同」会漏掉「视图又跨回来了、旧请求必须作废」
  /// 这一种 —— 那次请求晚一步提交，画面就被拽到用户已经离开的章。请求是幂等的，
  /// `_loadToken` 会让除最后一次以外的全部作废。
  void _requestFollow() {
    final controller = widget.controller;
    if (controller.chapterIndex == _chapter && !controller.chapterLoading) {
      _requestedChapter = null;
      return;
    }
    _requestedChapter = _chapter;
    // 页码按当前页的首字符偏移换算：`paginate` 是纯函数，换算出来的就是视图
    // 停着的那一页，controller 的页码 / 进度 / 菜单标题因此与画面一致。
    final offset = _pages.isEmpty
        ? 0
        : _pages[_pageIndex.clamp(0, _pageCount - 1)].startOffset;
    unawaited(controller.followScroll(_chapter, offset));
  }

  // ------------------------------------------------------------ 邻章预取

  /// 预取视图当前章两侧的邻章分页。
  ///
  /// 原版常驻 prev/next 两个 `TextChapter`，所以「跨章」是纯计算；这里靠它把同样的
  /// 条件准备好。下一个先取（阅读方向），前一个随后 —— 分页是同步 CPU 活，
  /// 串行至少不会把两章的重排压在同一帧里。
  Future<void> _prefetch() async {
    if (_placeholder) return;
    final from = _chapter;
    await _ensureEdge(from, 1);
    if (!mounted || _chapter != from || _placeholder) return;
    await _ensureEdge(from, -1);
  }

  /// 取 [chapterIndex] 的某个方向邻章分页，存进 [_prevPages] / [_nextPages]。
  ///
  /// 按 (章号, 方向) 去重：滚动过程中每次 `_maybePrefetch` 都会调到这里，
  /// 不缓存会把同一章反复分页。
  Future<void> _ensureEdge(int chapterIndex, int dir) async {
    final controller = widget.controller;
    final target = controller.neighborChapter(chapterIndex, dir);
    if (target == null) return;
    if (chapterIndex == _chapter && (dir < 0 ? _prevPages : _nextPages) != null) {
      return;
    }
    final key = (chapterIndex, dir);
    if (!_edgePending.add(key)) return;
    try {
      final pages = await controller.chapterPages(target);
      if (!mounted || pages == null) return;
      // 已经滚到别的章：这份预取对当前窗口没用（新章会自己再取）。
      if (_chapter != chapterIndex || _placeholder) return;
      setState(() {
        if (dir < 0) {
          _prevPages = pages;
        } else {
          _nextPages = pages;
        }
      });
    } finally {
      _edgePending.remove(key);
    }
  }

  /// 距章边界还剩几页时补一次预取（预取失败 / 中途被丢弃时兜底）。
  static const int _prefetchPages = 2;

  void _maybePrefetch() {
    if (_placeholder) return;
    if (_pageIndex <= _prefetchPages && _prevPages == null) {
      unawaited(_ensureEdge(_chapter, -1));
    }
    if (_pageCount - 1 - _pageIndex <= _prefetchPages && _nextPages == null) {
      unawaited(_ensureEdge(_chapter, 1));
    }
  }

  // ------------------------------------------------------------ 滚动核心

  /// 原版 `ContentTextView.scroll(mOffset)`。
  ///
  /// 一轮判定与一次归一化，循环只是把「一次手势滚过多页」摊平成多次，公式与
  /// 原版逐条对应（含三处边界钳制）。原版每次 MotionEvent 只归一化一步，这里
  /// 用循环是因为惯性动画每帧的位移可能大于一页。
  void _scrollBy(double dy) {
    if (dy == 0 || _h <= 0 || _pages.isEmpty) return;
    var off = _offset + dy;
    var page = _pageIndex;
    var hops = 0;

    while (hops++ < _maxHops) {
      final pageH = _heightOf(_pages[page]);
      final hasPrev = page > 0 || _hasPrev;
      final hasNext = page < _pageCount - 1 || _hasNext;

      // ① 全书第一页继续往上：停在顶端。
      if (!hasPrev && off > 0) {
        off = 0;
        _stopScroll(-1);
        break;
      }
      // ② 全书最后一页继续往下：原版 `pageOffset = min(0, visibleHeight - height)`，
      //    末页下方没有内容可露，于是钳回 0（这一页不再随手指移动）。
      //    占位加载页不算「最后一页」：它下面还有正文，只是还没到。
      if (!hasNext && !_placeholder && off < 0 && off + pageH < _h) {
        off = math.min(0.0, _h - pageH);
        _stopScroll(1);
        break;
      }
      // ③ 越过页顶：后退一页，减掉**新当前页**的高（原版 pageOffset -= textPage.height，
      //    此时 textPage 已经是新的那一页）。
      if (off > 0) {
        if (page > 0) {
          page -= 1;
          off -= _heightOf(_pages[page]);
          continue;
        }
        if (_crossPrev()) {
          page = _pageIndex;
          off -= _heightOf(_pages[page]);
          continue;
        }
        off = 0;
        _stopScroll(-1);
        break;
      }
      // ④ 越过页底：前进一页，加回**正在离开的那一页**的高（原版先把
      //    textPage.height 存进局部变量，再 moveToNext 并 pageOffset += height）。
      if (off < -pageH) {
        if (page < _pageCount - 1) {
          page += 1;
          off += pageH;
          continue;
        }
        if (_crossNext()) {
          page = _pageIndex;
          off += pageH;
          continue;
        }
        off = -pageH;
        _stopScroll(1);
        break;
      }
      break;
    }

    // 归一到合法区间：只有「一次喂进超过 _maxHops 页」这种合成场景才会越界。
    _pageIndex = page;
    _offset = off.clamp(-_curHeight, 0.0);
    _markGliding();
    setState(() {});
    _noteScrollPage();
    _maybePrefetch();
  }

  /// 当前章之前还有内容（还要再往前才是更远的一章 / 全书开头）。
  bool get _hasPrev =>
      !_placeholder && widget.controller.hasChapterBefore(_chapter);

  /// 当前章之后还有内容。
  bool get _hasNext =>
      !_placeholder && widget.controller.hasChapterAfter(_chapter);

  /// 滚过章末：换成下一章的整章分页。
  ///
  /// 分页已经在手就直接换（纯计算，和章内换页一样）；还没算好就铺占位加载页，
  /// 等正文到齐由 controller 提交时换成真实分页 —— 原版 `moveToNextChapter` 在
  /// `nextTextChapter == null` 时也是先 `upContent()` 出加载页、再 `loadContent`。
  /// **不在这里刹车**，否则「快速上拉跨章」会停在边界上等网络。
  bool _crossNext() {
    if (_pages.isEmpty || _placeholder) return false;
    final next = widget.controller.neighborChapter(_chapter, 1);
    if (next == null) return false;
    final edge = _nextPages;
    // 刚离开的这一章留作对侧邻章：往回滚时立即能回去，不用重新分页。
    _prevPages = ChapterPages(
      chapterIndex: _chapter,
      title: _title,
      pages: _pages,
    );
    _chapter = next;
    _title = edge?.title ?? widget.controller.chapterTitleOf(next);
    _placeholder = edge == null;
    _pages = edge?.pages ?? const [_loadingPage];
    _pageCount = _pages.length;
    _pageIndex = 0;
    _nextPages = null;
    _requestFollow();
    if (_placeholder) return true;
    unawaited(_prefetch());
    return true;
  }

  /// 滚过章首：换成上一章的整章分页，落到末页。
  ///
  /// 上一章的分页还没到手时这里**不铺加载页**：往回翻时靠底部的补偿量把上一章
  /// 的页顶推到屏幕上方，加载页只有最下面几十像素露在屏幕里，看到的是一片空白
  /// —— 还不如先停在章首。分页预取随即就到，再拖一次就接上了。
  bool _crossPrev() {
    if (_pages.isEmpty || _placeholder) return false;
    final prev = widget.controller.neighborChapter(_chapter, -1);
    if (prev == null) return false;
    final edge = _prevPages;
    if (edge == null) {
      unawaited(_ensureEdge(_chapter, -1));
      return false;
    }
    _nextPages = ChapterPages(
      chapterIndex: _chapter,
      title: _title,
      pages: _pages,
    );
    _chapter = prev;
    _title = edge.title;
    _pages = edge.pages;
    _pageCount = _pages.length;
    _pageIndex = _pageCount - 1;
    _prevPages = null;
    _requestFollow();
    unawaited(_prefetch());
    return true;
  }

  /// 只写页码不广播（原版滚动过程中也只更新进度，不重排）。
  void _noteScrollPage() {
    final controller = widget.controller;
    if (_placeholder ||
        controller.chapterLoading ||
        controller.chapterIndex != _chapter) {
      return;
    }
    controller.noteScrollPage(_pageIndex);
  }

  // ------------------------------------------------------------ 手势

  void _markGliding() {
    if (_gliding) return;
    _gliding = true;
    _glideTimer?.cancel();
    _glideTimer = Timer(const Duration(milliseconds: 150), () {
      if (mounted) _gliding = false;
    });
  }

  /// 原版 `abortAnim()`：中止惯性/平滑滚动。
  void _abortScroll() {
    _sim = null;
    if (_ticker?.isActive ?? false) _ticker!.stop();
    final anim = _anim;
    if (anim != null && anim.isAnimating) anim.stop();
  }

  /// 到边界：停下并给一次提示（节流，避免长拖连发几十条）。
  ///
  /// 只处理「真的没有下一章」：占位加载页还在等正文，不是到头了。
  void _stopScroll(int dir) {
    _abortScroll();
    if (_placeholder || _hasPrev || _hasNext) return;
    final now = DateTime.now();
    if (now.difference(_boundaryAt) < const Duration(milliseconds: 700)) return;
    _boundaryAt = now;
    widget.onBoundary?.call(dir);
  }

  void _onVerticalDragStart(DragStartDetails details) {
    _abortScroll();
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    _abortScroll();
    _scrollBy(details.delta.dy);
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    _startFling(details.velocity.pixelsPerSecond.dy);
  }

  /// 原版 `ScrollPageDelegate.onAnimStart` → `fling(...)`：用 Android 同款
  /// 摩擦模型把速度衰减成位移，每帧喂给 [_scrollBy]。
  void _startFling(double velocity) {
    if (velocity.abs() < 60) return;
    _sim = ClampingScrollSimulation(position: 0, velocity: velocity);
    _simX = 0;
    _ticker ??= createTicker(_onTick);
    if (!_ticker!.isActive) _ticker!.start();
  }

  void _onTick(Duration elapsed) {
    final sim = _sim;
    if (sim == null) {
      _ticker?.stop();
      return;
    }
    final t = elapsed.inMicroseconds / Duration.microsecondsPerSecond;
    final x = sim.x(t);
    final dx = x - _simX;
    _simX = x;
    if (sim.isDone(t)) {
      _sim = null;
      _ticker?.stop();
    }
    if (dx != 0) _scrollBy(dx);
  }

  /// 平滑滚动 [total]（正=回翻，负=前翻）。
  ///
  /// 用曲线差分逐帧喂 [_scrollBy]：被边界挡住时剩余距离自然作废，
  /// 视觉上就是「滑到边界停住」。跨章时**不截断**剩余位移——邻章内容齐备，
  /// 位移继续落到新章里，和拖动/惯性跨章的手感一致。
  Future<void> _animateScroll(
    double total, {
    Duration duration = const Duration(milliseconds: 220),
  }) async {
    if (total == 0) return;
    _abortScroll();
    final anim = _anim ??= AnimationController(vsync: this);
    anim.duration = duration;
    _animTotal = total;
    _animLast = 0;
    void step() {
      final value = _animCurve.transform(anim.value);
      final delta = (value - _animLast) * _animTotal;
      _animLast = value;
      if (delta != 0) _scrollBy(delta);
    }

    anim.addListener(step);
    try {
      await anim.forward(from: 0);
    } on TickerCanceled {
      // 被按下/换章/销毁中止：位置已经由 _scrollBy 落定，这里不需要补偿。
    } finally {
      anim.removeListener(step);
    }
  }

  // ------------------------------------------------------------ 对外接口

  /// 测试与调试用：当前渲染的章号 / 页号 / 页内偏移。
  ///
  /// 滚动模型不经过任何列表控件，没有 `ScrollPosition` 可读，这几项就是
  /// 「画面到底停在哪」的唯一真值，回归测试直接断言它们。
  @visibleForTesting
  int get debugChapter => _chapter;

  @visibleForTesting
  int get debugPageIndex => _pageIndex;

  @visibleForTesting
  double get debugOffset => _offset;

  /// 当前窗口是不是还没分页好的邻章的占位加载页。
  @visibleForTesting
  bool get debugPlaceholder => _placeholder;

  /// 测试用：当前页高（原版 `textPage.height`），断言偏移补偿时要用它。
  @visibleForTesting
  double get debugPageHeight => _curHeight;

  /// 测试用：按像素直接滚动，跳过手势与动画时序。
  @visibleForTesting
  void debugScrollBy(double dy) => _scrollBy(dy);

  /// 菜单进度条：跳到本章第 [index] 页，页顶对齐。
  void jumpToPage(int index) {
    final controller = widget.controller;
    if (controller.pageCount == 0 || _placeholder) return;
    final target = index.clamp(0, controller.pageCount - 1);
    controller.jumpToPage(target);
    _pages = controller.pages;
    _pageCount = _pages.length;
    _chapter = controller.chapterIndex;
    _title = controller.chapterTitle;
    _pageIndex = target.clamp(0, math.max(0, _pageCount - 1));
    _placeholder = false;
    _requestedChapter = null;
    _offset = 0;
    _pageCache.clear();
    setState(() {});
    _maybePrefetch();
  }

  /// 键盘上下键 / 点击上下格：按像素平滑滚动正文。
  ///
  /// [forward] > 0 表示往下读。小步滚动**不预先跨章**：位移交给 [_scrollBy]
  /// 同一套公式，滚过章末自然就衔接到下一章（按住方向键能一路读下去，和长拖一致）。
  Future<void> scrollByStep(double forward) async {
    if (forward == 0 || _h <= 0) return;
    await _animateScroll(-forward, duration: const Duration(milliseconds: 160));
  }

  /// 键盘左右键 / 点击左右格：整屏滚动，到边界再衔接邻章。
  ///
  /// 对齐原版 `calcNextPageOffset` / `calcPrevPageOffset`：翻一屏但**保留一行**
  /// （滚到屏幕上最后一行刚好变成新的第一行），而不是硬滚一页高。
  Future<void> scrollByPage(int dir) async {
    if (dir == 0 || _h <= 0 || _pages.isEmpty) return;
    if (_atBoundary(dir.toDouble())) {
      // 已经在边界（含「页底已对齐、屏幕上就是下一页」）：这一下就是换章，
      // 换完停在那一页，不能再多滚一屏。
      await _crossBoundary(dir);
      return;
    }
    await _animateScroll(dir > 0 ? -_pageStep() : _prevStep());
  }

  /// 「翻一屏但保留一行」的位移量（原版 `calcNextPageOffset`）。
  ///
  /// 原版取的是**屏幕上最后一条可见行**的行顶，把它滚到版心顶端，所以每次翻页都
  /// 保留一行上下文、不会像「硬滚一页高」那样把行切在中间。行高均匀时等价于
  /// 「屏幕底往上退一行」。
  double _pageStep() {
    final lineH = widget.style.fontSize * widget.style.lineHeight;
    // 屏幕底在页内坐标里的位置，退一行就是最后一条完整可见行的行顶。
    final bottom = _offset + _h;
    final lastTop = ((bottom - lineH) / lineH).floorToDouble() * lineH;
    return (lastTop - _offset).clamp(lineH, _h);
  }

  /// 「往回翻一屏但保留一行」的位移量（原版 `calcPrevPageOffset`）。
  ///
  /// 原版取屏幕上第一条可见行的**底线**，滚到版心底 —— 那一行仍然完整可见，
  /// 它上面补满一屏更早的内容。页内行高均匀时退化成「一屏减一行」。
  double _prevStep() {
    final lineH = widget.style.fontSize * widget.style.lineHeight;
    final scrolled = (-_offset / lineH).floorToDouble();
    final firstBottom = (scrolled + 1) * lineH;
    return (_h - (firstBottom + _offset)).clamp(lineH, _h);
  }

  /// 是否已经顶到章边界、继续同方向就该跨章。
  bool _atBoundary(double dir) {
    if (_pages.isEmpty) return true;
    if (dir > 0) {
      return _pageIndex >= _pageCount - 1 && _offset <= -_curHeight + 0.5;
    }
    return _pageIndex <= 0 && _offset >= -0.5;
  }

  /// 在边界上继续同方向：有邻章就跨过去，没有就现取一次，取不到给提示。
  ///
  /// 这个入口只服务「整屏翻页」——拖动/惯性不经过它，由 [_scrollBy] 自然衔接。
  Future<bool> _crossBoundary(int dir) async {
    if (_placeholder || _pages.isEmpty) return false;
    final controller = widget.controller;
    final target = controller.neighborChapter(_chapter, dir);
    if (target == null) {
      _stopScroll(dir);
      return false;
    }
    final from = _chapter;
    if ((dir > 0 ? _nextPages : _prevPages) == null) {
      await _ensureEdge(from, dir);
      if (!mounted || _chapter != from) return false;
    }
    final crossed = dir > 0 ? _crossNext() : _crossPrev();
    if (!crossed) return false;
    _offset = 0;
    setState(() {});
    return true;
  }

  // ------------------------------------------------------------ 渲染

  /// 渲染用的页引用：章号要带上，页面 Widget 的缓存键才是稳定的 ——
  /// 跨章那一帧「原来的下一页」变成「现在的当前页」，键不变就不用重建子树。
  _PageRef? _entryAfter(int steps) {
    if (_pages.isEmpty) return null;
    final index = _pageIndex + steps;
    if (index >= 0 && index < _pages.length) {
      return _PageRef(_chapter, _pages[index], _pageCount, _title);
    }
    if (steps > 0) {
      final edge = _nextPages;
      if (edge == null) return null;
      final i = index - _pages.length;
      if (i >= 0 && i < edge.pages.length) {
        return _PageRef(
          edge.chapterIndex,
          edge.pages[i],
          edge.pageCount,
          edge.title,
        );
      }
    }
    return null;
  }

  Widget _pageWidget(_PageRef ref, Size viewport) {
    final page = ref.page;
    final key =
        '${ref.chapterIndex}:${page.index}:${ref.pageCount}:'
        '${page.height.toStringAsFixed(1)}:${_h.toStringAsFixed(2)}';
    final cached = _pageCache[key];
    if (cached != null) return cached;
    final box = context.findRenderObject() as RenderBox?;
    final content = ReaderPageContent(
      page: page,
      style: widget.style,
      pageCount: ref.pageCount,
      chapterTitle: ref.title,
      // 页边距与页脚由本视图统一处理：页面按自然高度堆叠，页脚固定在版心下方。
      chrome: false,
      // 插图单击：透传全局坐标，换算成阅读区局部坐标后复用同一套分区翻页。
      onImageTapUp: (global) {
        if (box == null || !box.hasSize) return;
        _maybeTap(box.globalToLocal(global), viewport);
      },
      onImageDoubleTap: widget.onImageDoubleTap,
      localImagePath: widget.localImagePath,
      imageTransform: widget.imageTransform,
      imageSourceHeaders: widget.imageSourceHeaders,
    );
    _pageCache[key] = content;
    if (_pageCache.length > _maxCachedPageWidgets) {
      _pageCache.remove(_pageCache.keys.first);
    }
    return content;
  }

  /// 点击分区：原版 3×3 布局，滚动模式下左右列与上下行都是滚动。
  void _handleTap(Offset local, Size viewport) {
    if (widget.menuVisible) {
      widget.onTapCenter();
      return;
    }
    switch (readerTapZoneAt(local, viewport)) {
      case ReaderTapZone.prev:
        unawaited(scrollByPage(-1));
      case ReaderTapZone.next:
        unawaited(scrollByPage(1));
      case ReaderTapZone.menu:
        widget.onTapCenter();
    }
  }

  /// 一次点击的入口：先过 [ReaderTapTracker]，再区分「只是按停滚动」。
  void _maybeTap(Offset local, Size viewport) {
    final abortedScroll = _tap.busyDown;
    if (!_tap.confirm()) return;
    if (abortedScroll) return;
    _handleTap(local, viewport);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        if (_pages.isEmpty || size.height <= 0) {
          return const SizedBox.shrink();
        }
        final contentSize = widget.style.contentSize(size);
        if (contentSize.height != _h) {
          // 视口变了：`ReaderPage` 同帧已调过 `ensureLayout` 重排分页（不广播），
          // 这里当帧把新分页采纳进来，否则下一帧还按旧页高定位。
          _h = contentSize.height;
          _offset = 0;
          _pageCache.clear();
          // 邻章分页是按旧版面算的，控制器那边的记忆也已清空，这里一并丢掉。
          _prevPages = null;
          _nextPages = null;
          final controller = widget.controller;
          if (!controller.chapterLoading &&
              controller.chapterIndex == _chapter &&
              !identical(controller.pages, _pages)) {
            _pages = controller.pages;
            _pageCount = _pages.length;
            _title = controller.chapterTitle;
            _placeholder = false;
            _pageIndex = controller.pageIndex.clamp(
              0,
              math.max(0, _pageCount - 1),
            );
          }
          if (_pageIndex >= _pageCount) {
            _pageIndex = math.max(0, _pageCount - 1);
          }
          unawaited(_prefetch());
        }

        // 原版 drawPage：当前页、下一页、下下页按各自页高首尾相接画出来。
        // 章末短页时屏幕上可能同时出现三页，缺了第三页会在页脚上方露出空白。
        final layers = <Widget>[];
        var top = _offset;
        for (var rel = 0; rel <= 2; rel++) {
          final ref = _entryAfter(rel);
          if (ref == null) break;
          // 只有往下读时才需要画后面的页：它们接在当前页底部。
          if (rel > 0 && top >= _h - 0.5) break;
          layers.add(
            Positioned(
              // 键按「哪一章第几页」而不是槽位 `rel`：跨章那一帧原来的「下一页」
              // 变成「当前页」，键不变 ⇒ 只改位置、不重建文字子树，接缝处不闪。
              key: ValueKey<String>('${ref.chapterIndex}:${ref.page.index}'),
              top: top,
              left: 0,
              right: 0,
              child: _pageWidget(ref, size),
            ),
          );
          top += _heightOf(ref.page);
        }

        return Listener(
          // Listener 不进手势竞技场，只旁观：正文插图自己的 detector 抢走
          // tap 时，这里仍能拿到同一份按下/移动数据。
          behavior: HitTestBehavior.translucent,
          onPointerDown: (event) => _tap.down(
            event,
            busy: _gliding || _sim != null || (_anim?.isAnimating ?? false),
          ),
          onPointerMove: _tap.move,
          onPointerCancel: _tap.cancel,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            // 原版 `ScrollPageDelegate.onScroll` 在超过 system slop 的那一次
            // `setStartPoint(event.x, event.y)`，把起手那点抖动吃掉；对应 Flutter
            // 的 `DragStartBehavior.start`（`.down` 会把 slop 一并计入位移，
            // 手指一动内容就先跳十几像素）。
            dragStartBehavior: DragStartBehavior.start,
            onTapUp: (details) => _maybeTap(details.localPosition, size),
            onVerticalDragStart: _onVerticalDragStart,
            onVerticalDragUpdate: _onVerticalDragUpdate,
            onVerticalDragEnd: _onVerticalDragEnd,
            onVerticalDragCancel: _abortScroll,
            child: Padding(
              padding: widget.style.pagePadding,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: ClipRect(
                      child: Stack(
                        clipBehavior: Clip.hardEdge,
                        children: layers,
                      ),
                    ),
                  ),
                  SizedBox(
                    height: ReaderStyle.footerHeight,
                    child: ReaderPageFooter(
                      style: widget.style,
                      background: widget.style.background,
                      chapterTitle: _title,
                      pageIndex: _pageIndex,
                      pageCount: _pageCount,
                      trailingInset: widget.footerTrailingInset,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 渲染层用的页引用：页本身 + 它属于哪一章（决定页脚与缓存键）。
class _PageRef {
  const _PageRef(this.chapterIndex, this.page, this.pageCount, this.title);

  final int chapterIndex;
  final PageSlice page;
  final int pageCount;
  final String title;
}
