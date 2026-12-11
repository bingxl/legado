import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado/features/source/source_edit_page.dart';

/// 编辑页的「新建」分支不依赖 core，可以在没有 bridge 的情况下直接渲染。
void main() {
  String? clipboard;

  setUp(() {
    clipboard = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = (call.arguments as Map)['text'] as String?;
            return null;
          }
          if (call.method == 'Clipboard.getData') {
            if (clipboard == null) return null;
            return <String, dynamic>{'text': clipboard};
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Future<void> pumpEdit(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: SourceEditPage()));
    await tester.pumpAndSettle();
  }

  Finder rawField() => find.byType(TextField).last;

  testWidgets('新建时展示空表单', (tester) async {
    await pumpEdit(tester);
    expect(find.text('新建书源'), findsOneWidget);
    expect(find.text('书源地址 *'), findsOneWidget);
    expect(find.text('原始 JSON'), findsOneWidget);
  });

  testWidgets('raw JSON 语法错误即时提示', (tester) async {
    await pumpEdit(tester);
    await tester.enterText(rawField(), '{"a": }');
    await tester.pump();
    expect(find.textContaining('JSON 格式错误'), findsOneWidget);
  });

  testWidgets('无地址时保存被表单校验拦住', (tester) async {
    await pumpEdit(tester);
    await tester.tap(find.text('保存'));
    await tester.pump();
    expect(find.text('书源地址不能为空'), findsOneWidget);
  });

  testWidgets('用 JSON 补齐表单', (tester) async {
    await pumpEdit(tester);
    await tester.enterText(
      rawField(),
      '{"bookSourceName":"示例源","bookSourceUrl":"https://a.example.com",'
      '"bookSourceGroup":"测试"}',
    );
    await tester.pump();
    await tester.tap(find.text('用 JSON 补齐表单'));
    await tester.pump();

    final url = tester.widget<TextFormField>(find.byType(TextFormField).at(2));
    expect(url.controller?.text, 'https://a.example.com');
    final name = tester.widget<TextFormField>(find.byType(TextFormField).at(0));
    expect(name.controller?.text, '示例源');
  });

  testWidgets('窄屏下复制/粘贴/保存均可见且不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await pumpEdit(tester);
    expect(tester.takeException(), isNull);
    expect(find.byTooltip('复制书源'), findsOneWidget);
    expect(find.byTooltip('粘贴书源'), findsOneWidget);
    expect(find.text('保存'), findsOneWidget);
  });

  testWidgets('复制按钮导出表单覆盖后的完整书源', (tester) async {
    await pumpEdit(tester);
    await tester.enterText(find.byType(TextFormField).at(0), '示例源');
    await tester.enterText(
      find.byType(TextFormField).at(2),
      'https://a.example.com',
    );
    await tester.tap(find.byTooltip('复制书源'));
    await tester.pump();

    expect(clipboard, isNotNull);
    expect(clipboard, contains('"bookSourceName": "示例源"'));
    expect(clipboard, contains('"bookSourceUrl": "https://a.example.com"'));
    expect(clipboard, contains('"enabled": true'));
  });

  testWidgets('粘贴按钮接受数组并回填表单与 raw', (tester) async {
    clipboard =
        '[{"bookSourceName":"粘贴源",'
        '"bookSourceUrl":"https://paste.example.com",'
        '"bookSourceGroup":"分组","customOrder":7,"enabled":false}]';
    await pumpEdit(tester);
    await tester.tap(find.byTooltip('粘贴书源'));
    await tester.pump();

    final name = tester.widget<TextFormField>(find.byType(TextFormField).at(0));
    final group = tester.widget<TextFormField>(
      find.byType(TextFormField).at(1),
    );
    final url = tester.widget<TextFormField>(find.byType(TextFormField).at(2));
    final order = tester.widget<TextFormField>(
      find.byType(TextFormField).at(4),
    );
    expect(name.controller?.text, '粘贴源');
    expect(group.controller?.text, '分组');
    expect(url.controller?.text, 'https://paste.example.com');
    expect(order.controller?.text, '7');
    expect(
      tester.widget<TextField>(rawField()).controller?.text,
      contains('"bookSourceName": "粘贴源"'),
    );
  });

  testWidgets('粘贴 URL 时提示改走书源列表导入', (tester) async {
    clipboard = 'https://example.com/sources.json';
    await pumpEdit(tester);
    await tester.tap(find.byTooltip('粘贴书源'));
    await tester.pump();

    expect(find.textContaining('请在书源列表使用「从 URL 导入」'), findsOneWidget);
  });

  testWidgets('粘贴非书源 JSON 时给出提示且不改动表单', (tester) async {
    clipboard = '{"hello":"world"}';
    await pumpEdit(tester);
    await tester.tap(find.byTooltip('粘贴书源'));
    await tester.pump();

    expect(find.text('剪贴板里没有可识别的书源 JSON'), findsOneWidget);
    final url = tester.widget<TextFormField>(find.byType(TextFormField).at(2));
    expect(url.controller?.text, isEmpty);
  });
}
