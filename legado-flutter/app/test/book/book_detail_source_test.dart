import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado/core/bridge/api.dart';
import 'package:legado/core/bridge/legado_client.dart';
import 'package:legado/features/book/book_detail_page.dart';
import 'package:legado/features/shelf/shelf_api.dart';

/// 详情页「来源」行的页面级接线：本地书必须显示「本地书籍」，且不出现
/// 换源按钮（core 的 `Source.ChangeSource` 明确拒绝本地书）。
///
/// 网络书的来源名/跳转依赖真实书源与网络，页面里只做「反查不到就不给跳」的
/// 降级；名字回落的三种情况由 `book_source_row_test` 覆盖。
void main() {
  late Directory home;

  setUpAll(() async {
    home = await Directory.systemTemp.createTemp('legado-detail-source');
    await LegadoClient.connect(homeDir: home.path);
  });

  tearDownAll(() async {
    if (LegadoClient.isReady) await LegadoClient.instance.dispose();
    if (home.existsSync()) home.deleteSync(recursive: true);
  });

  testWidgets('本地书显示「来源：本地书籍」，且不给换源入口', (tester) async {
    int bookId = 0;
    await tester.runAsync(() async {
      final imported = await ShelfApi.importLocalBytes(
        [
          (
            name: '来源行验证.txt',
            bytes: utf8.encode('第一章 开始\n正文内容。\n'),
          ),
        ],
        0,
        homeDir: home.path,
      );
      expect(imported['imported'], isNotEmpty);
      final books = await LegadoClient.instance.callList(Api.shelfListBooks, [0]);
      bookId = (books.first['id'] as num).toInt();
    });
    expect(bookId, greaterThan(0));

    await tester.pumpWidget(MaterialApp(home: BookDetailPage(bookId: bookId)));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('来源：本地书籍'), findsOneWidget);
    // 本地书没有可跳的书源 → 没有箭头；也不该出现换源按钮。
    expect(find.byIcon(Icons.chevron_right), findsNothing);
    expect(find.text('换源'), findsNothing);
    // 反查书源的 RPC 在本地书上必须压根不发（否则会白查一次 `loc_book`）。
    expect(find.text('来源：来源行验证.txt'), findsNothing);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
