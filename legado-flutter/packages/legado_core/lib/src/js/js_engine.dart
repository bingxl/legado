/// 书源脚本执行器接口。
///
/// 唯一实现是 [QuickJsEngine]（真 JS 语义，App 与 CLI 同一份实现）。
/// 保留接口是为了规则层、服务层、宿主回调与具体引擎解耦，也便于单测注入。
abstract interface class JsEngine {
  /// 执行一段脚本，返回结果（Dart 值：null/bool/num/String/List/Map）。
  ///
  /// [bindings] 是脚本可见的全局变量与函数，例如 `java`、`result`、`baseUrl`。
  /// 传函数进 bindings 就是桥接（`java.ajax` 这类）：宿主函数可以返回
  /// `Future`，引擎会在调用点等待它完成，脚本侧拿到的仍是最终结果。
  Future<Object?> eval(String script, {Map<String, Object?> bindings});

  /// 释放引擎持有的资源（FFI 实现必须实现它，否则会泄漏 native 句柄）。
  void dispose();
}

/// 引擎根本跑不起来（native 库没编出来、平台不支持等）。
///
/// 注意它和 [JsException] 的区别：这个是「引擎不可用」，后者是「脚本写错了」。
/// 不再有替代引擎可回落，上层应把本异常作为环境故障显式暴露。
class JsEngineUnavailable implements Exception {
  JsEngineUnavailable(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() => 'JsEngineUnavailable: $message';
}
