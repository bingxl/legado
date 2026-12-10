import 'dart:io';

import 'package:test/test.dart';

import 'package:legado_core/src/js/java_host.dart';
import 'package:legado_core/src/js/values.dart';

import 'helpers.dart';

/// 漫蛙漫画源（manwame.com）真实规则端到端验证。
///
/// 章节页 fixture 用真实站点 HTML（含被 JS 转义的 params），验证内核补齐的
/// createSymmetricCrypto / base64DecodeToByteArray 字面量还原能解出图片清单。
/// 离线 fixture 放在 test/fixtures/manwame_chapter1.html，避免测试依赖网络。
void main() {
  group('漫蛙漫画源', () {
    test('正文规则：AES 解密 params 得到 68 张图片 URL', () async {
      final fixture = File('test/fixtures/manwame_chapter1.html');
      if (!fixture.existsSync()) {
        // 网络可用时按需录制；CI 离线环境跳过而不是失败。
        return;
      }
      final html = fixture.readAsStringSync();
      final java = createJavaObject();
      final script = r'''
(function () {
var s = String(result);
var m = s.match(/params\s*=\s*'([^']{100,})'/);
if (!m) return '';
var raw = java.base64DecodeToByteArray(m[1]);
if (!raw || raw.length < 32) return '';
var iv = [], data = [];
for (var i = 0; i < raw.length; i++) {
    if (i < 16) iv.push(raw[i]); else data.push(raw[i]);
}
var key = java.strToBytes('5V&RoR%Jf@pJPydF');
var txt = java.createSymmetricCrypto('AES/CBC/PKCS5Padding', key, iv).decryptStr(data);
var obj = JSON.parse(txt);
var imgs = obj.chapter_images || [];
var host = (obj.images_hosts && obj.images_hosts[0]) || '';
var out = '';
for (var j = 0; j < imgs.length; j++) {
    var u = String(imgs[j]);
    if (u.indexOf('://') < 0) u = host.replace(/\/$/, '') + '/' + u.replace(/^\//, '');
    out += '<img src="' + u + '">';
}
return out;
})()
''';
      final v = await run(script, bindings: {'result': html, 'java': java});
      final out = v as String;
      expect(out, isNotEmpty);
      final matches = RegExp(r'<img src="([^"]+)">').allMatches(out).toList();
      expect(matches.length, 68);
      expect(matches.first.group(1), startsWith('https://s1.gimg.top/'));
    });

    test('fixture 含真实 params 字面量转义', () {
      final fixture = File('test/fixtures/manwame_chapter1.html');
      if (!fixture.existsSync()) return;
      final html = fixture.readAsStringSync();
      // 页面里的 base64 被写成 JS 字面量：含 \/ 与 \u002b。
      expect(html, contains(r'\/'));
      expect(html, contains(r'\u002b'));
    });
  });
}
