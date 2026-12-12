import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado/features/settings/settings_api.dart';
import 'package:legado/features/settings/settings_models.dart';
import 'package:legado/features/settings/settings_store.dart';
import 'package:legado/features/settings/widgets/settings_section_view.dart';

Map<String, dynamic> _fixture(String name) =>
    jsonDecode(File('test/fixtures/$name').readAsStringSync())
        as Map<String, dynamic>;

SettingsStore _buildStore(Map<String, String> values) {
  return SettingsStore(
    caller: (method, args) async {
      switch (method) {
        case SettingsApi.schema:
          return _fixture('settings_schema.json');
        case SettingsApi.values:
        case SettingsApi.update:
          return values;
        default:
          return <String, String>{};
      }
    },
  );
}

void main() {
  final schema = SettingsSchema.fromJson(_fixture('settings_schema.json'));
  final network = schema
      .sectionsForPage('general')
      .firstWhere((section) => section.key == 'network');

  Future<void> pumpSection(
    WidgetTester tester,
    Map<String, String> values,
  ) async {
    final store = _buildStore(values);
    addTearDown(store.dispose);
    await store.load();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsSectionView(
            section: network,
            store: store,
            isItemVisible: (item) =>
                item.key != 'network.proxyUrl' ||
                store.values['network.proxyMode'] == 'manual',
            footer: const Text('状态行'),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  group('网络分组渲染', () {
    testWidgets('跟随系统：只显示模式，地址框隐藏且不残留分隔线', (tester) async {
      await pumpSection(tester, <String, String>{
        'network.proxyMode': 'system',
        'network.proxyUrl': '',
      });

      expect(find.text('代理模式'), findsOneWidget);
      expect(find.text('代理地址'), findsNothing);
      // 隐藏靠不渲染：用 SizedBox.shrink 顶替会在分组里留一条孤立分隔线。
      expect(find.byType(Divider), findsNothing);
    });

    testWidgets('手动设置：地址框出现，且与模式之间有一条分隔线', (tester) async {
      await pumpSection(tester, <String, String>{
        'network.proxyMode': 'manual',
        'network.proxyUrl': '127.0.0.1:7890',
      });

      expect(find.text('代理模式'), findsOneWidget);
      expect(find.text('代理地址'), findsOneWidget);
      expect(find.byType(Divider), findsOneWidget);
    });

    testWidgets('不使用代理：地址框同样隐藏', (tester) async {
      await pumpSection(tester, <String, String>{'network.proxyMode': 'none'});
      expect(find.text('代理地址'), findsNothing);
    });

    testWidgets('footer 挂在分组卡片下方', (tester) async {
      await pumpSection(tester, <String, String>{'network.proxyMode': 'system'});
      expect(find.text('状态行'), findsOneWidget);
    });
  });

  group('网络分组的 Schema 声明', () {
    test('三项取值与默认值', () {
      final mode = schema.itemByKey('network.proxyMode')!;
      expect(mode.kind, SettingsKind.select);
      // 默认跟随系统：需求主线是「检测到就用」，没检测到等价直连。
      expect(mode.defaultValue, 'system');
      expect(
        mode.options.map((option) => option.value),
        <String>['system', 'manual', 'none'],
      );

      final url = schema.itemByKey('network.proxyUrl')!;
      expect(url.kind, SettingsKind.text);
      expect(url.defaultValue, '');
    });
  });
}
