import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:legado/core/bridge/legado_client.dart';
import 'package:legado/features/shelf/book_group_dialogs.dart';
import 'package:legado/features/shelf/shelf_api.dart';

/// 分组管理弹窗的多端布局回归：小屏手机上分组名曾被 trailing 的开关+两个
/// 按钮挤到每行一两个字，列表项被撑成一条很高的竖块。这里用窄屏 + 长名字
/// 复现该场景，断言分组名保持单行且没有溢出异常。
void main() {
  late Directory home;
  const longName = '这是一个很长很长的分组名称专门用来验证窄屏下的换行一二三四五六七八九十';

  setUpAll(() async {
    home = await Directory.systemTemp.createTemp('legado-group-layout');
    await LegadoClient.connect(homeDir: home.path);
    await ShelfApi.createGroup(longName);
  });

  tearDownAll(() async {
    if (LegadoClient.isReady) await LegadoClient.instance.dispose();
    if (home.existsSync()) home.deleteSync(recursive: true);
  });

  testWidgets('窄屏（320dp）下分组名保持单行、无布局溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () => showBookGroupManageDialog(ctx),
              child: const Text('打开分组管理'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('打开分组管理'));
    await tester.pumpAndSettle();

    // 长名字只渲染一行（高度远小于多行堆叠时的高度）。
    final name = find.text(longName);
    expect(name, findsOneWidget);
    expect(tester.getSize(name).height, lessThan(28));

    // 没有任何溢出/布局异常。
    expect(tester.takeException(), isNull);
  });
}
