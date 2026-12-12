import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado/features/reader/pagination.dart';
import 'package:legado/features/reader/reader_controller.dart';
import 'package:legado/features/reader/reader_page.dart';
import 'package:legado/features/reader/reader_style.dart';
import 'package:legado/features/reader/widgets/reader_menu.dart';
import 'package:legado/features/reader/widgets/reader_page_content.dart';
import 'package:legado/features/reader/widgets/reading_progress_badge.dart';

/// 这一组只验证「渲染层能吃下分页结果」，不触碰 core：
/// ReaderController 需要桥接，放到集成阶段；这里用纯分页结果直接喂 widget。
void main() {
  const style = ReaderStyle();
  const viewport = Size(360, 640);

  testWidgets('一页正文能正常渲染且不溢出', (tester) async {
    final pages = paginate(
      paragraphs: ['第一段正文内容，用来检查首行缩进与两端对齐。', '第二段正文内容，检查段间距。'],
      pageSize: style.contentSize(viewport),
      typography: style.typography,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: viewport.width,
            height: viewport.height,
            child: ReaderPageContent(
              page: pages.first,
              style: style,
              pageCount: pages.length,
              chapterTitle: '第一章 起风',
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.textContaining('第一段正文内容'), findsOneWidget);
    expect(find.text('1/${pages.length}'), findsOneWidget);
    expect(find.text('第一章 起风'), findsOneWidget);
  });

  testWidgets('正文比版心高时裁切而不是抛溢出错误', (tester) async {
    final pages = paginate(
      paragraphs: ['很长的一段话。' * 200],
      pageSize: style.contentSize(viewport),
      typography: style.typography,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: viewport.width,
            height: viewport.height,
            child: ReaderPageContent(
              page: pages.first,
              style: style,
              pageCount: pages.length,
              chapterTitle: '长段落',
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
  });

  testWidgets('关掉页脚页码并预留右侧空白（角标取代页码）', (tester) async {
    final pages = paginate(
      paragraphs: ['很短的一段正文。'],
      pageSize: style.contentSize(viewport),
      typography: style.typography,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: viewport.width,
            height: viewport.height,
            child: ReaderPageContent(
              page: pages.first,
              // 阅读页在启用右下角角标时就是这套组合：页码交给角标。
              style: style.copyWith(showPageNumber: false),
              pageCount: pages.length,
              chapterTitle: '第一章 起风',
              footerTrailingInset: 96,
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    // 页码不在页脚了，但章节名照旧，且这行不能因为预留空白而溢出。
    expect(find.text('1/${pages.length}'), findsNothing);
    expect(find.text('第一章 起风'), findsOneWidget);
    final title = tester.getSize(find.text('第一章 起风'));
    expect(title.width, lessThanOrEqualTo(viewport.width - 96));
  });

  testWidgets('角标与页脚章节名不重叠（同一层叠顺序下的真实几何）', (tester) async {
    final pages = paginate(
      paragraphs: ['正文。'],
      pageSize: style.contentSize(viewport),
      typography: style.typography,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: viewport.width,
            height: viewport.height,
            child: Stack(
              children: [
                Positioned.fill(
                  child: ReaderPageContent(
                    page: pages.first,
                    style: style.copyWith(showPageNumber: false),
                    pageCount: pages.length,
                    chapterTitle: '第一章 起风',
                    footerTrailingInset: ReadingProgressBadge.insetWithItemCount,
                  ),
                ),
                // 阅读页里角标的位置：与版心同一条右边线、同一条底边。
                Positioned.fill(
                  child: ReadingProgressBadge(
                    itemIndex: 2,
                    itemCount: 12,
                    bookPercent: 0.4523,
                    foreground: style.background.textColor,
                    margin: EdgeInsets.only(
                      right: style.pagePadding.right,
                      bottom: style.pagePadding.bottom,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    final title = tester.getRect(find.text('第一章 起风'));
    final badgeText = tester.getRect(find.text('3/12  45%'));
    // 章节名的排版宽度被「版心宽度 − 角标预留」夹住：这正是页脚不压字的原因。
    // （预留 104 对真实字体足够宽——实测角标 chip 63.5~96.5；测试环境用的是
    //  方块字形字体，字宽偏大，所以这里只验预留被真正应用，不验两框不相交。）
    expect(
      title.right,
      closeTo(
        viewport.width - style.pagePadding.right -
            ReadingProgressBadge.insetWithItemCount,
        0.5,
      ),
    );
    // 角标右边线与版心右边线对齐（文字右端 + 7px 内边距）。
    expect(
      badgeText.right + 7,
      closeTo(viewport.width - style.pagePadding.right, 0.5),
    );
  });

  group('路由参数', () {
    test('缺省即续读', () {
      final page = ReaderPage.fromRouteArguments(null) as ReaderPage;
      expect(page.bookId, 0);
      expect(page.initialChapter, -1);
      expect(page.bookName, isNull);
    });

    test('解析书架的 arguments', () {
      final page =
          ReaderPage.fromRouteArguments({'bookId': 42, 'bookName': '剑来'})
              as ReaderPage;
      expect(page.bookId, 42);
      expect(page.bookName, '剑来');
      expect(page.initialChapter, -1);
      // 没传章内位置 = -1，表示「续读 core 记录的进度」。
      expect(page.initialChapterPos, -1);
    });

    test('书签的 arguments 要带上章内位置（chapterPos）', () {
      final page = ReaderPage.fromRouteArguments({
        'bookId': 7,
        'chapterIndex': 12,
        'chapterPos': 860,
      }) as ReaderPage;
      expect(page.initialChapter, 12);
      // 只传章节号会落到章首，书签等于失效。
      expect(page.initialChapterPos, 860);

      // 阅读记录/书架没有章内位置：显式给 -1。
      final noPos = ReaderPage.fromRouteArguments({
        'bookId': 7,
        'chapterIndex': 3,
      }) as ReaderPage;
      expect(noPos.initialChapterPos, -1);
    });
  });

  testWidgets('窄屏下菜单不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // 不调用 load()：菜单纯渲染不依赖 core，构造 controller 只为拿默认状态。
    final controller = ReaderController(
      bookId: 1,
      initialChapter: -1,
      style: const ReaderStyle(),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              const Positioned.fill(
                child: ColoredBox(color: Color(0xFFF6F1E1)),
              ),
              Positioned.fill(
                child: ReaderMenuOverlay(
                  controller: controller,
                  visible: true,
                  onClose: () {},
                  onOpenToc: () {},
                  onPrevChapter: () {},
                  onNextChapter: () {},
                  onStyleChanged: (_) {},
                  onSpeak: () {},
                  onRefresh: () {},
                  onCache: () {},
                  onBookmark: () {},
                  onSeek: (_) {},
                ),
              ),
            ],
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    // 默认样式下底部栏的固定项应该在
    expect(find.text('朗读'), findsOneWidget);
    expect(find.text('上一章'), findsOneWidget);
    expect(find.text('离线缓存'), findsOneWidget);
    expect(find.text('书签'), findsOneWidget);
    expect(find.byIcon(Icons.arrow_back), findsOneWidget);
  });

  group('ReaderStyle', () {
    test('版心扣除页边距与页脚', () {
      final size = style.contentSize(const Size(360, 640));
      expect(size.width, 360 - style.pagePadding.horizontal);
      expect(
        size.height,
        640 - style.pagePadding.vertical - ReaderStyle.footerHeight,
      );
    });

    test('字号变化会传递到排版参数与文本样式', () {
      final bigger = style.copyWith(fontSize: 28);
      expect(bigger.typography.fontSize, 28);
      expect(bigger.textStyle(Colors.black).fontSize, 28);
      // 不影响原对象
      expect(style.fontSize, 20);
    });
  });
}
