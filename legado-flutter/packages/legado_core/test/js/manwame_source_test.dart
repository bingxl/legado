import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'package:legado_core/src/js/java_host.dart';
import 'package:legado_core/src/js/values.dart';

import 'helpers.dart';

/// 直接从仓库书源 JSON 读规则跑，确保「交付的 JSON」本身可用，
/// 而不是只在测试里重写一份等价脚本。
void main() {
  test('manwame_comic_source.json 正文规则解出 68 张图', () async {
    final src = File('../../../sources/manwame_comic_source.json');
    final fix = File('test/fixtures/manwame_chapter1.html');
    if (!src.existsSync() || !fix.existsSync()) return;
    final source = (jsonDecode(src.readAsStringSync()) as List).first as Map<String, dynamic>;
    final content = source['ruleContent']['content'] as String;
    expect(content, startsWith('@js:'));
    final script = content.substring(4); // 去掉 @js: 前缀
    final v = await run(script, bindings: {
      'result': fix.readAsStringSync(),
      'java': createJavaObject(),
    });
    final out = v as String;
    final imgs = RegExp(r'<img src="([^"]+)">').allMatches(out).map((m) => m.group(1)!).toList();
    expect(imgs.length, 68);
    expect(imgs.every((u) => u.startsWith('https://s1.gimg.top/')), true);
  });
}
