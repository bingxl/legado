import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'reader_controller.dart';

/// 章内两张漫画图之间、以及章与章接缝处的统一间距。
///
/// 接缝不额外加间距或标题块，否则跨章一眼就看得出「换页了」。
const double kMangaImageGap = 0;

/// 整张连续画布顶部留白（与旧 ListView 的 top padding 一致）。
const double kMangaTopPadding = 8;

String mangaImageKey(int chapterIndex, int imageIndex) =>
    '$chapterIndex:$imageIndex';

enum MangaSegmentState { loading, ready, error }

/// 连续流窗口里的一章：可能已加载，也可能只是占位或失败块。
class MangaSegment {
  const MangaSegment({
    required this.chapterIndex,
    required this.state,
    this.data,
    this.error,
  });

  final int chapterIndex;
  final MangaSegmentState state;
  final MangaChapterData? data;
  final String? error;
}

/// 连续流窗口：当前章 + 前后邻章的加载状态。
///
/// 窗口只保留「上一章 / 当前章 / 下一章」。读取数据不改 controller 的当前章；
/// 只有视图滚过章界后才让 controller 跟上，所以预取邻章不会触发页面重建。
class MangaStream extends ChangeNotifier {
  MangaStream(
    this.controller, {
    required int chapterIndex,
    MangaChapterData? seed,
  }) : _activeChapter = chapterIndex {
    if (seed != null && seed.chapterIndex == chapterIndex) {
      _loaded[chapterIndex] = seed;
    }
    _rebuildWindow(notify: false);
  }

  final ReaderController controller;

  int _activeChapter;
  int get activeChapter => _activeChapter;

  List<MangaSegment> _segments = const [];
  List<MangaSegment> get segments => _segments;

  final Map<int, MangaChapterData> _loaded = {};
  final Map<int, String> _errors = {};
  final Set<int> _loading = {};
  final Map<int, int> _tokens = {};

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    for (final index in _tokens.keys.toList(growable: false)) {
      _tokens[index] = (_tokens[index] ?? 0) + 1;
    }
    super.dispose();
  }

  /// 目录/跳页等显式切章：丢掉旧窗口，以目标章为中心重建。
  ///
  /// [seed] 是 controller 刚提交的那一章快照，有它就能在新窗口首帧直接画出
  /// 目标章，不必先闪一下加载占位。
  void resetTo(int chapterIndex, {MangaChapterData? seed, bool notify = true}) {
    if (_disposed) return;
    _activeChapter = chapterIndex;
    for (final index in _tokens.keys.toList(growable: false)) {
      _tokens[index] = (_tokens[index] ?? 0) + 1;
    }
    _loaded.clear();
    _errors.clear();
    _loading.clear();
    if (seed != null && seed.chapterIndex == chapterIndex) {
      _loaded[chapterIndex] = seed;
    }
    _rebuildWindow(notify: notify);
  }

  /// 手势滚进邻章：只换窗口中心，不重载已经接好的章节。
  void followChapter(int chapterIndex) {
    if (_disposed || chapterIndex == _activeChapter) return;
    _activeChapter = chapterIndex;
    _rebuildWindow(notify: true);
  }

  /// 失败块上的「重试」：只重拉这一章，窗口其他部分不动。
  void retry(int chapterIndex) {
    if (_disposed) return;
    if (!_segments.any((s) => s.chapterIndex == chapterIndex)) return;
    _errors.remove(chapterIndex);
    _loading.add(chapterIndex);
    _rebuildSegments();
    notifyListeners();
    _startLoad(chapterIndex);
  }

  void _rebuildWindow({required bool notify}) {
    final previous = controller.neighborChapter(_activeChapter, -1);
    final next = controller.neighborChapter(_activeChapter, 1);
    final desired = <int>[?previous, _activeChapter, ?next]..sort();

    // 只有当当前章就是 controller 刚提交的章时才借它的快照（初始进入 / 显式
    // 跳章）。预取邻章绝不能从这里拿，否则会拿到上一章的旧数据。
    final seed = controller.chapterIndex == _activeChapter
        ? controller.currentMangaData
        : null;
    if (seed != null &&
        seed.chapterIndex == _activeChapter &&
        !_loaded.containsKey(_activeChapter) &&
        !_errors.containsKey(_activeChapter) &&
        !_loading.contains(_activeChapter)) {
      _loaded[_activeChapter] = seed;
    }

    // 被移出窗口的章节：作废还在飞的请求，结果回来也不能再写进窗口。
    for (final index in _tokens.keys.toList(growable: false)) {
      if (!desired.contains(index)) {
        _tokens[index] = (_tokens[index] ?? 0) + 1;
      }
    }
    _loaded.removeWhere((index, _) => !desired.contains(index));
    _errors.removeWhere((index, _) => !desired.contains(index));
    _loading.removeWhere((index) => !desired.contains(index));

    final launches = <int>[];
    for (final index in desired) {
      if (_loaded.containsKey(index) ||
          _errors.containsKey(index) ||
          _loading.contains(index)) {
        continue;
      }
      _loading.add(index);
      launches.add(index);
    }
    _rebuildSegments();
    if (notify) notifyListeners();
    for (final index in launches) {
      _startLoad(index);
    }
  }

  void _rebuildSegments() {
    final previous = controller.neighborChapter(_activeChapter, -1);
    final next = controller.neighborChapter(_activeChapter, 1);
    final order = <int>[?previous, _activeChapter, ?next]..sort();
    final out = <MangaSegment>[];
    for (final index in order) {
      final data = _loaded[index];
      final error = _errors[index];
      if (data != null) {
        out.add(
          MangaSegment(
            chapterIndex: index,
            state: MangaSegmentState.ready,
            data: data,
          ),
        );
      } else if (error != null) {
        out.add(
          MangaSegment(
            chapterIndex: index,
            state: MangaSegmentState.error,
            error: error,
          ),
        );
      } else {
        out.add(
          MangaSegment(chapterIndex: index, state: MangaSegmentState.loading),
        );
      }
    }
    _segments = List<MangaSegment>.unmodifiable(out);
  }

  void _startLoad(int index) {
    final token = (_tokens[index] ?? 0) + 1;
    _tokens[index] = token;
    unawaited(_load(index, token));
  }

  Future<void> _load(int index, int token) async {
    MangaChapterData? data;
    String? error;
    try {
      data = await controller.loadMangaChapter(index);
      if (data == null) error = '这一章不是图片章';
    } catch (e) {
      error = '$e';
    }
    if (_disposed || _tokens[index] != token || !_loading.contains(index)) {
      return;
    }
    _loading.remove(index);
    if (data != null) {
      _loaded[index] = data;
      _errors.remove(index);
    } else {
      _errors[index] = error ?? '加载失败';
    }
    // 加载期间窗口可能已被 reset/follow 换掉：按最新 active 重算，不能把
    // 旧窗口的键重新塞回去。
    _rebuildSegments();
    if (index == _activeChapter) {
      _rebuildWindow(notify: false);
    }
    notifyListeners();
  }
}

/// 连续画布上的一个布局块：一张图、一个章节加载占位或失败块。
class MangaLayoutItem {
  const MangaLayoutItem({
    required this.key,
    required this.chapterIndex,
    required this.state,
    required this.start,
    required this.height,
    required this.imageHeight,
    this.imageIndex,
  });

  final String key;
  final int chapterIndex;

  /// null 表示这是整章的加载/失败块。
  final int? imageIndex;
  final MangaSegmentState state;
  final double start;
  final double height;
  final double imageHeight;

  double get end => start + height;
  bool get isImage => imageIndex != null;

  /// 图片属于本章第几张；占位块没有可靠的章内位置。
  int? get position => imageIndex;
}

/// 视口顶部当前对应的锚点：哪一块、落在块内多少像素。
class MangaAnchor {
  const MangaAnchor(this.key, this.localOffset);

  final String key;
  final double localOffset;
}

/// 把连续流拍平成可测量的纵向布局。
///
/// 这一层是纯函数：图片宽度固定为屏幕宽，已知宽高比就按真实高度占位；
/// 宽高比未知时用稳定的占位高度，绝不先画一个「猜的高度」再让图片撑开。
/// 滚动偏移的保持、跨章不跳动、上方内容加载后不顶走当前画面，全部由这里的
/// 稳定 key + [anchorAt] / [offsetForAnchor] 计算，不依赖 RenderObject。
class MangaLayout {
  const MangaLayout._(this.items, this.contentHeight);

  final List<MangaLayoutItem> items;
  final double contentHeight;

  static const double _unknownImageAspect = 0.72;

  static MangaLayout build({
    required List<MangaSegment> segments,
    required Map<String, double> aspects,
    required double width,
    required double viewportHeight,
  }) {
    final safeWidth = width > 0 ? width : 1.0;
    final safeHeight = viewportHeight > 0 ? viewportHeight : 1.0;
    final placeholderHeight = safeWidth / _unknownImageAspect;
    final loadingHeight = math.max(safeHeight * 0.55, 280.0);
    const errorHeight = 200.0;

    var cursor = kMangaTopPadding;
    final items = <MangaLayoutItem>[];
    for (final segment in segments) {
      if (segment.state == MangaSegmentState.ready && segment.data != null) {
        final data = segment.data!;
        for (var i = 0; i < data.images.length; i++) {
          final aspect = aspects[mangaImageKey(segment.chapterIndex, i)];
          final imageHeight = aspect != null && aspect > 0
              ? safeWidth / aspect
              : placeholderHeight;
          final height = imageHeight + kMangaImageGap;
          items.add(
            MangaLayoutItem(
              key: mangaImageKey(segment.chapterIndex, i),
              chapterIndex: segment.chapterIndex,
              imageIndex: i,
              state: MangaSegmentState.ready,
              start: cursor,
              height: height,
              imageHeight: imageHeight,
            ),
          );
          cursor += height;
        }
      } else {
        final isError = segment.state == MangaSegmentState.error;
        final imageHeight = isError ? errorHeight : loadingHeight;
        final height = imageHeight + kMangaImageGap;
        items.add(
          MangaLayoutItem(
            key: '${isError ? 'error' : 'loading'}:${segment.chapterIndex}',
            chapterIndex: segment.chapterIndex,
            state: segment.state,
            start: cursor,
            height: height,
            imageHeight: imageHeight,
          ),
        );
        cursor += height;
      }
    }
    return MangaLayout._(List<MangaLayoutItem>.unmodifiable(items), cursor);
  }

  double maxScroll(double viewportHeight) =>
      math.max(0.0, contentHeight - viewportHeight);

  int indexAt(double offset) {
    if (items.isEmpty) return -1;
    // 顶部留白或滚动惯性越过末端时，分别落到首/末块，避免 active 抖动。
    if (offset <= items.first.start) return 0;
    if (offset >= items.last.end) return items.length - 1;
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (offset >= item.start && offset < item.end) return i;
      // 块与块之间没有空隙，这里只防御浮点误差。
      if (offset < item.start) return i;
    }
    return items.length - 1;
  }

  MangaLayoutItem? itemAt(double offset) {
    final index = indexAt(offset);
    return index < 0 ? null : items[index];
  }

  MangaLayoutItem? itemByKey(String key) {
    for (final item in items) {
      if (item.key == key) return item;
    }
    return null;
  }

  /// 记住视口顶部落在哪一块、块内偏移多少。动画或加载导致布局重排后，
  /// 用同一块 + 同一块内偏移滚回去，用户画面就不会被顶走。
  MangaAnchor? anchorAt(double offset) {
    final item = itemAt(offset);
    if (item == null) return null;
    return MangaAnchor(item.key, offset - item.start);
  }

  double? offsetForAnchor(MangaAnchor anchor) {
    final item = itemByKey(anchor.key);
    if (item == null) return null;
    return item.start + anchor.localOffset;
  }

  /// 布局变化后把旧锚点映射回新滚动偏移。
  ///
  /// 锚点块不在新布局里（例如目标章被显式跳走）返回 null，由调用方决定新落点。
  double? restoreAnchor(MangaAnchor anchor, {required double viewportHeight}) {
    final raw = offsetForAnchor(anchor);
    if (raw == null) return null;
    return raw.clamp(0.0, maxScroll(viewportHeight));
  }
}
