import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado/core/input/app_back.dart';
import 'package:legado/core/router/navigator.dart';

/// ESC 与鼠标侧键都要等价于系统返回键：页面内先处理，没人处理才 pop。
void main() {
  Widget app({bool handleEsc = false}) => AppBackHandler(
    child: MaterialApp(
      navigatorKey: appNavigatorKey,
      home: _FirstPage(handleEsc: handleEsc),
    ),
  );

  Future<void> openSecond(WidgetTester tester, {bool handleEsc = false}) async {
    await tester.pumpWidget(app(handleEsc: handleEsc));
    await tester.tap(find.text('打开第二页'));
    await tester.pumpAndSettle();
    expect(find.text('第二页 0'), findsOneWidget);
  }

  testWidgets('ESC 等于系统返回：弹出当前页', (tester) async {
    await openSecond(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(find.text('第二页 0'), findsNothing);
    expect(find.text('打开第二页'), findsOneWidget);
  });

  testWidgets('鼠标侧键（后退键）等于系统返回', (tester) async {
    await openSecond(tester);

    // 侧键在 Flutter 里是 kBackMouseButton 这个位，Android 外接鼠标同一位。
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    GestureBinding.instance.handlePointerEvent(
      pointer.down(const Offset(10, 10), buttons: kBackMouseButton),
    );
    await tester.pumpAndSettle();

    expect(find.text('第二页 0'), findsNothing);
    expect(find.text('打开第二页'), findsOneWidget);
  });

  testWidgets('主键点击不会被当成返回', (tester) async {
    await openSecond(tester);

    final pointer = TestPointer(2, PointerDeviceKind.mouse);
    GestureBinding.instance.handlePointerEvent(
      pointer.down(const Offset(10, 10), buttons: kPrimaryMouseButton),
    );
    await tester.pumpAndSettle();

    expect(find.text('第二页 0'), findsOneWidget);
  });

  testWidgets('首页按 ESC 不抛异常（无处可退）', (tester) async {
    await tester.pumpWidget(app());

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('打开第二页'), findsOneWidget);
  });

  testWidgets('页面内已处理的 ESC 不再触发返回（如阅读页关菜单）', (tester) async {
    await openSecond(tester, handleEsc: true);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    // 内层吃掉按键：页面还在，且真的收到了这一下。
    expect(find.text('第二页 1'), findsOneWidget);
  });
}

class _FirstPage extends StatelessWidget {
  const _FirstPage({required this.handleEsc});

  final bool handleEsc;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: TextButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => _SecondPage(handleEsc: handleEsc),
            ),
          ),
          child: const Text('打开第二页'),
        ),
      ),
    );
  }
}

class _SecondPage extends StatefulWidget {
  const _SecondPage({required this.handleEsc});

  final bool handleEsc;

  @override
  State<_SecondPage> createState() => _SecondPageState();
}

class _SecondPageState extends State<_SecondPage> {
  int _escCount = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Focus(
        autofocus: true,
        onKeyEvent: (node, event) {
          if (!widget.handleEsc) return KeyEventResult.ignored;
          if (event is KeyUpEvent) return KeyEventResult.ignored;
          if (event.logicalKey != LogicalKeyboardKey.escape) {
            return KeyEventResult.ignored;
          }
          setState(() => _escCount++);
          return KeyEventResult.handled;
        },
        child: Center(child: Text('第二页 $_escCount')),
      ),
    );
  }
}
