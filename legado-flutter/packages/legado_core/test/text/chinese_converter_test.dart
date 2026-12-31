import 'package:test/test.dart';

import 'package:legado_core/legado_core.dart';
import 'package:legado_core/src/js/java_host.dart';
import 'package:legado_core/src/rules/rules.dart';

import '../js/helpers.dart';

void main() {
  group('ChineseConverter', () {
    test('繁转简：单字与词组', () {
      expect(t2s('這是繁體轉簡體測試'), '这是繁体转简体测试');
      expect(ChineseConverter.t2s('軟體與滑鼠'), '软件与鼠标');
    });

    test('简转繁：单字与词组', () {
      expect(s2t('这是简体转繁体测试'), '這是簡體轉繁體測試');
      expect(ChineseConverter.s2t('软件与鼠标'), '軟件與鼠標');
    });

    test('最长前缀优先（词组不被单字拆开）', () {
      expect(t2s('軟體動物'), '软体动物');
      expect(t2s('軟體'), '软件');
    });

    test('繁转简排除词保持原样', () {
      expect(t2s('魔戒'), '魔戒');
      expect(t2s('零錢'), '零錢');
      expect(t2s('魔戒與零錢'), '魔戒与零錢');
      expect(t2s('滑鼠'), '鼠标');
    });

    test('非中文与空串原样保留', () {
      for (final text in ['', 'abc 123', '！？，。…—', '😀']) {
        expect(t2s(text), text);
        expect(s2t(text), text);
      }
    });

    test('混合 emoji/代理对时中文部分正常转换', () {
      expect(t2s('😀漢字'), '😀汉字');
      expect(s2t('😀汉字'), '😀漢字');
    });

    test('convert 按方向分派', () {
      expect(ChineseConverter.convert('漢字', toSimplified: true), '汉字');
      expect(ChineseConverter.convert('汉字', toSimplified: false), '漢字');
    });
  });

  group('源脚本注入 java.t2s / java.s2t', () {
    test('默认 java 宿主（规则层默认对象）可用', () async {
      final java = createJavaObject();
      expect(
        await run('java.t2s("這是繁體轉簡體")', bindings: {'java': java}),
        '这是繁体转简体',
      );
      expect(
        await run('java.s2t("这是简体转繁体")', bindings: {'java': java}),
        '這是簡體轉繁體',
      );
    });

    test('非字符串参数与缺省参数不抛错', () async {
      final java = createJavaObject();
      expect(await run('java.t2s(123)', bindings: {'java': java}), '123');
      expect(await run('java.s2t()', bindings: {'java': java}), '');
    });

    test('视频源/书源共用的规则上下文可见 java.t2s', () async {
      final context = SimpleRuleContext(
        js: newDartEngine(),
        baseUrl: 'https://example.com',
        javaHost: createJavaObject(),
      );
      expect(await context.evalJs('java.t2s(result)', '繁體字'), '繁体字');
    });
  });
}
