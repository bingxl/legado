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

/// 滚动模式：对齐原版 `ReadView` + `ContentTextView` 的滚动模型重写。
///
/// 原版没有列表控件，滚动状态只有两个量：
///   - `pageIndex`：当前页在章内的下标；
///   - `pageOffset`：当前页顶相对视口顶的偏移，范围 `(-页高, 0]`。
///     向下读（前翻）时变负，屏幕同时露出当前页尾部与下一页头部；
///     向上读（回翻）时向 0 靠近，到 0 还继续就是回翻到上一页。
///
/// 换页/换章都只有两步（原版 `ContentTextView.scroll`）：
///   1. `offset < -页高` → 前进一页，并把**旧页高**加回 `offset`；
///   2. `offset > 0` → 后退一页，并把旧页高从 `offset` 里减掉。
/// 跨章复用同一套补偿，所以「翻过章末」与「翻过页底」在视觉上是同一件事，
/// 不需要把邻章塞进列表的「衔接页」补丁。
///
/// 上一版用 ListView 实现：绝对像素偏移与 `pageIndex` 是两套真值，换章时还得
/// 往列表头尾插邻章页并补偿偏移。正文异步到达、页数恰好相同、惯性动画跨过
/// 换章，都会让这两套真值脱钩——表现就是「菜单显示第 1 页、画面停在第 20 多页」。
/// 现在只有一套真值；`controller` 的章/页变化只用来**采纳**，不再用来**对齐**。
class ReaderScrollView extends StatefulWidget {
  const ReaderScrollView({
    super.key,
    required this.controller,
    required this.style,
    required this.menuVisible,
    required this.onTapCenter,
    this.onBoundary,
    this.onImageDoubleTap,
    this.localImagePath,
    this.imageTransform,
  });

  final ReaderController controller;
  final ReaderStyle style;
  final bool menuVisible;
  final VoidCallback onTapCenter;

  /// 到第一章开头 / 最后一章末尾还继续拖时回调（1=向后，-1=向前）。
  final ValueChanged<int>? onBoundary;

  /// 双击正文插图：打开全屏看图。
  final ValueChanged<String>? onImageDoubleTap;

  /// 插图本地缓存路径查询（ReaderController.imagePathOf）。
  final LocalImagePathResolver? localImagePath;

  /// 插图的像素变换查询（ReaderController.planOf）。
  final ImageTransformResolver? imageTransform;

  @override
  State<ReaderScrollView> createState() => ReaderScrollViewState();
}

class ReaderScrollViewState extends State<ReaderScrollView>
    with TickerProviderStateMixin {
  // ------------------------------------------------------------ 滚动真值

  /// 正在展示的章号与分页。可能领先于 controller：本视图刚滚过章末、正文还在
  /// 抓取时，用它预取的边界页顶上（见 [_crossNext]）。
  int _chapter = 0;
  List<PageSlice> _pages = const [];
  int _pageCount = 0;
  String _title = '';
  int _pageIndex = 0;

  /// 当前页顶相对视口顶的偏移（原版 `pageOffset`），恒在 `[-_h, 0]`。
  double _offset = 0;

  /// 一页的高度。分页时版心固定，因此页高等同视口高（原版末页可矮，
  /// 这里统一按满页处理，滚动公式才能只有一支）。
  double _h = 0;

  /// `_pages` 只是邻章的一张边界页（正文未到）。此时不能继续换页/换章。
  bool _tempChapter = false;

  /// 本视图滚过去、正在加载的章号。用来区分「自己滚过去的」和
  /// 「菜单/进度条/朗读从外部切过来的」：前者保留落点，后者回到指定页。
  int? _pendingChapter;

  /// 邻章的边界页，跨章时直接顶上，画面不跳。
  ChapterEdge? _edgePrev;
  ChapterEdge? _edgeNext;
  final Set<int> _edgePending = {};

  /// 渲染过的页 Widget 实例。滚动时每帧都要重建 `Stack`，但页内容只要拿到
  /// 同一个实例，Flutter 就会跳过子树更新 —— 否则每帧重排整页文字。
  final Map<String, Widget> _pageCache = {};
  static const int _pageCacheLimit = 64;

  static const int _maxHops = 8;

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

  /// 本次平滑滚动已经跨过章：剩余位移作废。
  ///
  /// 跨章后可用的只有预取的那一页，继续把剩下的动画位移喂进去会让新章
  /// 被多推一屏（原版 `nextPageByAnim` 的语义就是「正好翻一屏」）。
  bool _animStopRequested = false;

  /// 边界提示的节流：一次长拖会连续触发几十次「到底了」。
  DateTime _boundaryAt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    _adoptFromController();
    widget.controller.addListener(_onControllerChanged);
    // 首帧之后再预取邻章：`edgePage` 依赖版心尺寸，构建期还没有。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _ensureEdge(1);
      if (_pageIndex <= 2) _ensureEdge(-1);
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

  // ------------------------------------------------------------ 采纳 controller 状态

  /// 把 controller 的当前章完整采纳为视图状态。
  ///
  /// 页码直接取 `controller.pageIndex`：视口变化、改字号引起的重排，
  /// `ReaderController._repaginate` 内部已经按「原页首字符偏移」换算过了，
  /// 视图这边再算一次只会两套口径打架。
  void _adoptFromController() {
    final controller = widget.controller;
    _chapter = controller.chapterIndex;
    _pages = controller.pages;
    _pageCount = _pages.length;
    _title = controller.chapterTitle;
    _tempChapter = false;
    _pendingChapter = null;
    _pageIndex = controller.pageIndex.clamp(0, math.max(0, _pageCount - 1));
    _offset = 0;
    _pageCache.clear();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final controller = widget.controller;
    // 正文没到（章号仍是旧的）时内容还是上一章的：此刻采纳会把画面拉回旧章，
    // 也正是上一版「换章先跳到旧页码」的来源。等数据到齐那一次广播再换。
    if (controller.chapterLoading) return;
    // 本视图刚滚过章边界、整章还在抓：此时 controller 的章号仍是**旧章**，
    // 若被别的广播（改字号重排、图片索引变化）带到下面的分支，就会把画面
    // 一秒钟前刚跨过去的新章又拉回旧章。只认「目标章到齐」那一次。
    if (_tempChapter && controller.chapterIndex != _pendingChapter) return;

    if (controller.chapterIndex == _chapter) {
      _adoptSameChapter();
    } else if (controller.chapterIndex == _pendingChapter) {
      _adoptPendingChapter();
    } else {
      // 外部换章（菜单 / 进度条 / 朗读）：落到 controller 指定的页。
      _adoptFromController();
      _dropEdges();
      _ensureEdge(1);
      _ensureEdge(-1);
    }
    setState(() {});
  }

  /// 同章：没有重排就直接返回，否则跟随 controller 重新分页后的页码。
  void _adoptSameChapter() {
    final controller = widget.controller;
    if (identical(controller.pages, _pages) && !_tempChapter) return;
    _pages = controller.pages;
    _pageCount = _pages.length;
    _title = controller.chapterTitle;
    _pageIndex = controller.pageIndex.clamp(0, math.max(0, _pageCount - 1));
    _tempChapter = false;
    _pageCache.clear();
  }

  /// 本视图滚过去的那一章，正文到齐：位置保持（此时就在首页/末页顶部）。
  void _adoptPendingChapter() {
    final controller = widget.controller;
    _chapter = controller.chapterIndex;
    _pages = controller.pages;
    _pageCount = _pages.length;
    _title = controller.chapterTitle;
    _pageIndex = controller.pageIndex.clamp(0, math.max(0, _pageCount - 1));
    _tempChapter = false;
    _pendingChapter = null;
    // 保留偏移：回翻跨章时它是 `-页高 + ε`（末页只露出底部 ε），
    // 归零等于把画面往上顶 ε —— 快速拖动时这一步就是一次可见的跳动。
    if (_h > 0) _offset = _offset.clamp(-_h, 0.0);
    _pageCache.clear();
    _ensureEdge(1);
    _ensureEdge(-1);
  }

  void _dropEdges() {
    _edgePrev = null;
    _edgeNext = null;
  }

  /// 预取邻章的边界页（异步、按方向去重）。
  ///
  /// 只在 controller 与视图同一章且不在加载时才发：`edgePage` 是按 controller
  /// 的当前章算的，视图领先于它时拿到的会是「自己」。
  Future<void> _ensureEdge(int dir) async {
    final controller = widget.controller;
    if (controller.chapterLoading ||
        controller.chapterIndex != _chapter ||
        _tempChapter) {
      return;
    }
    if ((dir < 0 ? _edgePrev : _edgeNext) != null) return;
    if (!_edgePending.add(dir)) return;
    final from = _chapter;
    try {
      final edge = await controller.edgePage(dir);
      if (!mounted || _chapter != from) return;
      if (edge == null) return;
      if (dir < 0 ? _edgePrev != null : _edgeNext != null) return;
      setState(() {
        if (dir < 0) {
          _edgePrev = edge;
        } else {
          _edgeNext = edge;
        }
      });
    } finally {
      _edgePending.remove(dir);
    }
  }

  /// 距章边界还剩几页时提前预取，正常阅读到边界时边界页已在手。
  static const int _prefetchPages = 2;

  void _maybePrefetch() {
    if (_tempChapter) return;
    if (_pageIndex <= _prefetchPages) _ensureEdge(-1);
    if (_pageCount - 1 - _pageIndex <= _prefetchPages) _ensureEdge(1);
  }

  // ------------------------------------------------------------ 滚动核心

  /// 原版 `ContentTextView.scroll(mOffset)`。
  ///
  /// 一次手势/惯性可能滚过好几页，所以用循环把偏移归一化到 `[-_h, 0]`。
  /// 跨章只允许跨一次：跨过去之后可用内容只有预取的那一页。
  void _scrollBy(double dy) {
    if (dy == 0 || _h <= 0 || _pages.isEmpty) return;
    var off = _offset + dy;
    var page = _pageIndex;
    var changed = false;
    var hops = 0;

    while (off > 0 && hops++ < _maxHops) {
      if (!_tempChapter && page > 0) {
        page -= 1;
        off -= _h;
        changed = true;
        continue;
      }
      if (_crossPrev()) {
        page = _pageIndex;
        // 跨章沿用「减掉旧页高」的补偿：屏幕上方那 ε 仍是上一章末页的底部，
        // 下半屏由留在 [_edgeNext] 的「刚离开那一章首页」补齐，画面完全连续。
        off -= _h;
        changed = true;
        // 继续归一化：拖得比一屏还多时剩余位移要落到新章里，
        // 临时章挡不住的部分由下一圈收敛到 0。
        continue;
      }
      off = 0;
      _stopAtBoundary(-1);
      break;
    }

    // 注意是 `<=`：`off` 恰好等于一页高时，当前页已经整页滚出视口，
    // 若还留着 `pageIndex` 不前进，页码就会比画面慢一页。
    while (off <= -_h && hops++ < _maxHops) {
      if (!_tempChapter && page < _pageCount - 1) {
        page += 1;
        off += _h;
        changed = true;
        continue;
      }
      if (_crossNext()) {
        page = _pageIndex;
        off = 0;
        changed = true;
      } else {
        // 停在「页底对齐」：屏幕上接着显示下一页（章末则是下一章首页）。
        off = -_h;
        _stopAtBoundary(1);
      }
      break;
    }

    _offset = off;
    if (changed) {
      _pageIndex = page;
      if (_pageCache.length > _pageCacheLimit) _pageCache.clear();
    }
    _markGliding();
    setState(() {});
    _noteScrollPage();
    _maybePrefetch();
  }

  /// 滚过章末：用预取的「下一章第一页」顶上，再异步抓整章正文。
  bool _crossNext() {
    final controller = widget.controller;
    if (_tempChapter ||
        _pages.isEmpty ||
        controller.chapterLoading ||
        controller.chapterIndex != _chapter) {
      return false;
    }
    final edge = _edgeNext;
    if (edge == null) {
      unawaited(_ensureEdge(1));
      return false;
    }
    // 刚离开的那一页正好是「上一页」，留作对侧边界：往回滚时立即能回去。
    _edgePrev = ChapterEdge(
      chapterIndex: _chapter,
      title: _title,
      page: _pages.last,
      pageCount: _pageCount,
    );
    _chapter = edge.chapterIndex;
    _title = edge.title;
    _pages = [edge.page];
    _pageCount = edge.pageCount;
    _pageIndex = 0;
    _tempChapter = true;
    _pendingChapter = edge.chapterIndex;
    _edgeNext = null;
    _offset = 0;
    _pageCache.clear();
    _animStopRequested = true;
    unawaited(controller.nextChapter(notifyStart: false));
    return true;
  }

  /// 滚过章首：用预取的「上一章最后一页」顶上。
  bool _crossPrev() {
    final controller = widget.controller;
    if (_tempChapter ||
        _pages.isEmpty ||
        controller.chapterLoading ||
        controller.chapterIndex != _chapter) {
      return false;
    }
    final edge = _edgePrev;
    if (edge == null) {
      unawaited(_ensureEdge(-1));
      return false;
    }
    _edgeNext = ChapterEdge(
      chapterIndex: _chapter,
      title: _title,
      page: _pages.first,
      pageCount: _pageCount,
    );
    _chapter = edge.chapterIndex;
    _title = edge.title;
    _pages = [edge.page];
    _pageCount = edge.pageCount;
    // 临时章只有这一页；逻辑页码由 controller 就绪后接管（= pageCount-1）。
    _pageIndex = 0;
    _tempChapter = true;
    _pendingChapter = edge.chapterIndex;
    _edgePrev = null;
    _offset = 0;
    _pageCache.clear();
    _animStopRequested = true;
    unawaited(controller.prevChapter(notifyStart: false));
    return true;
  }

  /// 只写页码不广播（原版也是滚动过程中只更新进度，不重排）。
  void _noteScrollPage() {
    final controller = widget.controller;
    if (_tempChapter ||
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
  /// 临时章（刚跨过去、正文还在抓）不算边界：那时滚不动是因为只有一张
  /// 边界页可用，不是真的到了全书首尾，提示会误导。
  void _stopAtBoundary(int dir) {
    _abortScroll();
    if (_tempChapter) return;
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
  /// 视觉上就是「滑到边界停住」；跨章时由 `_animStopRequested` 提前收尾。
  Future<void> _animateScroll(
    double total, {
    Duration duration = const Duration(milliseconds: 220),
  }) async {
    if (total == 0) return;
    _abortScroll();
    _animStopRequested = false;
    final anim = _anim ??= AnimationController(vsync: this);
    anim.duration = duration;
    _animTotal = total;
    _animLast = 0;
    void step() {
      if (_animStopRequested) {
        _animStopRequested = false;
        if (anim.isAnimating) anim.stop();
        return;
      }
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

  @visibleForTesting
  bool get debugTempChapter => _tempChapter;

  /// 测试用：按像素直接滚动，跳过手势与动画时序。
  @visibleForTesting
  void debugScrollBy(double dy) => _scrollBy(dy);

  /// 菜单进度条：跳到本章第 [index] 页，页顶对齐。
  void jumpToPage(int index) {
    final controller = widget.controller;
    // 临时章期间 controller 还停在旧章，跳页会落到旧章上；等正文到齐再说。
    if (controller.pageCount == 0 || _tempChapter) return;
    final target = index.clamp(0, controller.pageCount - 1);
    controller.jumpToPage(target);
    _pages = controller.pages;
    _pageCount = _pages.length;
    _chapter = controller.chapterIndex;
    _title = controller.chapterTitle;
    _pageIndex = target.clamp(0, math.max(0, _pageCount - 1));
    _tempChapter = false;
    _offset = 0;
    _pageCache.clear();
    setState(() {});
    _maybePrefetch();
  }

  /// 键盘上下键 / 点击上下格：按像素平滑滚动。
  ///
  /// 小步滚动不跨章——否则按住方向键一路滚到章末会莫名其妙换章。
  /// 只有「已经在章首/章末还继续同方向」才衔接邻章，和整屏翻页的手感一致。
  Future<void> scrollByStep(double dy) async {
    if (dy == 0 || _h <= 0) return;
    if (_atBoundary(dy)) {
      if (!await _crossBoundary(dy > 0 ? 1 : -1)) return;
    }
    await _animateScroll(dy, duration: const Duration(milliseconds: 160));
  }

  /// 键盘左右键 / 点击左右格：整屏滚动，到边界再衔接邻章。
  Future<void> scrollByPage(int dir) async {
    if (dir == 0 || _h <= 0) return;
    if (_atBoundary(dir.toDouble())) {
      // 已经在边界（含「页底已对齐、屏幕上就是下一页」）：这一下就是换章，
      // 换完停在那一页，不能再多滚一屏。
      await _crossBoundary(dir);
      return;
    }
    await _animateScroll(dir * _h);
  }

  /// 是否已经顶到章边界、继续同方向就该跨章。
  bool _atBoundary(double dir) {
    if (_pages.isEmpty || _tempChapter) return true;
    if (dir > 0) {
      return _pageIndex >= _pageCount - 1 && _offset <= -_h + 0.5;
    }
    return _pageIndex <= 0 && _offset >= -0.5;
  }

  /// 在边界上继续同方向：有边界页就跨过去（返回 true 让调用方继续滚），
  /// 没有就现取一次，取不到给提示。
  Future<bool> _crossBoundary(int dir) async {
    if (_tempChapter || _pages.isEmpty) return false;
    final controller = widget.controller;
    if (controller.chapterLoading) return false;
    final hasChapter = dir > 0
        ? controller.hasNextChapter
        : controller.hasPrevChapter;
    if (!hasChapter) {
      _stopAtBoundary(dir);
      return false;
    }
    if ((dir > 0 ? _edgeNext : _edgePrev) == null) {
      await _ensureEdge(dir);
      if (!mounted) return false;
    }
    final crossed = dir > 0 ? _crossNext() : _crossPrev();
    if (crossed) {
      _animStopRequested = false;
      setState(() {});
    } else {
      _stopAtBoundary(dir);
    }
    return crossed;
  }

  // ------------------------------------------------------------ 渲染

  /// 单页内容的来源：章内页，或章外那一张边界页。
  (PageSlice, int, String)? _pageEntry(int rel) {
    if (_tempChapter) {
      if (rel == 0 && _pages.isNotEmpty) {
        return (_pages.first, _pageCount, _title);
      }
      if (rel < 0) {
        final edge = _edgePrev;
        if (edge != null) return (edge.page, edge.pageCount, edge.title);
      }
      return null;
    }
    final index = _pageIndex + rel;
    if (index >= 0 && index < _pages.length) {
      return (_pages[index], _pageCount, _title);
    }
    if (rel != 0) {
      final edge = rel < 0 ? _edgePrev : _edgeNext;
      if (edge != null) return (edge.page, edge.pageCount, edge.title);
    }
    return null;
  }

  Widget _pageWidget(int rel, Size viewport) {
    final entry = _pageEntry(rel);
    if (entry == null) return const SizedBox.shrink();
    final (page, count, title) = entry;
    final key = '$_chapter:${page.index}:$count:${_h.toStringAsFixed(2)}';
    final cached = _pageCache[key];
    if (cached != null) return cached;
    final box = context.findRenderObject() as RenderBox?;
    final content = ReaderPageContent(
      page: page,
      style: widget.style,
      pageCount: count,
      chapterTitle: title,
      // 插图单击：透传全局坐标，换算成阅读区局部坐标后复用同一套分区翻页。
      onImageTapUp: (global) {
        if (box == null || !box.hasSize) return;
        _maybeTap(box.globalToLocal(global), viewport);
      },
      onImageDoubleTap: widget.onImageDoubleTap,
      localImagePath: widget.localImagePath,
      imageTransform: widget.imageTransform,
    );
    if (_pageCache.length > _pageCacheLimit) _pageCache.clear();
    _pageCache[key] = content;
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
        if (size.height != _h) {
          // 视口变了：`ReaderPage` 同帧已调过 `ensureLayout` 重排分页（不广播），
          // 这里当帧把新分页采纳进来，否则下一帧还按旧页高定位。
          _h = size.height;
          _offset = 0;
          _pageCache.clear();
          final controller = widget.controller;
          if (!controller.chapterLoading &&
              controller.chapterIndex == _chapter &&
              !identical(controller.pages, _pages)) {
            _pages = controller.pages;
            _pageCount = _pages.length;
            _title = controller.chapterTitle;
            _pageIndex = controller.pageIndex.clamp(
              0,
              math.max(0, _pageCount - 1),
            );
          }
          if (_pageIndex >= _pageCount) {
            _pageIndex = math.max(0, _pageCount - 1);
          }
        }

        final current = _pageWidget(0, size);
        // 只有向下读时才会同时看到两页：`offset` 为负，屏幕上方是当前页尾部、
        // 下方是下一页头部（原版 `ContentTextView.drawPage` 画的就是这两页）。
        final next = _offset < -0.5 ? _pageWidget(1, size) : null;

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
            // 从按下点起算位移：默认的 `.start` 会丢掉识别 slop 那一段，
            // 手指先滑十几像素内容却不动，手感比原版（8dp 就响应）发涩。
            dragStartBehavior: DragStartBehavior.down,
            onTapUp: (details) => _maybeTap(details.localPosition, size),
            onVerticalDragStart: _onVerticalDragStart,
            onVerticalDragUpdate: _onVerticalDragUpdate,
            onVerticalDragEnd: _onVerticalDragEnd,
            onVerticalDragCancel: _abortScroll,
            child: ClipRect(
              child: Stack(
                clipBehavior: Clip.hardEdge,
                children: [
                  Positioned(
                    key: const ValueKey<String>('current'),
                    top: _offset,
                    left: 0,
                    right: 0,
                    height: size.height,
                    child: current,
                  ),
                  if (next != null)
                    Positioned(
                      key: const ValueKey<String>('next'),
                      top: _offset + size.height,
                      left: 0,
                      right: 0,
                      height: size.height,
                      child: next,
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
