import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado/core/bridge/api.dart';
import 'package:legado/core/bridge/legado_client.dart';
import 'package:legado/features/reader/reader_page.dart';
import 'package:legado/features/reader/widgets/reader_pager.dart';
import 'package:legado/features/reader/widgets/reader_scroll_view.dart';
import 'package:legado/features/settings/settings_api.dart';
import 'package:legado/features/settings/settings_store.dart';
import 'package:legado/features/shelf/shelf_api.dart';

/// 换章落点：不论用哪种翻页方式，进入新章都必须落在**第 1 页**。
///
/// 这一组锁住滚动模式的一个真实缺陷：旧实现里 `_openChapter` 先把章号改成新章
/// 再 await 正文，切章开头那次广播里「章号已新、页码与分页仍是旧的」，滚动视图
/// 就拿旧章读到的那一页去新章对齐；各章页数恰好相同时，正文到达后连「页数变了」
/// 这个判据也不成立，画面就永久停在新章第 N 页。
/// 现在 controller 的切章是原子提交，视图只有一套真值，这一类错位不可能再出现。
void main() {
  late Directory home;
  late int bookId;

  setUpAll(() async {
    home = await Directory.systemTemp.createTemp('legado-reader-switch');
    await LegadoClient.connect(homeDir: home.path);

    final text = StringBuffer();
    const body =
        '　　天色渐暗，风从山脊上压下来，吹得满林的松针一起响。'
        '他站在崖边，把信纸折了两折，塞进怀里，继续向前走去。';
    for (var i = 1; i <= 5; i++) {
      text.writeln('第$i章 测试章节');
      for (var p = 0; p < 120; p++) {
        text.writeln(body);
      }
      text.writeln();
    }
    final imported = await ShelfApi.importLocalBytes(
      [(name: '换章落点.txt', bytes: utf8.encode(text.toString()))],
      0,
      homeDir: home.path,
    );
    expect(imported['imported'], isNotEmpty);
    final books = await LegadoClient.instance.callList(Api.shelfListBooks, [0]);
    bookId = (books.first['id'] as num).toInt();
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

  Future<void> openReader(
    WidgetTester tester, {
    required int chapter,
    required String pageTurn,
  }) async {
    await tester.runAsync(() async {
      await SettingsApi.updateValues({'reader.pageTurn': pageTurn});
      await SettingsStore.instance.load(force: true);
    });
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderPage(bookId: bookId, initialChapter: chapter),
      ),
    );
    for (var i = 0; i < 60; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 30));
      if (find.byType(ReaderScrollView).evaluate().isNotEmpty ||
          find.textContaining('/').evaluate().isNotEmpty) {
        break;
      }
    }
    await settle(tester, rounds: 15);
  }

  testWidgets('滚动模式：章内读到中后段后点「下一章」应落回第 1 页', (tester) async {
    await openReader(tester, chapter: 1, pageTurn: 'scroll');
    expect(find.byType(ReaderScrollView), findsOneWidget);
    final state = tester.state<ReaderScrollViewState>(
      find.byType(ReaderScrollView),
    );
    final controller = state.widget.controller;
    expect(controller.chapterIndex, 1);
    expect(controller.pageCount, greaterThan(5), reason: '章节要足够长才有中后段');

    // 模拟「已经读到本章第 12 页左右」。
    final target = (controller.pageCount - 3).clamp(
      0,
      controller.pageCount - 1,
    );
    state.jumpToPage(target);
    await settle(tester, rounds: 10);
    expect(controller.pageIndex, target);
    // 自检：确认跳页真的改变了视图位置，否则后面的断言等于没测。
    expect(state.debugPageIndex, target, reason: '跳页后视图应停在目标页');
    expect(state.debugOffset, 0);

    // 菜单「下一章」等价调用。
    final oldCount = controller.pageCount;
    await tester.runAsync(() => controller.nextChapter());
    await settle(tester, rounds: 25);

    expect(controller.chapterIndex, 2);
    // 各章正文完全相同，页数必然相同：这正是「靠页数变化判断要不要重新对齐」
    // 失效的场景，必须靠别的信号也能回正。
    expect(controller.pageCount, oldCount, reason: '两章正文一致，页数应相同');
    expect(controller.pageIndex, 0, reason: '新章必须从第 1 页开始');
    expect(state.debugChapter, 2);
    expect(state.debugPageIndex, 0, reason: '菜单显示第 1 页，画面也必须在第 1 页');
    expect(state.debugOffset, 0, reason: '换章后偏移必须归零，不能停在旧章那一页');
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('分页模式：章内读到中后段后点「下一章」应落回第 1 页', (tester) async {
    await openReader(tester, chapter: 1, pageTurn: 'cover');
    final pager = find.byType(ReaderPager);
    expect(pager, findsOneWidget);
    final controller = tester.widget<ReaderPager>(pager).controller;
    expect(controller.chapterIndex, 1);

    final target = (controller.pageCount - 3).clamp(
      0,
      controller.pageCount - 1,
    );
    tester.state<ReaderPagerState>(pager).jumpToPage(target);
    await settle(tester, rounds: 10);
    expect(controller.pageIndex, target);

    await tester.runAsync(() => controller.nextChapter());
    await settle(tester, rounds: 25);

    expect(controller.chapterIndex, 2);
    expect(controller.pageIndex, 0, reason: '新章必须从第 1 页开始');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
