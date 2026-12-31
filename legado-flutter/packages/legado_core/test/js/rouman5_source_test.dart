import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'package:legado_core/src/js/java_host.dart';

import 'helpers.dart';

/// rouman5 书源的图片分带声明离线验证。
///
/// 分带图（`/sr:1/`）的带数由站点私有算法决定：`md5(base64(文件名去扩展名))`
/// 末两位十六进制 `% 10 + 5`。这条规则属于站点知识，**必须写在书源里** ——
/// 内核只解析 `{"op":"bandUnshuffle","bands":N}` 这个声明，不认识任何图床特征。
/// 本用例直接跑仓库 `sources/` 里的真书源，防止哪天有人把算法又挪回 Dart。
File? _findSourceFile(String file) {
  var dir = Directory.current;
  for (var i = 0; i < 6; i++) {
    final candidate = '${dir.path.replaceAll(r'\', '/')}/sources/$file';
    final f = File(candidate);
    if (f.existsSync()) return f;
    if (dir.parent.path == dir.path) break;
    dir = dir.parent;
  }
  return null;
}

Map<String, dynamic> _source(String file) {
  final f = _findSourceFile(file);
  if (f == null) throw StateError('找不到 sources/$file（cwd=${Directory.current.path}）');
  final list = jsonDecode(f.readAsStringSync()) as List;
  return list.first as Map<String, dynamic>;
}

/// 规则层的 `@js:` / `<js>` 由 AnalyzeRule 剥离；直接交给引擎时要手动去壳。
String _stripJs(String rule) {
  var r = rule.trim();
  if (r.toLowerCase().startsWith('@js:')) return r.substring(4).trim();
  if (r.toLowerCase().startsWith('<js>')) {
    final close = RegExp(r'</js>\s*$', caseSensitive: false).firstMatch(r);
    return r.substring(4, close?.start ?? r.length).trim();
  }
  return r;
}

Future<Object?> _evalDecode(String script, String url) async {
  final engine = newEngine();
  try {
    return await engine.eval(script, bindings: <String, Object?>{
      'src': url,
      'java': createJavaObject(),
    });
  } finally {
    engine.dispose();
  }
}

void main() {
  // sources/ 是私有 submodule；CI 未检出时跳过依赖真实书源的用例。
  if (_findSourceFile('rouman5_comic_source.json') == null) return;
  final source = _source('rouman5_comic_source.json');
  final ruleContent = source['ruleContent'] as Map<String, dynamic>;
  final decode = _stripJs('${ruleContent['imageDecode']}');

  const host = 'https://v1.towm85.xyz/m/Kpwm_GkMSE/wm:0';

  test('sr:1 图由书源自己算带数，声明里带 bands', () async {
    var out = '${await _evalDecode(decode, '$host/sr:1/YS9iLzAwMDAzLndlYnA.webp')}';
    expect(jsonDecode(out), <String, Object?>{
      'op': 'bandUnshuffle',
      'bands': 10, // md5('a/b/00003.webp') 末两位 0x23 → 35 % 10 + 5
    });

    out = '${await _evalDecode(decode, '$host/sr:1/YS9iLzAwMDA0LndlYnA.webp')}';
    expect((jsonDecode(out) as Map)['bands'], 6);

    out = '${await _evalDecode(decode, '$host/sr:1/YS9iLzAwMDEyLndlYnA.webp')}';
    expect((jsonDecode(out) as Map)['bands'], 9);
  });

  test('sr:0 是明文图，返回空串表示不处理', () async {
    expect(await _evalDecode(decode, '$host/sr:0/YS9iLzAwMDAzLndlYnA.webp'), '');
  });

  test('token 不是 base64 或地址缺文件名时不出声明', () async {
    // 宁可不还原，也不要按错误带数切图 —— 那比不处理更难看。
    expect(await _evalDecode(decode, '$host/sr:1/!!!notbase64!!!.webp'), '');
    expect(await _evalDecode(decode, '$host/sr:1/'), '');
    expect(await _evalDecode(decode, 'not a url'), '');
  });

  test('带查询串的地址只按路径段取文件名', () async {
    final out =
        '${await _evalDecode(decode, '$host/sr:1/YS9iLzAwMDAzLndlYnA.webp?sign=abc')}';
    expect((jsonDecode(out) as Map)['bands'], 10);
  });
}
