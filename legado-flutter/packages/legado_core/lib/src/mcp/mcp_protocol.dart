import 'dart:convert';

import 'mcp_tools.dart';

/// MCP 协议版本（Streamable HTTP，2025-06-18 修订）。
const String kMcpProtocolVersion = '2025-06-18';

/// JSON-RPC 2.0 / MCP 消息分发。
///
/// 纯内存逻辑，不碰 HTTP 与 Flutter，因此可以单独单测：
/// 给一条已解码的 JSON 消息，返回一条响应对象（notification 返回 null）。
/// 传输层（HTTP / 未来的 stdio）只负责收发，不重复实现协议语义。
class McpProtocol {
  McpProtocol({
    required List<McpTool> tools,
    String serverVersion = 'dev',
    String protocolVersion = kMcpProtocolVersion,
  })  : _tools = {for (final tool in tools) tool.name: tool},
        _toolList = List.unmodifiable(tools),
        _serverVersion = serverVersion,
        _protocolVersion = protocolVersion;

  final Map<String, McpTool> _tools;
  final List<McpTool> _toolList;
  final String _serverVersion;
  final String _protocolVersion;

  List<McpTool> get tools => _toolList;

  Map<String, Object?> describeServer() => <String, Object?>{
        'name': 'legado',
        'version': _serverVersion,
        'protocolVersion': _protocolVersion,
        'toolCount': _tools.length,
      };

  /// 处理一条 JSON-RPC 消息。
  ///
  /// 返回 null 表示 notification，调用方按 202 Accepted 处理。
  Future<Map<String, Object?>?> handle(Object? raw) async {
    if (raw is! Map) {
      return _error(null, -32600, 'Invalid Request: 需要 JSON 对象');
    }
    final id = raw['id'];
    final hasId = raw.containsKey('id') && id != null;
    final method = raw['method'];
    if (raw['jsonrpc'] != '2.0' || method is! String) {
      return hasId
          ? _error(id, -32600, 'Invalid Request: 需要 jsonrpc=2.0 与 method')
          : null;
    }

    Object? result;
    _RpcError? rpcError;
    try {
      final params = raw['params'];
      final args = params is Map
          ? Map<String, Object?>.from(params)
          : <String, Object?>{};
      result = await _dispatch(method, args);
    } on _RpcError catch (e) {
      rpcError = e;
    } catch (e) {
      rpcError = _RpcError(-32603, 'Internal error: $e');
    }

    if (!hasId) return null;
    if (rpcError != null) return _error(id, rpcError.code, rpcError.message);
    return <String, Object?>{
      'jsonrpc': '2.0',
      'id': id,
      'result': result,
    };
  }

  Future<Object?> _dispatch(String method, Map<String, Object?> args) async {
    switch (method) {
      case 'initialize':
        final requested = args['protocolVersion'];
        final version = requested is String && requested.isNotEmpty
            ? requested
            : _protocolVersion;
        return <String, Object?>{
          'protocolVersion': version,
          'capabilities': <String, Object?>{
            'tools': <String, Object?>{'listChanged': false},
          },
          'serverInfo': <String, Object?>{
            'name': 'legado',
            'version': _serverVersion,
          },
          'instructions':
              'legado 阅读器内核 MCP 服务。工具覆盖书源、书籍漫画缓存、朗读控制、设置与书架；'
              '也可通过 core_call 调用任意内核方法。',
        };

      case 'notifications/initialized':
      case 'notifications/cancelled':
        return <String, Object?>{};

      case 'ping':
        return <String, Object?>{};

      case 'tools/list':
        return <String, Object?>{
          'tools': [for (final tool in _toolList) tool.describe()],
        };

      case 'tools/call':
        return _callTool(args);

      case 'resources/list':
        return <String, Object?>{'resources': <Object?>[]};

      case 'resources/templates/list':
        return <String, Object?>{'resourceTemplates': <Object?>[]};

      case 'prompts/list':
        return <String, Object?>{'prompts': <Object?>[]};

      default:
        throw _RpcError(-32601, 'Method not found: $method');
    }
  }

  Future<Map<String, Object?>> _callTool(Map<String, Object?> args) async {
    final name = args['name'];
    if (name is! String || name.isEmpty) {
      throw _RpcError(-32602, 'Invalid params: tools/call 需要 name');
    }
    final tool = _tools[name];
    if (tool == null) {
      throw _RpcError(-32602, 'Unknown tool: $name');
    }
    final rawArgs = args['arguments'];
    if (rawArgs != null && rawArgs is! Map) {
      throw _RpcError(-32602, 'Invalid params: arguments 必须是 JSON 对象');
    }
    final callArgs = rawArgs is Map
        ? Map<String, Object?>.from(rawArgs)
        : <String, Object?>{};

    // MCP 规范：缺少必填参数属于参数错误，应在工具执行前返回 JSON-RPC -32602，
    // 而不是把 null 摊平给内核后得到含混的业务错误（如「书源不存在 0」）。
    final required = tool.inputSchema['required'];
    if (required is List) {
      final missing = <String>[
        for (final key in required)
          if (key is String &&
              (!callArgs.containsKey(key) || callArgs[key] == null))
            key,
      ];
      if (missing.isNotEmpty) {
        throw _RpcError(
          -32602,
          'Invalid params: 工具 $name 缺少必填参数: ${missing.join(', ')}',
        );
      }
    }

    try {
      final result = await tool.handler(callArgs);
      return <String, Object?>{
        'content': <Object?>[
          <String, Object?>{'type': 'text', 'text': _textOf(result)},
        ],
      };
    } catch (e) {
      // MCP 规范：工具业务失败以 isError=true 的结果返回，而不是 JSON-RPC error，
      // 这样客户端 knows 工具确实被调用了、只是执行没成功。
      return <String, Object?>{
        'content': <Object?>[
          <String, Object?>{'type': 'text', 'text': '$e'},
        ],
        'isError': true,
      };
    }
  }

  static String _textOf(Object? result) {
    if (result == null) return 'null';
    if (result is String) return result;
    try {
      return const JsonEncoder.withIndent('  ').convert(result);
    } catch (_) {
      return '$result';
    }
  }

  static Map<String, Object?> _error(Object? id, int code, String message) =>
      <String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'error': <String, Object?>{'code': code, 'message': message},
      };
}

class _RpcError implements Exception {
  const _RpcError(this.code, this.message);

  final int code;
  final String message;
}
