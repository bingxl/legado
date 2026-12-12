import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado/core/bridge/api.dart';
import 'package:legado/core/bridge/legado_client.dart';
import 'package:legado/features/reader/reader_page.dart';
import 'package:legado/features/reader/widgets/reader_scroll_view.dart';
import 'package:legado/features/settings/settings_api.dart';
import 'package:legado/features/settings/settings_store.dart';
import 'package:legado/features/shelf/shelf_api.dart';

/// 滚动模式的章节衔接，语义对齐原版 `ContentTextView.scroll`：
///
/// 滚过页底就前进一页并把**正在离开的那一页的页高**加回偏移；滚过章末则直接换成
/// 邻章的整章分页，补偿量仍是那一页的页高 —— 也就是「跨章」与「跨页」是同一件事，
/// 新章首页顶紧贴旧页底，滚进去多少就停在多少（不归零、不多滚）。
/// 这一组锁住：
///   1. 边界页与真正换章后的落点是同一页（否则跨章那一下会跳/闪）；
///   2. 章首继续回翻：进入上一章末页，偏移 = 上推量 - 末页页高；
///   3. 章末继续下翻：进入下一章首页，偏移 = -(越过量)，不是 0；
///   4. 越界后立刻回拖：不等 controller 提交就能回到上一章，且那次已经作废的
///      切章请求不得在稍后提交时把画面拽走（原版换章是同步换 `curTextChapter`，
///      不存在这个窗口）。
void main() {
  late Directory home;
  late int bookId;

  setUpAll(() async {
    home = await Directory.systemTemp.createTemp('legado-reader-seam');
    await LegadoClient.connect(homeDir: home.path);

    await _runAsyncRaw(() async {
      final text = StringBuffer();
      const body =
          '　　天色渐暗，风从山脊上压下来，吹得满林的松针一起响。'
          '他站在崖边，把信纸折了两折，塞进怀里，继续向前走去。';
      for (var i = 1; i <= 4; i++) {
        text.writeln('第$i章 测试章节');
        for (var p = 0; p < 24; p++) {
          text.writeln(body);
        }
        text.writeln();
      }
      final imported = await ShelfApi.importLocalBytes(
        [(name: '衔接测试.txt', bytes: utf8.encode(text.toString()))],
        0,
        homeDir: home.path,
      );
      expect(imported['imported'], isNotEmpty);
      final books = await LegadoClient.instance.callList(Api.shelfListBooks, [
        0,
      ]);
      bookId = (books.first['id'] as num).toInt();
    });
  });

  tearDownAll(() async {
    if (LegadoClient.isReady) await LegadoClient.instance.dispose();
    if (home.existsSync()) {
      try {
        home.deleteSync(recursive: true);
      } on Object {
        // 内核可能还握着 sqlite 文件句柄，留给系统清理临时目录。
      }
    }
  });

  /// 内核调用要真实事件循环才会推进，假时钟里 pump 再多也不动。
  Future<void> settle(WidgetTester tester, {int rounds = 25}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<ReaderScrollViewState> openReader(
    WidgetTester tester, {
    required int chapter,
  }) async {
    await tester.runAsync(() async {
      await SettingsApi.updateValues({'reader.pageTurn': 'scroll'});
      await SettingsStore.instance.load(force: true);
    });
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderPage(bookId: bookId, initialChapter: chapter),
      ),
    );
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 30));
      if (find.byType(ReaderScrollView).evaluate().isNotEmpty) break;
    }
    expect(find.byType(ReaderScrollView), findsOneWidget);
    await settle(tester, rounds: 12);
    return tester.state<ReaderScrollViewState>(find.byType(ReaderScrollView));
  }

  testWidgets('边界页与换章落点是同一页（上一章最后一页）', (tester) async {
    await openReader(tester, chapter: 2);
    final controller = tester
        .widget<ReaderScrollView>(find.byType(ReaderScrollView))
        .controller;
    expect(controller.chapterIndex, 2);

    final edge = await tester.runAsync(() => controller.chapterPages(1));
    expect(edge, isNotNull, reason: '第 3 章存在上一章，必须能取到它的整章分页');
    expect(edge!.chapterIndex, 1);

    await tester.runAsync(() => controller.prevChapter());
    await tester.pump();
    expect(controller.chapterIndex, 1);
    expect(controller.pageIndex, controller.pageCount - 1, reason: '往回翻落点是末页');

    final landed = controller.pages.last;
    // 逐项比对：边界页就是换章后停住的那一页，否则「滚进去 → 换章」会跳画面。
    expect(edge.pageCount, controller.pageCount);
    expect(edge.last.startOffset, landed.startOffset);
    expect(edge.last.blocks.length, landed.blocks.length);
    expect(edge.last.text, landed.text, reason: '边界页文本必须与新章末页一致');
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('章首继续回翻：进入上一章末页，偏移 = 上推量 - 末页页高', (tester) async {
    final state = await openReader(tester, chapter: 2);
    final controller = state.widget.controller;
    expect(controller.chapterIndex, 2);
    expect(state.debugChapter, 2);
    expect(state.debugPageIndex, 0);
    expect(state.debugOffset, 0);

    // 等上一章的邻章分页预取完成（本地导入书，一两轮就够）。
    await settle(tester);

    final edge = await tester.runAsync(() => controller.chapterPages(1));
    expect(edge, isNotNull);
    final hLast = edge!.last.height;
    expect(hLast, greaterThan(40), reason: '末页要够高，这个用例才是单次跨章');

    // 章首再往上滚 40 像素：跨进上一章末页，偏移 = 40 - 末页页高。
    // 原版 `pageOffset -= textPage.height`（此时 textPage 已是新的当前页）。
    state.debugScrollBy(40);
    await tester.pump();
    expect(state.debugChapter, 1, reason: '章首继续回翻应进入上一章');
    expect(state.debugPageIndex, edge.pageCount - 1, reason: '落点是末页');
    expect(
      state.debugOffset,
      closeTo(40 - hLast, 0.01),
      reason: '上推 40 像素、末页高 $hLast ⇒ 落点只露出末页底部 40 像素',
    );

    // 正文到齐：预分页换成真实分页，位置不变。
    await settle(tester, rounds: 40);
    expect(state.debugPlaceholder, isFalse);
    expect(controller.chapterIndex, 1);
    expect(
      controller.pageIndex,
      controller.pageCount - 1,
      reason: '落点是上一章最后一页，不是首页',
    );
    expect(state.debugPageIndex, controller.pageCount - 1);
    expect(
      state.debugOffset,
      closeTo(40 - hLast, 0.01),
      reason: '换章完成后偏移不变，画面不跳',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('章末继续下翻：进入下一章首页，偏移是越过的像素', (tester) async {
    final state = await openReader(tester, chapter: 1);
    final controller = state.widget.controller;
    expect(controller.chapterIndex, 1);

    state.jumpToPage(controller.pageCount - 1);
    await settle(tester, rounds: 8);
    expect(state.debugPageIndex, controller.pageCount - 1);
    expect(state.debugOffset, 0);

    // 等下一章的邻章分页预取完成。
    await settle(tester);

    final hCur = state.debugPageHeight;
    // 滚过页底 120 像素：跨进下一章首页，偏移 = 120 - 首页页高 ⇒ -120 的上半屏。
    state.debugScrollBy(-(hCur + 120));
    await tester.pump();
    expect(state.debugChapter, 2, reason: '章末继续下翻应进入下一章');
    expect(state.debugPageIndex, 0, reason: '菜单必须显示第 1 页');
    expect(
      state.debugOffset,
      closeTo(-120, 0.01),
      reason: '原版 off += 旧页高：越过 120 像素就停在新章开头下方 120 像素',
    );

    await settle(tester, rounds: 40);
    expect(state.debugPlaceholder, isFalse);
    expect(controller.chapterIndex, 2);
    expect(controller.pageIndex, 0, reason: '落点是下一章第一页');
    expect(state.debugPageIndex, 0);
    expect(
      state.debugOffset,
      closeTo(-120, 0.01),
      reason: '换章完成后偏移保持不变，画面不跳',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('一次长拖穿过章界：继续在下一章里滚过多页，位移不归零', (tester) async {
    final state = await openReader(tester, chapter: 1);
    final controller = state.widget.controller;

    state.jumpToPage(controller.pageCount - 1);
    await settle(tester, rounds: 8);
    await settle(tester);
    expect(state.debugOffset, 0);

    final edge = await tester.runAsync(() => controller.chapterPages(2));
    expect(edge, isNotNull);
    final hCur = state.debugPageHeight;
    final hNext = edge!.first.height;

    // 越过章末 40 像素 + 下一章首页 + 100 像素：中间没有抬手，也没有重新起手。
    state.debugScrollBy(-(hCur + 40 + hNext + 100));
    await tester.pump();

    expect(state.debugChapter, 2, reason: '一次拖动可以连续越过章界');
    expect(state.debugPageIndex, 1, reason: '越界后继续滚进下一章第 2 页');
    expect(
      state.debugOffset,
      closeTo(-140, 0.01),
      reason: '两块位移累计：章界不吞像素、不归零，读起来像同一章',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('越界后立刻回拖：不等正文提交就能回到上一章', (tester) async {
    final state = await openReader(tester, chapter: 1);
    final controller = state.widget.controller;
    expect(controller.chapterIndex, 1);

    state.jumpToPage(controller.pageCount - 1);
    await settle(tester, rounds: 8);
    expect(state.debugOffset, 0);

    // 等两侧邻章分页预取完成。
    await settle(tester);

    final edge = await tester.runAsync(() => controller.chapterPages(1));
    expect(edge, isNotNull);
    final hLast = edge!.last.height;

    final hCur = state.debugPageHeight;
    // 往上拉越过章末 60 像素：进入下一章首页，偏移 -60。
    state.debugScrollBy(-(hCur + 60));
    await tester.pump();
    expect(state.debugChapter, 2, reason: '章末继续上拉应进入下一章');
    expect(state.debugOffset, closeTo(-60, 0.01));

    // 立刻往回拉。此刻 controller 那一次「切到第 2 章」的提交还没落地
    // （还是旧章、`chapterLoading` 已置位），上一版到这里会直接卡住不动。
    state.debugScrollBy(90);
    await tester.pump();
    expect(state.debugChapter, 1, reason: '越界后立刻回拖必须回到上一章');
    expect(
      state.debugPageIndex,
      controller.pageCount - 1,
      reason: '落点是上一章最后一页（controller 仍停在第 2 章）',
    );
    expect(
      state.debugOffset,
      closeTo(30 - hLast, 0.01),
      reason: '回推 90 越过 60 ⇒ 再减末页页高，只露出末页底部 30 像素',
    );

    // 正文都到齐之后：那次被作废的切章请求不能把画面拽到第 2 章。
    await settle(tester, rounds: 40);
    expect(controller.chapterIndex, 1, reason: '作废的切章请求不得提交');
    expect(state.debugChapter, 1);
    expect(state.debugPlaceholder, isFalse);
    expect(
      state.debugOffset,
      closeTo(30 - hLast, 0.01),
      reason: '提交落定后画面位置不变',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));
}

/// 与 `LegadoClient.connect` 外的内核调用隔离：setUpAll 里本来就在普通 Zone，
/// 单独包一层只为写法与 testWidgets 内的 runAsync 保持一致。
Future<void> _runAsyncRaw(Future<void> Function() body) async {
  await body();
}
