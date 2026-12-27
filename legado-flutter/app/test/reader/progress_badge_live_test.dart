import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado/core/bridge/api.dart';
import 'package:legado/core/bridge/legado_client.dart';
import 'package:legado/features/reader/reader_page.dart';
import 'package:legado/features/reader/widgets/reader_scroll_view.dart';
import 'package:legado/features/reader/widgets/reading_progress_badge.dart';
import 'package:legado/features/settings/settings_api.dart';
import 'package:legado/features/settings/settings_store.dart';
import 'package:legado/features/shelf/shelf_api.dart';

/// 右下角角标的**实时性**。
///
/// 滚动模式下 `pageIndex` / `pageOffset` 的真值在视图里，controller 只在跨章时
/// 跟随；章内滚动走 `noteScrollPage`，它刻意不 `notifyListeners()`（否则整个
/// 阅读页重建，滚动掉帧）。这条测试锁住由此引入的回归：
/// **页码与整书百分比必须随滚动立刻变化，不能等用户点开菜单（那次 setState）
/// 才刷新**。实现靠 `ReaderController.positionTick` 这条只重建角标的轻量广播。
void main() {
  late Directory home;
  late int bookId;

  setUpAll(() async {
    home = await Directory.systemTemp.createTemp('legado-badge-live');
    await LegadoClient.connect(homeDir: home.path);

    await _runAsyncRaw(() async {
      final text = StringBuffer();
      const body =
          '　　天色渐暗，风从山脊上压下来，吹得满林的松针一起响。'
          '他站在崖边，把信纸折了两折，塞进怀里，继续向前走去。';
      for (var i = 1; i <= 3; i++) {
        text.writeln('第$i章 测试章节');
        for (var p = 0; p < 24; p++) {
          text.writeln(body);
        }
        text.writeln();
      }
      final imported = await ShelfApi.importLocalBytes(
        [(name: '角标实时测试.txt', bytes: utf8.encode(text.toString()))],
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
        // 内核可能还握着 sqlite 句柄，交给系统清理临时目录。
      }
    }
  });

  Future<void> settle(WidgetTester tester, {int rounds = 25}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<ReaderScrollViewState> openScrollReader(WidgetTester tester) async {
    await tester.runAsync(() async {
      await SettingsApi.updateValues({'reader.pageTurn': 'scroll'});
      await SettingsStore.instance.load(force: true);
    });
    await tester.pumpWidget(
      MaterialApp(home: ReaderPage(bookId: bookId, initialChapter: 1)),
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

  String badgeText(WidgetTester tester) {
    final badge = find.byType(ReadingProgressBadge);
    expect(badge, findsOneWidget, reason: '角标应始终挂在阅读页右下角');
    final text = find.descendant(of: badge, matching: find.byType(Text));
    expect(text, findsOneWidget);
    return tester.widget<Text>(text).data ?? '';
  }

  testWidgets('滚动翻页后角标立即更新（不需要点开菜单）', (tester) async {
    final state = await openScrollReader(tester);
    final controller = state.widget.controller;
    final count = controller.pageCount;
    expect(count, greaterThan(2), reason: '这个用例需要至少三页，才能验证翻页前后');

    expect(state.debugPageIndex, 0);
    final before = badgeText(tester);
    expect(before.startsWith('1/$count'), isTrue, reason: '起始读数是 1/$count');

    // 滚过整页再多 40 像素：视图页码 +1，controller 静默记下，角标必须当场变。
    state.debugScrollBy(-(state.debugPageHeight + 40));
    await tester.pump();

    expect(state.debugPageIndex, 1);
    expect(controller.pageIndex, 1, reason: 'controller 要跟上视图页码');
    final after = badgeText(tester);
    expect(after, isNot(before), reason: '滑动本身就该刷新角标');
    expect(after.startsWith('2/$count'), isTrue, reason: '当前页换成第 2 页');

    // 再往前一页，确认不是只变一次。
    state.debugScrollBy(-(state.debugPageHeight + 40));
    await tester.pump();
    expect(state.debugPageIndex, 2);
    expect(badgeText(tester).startsWith('3/$count'), isTrue);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('回滚到上一页时角标同步回退', (tester) async {
    final state = await openScrollReader(tester);
    final controller = state.widget.controller;
    final count = controller.pageCount;

    state.debugScrollBy(-(state.debugPageHeight + 40));
    await tester.pump();
    expect(state.debugPageIndex, 1);

    // 反向滚回第 1 页（符号：正的 dy = 回翻）。
    state.debugScrollBy(state.debugPageHeight + 40);
    await tester.pump();
    expect(state.debugPageIndex, 0);
    expect(badgeText(tester).startsWith('1/$count'), isTrue);
  }, timeout: const Timeout(Duration(minutes: 2)));
}

/// `setUpAll` 里不能直接用 `test` 的时钟，必须回到真实事件循环等内核 RPC。
Future<void> _runAsyncRaw(Future<void> Function() body) async {
  await Future<void>.delayed(Duration.zero);
  await body();
}
