import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'mcp_protocol.dart';

/// 本地 MCP 服务状态快照（供设置页与 `Mcp.Status` 使用）。
class McpServerStatus {
  const McpServerStatus({
    required this.running,
    required this.port,
    this.token = '',
    this.toolCount = 0,
    this.error,
  });

  final bool running;
  final int port;
  final String token;
  final int toolCount;
  final String? error;

  String get url => running ? 'http://127.0.0.1:$port/mcp' : '';

  Map<String, Object?> toJson() => <String, Object?>{
        'running': running,
        'port': port,
        'url': url,
        'token': token,
        'toolCount': toolCount,
        if (error != null) 'error': error,
      };
}

/// MCP Streamable HTTP 传输（仅本地回环）。
///
/// 三条安全边界：
///   1. 只绑定 `127.0.0.1`，不监听局域网；
///   2. 设置 `mcp.token` 非空时强制 Bearer 鉴权（首次启用自动生成一个）；
///   3. 默认关闭，由设置项 `mcp.enabled` 控制启停，不会被隐式拉起。
///
/// 协议上实现 2025-06-18 Streamable HTTP 的最小可用子集：
/// POST /mcp（JSON 或 SSE 响应、Mcp-Session-Id）、DELETE /mcp（结束会话）、
/// 其余路径/方法返回 404/405；不实现 GET SSE 长连接（客户端初始化与调用均走 POST）。
class McpHttpServer {
  McpHttpServer({
    required McpProtocol protocol,
    Duration sessionTtl = const Duration(minutes: 30),
    int maxSessions = 256,
    DateTime Function()? clock,
  })  : _protocol = protocol,
        _sessionTtl = sessionTtl,
        _maxSessions = maxSessions < 1 ? 1 : maxSessions,
        _now = clock ?? DateTime.now;

  final McpProtocol _protocol;
  final Duration _sessionTtl;
  final int _maxSessions;
  final DateTime Function() _now;
  HttpServer? _server;
  String _token = '';
  String? _lastError;

  /// 会话 ID → 最近一次活动时间。无状态请求（未带 Mcp-Session-Id）也会被分配
  /// 会话，因此必须按 TTL 过期与容量上限淘汰，避免长期运行后无限增长。
  final Map<String, DateTime> _sessions = <String, DateTime>{};

  /// 当前存活会话数（供测试观察淘汰行为）。
  int get sessionCount {
    _pruneExpiredSessions();
    return _sessions.length;
  }

  bool get isRunning => _server != null;

  void setError(String? error) => _lastError = error;

  McpServerStatus status() => McpServerStatus(
        running: isRunning,
        port: _server?.port ?? 0,
        token: _token,
        toolCount: _protocol.tools.length,
        error: _lastError,
      );

  /// 启动（幂等：已运行时只更新 token）。
  Future<McpServerStatus> start({
    required int port,
    String token = '',
  }) async {
    if (port < 0 || port > 65535) {
      _lastError = '端口超出范围（0~65535）';
      return status();
    }
    _token = token;
    final existing = _server;
    if (existing != null) {
      _lastError = null;
      return status();
    }

    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
      _server = server;
      _lastError = null;
      server.listen(
        (request) => unawaited(_handle(request)),
        onError: (Object error) {},
        cancelOnError: false,
      );
      return status();
    } catch (e) {
      _lastError = '无法监听 127.0.0.1:$port：$e';
      return status();
    }
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    _lastError = null;
    _sessions.clear();
    if (server != null) {
      await server.close(force: true);
    }
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      if (request.uri.path != '/mcp') {
        await _respond(request, 404, jsonEncode(<String, Object?>{
          'error': 'not found; use POST /mcp',
        }));
        return;
      }
      if (!_authorized(request)) {
        await _respond(request, 401, jsonEncode(<String, Object?>{
          'error': 'unauthorized: 需要匹配的 Bearer token',
        }));
        return;
      }
      final method = request.method.toUpperCase();
      if (method == 'DELETE') {
        final sessionId = request.headers.value('mcp-session-id');
        if (sessionId != null) _sessions.remove(sessionId);
        request.response.statusCode = 200;
        await request.response.close();
        return;
      }
      if (method != 'POST') {
        await _respond(request, 405, jsonEncode(<String, Object?>{
          'error': 'method not allowed',
        }));
        return;
      }
      final sessionHeader = request.headers.value('mcp-session-id');
      if (sessionHeader != null && !_touchSession(sessionHeader)) {
        await _respond(request, 404, jsonEncode(<String, Object?>{
          'error': 'unknown Mcp-Session-Id',
        }));
        return;
      }

      final body = await utf8.decoder.bind(request).join();
      Object? decoded;
      try {
        decoded = jsonDecode(body);
      } on FormatException catch (e) {
        await _writeResult(
          request,
          <String, Object?>{
            'jsonrpc': '2.0',
            'id': null,
            'error': <String, Object?>{'code': -32700, 'message': 'Parse error: ${e.message}'},
          },
          sessionHeader,
        );
        return;
      }

      if (decoded is List) {
        final responses = <Object?>[];
        for (final item in decoded) {
          final response = await _protocol.handle(item);
          if (response != null) responses.add(response);
        }
        if (responses.isEmpty) {
          request.response.statusCode = 202;
          await request.response.close();
        } else {
          await _writeResults(request, responses, sessionHeader);
        }
        return;
      }

      final response = await _protocol.handle(decoded);
      if (response == null) {
        // notification：按 MCP 规范返回 202 Accepted，无正文。
        request.response.statusCode = 202;
        await request.response.close();
        return;
      }
      await _writeResult(request, response, sessionHeader);
    } catch (e) {
      try {
        await _respond(request, 500, jsonEncode(<String, Object?>{
          'error': '$e',
        }));
      } catch (_) {
        // 连接已断开，忽略。
      }
    }
  }

  bool _authorized(HttpRequest request) {
    if (_token.isEmpty) return true;
    final auth = request.headers.value('authorization') ?? '';
    if (auth == 'Bearer $_token') return true;
    return request.headers.value('x-legado-token') == _token;
  }

  Future<void> _writeResult(
    HttpRequest request,
    Map<String, Object?> response,
    String? sessionHeader,
  ) =>
      _writeResults(request, [response], sessionHeader);

  Future<void> _writeResults(
    HttpRequest request,
    List<Object?> responses,
    String? sessionHeader,
  ) async {
    final accept = request.headers.value('accept') ?? '';
    final wantSse = accept.contains('text/event-stream') &&
        !accept.contains('application/json');
    final body = jsonEncode(responses.length == 1 ? responses.single : responses);

    // 客户端未提供会话 ID 时分配一个；initialize 之后客户端应在后续请求回传。
    final sessionId = sessionHeader ?? _newSession();
    request.response.headers.set('Mcp-Session-Id', sessionId);
    request.response.headers.set('MCP-Protocol-Version', kMcpProtocolVersion);

    if (wantSse) {
      request.response.headers.contentType = ContentType(
        'text',
        'event-stream',
        charset: 'utf-8',
      );
      request.response.write('event: message\ndata: $body\n\n');
    } else {
      request.response.headers.contentType = ContentType.json;
      request.response.write(body);
    }
    await request.response.close();
  }

  bool _touchSession(String id) {
    final now = _now();
    final lastSeen = _sessions[id];
    if (lastSeen == null) return false;
    if (now.difference(lastSeen) > _sessionTtl) {
      _sessions.remove(id);
      return false;
    }
    _sessions[id] = now;
    return true;
  }

  void _pruneExpiredSessions() {
    final cutoff = _now().subtract(_sessionTtl);
    _sessions.removeWhere((_, lastSeen) => lastSeen.isBefore(cutoff));
  }

  /// 淘汰最久未活动的会话，直到能再容纳一个新会话。
  void _evictOverflow() {
    while (_sessions.length >= _maxSessions) {
      String? oldestId;
      DateTime? oldest;
      _sessions.forEach((id, seen) {
        if (oldest == null || seen.isBefore(oldest!)) {
          oldest = seen;
          oldestId = id;
        }
      });
      if (oldestId == null) break;
      _sessions.remove(oldestId);
    }
  }

  String _newSession() {
    _pruneExpiredSessions();
    _evictOverflow();
    final bytes = List<int>.generate(16, (_) => Random.secure().nextInt(256));
    final id = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    _sessions[id] = _now();
    return id;
  }

  static Future<void> _respond(
    HttpRequest request,
    int status,
    String body,
  ) async {
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType.json;
    request.response.write(body);
    await request.response.close();
  }
}

/// 生成用于本地 MCP 鉴权的随机 token。
String generateMcpToken() {
  final bytes = List<int>.generate(24, (_) => Random.secure().nextInt(256));
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}
