import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:legado_core/src/net/net.dart';
import 'package:test/test.dart';

import 'support.dart';

TestServer? _server;
TestServer get server => _server!;

void main() {
  late NetClient net;
  var _hasNet = false;

  setUp(() {
    HostBackstage.dispose();
  });

  tearDown(() async {
    HostBackstage.dispose();
    if (_hasNet) net.close();
    await _server?.close();
  });

  NetClient newClient() {
    _hasNet = true;
    return NetClient(
      maxRetries: 0,
      timeout: const Duration(seconds: 5),
      limiter: testLimiter(),
    );
  }

  Future<void> startServer(
    FutureOr<void> Function(RecordedRequest request, io.HttpRequest raw) handler,
  ) async {
    _server = await TestServer.start(handler);
  }

  group('ChallengeState 浏览器传输层标记', () {
    test('精确 host 与父域回退', () {
      final state = ChallengeState();
      expect(state.usesBrowserTransport('a.example.com'), isFalse);
      state.markBrowserTransport('example.com');
      expect(state.usesBrowserTransport('example.com'), isTrue);
      expect(state.usesBrowserTransport('a.example.com'), isTrue);
      expect(state.usesBrowserTransport('b.a.example.com'), isTrue);
      expect(state.usesBrowserTransport('notexample.com'), isFalse);
      state.unmarkBrowserTransport('example.com');
      expect(state.usesBrowserTransport('a.example.com'), isFalse);
      state.markBrowserTransport('other.org');
      state.clear();
      expect(state.browserTransportHosts, isEmpty);
    });
  });

  group('CloudflareGuard.apply', () {
    test('验证成功后标记为浏览器传输层并落盘 cookie / UA', () {
      final store = CookieStore();
      final state = ChallengeState();
      final guard = CloudflareGuard(store: store, state: state);
      final req = ChallengeRequest(
        uri: Uri.parse('https://example.com/chapter/1'),
        statusCode: 403,
      );
      guard.apply(
        req,
        const ChallengeSolution(
          cookie: 'cf_clearance=abc',
          userAgent: 'Browser/1.0',
        ),
      );
      expect(state.usesBrowserTransport('example.com'), isTrue);
      expect(state.userAgentFor('example.com'), 'Browser/1.0');
      expect(store.getCookieHeader(Uri.parse('https://example.com/')),
          contains('cf_clearance=abc'));
    });
  });

  group('LegadoHttpClient 浏览器传输层', () {
    test('未标记 host 仍走普通 HTTP', () async {
      await startServer((req, raw) => sendHtml(raw, 'plain'));
      net = newClient();
      HostBackstage.registerTransport((r) async => BackstageHttpResponse(
            statusCode: 200,
            headers: const {},
            bodyBytes: utf8.encode('browser'),
            finalUri: r.uri,
          ));
      final resp = await net.get(server.uri('/a'));
      expect(resp.text(), 'plain');
      expect(server.requests.length, 1);
    });

    test('验证过的 host 后续请求走浏览器传输层', () async {
      await startServer((req, raw) => sendHtml(raw, 'plain'));
      net = newClient();
      HostBackstage.registerTransport((r) async {
        expect(r.method, 'GET');
        return BackstageHttpResponse(
          statusCode: 200,
          headers: {'content-type': ['text/html']},
          bodyBytes: utf8.encode('browser:${r.uri.path}'),
          finalUri: r.uri,
          cookie: 'cf_clearance=tok',
          userAgent: 'Browser/1.0',
        );
      });
      final uri = server.uri('/chapter/2');
      net.guard.apply(
        ChallengeRequest(uri: uri, statusCode: 403),
        const ChallengeSolution(cookie: 'cf_clearance=tok'),
      );
      final resp = await net.get(uri);
      expect(resp.text(), 'browser:/chapter/2');
      expect(server.requests, isEmpty);
      expect(net.guard.state.userAgentFor(uri.host), 'Browser/1.0');
    });

    test('传输层返回 null 时回退普通 HTTP', () async {
      await startServer((req, raw) => sendHtml(raw, 'fallback'));
      net = newClient();
      HostBackstage.registerTransport((r) async => null);
      net.guard.state.markBrowserTransport(server.uri('/a').host);
      final resp = await net.get(server.uri('/a'));
      expect(resp.text(), 'fallback');
      expect(server.requests.length, 1);
    });

    test('传输层抛异常时回退普通 HTTP', () async {
      await startServer((req, raw) => sendHtml(raw, 'fallback'));
      net = newClient();
      HostBackstage.registerTransport((r) async => throw StateError('crash'));
      net.guard.state.markBrowserTransport(server.uri('/a').host);
      final resp = await net.get(server.uri('/a'));
      expect(resp.text(), 'fallback');
      expect(server.requests.length, 1);
    });
  });

  group('BackstageTransportRequest.bodyAsText', () {
    test('JSON 按 UTF-8 还原，二进制按 latin1 逐字节保留', () {
      final jsonReq = BackstageTransportRequest(
        uri: Uri.parse('https://example.com/api'),
        method: 'POST',
        headers: {'content-type': 'application/json'},
        body: utf8.encode('{"name":"测试"}'),
      );
      expect(jsonReq.bodyAsText, '{"name":"测试"}');
      final binReq = BackstageTransportRequest(
        uri: Uri.parse('https://example.com/raw'),
        method: 'POST',
        headers: {'content-type': 'application/octet-stream'},
        body: [0x00, 0xFF, 0x80],
      );
      expect(binReq.bodyAsText, String.fromCharCodes([0x00, 0xFF, 0x80]));
      expect(
        BackstageTransportRequest(
          uri: Uri.parse('https://example.com/'),
        ).bodyAsText,
        isNull,
      );
    });
  });
}
