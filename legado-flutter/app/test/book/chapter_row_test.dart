import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:legado/features/reader/widgets/chapter_row.dart';

/// 目录行的缓存/当前章标识：对齐原版 ChapterListAdapter.upHasCache 的语义。
/// * 未缓存章节 → 云下载图标
/// * 已缓存章节 → 无云图标
/// * 当前章 → 勾选图标（覆盖云朵）
/// * 本地书 / 卷名 → 一律视为已缓存，不显示云图标
void main() {
  Future<void> pumpRow(
    WidgetTester tester, {
    required Map<String, dynamic> chapter,
    int index = 0,
    bool current = false,
    Set<int> cached = const <int>{},
    bool isLocalBook = false,
    ChapterRowStyle style = ChapterRowStyle.reader,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChapterRow(
            chapter: chapter,
            index: index,
            current: current,
            cachedIndexes: cached,
            isLocalBook: isLocalBook,
            style: style,
            onTap: () {},
          ),
        ),
      ),
    );
  }

  const chapter = {'title': '第1章 测试', 'index': 0};

  testWidgets('未缓存章节显示云下载标识', (tester) async {
    await pumpRow(tester, chapter: chapter, cached: const <int>{});
    expect(find.byTooltip('未缓存，缓存后可离线阅读'), findsOneWidget);
    expect(find.byIcon(Icons.cloud_outlined), findsOneWidget);
  });

  testWidgets('已缓存章节隐藏云标识', (tester) async {
    await pumpRow(tester, chapter: chapter, cached: const <int>{0});
    expect(find.byIcon(Icons.cloud_outlined), findsNothing);
  });

  testWidgets('当前章显示勾选且不再显示云朵', (tester) async {
    await pumpRow(tester, chapter: chapter, current: true);
    expect(find.byTooltip('当前阅读章'), findsOneWidget);
    expect(find.byIcon(Icons.check), findsOneWidget);
    expect(find.byIcon(Icons.cloud_outlined), findsNothing);
  });

  testWidgets('本地书即便无缓存索引也不显示云朵', (tester) async {
    await pumpRow(tester, chapter: chapter, isLocalBook: true);
    expect(find.byIcon(Icons.cloud_outlined), findsNothing);
  });

  testWidgets('卷名视为已缓存，不显示云朵也不响应点击', (tester) async {
    await pumpRow(tester, chapter: {'title': '第一卷', 'isVolume': true});
    expect(find.byIcon(Icons.cloud_outlined), findsNothing);
    // 阅读器卷行点击无效（onTap 被屏蔽），这里只确保不抛异常。
    await tester.tap(find.text('第一卷'));
    await tester.pump();
  });

  testWidgets('详情页风格同样显示缓存标识与当前章勾选', (tester) async {
    await pumpRow(
      tester,
      chapter: chapter,
      style: ChapterRowStyle.detail,
      cached: const <int>{},
    );
    expect(find.byIcon(Icons.cloud_outlined), findsOneWidget);

    await pumpRow(
      tester,
      chapter: chapter,
      style: ChapterRowStyle.detail,
      current: true,
    );
    expect(find.byIcon(Icons.check), findsOneWidget);
  });

  testWidgets('付费 / VIP 标记在两种风格下都保留', (tester) async {
    await pumpRow(
      tester,
      chapter: {'title': '付费章', 'isPay': true},
      style: ChapterRowStyle.reader,
    );
    expect(find.byTooltip('付费章节'), findsOneWidget);

    await pumpRow(
      tester,
      chapter: {'title': 'VIP章', 'isVip': true},
      style: ChapterRowStyle.detail,
    );
    expect(find.byTooltip('VIP 章节'), findsOneWidget);
  });
}
