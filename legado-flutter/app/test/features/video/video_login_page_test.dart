import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado/core/bridge/legado_client.dart';
import 'package:legado/features/source/source_login_webview_page.dart';
import 'package:legado/features/video/login/video_login_page.dart';
import 'package:legado/features/video/video_api.dart';

/// 视频源登录页与通用内置浏览器登录页的契约：
/// 1. 未连接 core 时落到错误态（不红屏），标题回落到传入的源名；
/// 2. 视频源复用内置浏览器登录页时通过回调注入回导，`sourceId` 可省略；
/// 3. `manual: true` 直接展示「手动粘贴 Cookie / 请求头」且不自动弹出登录页；
/// 4. 普通模式也能用右上角按钮切到手动粘贴视图（不必等登录页取消）。
void main() {
  testWidgets('视频源登录页：未连接 core 时显示错误态与重试', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: VideoLoginPage(
          sourceUrl: 'https://video.example.com',
          sourceName: '示例视频源',
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('示例视频源'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
  });

  test('内置浏览器登录页：视频源注入回导回调时 sourceId 可省略', () {
    Future<Map<String, dynamic>?> importCookies(
      String cookie,
      String userAgent,
      List<Map<String, Object?>> jar,
    ) async =>
        <String, dynamic>{'message': 'ok'};

    Future<void> importTokens(Map<String, String> tokens) async {}

    final page = SourceLoginWebViewPage(
      sourceName: '示例视频源',
      loginUrl: 'https://video.example.com/login',
      headers: const {'referer': 'https://video.example.com/'},
      importCookies: importCookies,
      importTokens: importTokens,
    );

    expect(page.sourceId, 0);
    expect(page.importCookies, same(importCookies));
    expect(page.importTokens, same(importTokens));
    expect(page.loginUrl, 'https://video.example.com/login');
  });

  group('手动粘贴入口', () {
    late Directory home;
    const pageSource = 'https://page-login.example.com';
    const headerSource = 'https://header-login.example.com';

    setUpAll(() async {
      home = await Directory.systemTemp.createTemp('legado-video-login');
      await LegadoClient.connect(homeDir: home.path);
      for (final item in [
        {
          'videoSourceUrl': pageSource,
          'videoSourceName': '网页登录视频源',
          'loginUrl': '$pageSource/login',
          'ruleVideoPlay': '{"streams":"@js:return \'\';"}',
        },
        {
          'videoSourceUrl': headerSource,
          'videoSourceName': '粘贴视频源',
          'ruleVideoPlay': '{"streams":"@js:return \'\';"}',
        },
      ]) {
        await VideoApi.saveSource(jsonEncode(item));
      }
    });

    tearDownAll(() async {
      if (LegadoClient.isReady) await LegadoClient.instance.dispose();
      if (home.existsSync()) home.deleteSync(recursive: true);
    });

    testWidgets('manual: true 直接进入手动粘贴视图，不自动打开内置浏览器', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: VideoLoginPage(sourceUrl: pageSource, manual: true),
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      // 页面 `page` 方式原本会自动弹内置浏览器；manual 入口必须停在粘贴面板。
      expect(
        find.text('直接粘贴 Cookie 或整段 HTTP 请求头即可保存，无需打开登录页'),
        findsOneWidget,
      );
      expect(find.text('保存 Cookie / 请求头'), findsOneWidget);
      // 已在手动视图里，不再重复给切换按钮。
      expect(find.byTooltip('手动粘贴 Cookie/请求头'), findsNothing);
    });

    testWidgets('普通模式可从右上角切到手动粘贴视图', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: VideoLoginPage(sourceUrl: headerSource)),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(find.text('手动粘贴 Cookie / 请求头'), findsOneWidget);
      await tester.tap(find.byTooltip('手动粘贴 Cookie/请求头'));
      await tester.pumpAndSettle();

      expect(
        find.text('直接粘贴 Cookie 或整段 HTTP 请求头即可保存，无需打开登录页'),
        findsOneWidget,
      );
      expect(find.text('保存 Cookie / 请求头'), findsOneWidget);
      expect(find.byTooltip('手动粘贴 Cookie/请求头'), findsNothing);
    });
  });
}
