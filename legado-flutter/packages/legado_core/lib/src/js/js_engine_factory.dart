import 'js_engine.dart';
import 'quickjs_engine.dart';

/// 构造书源脚本引擎：QuickJS 为唯一生产与测试语义基准。
///
/// 不做静默降级：native 库加载失败或平台不支持时直接抛 [JsEngineUnavailable]，
/// 让问题在启动/首次求值时显式暴露，避免同一份书源在不同环境下落到两套
/// 有细微差异的 JS 语义上（复杂漫画 / 加密书源尤其敏感）。
JsEngine createJsEngine({void Function(String level, String msg)? onLog}) =>
    QuickJsEngine(onLog: onLog);
