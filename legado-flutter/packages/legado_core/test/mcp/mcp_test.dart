import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:legado_core/legado_core.dart';
import 'package:legado_core/src/mcp/mcp_protocol.dart';
import 'package:legado_core/src/mcp/mcp_server.dart';
import 'package:legado_core/src/mcp/mcp_tools.dart';
import 'package:test/test.dart';

void main() {
  group('MCP 协议层', () {
    late McpProtocol protocol;

    setUp(() {
      final registry = Registry()
        ..method('System.Echo', (args) async => args[0], params: const ['value any'])
        ..method('Settings.Values', (args) async => {'reader.fontSize': '20'});
      protocol = McpProtocol(
        tools: buildMcpTools(
          registry: registry,
          host: McpHostRegistry.instance,
        ),
        serverVersion: 'test',
      );
    });

    test('initialize 返回协议版本与工具能力', () async {
      final res = (await protocol.handle({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': {'protocolVersion': kMcpProtocolVersion},
      }))!;
      expect(res.result['protocolVersion'], kMcpProtocolVersion);
      expect((res.result['serverInfo'] as Map)['name'], 'legado');
      expect((res.result['capabilities'] as Map)['tools'], isNotNull);
    });

    test('tools/list 覆盖书源、缓存、朗读与设置，且每个工具有 JSON Schema', () async {
      final res = (await protocol.handle({
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/list',
      }))!;
      final tools = (res.result['tools'] as List).cast<Map<String, dynamic>>();
      final names = tools.map((t) => t['name'] as String).toSet();
      expect(names.length, tools.length);
      for (final required in <String>[
        'source_list', 'source_get', 'source_save', 'source_delete',
        'source_debug_run', 'source_search',
        'cache_start', 'cache_cancel', 'cache_delete', 'cache_stats',
        'reader_get_content', 'reader_get_local_page',
        'read_aloud_start', 'read_aloud_pause', 'read_aloud_stop',
        'read_aloud_next_sentence', 'read_aloud_prev_sentence',
        'read_aloud_next_chapter', 'read_aloud_prev_chapter',
        'settings_get', 'settings_update', 'settings_reset',
        'core_call',
      ]) {
        expect(names, contains(required), reason: '缺少工具 $required');
      }
      for (final tool in tools) {
        expect((tool['inputSchema'] as Map)['type'], 'object');
      }
    });

    test('tools/call 把命名参数按位置顺序摊平给内核方法', () async {
      final res = (await protocol.handle({
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'tools/call',
        'params': {
          'name': 'core_call',
          'arguments': {'method': 'System.Echo', 'args': ['hello']},
        },
      }))!;
      expect(res.result['isError'], isNull);
      final text = (res.result['content'] as List).first['text'] as String;
      expect(text, 'hello');
    });

    test('tools/call 缺少必填参数返回 JSON-RPC -32602，不落到内核业务错误', () async {
      final missing = (await protocol.handle({
        'jsonrpc': '2.0',
        'id': 50,
        'method': 'tools/call',
        'params': {'name': 'source_get', 'arguments': {}},
      }))!;
      expect(missing.containsKey('result'), isFalse);
      expect(missing.error['code'], -32602);
      expect(missing.error['message'] as String, contains('source_get'));
      expect(missing.error['message'] as String, contains('id'));

      // 显式传 null 也按缺失处理。
      final nullValue = (await protocol.handle({
        'jsonrpc': '2.0',
        'id': 51,
        'method': 'tools/call',
        'params': {
          'name': 'source_get',
          'arguments': {'id': null},
        },
      }))!;
      expect(nullValue.error['code'], -32602);
      expect(nullValue.error['message'] as String, contains('id'));

      // 多个必填参数全部列出。
      final multi = (await protocol.handle({
        'jsonrpc': '2.0',
        'id': 52,
        'method': 'tools/call',
        'params': {'name': 'source_debug_run', 'arguments': {}},
      }))!;
      expect(multi.error['code'], -32602);
      expect(multi.error['message'] as String, contains('source_id'));
      expect(multi.error['message'] as String, contains('key'));

      // arguments 不是对象属于协议参数错误。
      final notObject = (await protocol.handle({
        'jsonrpc': '2.0',
        'id': 53,
        'method': 'tools/call',
        'params': {'name': 'read_aloud_status', 'arguments': 'oops'},
      }))!;
      expect(notObject.error['code'], -32602);
      expect(notObject.error['message'] as String, contains('arguments'));
    });

    test('工具业务异常转为 isError=true，而不是 JSON-RPC error', () async {
      final res = (await protocol.handle({
        'jsonrpc': '2.0',
        'id': 4,
        'method': 'tools/call',
        'params': {
          'name': 'core_call',
          'arguments': {'method': 'No.SuchMethod'},
        },
      }))!;
      expect(res.result['isError'], true);
      expect(res.containsKey('error'), isFalse);
    });

    test('notification 无响应，未知 method 返回 -32601', () async {
      expect(
        await protocol.handle({
          'jsonrpc': '2.0',
          'method': 'notifications/initialized',
        }),
        isNull,
      );
      final res = (await protocol.handle({
        'jsonrpc': '2.0',
        'id': 9,
        'method': 'nope',
      }))!;
      expect(res.error['code'], -32601);
    });
  });

  group('MCP 朗读桥', () {
    late Registry registry;
    late McpProtocol protocol;
    late McpHostRegistry host;

    setUp(() {
      host = McpHostRegistry.instance..clearReadAloud();
      registry = Registry()
        ..method('System.Info', (args) async => {'version': 'test'});
      protocol = McpProtocol(
        tools: buildMcpTools(registry: registry, host: host),
      );
    });

    tearDown(() => host.clearReadAloud());

    test('未注册宿主时朗读工具报 UNSUPPORTED', () async {
      final res = (await protocol.handle({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {'name': 'read_aloud_start'},
      }))!;
      expect(res.result['isError'], true);
      expect(
        (res.result['content'] as List).first['text'],
        contains('UNSUPPORTED'),
      );
    });

    test('注册宿主后所有朗读控制动作都正确转发', () async {
      final calls = <String>[];
      host.registerReadAloud(_FakeBridge(calls));
      for (final name in <String>[
        'read_aloud_start',
        'read_aloud_pause',
        'read_aloud_stop',
        'read_aloud_next_sentence',
        'read_aloud_prev_sentence',
        'read_aloud_next_chapter',
        'read_aloud_prev_chapter',
      ]) {
        final res = (await protocol.handle({
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/call',
          'params': {'name': name},
        }))!;
        expect(res.result['isError'], isNull, reason: name);
      }
      await protocol.handle({
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/call',
        'params': {
          'name': 'read_aloud_set_speed',
          'arguments': {'speed': 1.5},
        },
      });
      expect(calls, [
        'start', 'pause', 'stop', 'nextSentence', 'prevSentence',
        'nextChapter', 'prevChapter', 'setSpeed:1.5',
      ]);
    });
  });

  group('MCP 服务与设置联动', () {
    late Directory home;
    late HttpClient http;

    setUp(() async {
      home = await Directory.systemTemp.createTemp('legado-mcp');
      http = HttpClient();
      await LegadoCore.instance.init(homeDir: home.path, version: 'test', host: 'test');
    });

    tearDown(() async {
      http.close();
      await LegadoCore.instance.close();
      if (home.existsSync()) home.deleteSync(recursive: true);
    });

    Future<Map<String, dynamic>> status() async =>
        (await LegadoCore.instance.call('Mcp.Status') as Map).cast<String, dynamic>();

    Future<void> waitUntil(bool Function(Map<String, dynamic>) ok) async {
      for (var i = 0; i < 100; i++) {
        final s = await status();
        if (ok(s)) return;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      fail('等待 MCP 服务状态超时，最后一次: ${await status()}');
    }

    Future<_Resp> post(
      int port,
      Object body, {
      String? token,
      String accept = 'application/json',
      String? sessionId,
      bool delete = false,
    }) async {
      final uri = Uri.parse('http://127.0.0.1:$port/mcp');
      final req = delete
          ? await http.deleteUrl(uri)
          : await http.postUrl(uri);
      if (token != null) req.headers.set('Authorization', 'Bearer $token');
      if (sessionId != null) req.headers.set('Mcp-Session-Id', sessionId);
      if (!delete) {
        req.headers.contentType = ContentType.json;
        req.headers.set('Accept', accept);
        req.write(jsonEncode(body));
      }
      final res = await req.close();
      final text = await utf8.decoder.bind(res).join();
      return _Resp(
        res.statusCode,
        text,
        res.headers.value('mcp-session-id'),
        res.headers.contentType?.mimeType,
      );
    }

    test('默认关闭；打开设置后自动启动并生成 token，关闭即停止', () async {
      final initial = await status();
      expect(initial['running'], false);
      expect(initial['url'], '');
      expect(initial['toolCount'], greaterThan(50));

      await LegadoCore.instance.call('Settings.Update', [
        {'mcp.enabled': 'true', 'mcp.port': '0'},
      ]);
      await waitUntil((s) => s['running'] == true);
      final running = await status();
      expect(running['url'], startsWith('http://127.0.0.1:'));
      expect(running['token'], isNotEmpty);
      final values = await LegadoCore.instance.call('Settings.Values') as Map;
      expect(values['mcp.token'], running['token']);

      final port = running['port'] as int;
      // 无令牌 / 错令牌一律 401。
      final unauth = await post(port, {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'ping',
      });
      expect(unauth.status, 401);

      final token = running['token'] as String;
      final init = await post(
        port,
        {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'initialize',
          'params': {'protocolVersion': kMcpProtocolVersion},
        },
        token: token,
      );
      expect(init.status, 200);
      expect(jsonDecode(init.body)['result']['serverInfo']['name'], 'legado');
      expect(init.sessionId, isNotEmpty);

      final called = await post(
        port,
        {
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/call',
          'params': {
            'name': 'settings_get',
            'arguments': {},
          },
        },
        token: token,
        sessionId: init.sessionId,
      );
      expect(called.status, 200);
      final data = jsonDecode(called.body) as Map<String, dynamic>;
      expect(
        (data['result']['content'] as List).first['text'],
        contains('mcp.enabled'),
      );

      // SSE 模式：客户端只接受 text/event-stream 时返回 event: message。
      final sse = await post(
        port,
        {'jsonrpc': '2.0', 'id': 3, 'method': 'ping'},
        token: token,
        accept: 'text/event-stream',
      );
      expect(sse.status, 200);
      expect(sse.body, startsWith('event: message\ndata: '));

      final removed = await post(
        port,
        {},
        token: token,
        sessionId: init.sessionId,
        delete: true,
      );
      expect(removed.status, 200);

      await LegadoCore.instance.call('Settings.Update', [
        {'mcp.enabled': 'false'},
      ]);
      await waitUntil((s) => s['running'] == false);
    });

    test('显式 Mcp.Start / Mcp.Stop 可绕过设置开关控制服务', () async {
      final started = await LegadoCore.instance.call('Mcp.Start', [0, 'fixed-token']) as Map;
      expect(started['running'], true);
      expect(started['token'], 'fixed-token');
      final tools = await LegadoCore.instance.call('Mcp.Tools') as List;
      expect(tools.length, greaterThan(50));

      final stopped = await LegadoCore.instance.call('Mcp.Stop') as Map;
      expect(stopped['running'], false);
      expect((await status())['url'], '');
    });
  });

  group('MCP 会话生命周期', () {
    late McpHttpServer server;
    late HttpClient http;
    late DateTime now;
    late int port;

    setUp(() async {
      now = DateTime.utc(2026, 1, 1);
      http = HttpClient();
      final registry = Registry()
        ..method('System.Info', (args) async => {'version': 'test'});
      server = McpHttpServer(
        protocol: McpProtocol(
          tools: buildMcpTools(
            registry: registry,
            host: McpHostRegistry.instance,
          ),
        ),
        sessionTtl: const Duration(minutes: 5),
        maxSessions: 2,
        clock: () => now,
      );
      final started = await server.start(port: 0, token: '');
      expect(started.running, true);
      port = started.port;
    });

    tearDown(() async {
      http.close();
      await server.stop();
    });

    Future<_Resp> post(
      Object body, {
      String? sessionId,
      bool delete = false,
    }) async {
      final uri = Uri.parse('http://127.0.0.1:$port/mcp');
      final req = delete ? await http.deleteUrl(uri) : await http.postUrl(uri);
      if (sessionId != null) req.headers.set('Mcp-Session-Id', sessionId);
      if (!delete) {
        req.headers.contentType = ContentType.json;
        req.headers.set('Accept', 'application/json');
        req.write(jsonEncode(body));
      }
      final res = await req.close();
      final text = await utf8.decoder.bind(res).join();
      return _Resp(
        res.statusCode,
        text,
        res.headers.value('mcp-session-id'),
        res.headers.contentType?.mimeType,
      );
    }

    Future<_Resp> initialize() => post({
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'initialize',
          'params': {'protocolVersion': kMcpProtocolVersion},
        });

    Future<_Resp> ping(String? sessionId) => post({
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'ping',
        }, sessionId: sessionId);

    test('会话按 TTL 过期，活跃请求会续期', () async {
      final init = await initialize();
      final sid = init.sessionId!;
      expect(server.sessionCount, 1);

      now = now.add(const Duration(minutes: 4));
      expect((await ping(sid)).status, 200);
      now = now.add(const Duration(minutes: 4));
      expect((await ping(sid)).status, 200, reason: '距上次活动 4 分钟，应续期');

      now = now.add(const Duration(minutes: 5, seconds: 1));
      final expired = await ping(sid);
      expect(expired.status, 404);
      expect(server.sessionCount, 0);
    });

    test('会话数受上限约束，淘汰最久未活动者', () async {
      final s1 = (await initialize()).sessionId!;
      now = now.add(const Duration(seconds: 1));
      final s2 = (await initialize()).sessionId!;
      now = now.add(const Duration(seconds: 1));
      final s3 = (await initialize()).sessionId!;
      expect(server.sessionCount, 2);
      expect((await ping(s1)).status, 404, reason: '最旧会话应被淘汰');
      expect((await ping(s2)).status, 200);
      expect((await ping(s3)).status, 200);

      // 不带会话头的无状态请求也会分配会话；同样受上限约束，不会无限累积。
      for (var i = 0; i < 5; i++) {
        final res = await ping(null);
        expect(res.status, 200);
        expect(res.sessionId, isNotEmpty);
        expect(server.sessionCount, lessThanOrEqualTo(2));
      }
    });
  });
}

extension _JsonRpcResult on Map<String, Object?> {
  Map<String, Object?> get result => this['result'] as Map<String, Object?>;
  Map<String, Object?> get error => this['error'] as Map<String, Object?>;
}

class _Resp {
  const _Resp(this.status, this.body, this.sessionId, this.mimeType);

  final int status;
  final String body;
  final String? sessionId;
  final String? mimeType;
}

class _FakeBridge implements McpReadAloudBridge {
  _FakeBridge(this.calls);

  final List<String> calls;

  @override
  Future<Map<String, Object?>> status() async => {'hasSession': true};

  @override
  Future<void> start() async => calls.add('start');

  @override
  Future<void> pause() async => calls.add('pause');

  @override
  Future<void> stop() async => calls.add('stop');

  @override
  Future<void> nextSentence() async => calls.add('nextSentence');

  @override
  Future<void> prevSentence() async => calls.add('prevSentence');

  @override
  Future<void> nextChapter() async => calls.add('nextChapter');

  @override
  Future<void> prevChapter() async => calls.add('prevChapter');

  @override
  Future<void> setSpeed(double speed) async => calls.add('setSpeed:$speed');

  @override
  Future<void> setPitch(double pitch) async => calls.add('setPitch:$pitch');

  @override
  Future<void> setAutoPage(bool enabled) async => calls.add('setAutoPage:$enabled');
}
