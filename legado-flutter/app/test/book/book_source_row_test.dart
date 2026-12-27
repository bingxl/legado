import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado/features/book/book_source_row.dart';

/// 详情页「来源」行：名字三层回落 + 两个动作的可点性与显隐。
///
/// 这一层不碰内核 —— 书源有没有被删、本地书还是网络书，都由页面判断后传参，
/// 所以这里只验组件契约（原版 `tv_origin` / `tv_change_source` 的形态）。
void main() {
  group('resolveSourceLabel 三层回落', () {
    test('实时名优先（书源改名后显示新名字）', () {
      expect(
        resolveSourceLabel(
          url: 'https://a.test/s',
          liveName: '新名字',
          storedName: '入库时的名字',
        ),
        '新名字',
      );
    });

    test('查不到实时名时用入库快照（书源已删除）', () {
      expect(
        resolveSourceLabel(url: 'https://a.test/s', storedName: ' 旧名字 '),
        '旧名字',
      );
    });

    test('两者都空退回书源地址，不会出现空标签', () {
      expect(
        resolveSourceLabel(
          url: ' https://a.test/s ',
          liveName: '  ',
          storedName: '',
        ),
        'https://a.test/s',
      );
    });
  });

  group('BookSourceRow', () {
    Future<void> pump(WidgetTester tester, Widget child) async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
    }

    testWidgets('点名字跳书源页、点换源触发换源', (tester) async {
      var opened = 0;
      var changed = 0;
      await pump(
        tester,
        BookSourceRow(
          label: '示例书源',
          onOpenSource: () => opened++,
          onChangeSource: () => changed++,
        ),
      );

      expect(find.text('来源：示例书源'), findsOneWidget);
      // 可跳时给出箭头提示，否则用户不知道这行能点。
      expect(find.byIcon(Icons.chevron_right), findsOneWidget);

      await tester.tap(find.text('来源：示例书源'));
      expect(opened, 1);

      await tester.tap(find.text('换源'));
      expect(changed, 1);
    });

    testWidgets('不可跳时没有箭头，点名字不报错', (tester) async {
      await pump(tester, const BookSourceRow(label: '本地书籍'));

      expect(find.text('来源：本地书籍'), findsOneWidget);
      expect(find.byIcon(Icons.chevron_right), findsNothing);
      // 本地书 core 明确不支持换源 → 不显示按钮。
      expect(find.text('换源'), findsNothing);

      await tester.tap(find.text('来源：本地书籍'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('书源已删除：名字用快照、带提示、仍可换源', (tester) async {
      await pump(
        tester,
        BookSourceRow(
          label: '已删书源',
          hint: '书源已删除',
          onChangeSource: () {},
        ),
      );

      expect(find.text('来源：已删书源'), findsOneWidget);
      expect(find.text('书源已删除'), findsOneWidget);
      expect(find.byIcon(Icons.chevron_right), findsNothing);
      expect(find.text('换源'), findsOneWidget);
    });

    testWidgets('长名字单行省略，不把换源按钮挤出屏幕', (tester) async {
      await pump(
        tester,
        SizedBox(
          width: 280,
          child: BookSourceRow(
            label: '一个名字特别长的书源，长到必须被省略号截断才行',
            onOpenSource: () {},
            onChangeSource: () {},
          ),
        ),
      );

      final text = tester.widget<Text>(
        find.text('来源：一个名字特别长的书源，长到必须被省略号截断才行'),
      );
      expect(text.maxLines, 1);
      expect(text.overflow, TextOverflow.ellipsis);
      // 换源按钮依然在屏内。
      final rect = tester.getRect(find.text('换源'));
      expect(rect.right, lessThanOrEqualTo(280));
    });
  });
}
