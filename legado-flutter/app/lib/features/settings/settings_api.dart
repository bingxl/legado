import '../../core/bridge/dto.dart';
import '../../core/bridge/legado_client.dart';

/// 设置域的控制面方法封装。
///
/// 方法名刻意留在本 feature 内，而不是追加到共享的 `core/bridge/api.dart`：
/// 那是并行开发时的公共写入点，set 模块还没定型，先局部维护避免冲突。
/// 参数全部是位置参数（Settings.Update 是唯一一个 map 参数）。
class SettingsApi {
  SettingsApi._();

  static const schema = 'Settings.Schema';
  static const values = 'Settings.Values';
  static const update = 'Settings.Update';
  static const reset = 'Settings.Reset';
  static const reader = 'Settings.Reader';
  static const systemProxy = 'Settings.SystemProxy';
  static const mcpStatus = 'Mcp.Status';

  static LegadoClient get _c => LegadoClient.instance;

  /// Schema 是页面结构的唯一来源，UI 不硬编码分组与控件类型。
  static Future<Map<String, dynamic>> fetchSchema() async =>
      asStringMap(await _c.call(schema));

  /// 全部有效值，键与 Schema item.key 一一对应，值统一为字符串。
  static Future<Map<String, dynamic>> fetchValues() async =>
      asStringMap(await _c.call(values));

  /// 增量保存，返回保存后的全量有效值（服务端已夹区间/对齐 step/校验下拉值）。
  static Future<Map<String, dynamic>> updateValues(
    Map<String, String> patch,
  ) async => asStringMap(await _c.call(update, [patch]));

  /// keys 为空表示全部重置。注意外层 args 仍是一个数组，故实际为 `[[]]`。
  static Future<Map<String, dynamic>> resetValues(List<String> keys) async =>
      asStringMap(await _c.call(reset, [keys]));

  /// 强类型阅读配置。设置页不直接用它（本地乐观值要即时生效），
  /// 保留给阅读器/校验脚本对照。
  static Future<Map<String, dynamic>> fetchReader() async =>
      asStringMap(await _c.call(reader));

  /// 代理状态快照：`{mode, manual, manualValid, systemChecked, systemProxy, effective}`。
  ///
  /// [refresh] 为 true 时内核先重新探测系统代理（用户在系统里刚开了代理客户端，
  /// 或从代理软件里复制了端口之后点「重新检测」）。
  static Future<Map<String, dynamic>> fetchSystemProxy({
    bool refresh = false,
  }) async => asStringMap(await _c.call(systemProxy, [refresh]));

  /// MCP 服务状态快照：`{running, port, url, token, toolCount, error?}`。
  static Future<Map<String, dynamic>> fetchMcpStatus() async =>
      asStringMap(await _c.call(mcpStatus));
}
