import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado/features/reader/widgets/reading_progress_badge.dart';

/// 右下角进度角标：只验证「显示什么」与「不抢点击」两件事，
/// 它挂在哪个页面由各阅读器的 widget 测试覆盖。
void main() {
  Future<void> pumpBadge(
    WidgetTester tester, {
    int itemIndex = 2,
    int itemCount = 12,
    double bookPercent = 0.4523,
    bool showItemCount = true,
  }) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: ReadingProgressBadge(
            itemIndex: itemIndex,
            itemCount: itemCount,
            bookPercent: bookPercent,
            foreground: const Color(0xFF222222),
            showItemCount: showItemCount,
          ),
        ),
      ),
    );
  }

  testWidgets('同时显示章内页码与全书百分比', (tester) async {
    await pumpBadge(tester);
    expect(find.text('3/12  45%'), findsOneWidget);
  });

  testWidgets('页码下标按 1 起算，越界被夹紧', (tester) async {
    await pumpBadge(tester, itemIndex: 0, itemCount: 1);
    expect(find.text('1/1  45%'), findsOneWidget);

    // 换章瞬间 controller 的页码可能还停在上一章末页，不能出现 0/12 或 13/12。
    await pumpBadge(tester, itemIndex: 99, itemCount: 12);
    expect(find.text('12/12  45%'), findsOneWidget);
  });

  testWidgets('关掉显示页码时只剩百分比', (tester) async {
    await pumpBadge(tester, showItemCount: false);
    expect(find.text('45%'), findsOneWidget);
    expect(find.textContaining('/'), findsNothing);
  });

  testWidgets('本章没有项时不留空的页码位', (tester) async {
    await pumpBadge(tester, itemCount: 0, bookPercent: 0);
    expect(find.text('0.0%'), findsOneWidget);
  });

  testWidgets('不拦截点击：翻页分区照旧收到事件', (tester) async {
    var tapped = 0;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => tapped++,
          child: SizedBox.expand(
            child: Stack(
              children: [
                Positioned.fill(
                  child: ReadingProgressBadge(
                    itemIndex: 0,
                    itemCount: 4,
                    bookPercent: 0.1,
                    foreground: const Color(0xFF222222),
                    margin: const EdgeInsets.all(12),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    // 点在角标正中：事件必须穿过角标落到外面的翻页检测器上。
    // `warnIfMissed: false` 正是因为这个「打不中目标」才是期望行为。
    await tester.tap(find.text('1/4  10%'), warnIfMissed: false);
    expect(tapped, 1);
  });

  test('页脚预留宽度随「显示页码」切换', () {
    expect(ReadingProgressBadge.footerInset(showItemCount: true),
        ReadingProgressBadge.insetWithItemCount);
    expect(ReadingProgressBadge.footerInset(showItemCount: false),
        ReadingProgressBadge.insetPercentOnly);
    // 只显示百分比时留白必须更窄，否则章节名被无谓截断。
    expect(ReadingProgressBadge.insetPercentOnly,
        lessThan(ReadingProgressBadge.insetWithItemCount));
  });
}
