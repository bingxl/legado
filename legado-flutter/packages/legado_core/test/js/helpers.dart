import 'package:legado_core/src/js/js_engine.dart';
import 'package:legado_core/src/js/js_engine_factory.dart';
import 'package:legado_core/src/js/js_exception.dart';

/// 测试统一入口：每次新建 QuickJS 引擎，避免跨用例污染全局变量。
JsEngine newEngine({void Function(String level, String msg)? onLog}) =>
    createJsEngine(onLog: onLog);

Future<Object?> run(String script, {Map<String, Object?> bindings = const {}}) async {
  final engine = newEngine();
  try {
    return await engine.eval(script, bindings: bindings);
  } finally {
    engine.dispose();
  }
}

/// 期望抛出 [JsException]，并把信息交给断言。
Future<JsException> expectError(String script, {Map<String, Object?> bindings = const {}}) async {
  final engine = newEngine();
  try {
    final v = await engine.eval(script, bindings: bindings);
    throw StateError('期望抛出 JsException，但返回了 $v');
  } on JsException catch (e) {
    return e;
  } finally {
    engine.dispose();
  }
}
