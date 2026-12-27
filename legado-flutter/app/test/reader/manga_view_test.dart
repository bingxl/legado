import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado/core/widgets/cached_reader_image.dart';
import 'package:legado/core/widgets/reader_image_error.dart';
import 'package:legado/features/reader/reader_controller.dart';
import 'package:legado/features/reader/reader_style.dart';
import 'package:legado/features/reader/widgets/manga_view.dart';

/// 只实现连续流用得到的接口；不连桥、不写库、不发网络。
class _FakeMangaController extends ReaderController {
  _FakeMangaController({required this.data, required int start})
    : _chapter = start,
      super(bookId: 1, initialChapter: start, style: const ReaderStyle());

  final Map<int, MangaChapterData> data;
  int _chapter;
  int _image = 0;
  final List<(int, int)> follows = [];

  @override
  int get chapterIndex => _chapter;

  @override
  int get imageIndex => _image;

  @override
  bool get isManga => true;

  @override
  MangaChapterData? get currentMangaData => data[_chapter] ?? data.values.first;

  @override
  Future<MangaChapterData?> loadMangaChapter(int index) async => data[index];

  @override
  int? neighborChapter(int index, int dir) {
    final next = index + dir;
    return data.containsKey(next) ? next : null;
  }

  @override
  bool hasChapterAfter(int index) => data.containsKey(index + 1);

  @override
  bool hasChapterBefore(int index) => data.containsKey(index - 1);

  @override
  void followManga(MangaChapterData chapter, int imageIndex) {
    follows.add((chapter.chapterIndex, imageIndex));
    _chapter = chapter.chapterIndex;
    _image = imageIndex;
    notifyListeners();
  }

  @override
  void noteImageIndex(int index, {bool notify = false}) {
    _image = index;
  }

  void jumpTo(int chapter, {int image = 0}) {
    _chapter = chapter;
    _image = image;
    notifyListeners();
  }
}

/// 和阅读页一样监听 controller 并重建 MangaView，覆盖真实 didUpdateWidget 路径。
Widget _app(_FakeMangaController controller) {
  return MaterialApp(
    home: Scaffold(
      backgroundColor: Colors.black,
      body: ListenableBuilder(
        listenable: controller,
        builder: (_, _) => MangaView(
          controller: controller,
          menuVisible: false,
          onTapCenter: () {},
          onBoundary: (_) {},
          textColor: Colors.white,
        ),
      ),
    ),
  );
}

/// 不用 pumpAndSettle：加载占位里的进度圈是无限动画，pumpAndSettle 会超时。
Future<void> _pumpFrames(WidgetTester tester, {int frames = 20}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

void main() {
  late Directory temp;
  late String imagePath;

  setUpAll(() {
    temp = Directory.systemTemp.createTempSync('legado_manga_view_test_');
    final file = File('${temp.path}/page.png');
    // 1x1 透明 PNG，足够让 FileImage 解出宽高比并走完真实图片组件。
    file.writeAsBytesSync(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
        'YAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
      ),
    );
    imagePath = file.path;
  });

  tearDownAll(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  MangaChapterData chapter(int index, int count) {
    final urls = [
      for (var i = 0; i < count; i++) 'https://img.test/$index/$i.jpg',
    ];
    return MangaChapterData(
      chapterIndex: index,
      title: '第 $index 章',
      images: urls,
      imagePaths: {for (final url in urls) url: imagePath},
    );
  }

  testWidgets('拖过章节接缝继续滚动：只更新位置，不换列表也不回到章首', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final controller = _FakeMangaController(
      data: {1: chapter(1, 2), 2: chapter(2, 3)},
      start: 1,
    );
    await tester.pumpWidget(_app(controller));
    // 等图片解出尺寸、布局按真实高度重排。
    await _pumpFrames(tester);

    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    // 拖过第一章末尾，落到下一章第一张图内部。
    expect(scrollable.position.pixels, closeTo(8, 0.5));
    await tester.drag(find.byType(MangaView), const Offset(0, -1250));
    await _pumpFrames(tester);

    expect(controller.chapterIndex, 2);
    expect(controller.follows, isNotEmpty);
    expect(controller.follows.last.$1, 2);
    expect(controller.follows.last.$2, 0);
    // 关键：进入下一章后滚动位置仍在接缝之后，没有被重置回新章顶部 8。
    expect(scrollable.position.pixels, greaterThan(1100));
    expect(scrollable.position.pixels, closeTo(1238, 60));
  });

  testWidgets('反向拖回上一章同样连续，不触发重新加载或位置归零', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final controller = _FakeMangaController(
      data: {1: chapter(1, 2), 2: chapter(2, 3)},
      start: 2,
    );
    controller.noteImageIndex(1);
    await tester.pumpWidget(_app(controller));
    await _pumpFrames(tester);

    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    // 初始落在第 2 章第 2 张图顶部；往上拖回第 1 章末尾。
    final before = scrollable.position.pixels;
    expect(before, greaterThan(800));
    await tester.drag(find.byType(MangaView), const Offset(0, 800));
    await _pumpFrames(tester);

    expect(controller.chapterIndex, 1);
    expect(controller.follows.last.$1, 1);
    expect(scrollable.position.pixels, lessThan(before));
    expect(scrollable.position.pixels, lessThan(1100));
  });

  testWidgets('章节中间多张图同一帧回传尺寸：视口锚点不漂移，仍能滚到下一章', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final controller = _FakeMangaController(
      data: {1: chapter(1, 6), 2: chapter(2, 6)},
      start: 1,
    );
    await tester.pumpWidget(_app(controller));
    await _pumpFrames(tester);

    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    final position = scrollable.position;
    // 未知尺寸占位高度 = 400 / 0.72，图片间距为 0。
    const itemHeight = 400 / 0.72;

    // 逐张滚过去，收集中间几张图的尺寸回调（模拟它们仍未加载完成）。
    final callbacks = <int, ValueChanged<Size>>{};
    for (var i = 1; i <= 4; i++) {
      position.jumpTo(8 + i * itemHeight);
      await tester.pump();
      final image = tester.widget<CachedReaderImage>(
        find.descendant(
          of: find.byKey(ValueKey('1:$i')),
          matching: find.byType(CachedReaderImage),
        ),
      );
      expect(image.onImageSize, isNotNull);
      callbacks[i] = image.onImageSize!;
    }

    // 停在本章最后一张图顶部，然后中间 4 张图在同一帧内集中回传尺寸。
    position.jumpTo(8 + 5 * itemHeight + 10);
    await tester.pump();
    for (var i = 1; i <= 4; i++) {
      callbacks[i]!(const Size(400, 150));
    }
    await tester.pump();

    // 修复前这里会因 SliverList 沿用旧偏移被钳到 700，视口被甩回本章中间。
    // 第 0 张仍是占位高度，第 1~4 张变成 150 高。
    expect(position.pixels, closeTo(8 + itemHeight + 4 * 150 + 10, 0.5));
    expect(find.byKey(const ValueKey('1:5')), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('1:5'))).dy,
      closeTo(-10, 1),
    );

    // 上滑仍能自然进入下一章。
    await tester.drag(find.byType(MangaView), const Offset(0, -800));
    await _pumpFrames(tester);
    expect(controller.follows, isNotEmpty);
    expect(controller.follows.last.$1, 2);
  });

  testWidgets('章中间图片加载失败：章末上滑仍进入下一章，不跳回本章中间', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final broken = MangaChapterData(
      chapterIndex: 1,
      title: '第 1 章',
      // 中间 4 张图地址无效，直接走失败占位；高度保持统一占位。
      images: const ['', '', '', '', '', ''],
    );
    final controller = _FakeMangaController(
      data: {1: broken, 2: chapter(2, 3)},
      start: 1,
    );
    await tester.pumpWidget(_app(controller));
    await _pumpFrames(tester);

    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    final position = scrollable.position;
    const itemHeight = 400 / 0.72;

    // 滚过本章中间，确认失败占位已出现且没有塌成 0 高。
    position.jumpTo(8 + 2 * itemHeight);
    await tester.pump();
    expect(find.byType(ReaderImageErrorTile), findsWidgets);
    expect(
      tester.getSize(find.byKey(const ValueKey('1:2'))).height,
      closeTo(itemHeight, 0.5),
    );

    // 停在本章最后一张图，再上滑越过章节接缝。
    position.jumpTo(8 + 5 * itemHeight);
    await tester.pump();
    final before = position.pixels;
    await tester.drag(find.byType(MangaView), const Offset(0, -800));
    await _pumpFrames(tester);

    expect(controller.follows, isNotEmpty);
    expect(controller.follows.last.$1, 2);
    expect(controller.follows.last.$2, 0);
    expect(controller.imageIndex, 0);
    expect(position.pixels, greaterThan(before));
  });

  testWidgets('目录/菜单外部跳章：窗口重建并把目标图放到视口顶部', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final controller = _FakeMangaController(
      data: {1: chapter(1, 2), 2: chapter(2, 3)},
      start: 1,
    );
    await tester.pumpWidget(_app(controller));
    await _pumpFrames(tester);

    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    controller.jumpTo(2, image: 1);
    await _pumpFrames(tester);

    // 第 2 章第 2 张图的块顶正好落在视口顶部（不依赖图片解码得到的真实高度）。
    expect(scrollable.position.pixels, greaterThan(8));
    final top = tester.getTopLeft(find.byKey(const ValueKey('2:1'))).dy;
    expect(top, closeTo(0, 2));
    // 外部跳章走 resetTo，不应被当成手势跨章再回调 followManga。
    expect(controller.follows, isEmpty);
    expect(controller.chapterIndex, 2);
    expect(controller.imageIndex, 1);
  });
}
