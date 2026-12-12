import 'package:flutter/material.dart';

import '../../../core/widgets/cached_reader_image.dart';
import '../pagination.dart';
import '../reader_controller.dart';
import '../reader_style.dart';
import '../tap_zone.dart';
import 'reader_page_content.dart';

/// 分页翻页区（none / cover / slide / simulation）。
///
/// 自绘而不是 PageView：PageView 只能做 slide，覆盖动画需要「旧页不动、新页压过来」，
/// 而且翻到章末要切换整章数据，用 PageView 的 itemCount 很难表达。
/// 这里只在「章内相邻页」之间做动画，跨章交给 controller（加载态由父级显示）。
class ReaderPager extends StatefulWidget {
  const ReaderPager({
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

  /// 点击正中格（或菜单打开时任意点击）：呼出/关闭菜单。
  final VoidCallback onTapCenter;

  /// 翻到第一章/最后一章的边界还要继续翻时回调（1=向后，-1=向前）。
  /// 父级用来提示「已经是最后一章」，不然用户只看到点击没反应。
  final ValueChanged<int>? onBoundary;

  /// 页脚右端预留宽度：右下角进度角标取代了页脚页码（见 [ReaderPageContent.footerTrailingInset]）。
  final double footerTrailingInset;

  /// 双击正文插图：打开全屏看图（由 ReaderPage 传入，带本章全部图片）。
  final ValueChanged<String>? onImageDoubleTap;

  /// 插图本地缓存路径查询（ReaderController.imagePathOf）。
  final LocalImagePathResolver? localImagePath;

  /// 插图的像素变换查询（ReaderController.planOf）。
  final ImageTransformResolver? imageTransform;

  /// 插图的书源层请求头（ReaderController.imageHeadersOf）。
  final Map<String, String> Function(String url)? imageSourceHeaders;

  @override
  State<ReaderPager> createState() => ReaderPagerState();
}

class ReaderPagerState extends State<ReaderPager>
    with SingleTickerProviderStateMixin {
  static const _duration = Duration(milliseconds: 240);

  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: _duration,
  )..addStatusListener(_onStatus);

  int _dir = 1;
  PageSlice? _from;
  PageSlice? _to;
  bool _turning = false;
  double _dragDx = 0;

  /// 当前翻页动画所属的章号。
  ///
  /// `_from/_to` 是开动画时的页面快照，属于那一章。若动画途中换了章
  /// （菜单下一章 / 朗读翻页 / 边界自动换章），动画结束时会再提交一次
  /// `turnPage`，把新章从第 1 页往后多推一格，画面停在「第 N 页」而菜单
  /// 仍显示刚换过来的页码。发现章号变了就直接丢弃快照。
  int _animChapter = 0;

  /// 点击判定（见 [ReaderTapTracker]）：移动超容差、或按下时有翻页动画在跑都不算点击。
  final ReaderTapTracker _tap = ReaderTapTracker();

  @override
  void initState() {
    super.initState();
    _animChapter = widget.controller.chapterIndex;
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  void _onStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    final dir = _dir;
    // 换章期间跑完的动画：旧页快照已经不属于当前章，提交页码只会把新章推走。
    final stillSameChapter = widget.controller.chapterIndex == _animChapter;
    _turning = false;
    _from = null;
    _to = null;
    _anim.reset();
    // 动画结束才真正提交页码，动画期间 controller.currentPage 仍是旧页，
    // 因此不用担心两套页码打架。
    if (stillSameChapter) widget.controller.turnPage(dir);
    if (mounted) setState(() {});
  }

  /// 供键盘/外部调用。
  void turn(int dir) => _begin(dir);

  /// 跳到本章第 [index] 页（菜单进度条用）。
  ///
  /// 先打断进行中的翻页动画：动画期间 `_from/_to` 是旧页快照，
  /// 直接改页码会让动画结束时又提交一次 `turnPage`，页码被多推一格。
  void jumpToPage(int index) {
    if (_turning) {
      _anim.stop();
      _anim.reset();
      _turning = false;
      _from = null;
      _to = null;
    }
    widget.controller.jumpToPage(index);
    if (mounted) setState(() {});
  }

  void _begin(int dir) {
    if (_turning) return;
    final controller = widget.controller;
    if (controller.chapterLoading) return;
    final target = controller.neighborPage(dir);

    // 章末/章首：下一动作是换章（要等网络），期间必须锁住，
    // 否则快速连点两下会连续 nextChapter 跳过一章。
    if (target == null) {
      final hasChapter = dir > 0
          ? controller.hasNextChapter
          : controller.hasPrevChapter;
      if (!hasChapter) {
        // 全书边界：给提示，别让用户以为点坏了。
        widget.onBoundary?.call(dir);
        return;
      }
      _turning = true;
      controller.turnPage(dir).whenComplete(() {
        _turning = false;
        if (mounted) setState(() {});
      });
      return;
    }

    if (widget.style.pageTurn == PageTurnMode.none) {
      controller.turnPage(dir);
      return;
    }
    setState(() {
      _dir = dir;
      _turning = true;
      _animChapter = controller.chapterIndex;
      _from = controller.currentPage;
      _to = target;
    });
    _anim.forward(from: 0);
  }

  /// 处理一次「翻页点击」：菜单打开时任意点击关菜单，否则按 3×3 分区。
  /// 供外层 detector 与正文插图的单击共用。
  ///
  /// [abortedAnim] 为真表示这一下按下时还在跑翻页动画，只是「按住打断动画」：
  /// 原版 `ReadView.onSingleTapUp` 对中间格有 `if (!isAbortAnim)` 的门槛，
  /// 左右翻页格不受影响。没有这道判断，连续翻页时手指一碰屏幕就弹菜单。
  void _handleTap(Offset localPosition, {bool abortedAnim = false}) {
    if (widget.menuVisible) {
      widget.onTapCenter();
      return;
    }
    final size = widget.controller.viewport;
    // 原版 3×3 分区：只有正中格是菜单，中上/中下也是翻页。
    final zone = readerTapZoneAt(localPosition, size);
    switch (zone) {
      case ReaderTapZone.prev:
        _begin(-1);
      case ReaderTapZone.next:
        _begin(1);
      case ReaderTapZone.menu:
        if (abortedAnim) return;
        widget.onTapCenter();
    }
  }

  /// 一次点击的入口：先过 [ReaderTapTracker]（容差 + 是否在动画中）。
  void _maybeTap(Offset localPosition) {
    final abortedAnim = _tap.busyDown;
    if (!_tap.confirm()) return;
    _handleTap(localPosition, abortedAnim: abortedAnim);
  }

  bool get _animating => _turning || _anim.isAnimating;

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final width = controller.viewport.width;
    return Listener(
      // Listener 不进手势竞技场：正文插图自己的 detector 抢走 tap 时，
      // 这里仍能拿到同一份按下/移动数据。
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) => _tap.down(event, busy: _animating),
      onPointerMove: _tap.move,
      onPointerCancel: _tap.cancel,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (details) => _maybeTap(details.localPosition),
        // 滑动阈值触发：手指/鼠标横拖超过 40px 就翻页。
        // 不做实时跟手，是为了保证覆盖/滑动两种动画的边界行为一致。
        onHorizontalDragStart: widget.menuVisible ? null : (_) => _dragDx = 0,
        onHorizontalDragUpdate: widget.menuVisible
            ? null
            : (details) => _dragDx += details.delta.dx,
        onHorizontalDragEnd: widget.menuVisible
            ? null
            : (_) {
                if (_dragDx < -40) {
                  _begin(1);
                } else if (_dragDx > 40) {
                  _begin(-1);
                }
                _dragDx = 0;
              },
        child: ClipRect(
          child: AnimatedBuilder(
            animation: _anim,
            builder: (context, _) {
              // 动画途中换了章：`_from/_to` 是上一章的页面快照，继续画它们
              // 就是「菜单显示新章第 1 页、画面却是上一章/新章靠后的页面」。
              // 这里直接丢弃快照（同时清 `_turning`，动画跑完也不会再提交页码）。
              if (_turning && controller.chapterIndex != _animChapter) {
                _turning = false;
                _from = null;
                _to = null;
              }
              if (!_turning || _from == null || _to == null) {
                final page = controller.currentPage;
                if (page == null) return const SizedBox.shrink();
                return _page(page, 0);
              }
              return _animatedStack(width, _anim.value);
            },
          ),
        ),
      ),
    );
  }

  Widget _animatedStack(double width, double progress) {
    final from = _from!;
    final to = _to!;
    final slide = widget.style.pageTurn == PageTurnMode.slide;
    final List<Widget> layers;
    if (slide) {
      layers = _dir > 0
          ? [
              _page(from, -progress * width),
              _page(to, (1 - progress) * width, shadow: true),
            ]
          : [
              _page(to, -(1 - progress) * width, shadow: true),
              _page(from, progress * width),
            ];
    } else {
      // cover：旧页静止，新页从侧面盖上来。simulation 暂用同一路径近似，
      // 等有了更细的绘制管线再换成真正的仿真卷曲。
      layers = _dir > 0
          ? [_page(from, 0), _page(to, (1 - progress) * width, shadow: true)]
          : [_page(to, 0), _page(from, progress * width, shadow: true)];
    }
    return Stack(children: layers);
  }

  Widget _page(PageSlice page, double dx, {bool shadow = false}) {
    // 每页必须自带不透明底色：覆盖/滑动动画里两页会重叠，
    // 透明底会让旧页文字从新页下面透出来。
    Widget child = ColoredBox(
      color: widget.style.background.color,
      child: ReaderPageContent(
        page: page,
        style: widget.style,
        pageCount: widget.controller.pageCount,
        chapterTitle: widget.controller.chapterTitle,
        footerTrailingInset: widget.footerTrailingInset,
        // 插图单击：把触点从全局坐标换算到翻页器坐标，复用同一套分区逻辑。
        // 触点来自插图内部的 detector（它认领了 tap），外层 detector 收不到。
        onImageTapUp: (global) {
          final box = context.findRenderObject() as RenderBox?;
          if (box == null || !box.hasSize) return;
          _maybeTap(box.globalToLocal(global));
        },
        onImageDoubleTap: widget.onImageDoubleTap,
        localImagePath: widget.localImagePath,
        imageTransform: widget.imageTransform,
        imageSourceHeaders: widget.imageSourceHeaders,
      ),
    );
    if (shadow) {
      child = DecoratedBox(
        decoration: BoxDecoration(
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.16),
              blurRadius: 14,
              offset: Offset(dx >= 0 ? -3 : 3, 0),
            ),
          ],
        ),
        child: child,
      );
    }
    return Transform.translate(offset: Offset(dx, 0), child: child);
  }
}
