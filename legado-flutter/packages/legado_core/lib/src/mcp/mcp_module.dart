import 'dart:async';

import '../kernel/module.dart';
import '../kernel/registry.dart';
import '../service/setting/settings_module.dart';
import '../service/setting/settings_service.dart';
import 'mcp_host.dart';
import 'mcp_protocol.dart';
import 'mcp_server.dart';
import 'mcp_tools.dart';

const String _kEnabled = 'mcp.enabled';
const String _kPort = 'mcp.port';
const String _kToken = 'mcp.token';
const Set<String> _kMcpKeys = {_kEnabled, _kPort, _kToken};

/// MCP 域模块。
///
/// 把协议层、HTTP 传输与设置联动装配到内核，并注册 `Mcp.*` 控制方法。
/// 服务默认关闭：只有设置项 `mcp.enabled=true` 或显式调用 `Mcp.Start` 才监听端口。
class McpModule extends CoreModule {
  static McpModule? instance;

  // 先用空工具表占位，register() 拿到完整注册表后替换成真正的协议与传输实例。
  McpProtocol _protocol = McpProtocol(tools: const []);
  McpHttpServer _server =
      McpHttpServer(protocol: McpProtocol(tools: const []));
  SettingsService? _settings;
  Future<void> _syncTail = Future.value();

  @override
  String get name => 'mcp';

  @override
  List<String> get dependsOn => const ['settings'];

  @override
  void register(Registry registry, LegadoContext ctx) {
    final settings = SettingsModule.instance?.service;
    if (settings == null) {
      throw StateError('mcp 依赖 settings，但 settings 模块尚未 register');
    }
    _settings = settings;
    instance = this;

    // 工具表此刻注册表已完整（拓扑排序保证 mcp 在最后注册），
    // 用整张注册表构造一次，后面启停服务复用同一份协议实例。
    final protocol = McpProtocol(
      tools: buildMcpTools(
        registry: registry,
        host: McpHostRegistry.instance,
      ),
      serverVersion: ctx.version,
    );
    _protocol = protocol;
    _server = McpHttpServer(protocol: protocol);

    settings.addListener(_onSettingsChanged);

    registry.method(
      'Mcp.Status',
      (args) async => _server.status().toJson(),
      doc: '本地 MCP 服务状态（运行/端口/地址/令牌/工具数）',
    );

    registry.method(
      'Mcp.Tools',
      (args) async => [
        for (final tool in _protocol.tools) tool.describe(),
      ],
      doc: '已注册的 MCP 工具清单（名称、说明、JSON Schema）',
    );

    registry.method(
      'Mcp.Start',
      (args) async {
        final portArg = _arg(args, 0);
        final tokenArg = _arg(args, 1);
        final values = Map<String, String>.from(settings.values());
        if (portArg is num) values[_kPort] = portArg.toInt().toString();
        if (tokenArg is String && tokenArg.isNotEmpty) {
          values[_kToken] = tokenArg;
        }
        // 显式启动不受 mcp.enabled 限制，也不改写用户设置；关闭开关仍由设置联动负责。
        await _sync(values, persistToken: true, forceEnabled: true);
        return _server.status().toJson();
      },
      params: const ['port int?', 'token String?'],
      doc: '启动本地 MCP 服务（端口/令牌省略时按设置项）；不受开关限制，返回状态快照',
    );

    registry.method(
      'Mcp.Stop',
      (args) async {
        await _server.stop();
        return _server.status().toJson();
      },
      doc: '停止本地 MCP 服务',
    );
  }

  @override
  void onReady(LegadoContext ctx) {
    final settings = _settings;
    if (settings == null) return;
    // 启动时不阻塞内核初始化：端口占用或令牌落库失败只影响 MCP 自身，
    // 通过 Mcp.Status 暴露，不能把整个 App 拖进启动失败页。
    unawaited(_sync(settings.values(), persistToken: true));
  }

  @override
  Future<void> close() async {
    _settings?.removeListener(_onSettingsChanged);
    _settings = null;
    instance = null;
    await _server.stop();
  }

  void _onSettingsChanged(Map<String, String> values, Set<String> changedKeys) {
    if (!changedKeys.any(_kMcpKeys.contains)) return;
    unawaited(_sync(values, persistToken: true));
  }

  /// 串行化启停请求：设置变更与显式 Mcp.Start 可能几乎同时到达，
  /// 用队列而不是「忙就丢弃」，避免快速切换时漏掉最后一次状态。
  Future<void> _sync(
    Map<String, String> values, {
    required bool persistToken,
    bool forceEnabled = false,
  }) {
    final task = _syncTail.then(
      (_) => _doSync(
        values,
        persistToken: persistToken,
        forceEnabled: forceEnabled,
      ),
    );
    _syncTail = task.catchError((Object _) {});
    return task;
  }

  Future<void> _doSync(
    Map<String, String> values, {
    required bool persistToken,
    bool forceEnabled = false,
  }) async {
    try {
      final enabled = forceEnabled || values[_kEnabled] == 'true';
      if (!enabled) {
        await _server.stop();
        return;
      }
      final port = int.tryParse(values[_kPort] ?? '') ?? 17890;
      var token = values[_kToken] ?? '';
      if (token.isEmpty) {
        token = generateMcpToken();
        if (persistToken && _settings != null) {
          await _settings!.update({_kToken: token});
        }
      }
      final current = _server.status();
      if (current.running && current.port == port && current.token == token) {
        return;
      }
      await _server.stop();
      await _server.start(port: port, token: token);
    } on Object catch (e) {
      // 吞掉并留在 status.error 中：设置页能看到原因，其余业务不受影响。
      await _server.stop();
      _server.setError('$e');
    }
  }
}

Object? _arg(List<Object?> args, int index) =>
    index < args.length ? args[index] : null;
