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
/// 滚过页底就前进一页并把旧页高加回偏移；滚到章末则先借预取的「下一章第一页」
/// 顶上、再异步换章，所以「跨章」与「跨页」在视觉上是同一件事。这一组锁住：
///   1. 边界页与真正换章后的落点是同一页（否则跨章那一下会跳/闪）；
///   2. 章首继续回翻最终停在上一章最后一页，且偏移归零（不多不少）；
///   3. 章末继续下翻落到下一章第一页，偏移归零。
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

    final edge = await tester.runAsync(() => controller.edgePage(-1));
    expect(edge, isNotNull, reason: '第 3 章存在上一章，必须能取到边界页');
    expect(edge!.chapterIndex, 1);

    await tester.runAsync(() => controller.prevChapter());
    await tester.pump();
    expect(controller.chapterIndex, 1);
    expect(controller.pageIndex, controller.pageCount - 1, reason: '往回翻落点是末页');

    final landed = controller.pages.last;
    // 逐项比对：边界页就是换章后停住的那一页，否则「滚进去 → 换章」会跳画面。
    expect(edge.pageCount, controller.pageCount);
    expect(edge.page.startOffset, landed.startOffset);
    expect(edge.page.blocks.length, landed.blocks.length);
    expect(edge.page.text, landed.text, reason: '边界页文本必须与新章末页一致');
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('章首继续回翻：停在上一章最后一页，偏移归零', (tester) async {
    final state = await openReader(tester, chapter: 2);
    final controller = state.widget.controller;
    expect(controller.chapterIndex, 2);
    expect(state.debugChapter, 2);
    expect(state.debugPageIndex, 0);
    expect(state.debugOffset, 0);

    // 等上一章的边界页预取完成（本地导入书，一两轮就够）。
    await settle(tester);

    // 章首再往上滚：直接跨进上一章末页，偏移归零。
    state.debugScrollBy(2000);
    await tester.pump();
    expect(state.debugChapter, 1, reason: '章首继续回翻应进入上一章');
    expect(state.debugOffset, 0, reason: '落点是末页顶部，不能停在页中间');

    // 正文到齐：临时页换成真实分页，位置不变。
    await settle(tester, rounds: 40);
    expect(state.debugTempChapter, isFalse);
    expect(controller.chapterIndex, 1);
    expect(
      controller.pageIndex,
      controller.pageCount - 1,
      reason: '落点是上一章最后一页，不是首页',
    );
    expect(state.debugPageIndex, controller.pageCount - 1);
    expect(state.debugOffset, 0, reason: '换章完成后仍停在该页顶部，画面不跳');
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('章末继续下翻：落到下一章第一页，偏移归零', (tester) async {
    final state = await openReader(tester, chapter: 1);
    final controller = state.widget.controller;
    expect(controller.chapterIndex, 1);

    state.jumpToPage(controller.pageCount - 1);
    await settle(tester, rounds: 8);
    expect(state.debugPageIndex, controller.pageCount - 1);
    expect(state.debugOffset, 0);

    // 等下一章的边界页预取完成。
    await settle(tester);

    // 滚过页底：跨进下一章第一页，偏移归零。
    state.debugScrollBy(-2000);
    await tester.pump();
    expect(state.debugChapter, 2, reason: '章末继续下翻应进入下一章');
    expect(state.debugOffset, 0, reason: '落在首页顶部，不能多滚一屏');
    expect(state.debugPageIndex, 0, reason: '菜单必须显示第 1 页');

    await settle(tester, rounds: 40);
    expect(state.debugTempChapter, isFalse);
    expect(controller.chapterIndex, 2);
    expect(controller.pageIndex, 0, reason: '落点是下一章第一页');
    expect(state.debugPageIndex, 0);
    expect(state.debugOffset, 0, reason: '换章完成后画面不跳');
  }, timeout: const Timeout(Duration(minutes: 2)));
}

/// 与 `LegadoClient.connect` 外的内核调用隔离：setUpAll 里本来就在普通 Zone，
/// 单独包一层只为写法与 testWidgets 内的 runAsync 保持一致。
Future<void> _runAsyncRaw(Future<void> Function() body) async {
  await body();
}
