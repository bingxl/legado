import 'package:legado_core/src/js/java_host.dart';
import 'package:legado_core/src/js/js_engine.dart';
import 'package:legado_core/src/js/js_engine_factory.dart';

import 'package:test/test.dart';

/// `java.put/get` 变量持久化的语义测试。
///
/// 原版 alicesw 这类站点把登录态放在 localStorage 的 Bearer token，
/// 登录脚本用 `java.put('access_token', ...)` 存、header 的 `@js:` 规则
/// 用 `java.get('access_token')` 取。跨请求必须读到同一个值，所以 store
/// 要能桥接到持久化缓存（这里用回调模拟，内核侧落在 v_<url>_<key>）。
void main() {
  test('java.put 写入触发持久化回调，java.get 从回调读回', () async {
    final disk = <String, Object?>{};
    final java = createJavaObject(
      onPutVariable: (key, value) => disk[key] = value,
      onGetVariable: (key) => disk[key],
    );
    final engine = createJsEngine();
    try {
      await engine.eval("java.put('access_token', 'abc123');", bindings: {'java': java});
      expect(disk['access_token'], 'abc123');

      // 换一个「新请求」的 java 宿主（内存 store 是空的），只带持久化回调：
      // 必须仍能读到登录脚本写入的 token。
      final fresh = createJavaObject(
        onGetVariable: (key) => disk[key],
      );
      final value = await engine.eval("java.get('access_token');", bindings: {'java': fresh});
      expect('$value', 'abc123');
    } finally {
      engine.dispose();
    }
  });

  test('内存变量优先于持久化值', () async {
    final disk = <String, Object?>{'token': 'from-disk'};
    final java = createJavaObject(
      variables: {'token': 'from-form'},
      onGetVariable: (key) => disk[key],
    );
    final engine = createJsEngine();
    try {
      final value = await engine.eval("java.get('token');", bindings: {'java': java});
      expect('$value', 'from-form');
    } finally {
      engine.dispose();
    }
  });

  test('header @js: 规则用 java.get 拼出 Authorization: Bearer', () async {
    final disk = <String, Object?>{'access_token': 'tok-xyz'};
    final java = createJavaObject(onGetVariable: (key) => disk[key]);
    const headerRule = r"""
(function(){
  var h={'User-Agent':'Mozilla/5.0'};
  var t=java.get('access_token');
  if(t){h['Authorization']='Bearer '+t;}
  return JSON.stringify(h);
})()
""";
    final engine = createJsEngine();
    try {
      final value = await engine.eval(headerRule, bindings: {'java': java});
      final text = '$value';
      expect(text, contains('Bearer tok-xyz'));
      expect(text, contains('User-Agent'));
    } finally {
      engine.dispose();
    }
  });

  test('未登录时 header @js: 不带 Authorization', () async {
    final java = createJavaObject(onGetVariable: (_) => null);
    const headerRule = r"""
(function(){
  var h={'User-Agent':'Mozilla/5.0'};
  var t=java.get('access_token');
  if(t){h['Authorization']='Bearer '+t;}
  return JSON.stringify(h);
})()
""";
    final engine = createJsEngine();
    try {
      final value = await engine.eval(headerRule, bindings: {'java': java});
      expect('$value', isNot(contains('Authorization')));
    } finally {
      engine.dispose();
    }
  });
}
