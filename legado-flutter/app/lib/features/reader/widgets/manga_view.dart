import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/widgets/cached_reader_image.dart';
import '../../../core/widgets/reader_image_error.dart';
import '../manga_stream.dart';
import '../reader_controller.dart';
import '../tap_zone.dart';
import 'overscroll_accumulator.dart';

/// 网络漫画阅读视图：把相邻章节接在同一张连续画布上。
///
/// 与旧实现最大的区别：跨章不是「换掉当前 ListView 再 jumpTo(0)」，而是
/// 窗口里已经接好了下一章 / 上一章，用户只是沿着同一张长画布继续滚。章节
/// 切换只更新 controller 的位置与进度，不重建、不重置滚动偏移。
class MangaView extends StatefulWidget {
  const MangaView({
    super.key,
    required this.controller,
    required this.menuVisible,
    required this.onTapCenter,
    required this.onBoundary,
    required this.textColor,
    this.onImageDoubleTap,
  });

  final ReaderController controller;
  final bool menuVisible;
  final VoidCallback onTapCenter;
  final ValueChanged<int>? onBoundary;
  final Color textColor;
  final void Function(MangaChapterData chapter, int imageIndex)?
  onImageDoubleTap;

  @override
  State<MangaView> createState() => MangaViewState();
}

class MangaViewState extends State<MangaView> {
  late final MangaStream _stream;
  ScrollController? _scroll;

  double _width = 0;
  double _viewportHeight = 0;

  /// 与当前滚动偏移一一对应的布局快照。
  ///
  /// 每次几何数据变化（窗口增删章节、图片尺寸到达）后都在 [_mutateGeometry]
  /// 里同步更新，和 `correctPixels` 写回的偏移保持同一版本。不能只在 build
  /// 里更新：同一帧内可能有多张图先后回传尺寸，若继续拿上一帧的旧布局算
  /// 锚点，第二次回传就会按错位的偏移定位，把视口甩回本章中间。
  ///
  /// 连续流是先改 `_stream` 数据、再 notify 视图，所以 `_onStreamChanged`
  /// 到达时 stream 已经是新窗口；旧锚点也必须来自这里保存的上一版布局。
  MangaLayout? _currentLayout;

  /// `章号:图序 -> 宽高比`。只存比例，不保存解码后的图片。
  final Map<String, double> _aspects = {};

  int _reportedChapter = -1;
  int _reportedImage = -1;
  int _initialImage = 0;

  final ReaderTapTracker _tap = ReaderTapTracker();
  final OverscrollAccumulator _overscroll = OverscrollAccumulator();
  bool _gliding = false;
  Timer? _glideTimer;

  @override
  void initState() {
    super.initState();
    final controller = widget.controller;
    _stream = MangaStream(
      controller,
      chapterIndex: controller.chapterIndex,
      seed: controller.currentMangaData,
    )..addListener(_onStreamChanged);
    _reportedChapter = controller.chapterIndex;
    _reportedImage = controller.imageIndex;
    _initialImage = controller.imageIndex;
  }

  @override
  void didUpdateWidget(covariant MangaView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) return;
    final controller = widget.controller;
    // 连续滚动内部的章节跟随会先更新 _stream，再更新 controller，因此这里
    // 两者相等；只有目录/跳页/菜单切章造成的「controller 领先」才需要重置窗口。
    if (!controller.chapterLoading &&
        controller.chapterIndex != _stream.activeChapter) {
      _jumpToControllerChapter();
    }
  }

  @override
  void dispose() {
    _stream.removeListener(_onStreamChanged);
    _stream.dispose();
    _scroll?.removeListener(_onScroll);
    _scroll?.dispose();
    _glideTimer?.cancel();
    super.dispose();
  }

  void _jumpToControllerChapter() {
    final controller = widget.controller;
    final chapter = controller.chapterIndex;
    final image = controller.imageIndex;
    _reportedChapter = chapter;
    _reportedImage = image;
    // didUpdateWidget 发生在 build 阶段：resetTo 不能同步 notify 回来 setState。
    // 父级这次 notify 本来就会重建本 widget，后续邻章加载完成再正常通知。
    _stream.resetTo(chapter, seed: controller.currentMangaData, notify: false);
    _pruneAspectsTo(_stream.segments.map((s) => s.chapterIndex).toSet());
    if (_width <= 0) return;
    final layout = _layoutFor(_width, _viewportHeight);
    _currentLayout = layout;
    final target = layout.itemByKey(mangaImageKey(chapter, image));
    final scroll = _scroll;
    if (target == null || scroll == null || !scroll.hasClients) return;
    final offset = layout.restoreAnchor(
      MangaAnchor(target.key, 0),
      viewportHeight: _viewportHeight,
    );
    if (offset != null) scroll.position.correctPixels(offset);
  }

  void _markGliding() {
    _gliding = true;
    _glideTimer?.cancel();
    _glideTimer = Timer(const Duration(milliseconds: 150), () {
      if (mounted) _gliding = false;
    });
  }

  bool get _busyAtDown => _gliding;

  void _maybeToggleMenu() {
    final abortedGlide = _tap.busyDown;
    if (!_tap.confirm()) return;
    if (abortedGlide) return;
    widget.onTapCenter();
  }

  MangaLayout _layoutFor(double width, double height) {
    return MangaLayout.build(
      segments: _stream.segments,
      aspects: _aspects,
      width: width,
      viewportHeight: height,
    );
  }

  MangaChapterData? _dataOf(int chapterIndex) {
    for (final segment in _stream.segments) {
      if (segment.chapterIndex == chapterIndex) return segment.data;
    }
    return null;
  }

  /// 把旧锚点映射到新布局；若锚点所在的加载块刚变成真实图片，改用该章
  /// 第一张图的开头，保证用户仍从这一章开头往下看。
  double? _resolveAnchor(MangaLayout layout, MangaAnchor? anchor) {
    if (anchor == null) return null;
    var target = layout.offsetForAnchor(anchor);
    if (target == null) {
      final colon = anchor.key.indexOf(':');
      final prefix = colon < 0 ? anchor.key : anchor.key.substring(0, colon);
      final isBlock = prefix == 'loading' || prefix == 'error';
      if (isBlock && colon >= 0) {
        final chapter = int.tryParse(anchor.key.substring(colon + 1));
        if (chapter != null) {
          for (final item in layout.items) {
            if (item.chapterIndex == chapter) {
              target = item.start;
              break;
            }
          }
        }
      }
    }
    if (target == null) {
      // 原锚点整章都已被移出窗口（例如显式跳章）时，保持当前滚动值，
      // 由上层的目标章定位接管。
      final scroll = _scroll;
      if (scroll != null && scroll.hasClients) {
        return scroll.position.pixels.clamp(
          0.0,
          layout.maxScroll(_viewportHeight),
        );
      }
      return null;
    }
    return target.clamp(0.0, layout.maxScroll(_viewportHeight));
  }

  /// 任何会改变布局高度的操作（图片尺寸到达、窗口插入/回收章节）都走这里：
  /// 先记锚点、再改数据、最后把锚点映射回新偏移。偏移用 `correctPixels`
  /// 在下一帧布局**之前**同步写入，不会先画一帧错位再补跳。
  ///
  /// 旧布局必须取 [_currentLayout]，不能用上一次 build 的布局：同一帧内可能
  /// 连续来多次图片尺寸，每次都把布局与偏移同步推进，下一次才能对上号。
  void _mutateGeometry(VoidCallback mutate) {
    final oldLayout = _currentLayout ?? _layoutFor(_width, _viewportHeight);
    final scroll = _scroll;
    final offset = scroll?.hasClients == true ? scroll!.position.pixels : 0.0;
    final anchor = oldLayout.anchorAt(offset);
    mutate();
    final newLayout = _layoutFor(_width, _viewportHeight);
    final target = _resolveAnchor(newLayout, anchor);
    _currentLayout = newLayout;
    if (target != null && scroll != null && scroll.hasClients) {
      final position = scroll.position;
      if ((position.pixels - target).abs() > 0.01) {
        position.correctPixels(target);
      }
    }
  }

  void _pruneAspectsTo(Set<int> allowed) {
    _aspects.removeWhere((key, _) {
      final colon = key.indexOf(':');
      final chapter = colon < 0 ? null : int.tryParse(key.substring(0, colon));
      return chapter == null || !allowed.contains(chapter);
    });
  }

  void _onStreamChanged() {
    if (!mounted) return;
    final allowed = _stream.segments.map((s) => s.chapterIndex).toSet();
    _mutateGeometry(() => _pruneAspectsTo(allowed));
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onScroll();
    });
  }

  void _onImageSize(int chapter, int imageIndex, Size size) {
    if (!mounted || size.width <= 0 || size.height <= 0) return;
    final aspect = size.width / size.height;
    final key = mangaImageKey(chapter, imageIndex);
    final old = _aspects[key];
    if (old != null && (old - aspect).abs() < 0.001) return;
    _mutateGeometry(() => _aspects[key] = aspect);
    setState(() {});
  }

  void _onScroll() {
    final scroll = _scroll;
    if (scroll == null || !scroll.hasClients) return;
    final layout = _layoutFor(_width, _viewportHeight);
    final item = layout.itemAt(scroll.position.pixels + 0.5);
    if (item == null ||
        !item.isImage ||
        item.state != MangaSegmentState.ready) {
      return;
    }
    final chapter = item.chapterIndex;
    final image = item.imageIndex!;
    final data = _dataOf(chapter);
    if (data == null) return;
    if (_reportedChapter == chapter &&
        _reportedImage == image &&
        widget.controller.chapterIndex == chapter) {
      return;
    }
    _reportedChapter = chapter;
    _reportedImage = image;
    if (widget.controller.chapterIndex != chapter) {
      // 先让窗口中心跟上，再提交 controller。controller 的 notify 会触发
      // didUpdateWidget，此时 stream.activeChapter 已相等，不会被误判成
      // 外部跳章而重建画布。
      _stream.followChapter(chapter);
      widget.controller.followManga(data, image);
    } else {
      widget.controller.noteImageIndex(image, notify: widget.menuVisible);
    }
  }

  /// 菜单进度条拖动：只在当前章内定位到第 [index] 张图。
  void scrollToImage(int index) {
    final scroll = _scroll;
    if (scroll == null || !scroll.hasClients) return;
    final data = _dataOf(_stream.activeChapter);
    if (data == null || data.images.isEmpty) return;
    final targetImage = index.clamp(0, data.images.length - 1);
    final layout = _layoutFor(_width, _viewportHeight);
    final item = layout.itemByKey(
      mangaImageKey(data.chapterIndex, targetImage),
    );
    if (item == null) return;
    unawaited(
      scroll
          .animateTo(
            item.start.clamp(0.0, layout.maxScroll(_viewportHeight)),
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
          )
          .then((_) {
            if (!mounted) return;
            widget.controller.noteImageIndex(targetImage, notify: true);
            _onScroll();
          }),
    );
  }

  Future<void> scrollByStep(double dy) async {
    final scroll = _scroll;
    if (scroll == null || !scroll.hasClients || dy == 0) return;
    final position = scroll.position;
    final max = position.maxScrollExtent;
    final boundary = dy > 0 ? max : 0.0;
    final atEdge = dy > 0
        ? position.pixels >= max - 0.5
        : position.pixels <= 0.5;
    if (atEdge) {
      final hasNext = dy > 0
          ? widget.controller.hasChapterAfter(_stream.activeChapter)
          : widget.controller.hasChapterBefore(_stream.activeChapter);
      if (!hasNext) widget.onBoundary?.call(dy > 0 ? 1 : -1);
      return;
    }
    final target = (position.pixels + dy).clamp(0.0, boundary);
    await scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOut,
    );
  }

  Future<void> scrollByPage(int dir) async {
    final scroll = _scroll;
    if (scroll == null || !scroll.hasClients) return;
    final position = scroll.position;
    final max = position.maxScrollExtent;
    final target = (position.pixels + dir * position.viewportDimension).clamp(
      0.0,
      max,
    );
    await scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
    if (!mounted) return;
    final p = scroll.position;
    final atEnd = p.pixels >= p.maxScrollExtent - 1;
    final atStart = p.pixels <= 1;
    if (dir > 0 && atEnd) {
      if (!widget.controller.hasChapterAfter(_stream.activeChapter)) {
        widget.onBoundary?.call(1);
      }
    } else if (dir < 0 && atStart) {
      if (!widget.controller.hasChapterBefore(_stream.activeChapter)) {
        widget.onBoundary?.call(-1);
      }
    }
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    _markGliding();
    final dir = _overscroll.accept(notification);
    if (dir != 0) {
      _overscroll.reset();
      final hasNext = dir > 0
          ? widget.controller.hasChapterAfter(_stream.activeChapter)
          : widget.controller.hasChapterBefore(_stream.activeChapter);
      // 中间章节边界现在只是同一张画布上的普通位置，绝不会滚到边界；
      // 真正能产生 overscroll 的只有全书首尾，或下一章还在加载的占位尽头。
      if (!hasNext) widget.onBoundary?.call(dir);
    }
    return false;
  }

  ScrollController _ensureScroll(double width, double viewportHeight) {
    _width = width;
    _viewportHeight = viewportHeight;
    final existing = _scroll;
    if (existing != null) return existing;
    final layout = _layoutFor(width, viewportHeight);
    final data = _dataOf(_stream.activeChapter);
    var initial = 0.0;
    if (data != null && data.images.isNotEmpty) {
      final index = _initialImage.clamp(0, data.images.length - 1);
      final item = layout.itemByKey(mangaImageKey(data.chapterIndex, index));
      if (item != null) {
        initial = item.start.clamp(0.0, layout.maxScroll(viewportHeight));
      }
    }
    final controller = ScrollController(initialScrollOffset: initial)
      ..addListener(_onScroll);
    _scroll = controller;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onScroll();
    });
    return controller;
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth > 0
            ? constraints.maxWidth
            : screen.width;
        final viewportHeight = constraints.maxHeight > 0
            ? constraints.maxHeight
            : screen.height;
        final scroll = _ensureScroll(width, viewportHeight);
        final layout = _layoutFor(width, viewportHeight);
        _currentLayout = layout;
        final items = layout.items;
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (event) => _tap.down(event, busy: _busyAtDown),
          onPointerMove: _tap.move,
          onPointerCancel: _tap.cancel,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (_) => _maybeToggleMenu(),
            child: NotificationListener<ScrollNotification>(
              onNotification: _onScrollNotification,
              child: ListView.builder(
                controller: scroll,
                padding: const EdgeInsets.only(top: kMangaTopPadding),
                // 高度完全由 MangaLayout 决定。显式给出 itemExtentBuilder，让
                // SliverVariedExtentList 每次按当前布局重算子项偏移；否则普通
                // SliverList 会沿用旧 layoutOffset，章内图片尺寸集中回传时
                // 产生 scrollOffsetCorrection / 边界钳制，把视口甩回本章中间。
                itemExtentBuilder: (index, _) => items[index].height,
                // 预取一屏多，跨章接缝前后不会空。
                cacheExtent: math.max(viewportHeight, screen.height),
                itemCount: items.length,
                itemBuilder: (context, index) {
                  final item = items[index];
                  if (!item.isImage) {
                    return _MangaChapterBlock(
                      key: ValueKey(item.key),
                      item: item,
                      textColor: widget.textColor,
                      onRetry: item.state == MangaSegmentState.error
                          ? () => _stream.retry(item.chapterIndex)
                          : null,
                    );
                  }
                  final data = _dataOf(item.chapterIndex);
                  if (data == null) {
                    return SizedBox(
                      key: ValueKey(item.key),
                      height: item.height,
                    );
                  }
                  final imageIndex = item.imageIndex!;
                  final aspect = _aspects[item.key];
                  return _MangaImageBlock(
                    key: ValueKey(item.key),
                    chapter: data,
                    imageIndex: imageIndex,
                    width: width,
                    imageHeight: item.imageHeight,
                    totalHeight: item.height,
                    aspect: aspect,
                    textColor: widget.textColor,
                    onSize: (size) =>
                        _onImageSize(item.chapterIndex, imageIndex, size),
                    onTap: _maybeToggleMenu,
                    onDoubleTap: widget.onImageDoubleTap == null
                        ? null
                        : () => widget.onImageDoubleTap!(data, imageIndex),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }
}

class _MangaImageBlock extends StatelessWidget {
  const _MangaImageBlock({
    super.key,
    required this.chapter,
    required this.imageIndex,
    required this.width,
    required this.imageHeight,
    required this.totalHeight,
    required this.aspect,
    required this.textColor,
    required this.onSize,
    required this.onTap,
    this.onDoubleTap,
  });

  final MangaChapterData chapter;
  final int imageIndex;
  final double width;
  final double imageHeight;
  final double totalHeight;
  final double? aspect;
  final Color textColor;
  final ValueChanged<Size> onSize;
  final VoidCallback onTap;
  final VoidCallback? onDoubleTap;

  @override
  Widget build(BuildContext context) {
    final url = chapter.images[imageIndex];
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final cacheWidth = (width * dpr).round();
    final known = aspect != null;
    final placeholder = Container(
      color: textColor.withValues(alpha: 0.04),
      alignment: Alignment.center,
      child: SizedBox(
        width: 22,
        height: 22,
        child: CircularProgressIndicator(
          strokeWidth: 2,
          color: textColor.withValues(alpha: 0.35),
        ),
      ),
    );
    final image = CachedReaderImage(
      url: url,
      localPath: chapter.pathOf(url),
      transform: chapter.planOf(url),
      sourceHeaders: chapter.imageHeaders,
      width: width,
      height: imageHeight,
      fit: known ? BoxFit.fill : BoxFit.contain,
      filterQuality: FilterQuality.medium,
      cacheWidth: cacheWidth > 0 ? cacheWidth : null,
      semanticLabel: '第 ${imageIndex + 1} 页',
      // 已知尺寸后就不再重复挂解析监听；未知时先解析准确宽高，再换真实高度。
      onImageSize: known ? null : onSize,
      errorBuilder: (context, error, stackTrace, retry) => Center(
        child: ReaderImageErrorTile(
          onRetry: retry,
          message: '第 ${imageIndex + 1} 页加载失败',
          color: textColor,
          iconSize: 32,
          background: textColor.withValues(alpha: 0.04),
          borderColor: textColor.withValues(alpha: 0.2),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: kMangaImageGap),
      child: SizedBox(
        width: width,
        height: imageHeight,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          onDoubleTap: onDoubleTap,
          child: Stack(
            fit: StackFit.expand,
            children: [if (!known) placeholder, image],
          ),
        ),
      ),
    );
  }
}

class _MangaChapterBlock extends StatelessWidget {
  const _MangaChapterBlock({
    super.key,
    required this.item,
    required this.textColor,
    this.onRetry,
  });

  final MangaLayoutItem item;
  final Color textColor;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final isError = item.state == MangaSegmentState.error;
    return Padding(
      padding: const EdgeInsets.only(bottom: kMangaImageGap),
      child: SizedBox(
        height: item.imageHeight,
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: textColor.withValues(alpha: 0.04),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: textColor.withValues(alpha: 0.12)),
          ),
          child: isError
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.broken_image_outlined,
                      color: textColor.withValues(alpha: 0.55),
                      size: 32,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '章节加载失败',
                      style: TextStyle(
                        color: textColor.withValues(alpha: 0.7),
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton(
                      onPressed: onRetry,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: textColor,
                      ),
                      child: const Text('重试'),
                    ),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: textColor.withValues(alpha: 0.4),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      '正在加载章节…',
                      style: TextStyle(
                        color: textColor.withValues(alpha: 0.55),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
