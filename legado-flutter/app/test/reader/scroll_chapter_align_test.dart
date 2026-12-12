import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado/features/reader/pagination.dart';
import 'package:legado/features/reader/reader_controller.dart';
import 'package:legado/features/reader/reader_style.dart';
import 'package:legado/features/reader/widgets/reader_scroll_view.dart';

/// 滚动模式的真值只有 `pageIndex` + `pageOffset`（原版 `ContentTextView`）。
///
/// 这一组锁住三件事：
///   1. 换页的补偿公式（`offset += 旧页高` / `offset -= 新页高`）没有跑偏，
///      且「页高」是页的内容高度（这里 400×600 视口 → 版心 562）；
///   2. 换章之后偏移必须归零 —— 用户报的「菜单第 1 页、画面在第 20 多页」；
///   3. 正文没到位（`chapterLoading`）时不采纳 controller 状态。
void main() {
  /// 与 `ReaderStyle.contentSize` 同口径：600 - 12 - 8 - 18 = 562。
  const pageH = 600.0 - 12 - 8 - ReaderStyle.footerHeight;

  Future<ReaderScrollViewState> pumpReader(
    WidgetTester tester,
    _FakeController controller,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 600,
            child: ReaderScrollView(
              controller: controller,
              style: const ReaderStyle(),
              menuVisible: false,
              onTapCenter: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    return tester.state<ReaderScrollViewState>(find.byType(ReaderScrollView));
  }

  testWidgets('页内滚动：滚过页底加回旧页高，滚过页顶减去旧页高', (tester) async {
    final controller = _FakeController(pages: _pages(20));
    final state = await pumpReader(tester, controller);
    expect(state.debugPageHeight, pageH, reason: '页高回落到版心高');

    // 半页：还停在第 1 页，偏移 -300。
    state.debugScrollBy(-300);
    await tester.pump();
    expect(state.debugPageIndex, 0);
    expect(state.debugOffset, -300);

    // 再往下 400：越过页底 138，页码前进一页、偏移补回 -138。
    state.debugScrollBy(-400);
    await tester.pump();
    expect(state.debugPageIndex, 1, reason: '滚过页底应前进一页');
    expect(
      state.debugOffset,
      -138,
      reason: '-700 + 562 = -138，补偿的是离开的那一页的页高',
    );

    // 往上 200：越过页顶 62，页码后退一页、偏移减掉一页高。
    state.debugScrollBy(200);
    await tester.pump();
    expect(state.debugPageIndex, 0, reason: '滚过页顶应后退一页');
    expect(state.debugOffset, -500, reason: '62 - 562 = -500');
  });

  testWidgets('旧章读到第 17 页后换章：偏移与页码一起归零', (tester) async {
    final controller = _FakeController(pages: _pages(20));
    final state = await pumpReader(tester, controller);

    // 一帧最多归一化 16 次，分两次滚到第 17 页。
    for (var i = 0; i < 2; i++) {
      state.debugScrollBy(-(pageH * 8 + 5));
      await tester.pump();
    }
    expect(state.debugPageIndex, 16, reason: '滚动应同步到第 17 页');
    expect(controller.pageIndex, 16);

    // 原子换章：章号、分页、页码一次到位（加载期间 controller 不会先改章号）。
    controller.setChapter(1, _pages(20));
    controller.poke();
    await tester.pump();

    expect(state.debugChapter, 1);
    expect(state.debugPageIndex, 0, reason: '菜单必须显示第 1 页');
    expect(state.debugOffset, 0, reason: '画面必须回到章首，不能停在旧章那一页');
  });

  testWidgets('正文未到（chapterLoading）时不采纳 controller 状态', (tester) async {
    final controller = _FakeController(pages: _pages(20));
    final state = await pumpReader(tester, controller);

    state.debugScrollBy(-(pageH * 8 + 5));
    await tester.pump();
    expect(state.debugPageIndex, 8);

    // 切章请求已发出、正文还没回来：controller 只会广播 loading，章号不变。
    controller.fakeLoading = true;
    controller.poke();
    await tester.pump();
    expect(state.debugChapter, 0, reason: '加载中画面仍是旧章，不能提前清空');
    expect(state.debugPageIndex, 8);
  });

  testWidgets('手指拖动驱动同一套偏移：拖过一页就前进一页', (tester) async {
    final controller = _FakeController(pages: _pages(20));
    final state = await pumpReader(tester, controller);

    // 手势层必须把位移喂给同一个 `_scrollBy`，不能另起一套滚动状态。
    // 起手那十几像素由 DragStartBehavior.start 吃掉（对齐原版 setStartPoint），
    // 所以位移略小于 700，但一定跨过页底。
    await tester.drag(find.byType(ReaderScrollView), const Offset(0, -700));
    await tester.pump();

    expect(state.debugPageIndex, 1, reason: '拖 700（一页 562）应前进一页');
    expect(
      state.debugOffset,
      allOf(greaterThan(-pageH), lessThan(0)),
      reason: '落点应是新页内部，不归零也不错位',
    );
    expect(controller.pageIndex, 1, reason: '拖动过程要把页码同步给控制器');
  });

  testWidgets('点击右侧整屏翻页：往后翻，且每次保留一行', (tester) async {
    final controller = _FakeController(pages: _pages(20));
    final state = await pumpReader(tester, controller);
    // 行高 = 20 * 1.8 = 36；版心 562 ⇒ 最后一条完整可见行的行顶是 504。
    const step = 14 * 36.0;

    final first = state.scrollByPage(1);
    await tester.pumpAndSettle();
    await first;
    expect(state.debugPageIndex, 0, reason: '第一下只滚到页尾前一行，页面还没换');
    expect(
      state.debugOffset,
      closeTo(-step, 0.5),
      reason: '方向不能取反：往后翻 = 偏移变负',
    );

    final second = state.scrollByPage(1);
    await tester.pumpAndSettle();
    await second;
    expect(state.debugPageIndex, 1, reason: '第二下越过页底，进入下一页');
    expect(
      state.debugOffset,
      closeTo(-(2 * step - pageH), 0.5),
      reason: '仍保留一行，节奏稳定',
    );

    final back = state.scrollByPage(-1);
    await tester.pumpAndSettle();
    await back;
    expect(state.debugPageIndex, 0, reason: '往回翻一页');
    expect(state.debugOffset, lessThan(0));
  });

  testWidgets('键盘下键（scrollByStep 正数）是往下读', (tester) async {
    final controller = _FakeController(pages: _pages(20));
    final state = await pumpReader(tester, controller);

    final done = state.scrollByStep(120);
    await tester.pumpAndSettle();
    await done;
    expect(state.debugOffset, closeTo(-120, 0.5), reason: '正数 = 往下读');
    expect(state.debugPageIndex, 0);
  });
}

List<PageSlice> _pages(int count) {
  return List<PageSlice>.generate(
    count,
    (i) => PageSlice(
      index: i,
      blocks: [
        PageBlock(
          paragraphIndex: i,
          text: '第 $i 页正文',
          endsParagraph: true,
          offset: i * 10,
        ),
      ],
      startOffset: i * 10,
    ),
  );
}

/// 只读替身：滚动视图需要的状态全部来自这几个 getter，
/// 用它就能精确摆出「换章前后」的控制器状态，不必让内核真的去抓网络。
class _FakeController extends ReaderController {
  _FakeController({required List<PageSlice> pages})
    : _fakePages = pages,
      super(bookId: 1, initialChapter: 0, style: const ReaderStyle());

  List<PageSlice> _fakePages;

  int fakePageIndex = 0;
  int fakeChapter = 0;
  bool fakeLoading = false;

  /// 广播一次变更（相当于内核的 notifyListeners）。
  void poke() => notifyListeners();

  void setChapter(int chapter, List<PageSlice> pages, {int pageIndex = 0}) {
    fakeChapter = chapter;
    _fakePages = pages;
    fakePageIndex = pageIndex;
  }

  @override
  List<PageSlice> get pages => _fakePages;

  @override
  int get pageCount => _fakePages.length;

  @override
  int get pageIndex => fakePageIndex;

  @override
  int get chapterIndex => fakeChapter;

  @override
  String get chapterTitle => '第 $fakeChapter 章';

  @override
  bool get chapterLoading => fakeLoading;

  @override
  Size get viewport => const Size(400, 600);

  /// 没有邻章：跨章时会停在边界，正好用来隔离「换页/换章」两条路径。
  @override
  Future<ChapterPages?> chapterPages(int index) async => null;

  @override
  int? neighborChapter(int index, int dir) => null;

  @override
  bool hasChapterBefore(int index) => false;

  @override
  bool hasChapterAfter(int index) => false;

  @override
  bool get hasNextChapter => false;

  @override
  bool get hasPrevChapter => false;

  @override
  void noteScrollPage(int index) {
    fakePageIndex = index.clamp(0, _fakePages.length - 1);
  }

  @override
  void jumpToPage(int index) {
    fakePageIndex = index.clamp(0, _fakePages.length - 1);
    notifyListeners();
  }
}
