import 'dart:async';
import 'dart:convert';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:legado_core/legado_core.dart';

import '../bridge/legado_client.dart';
import '../webview/webview_bridge.dart';

/// 无界面浏览器宿主：补齐原版 `BackstageWebView` 与 Cronet 两项通用能力。
///
/// 为什么不是每次请求新建一个 WebView：
/// - `cf_clearance` 与引擎的 TLS/HTTP2 指纹、Client Hints、cookie jar 绑定；
///   同一个长期存活的 HeadlessInAppWebView 既是签发端又是抓取端，指纹天然一致；
/// - Android 用系统 WebView、Windows 用 WebView2，与可见验证页同一内核，
///   两者共享 cookie 分区（Windows 上要求同一个默认 UserDataFolder）。
///
/// 单例 + 串行队列：WebView 的导航是共享状态，并发请求互相打断会导致
/// 「A 的页面取到 B 的正文」。串行化换来确定性，代价是同域并发退化为排队。
class HeadlessBrowserHost {
  HeadlessBrowserHost._();

  static final HeadlessBrowserHost instance = HeadlessBrowserHost._();

  HeadlessInAppWebView? _webView;
  InAppWebViewController? _controller;
  Completer<void>? _loadGate;
  Future<void> _queue = Future<void>.value();

  static void install() => instance._install();

  static void dispose() => instance._dispose();

  void _install() {
    // 未接入内置浏览器的平台（Linux / macOS）不注册宿主处理器：
    // HostBackstage.canRunPage / canTransport 为 false，内核直接退回普通 HTTP，
    // 不会尝试创建不存在的 WebView。
    if (!WebViewBridge.supported) return;
    HostBackstage.registerPage(_runPage);
    HostBackstage.registerTransport(_transport);
  }

  void _dispose() {
    HostBackstage.dispose();
    final wv = _webView;
    _webView = null;
    _controller = null;
    unawaited(wv?.dispose());
  }

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    // 队列自身不能因单次失败而断掉。
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<InAppWebViewController> _ensureController() async {
    final existing = _controller;
    if (existing != null && (_webView?.isRunning() ?? false)) return existing;
    final wv = HeadlessInAppWebView(
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        domStorageEnabled: true,
        blockNetworkImage: true,
        cacheEnabled: true,
        incognito: false,
      ),
      onLoadStop: (controller, url) {
        final gate = _loadGate;
        if (gate != null && !gate.isCompleted) gate.complete();
      },
    );
    await wv.run();
    final controller = wv.webViewController;
    if (controller == null) {
      await wv.dispose();
      throw StateError('后台 WebView 未能创建控制器');
    }
    _webView = wv;
    _controller = controller;
    return controller;
  }

  /// 确保后台浏览器当前停留在目标 origin 上，使后续 `fetch` 为同源请求。
  ///
  /// 从 `about:blank` 直接 fetch 跨域地址会被 CORS 拦掉；先导航到站点首页，
  /// 浏览器便在站点自己的安全上下文中带上 HttpOnly 的 `cf_clearance`。
  Future<InAppWebViewController> _ensureOrigin(
    Uri uri,
    Duration timeout,
  ) async {
    final c = await _ensureController();
    // 用一次极轻的 JS 读当前 origin，避免依赖 onLoadStop 的时序。
    final currentOrigin = jsStringValue(
      await c.evaluateJavascript(source: 'window.location.origin'),
    );
    if (currentOrigin != uri.origin) {
      await _navigate(c, uri, const <String, String>{}, timeout);
    }
    await _waitChallengeClear(c, timeout);
    return c;
  }

  Future<void> _navigate(
    InAppWebViewController c,
    Uri uri,
    Map<String, String> headers,
    Duration timeout,
  ) async {
    final gate = Completer<void>();
    _loadGate = gate;
    await c.loadUrl(
      urlRequest: URLRequest(
        url: WebUri(uri.toString()),
        headers: browserSafeHeaders(headers),
      ),
    );
    await gate.future.timeout(timeout);
  }

  /// 等待 JS 挑战自动完成；超过 30 秒仍在挑战页时返回 false。
  ///
  /// 后台 WebView 没有人机交互界面，卡在挑战页时应该让内核退回验证窗口，
  /// 而不是把挑战页 HTML 当正文交回规则解析。
  Future<bool> _waitChallengeClear(
    InAppWebViewController c,
    Duration timeout,
  ) async {
    final deadline = DateTime.now().add(
      timeout < const Duration(seconds: 30)
          ? timeout
          : const Duration(seconds: 30),
    );
    while (DateTime.now().isBefore(deadline)) {
      if (!await WebViewBridge.isCloudflareChallenge(c)) return true;
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    return !await WebViewBridge.isCloudflareChallenge(c);
  }

  /// 执行异步 JS 并轮询写回 `window.__legado_bg_result`。
  ///
  /// Android WebView 的 `evaluateJavascript` 不等待 Promise，WebView2 的
  /// 返回形态也随引擎而异；统一让脚本把 JSON 结果挂到窗口变量上再轮询，
  /// 两个平台行为一致。
  Future<String?> _evalAsync(
    InAppWebViewController c,
    String script,
    Duration timeout,
  ) async {
    await c.evaluateJavascript(
      source: 'window.__legado_bg_result = null; void ($script);',
    );
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final raw = jsStringValue(
        await c.evaluateJavascript(source: 'window.__legado_bg_result'),
      );
      if (raw != null && raw.isNotEmpty && raw != 'null') return raw;
      await Future<void>.delayed(const Duration(milliseconds: 80));
    }
    return null;
  }

  /// 在站点同源上下文中用浏览器网络栈发一个请求。
  Future<Map<String, Object?>?> _fetchInPage(
    InAppWebViewController c,
    Uri uri,
    String method,
    Map<String, String> headers,
    String? body,
    Duration timeout,
  ) async {
    final script = '''
(async function(){
  try {
    const r = await fetch(${jsonEncode(uri.toString())}, {
      method: ${jsonEncode(method)},
      headers: ${jsonEncode(browserSafeHeaders(headers))},
      body: ${jsonEncode(body)},
      credentials: 'include',
      redirect: 'follow'
    });
    const buf = new Uint8Array(await r.arrayBuffer());
    let bin = '';
    for (let i = 0; i < buf.length; i += 0x8000) {
      bin += String.fromCharCode.apply(null, buf.subarray(i, i + 0x8000));
    }
    const h = {};
    r.headers.forEach((v, k) => { h[k] = v; });
    window.__legado_bg_result = JSON.stringify({
      status: r.status, headers: h, url: r.url, body: btoa(bin)
    });
  } catch (e) {
    window.__legado_bg_result = JSON.stringify({ error: String(e) });
  }
})()''';
    final raw = await _evalAsync(c, script, timeout);
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, Object?> ? decoded : null;
    } on Object {
      return null;
    }
  }

  Future<void> _syncCookieToKernel(
    InAppWebViewController c,
    Uri uri,
  ) async {
    final cookie = await WebViewBridge.cookies(c, uri);
    if (cookie == null || cookie.trim().isEmpty) return;
    final ua = await WebViewBridge.userAgent(c) ?? '';
    try {
      await LegadoClient.instance.call('Source.ImportCookie', [
        uri.toString(),
        cookie,
        ua,
      ]);
    } on Object catch (_) {
      // 回填失败不能打断当前抓取（验证页同样做了这个兜底）。
    }
  }

  /// 对齐原版 `BackstageWebView.getStrResponse()`。
  Future<BackstageResult?> _runPage(BackstageRequest req) => _enqueue(() async {
        final timeout = req.timeout;
        final c = await _ensureController();
        final safeHeaders = browserSafeHeaders(req.headers);
        final method = req.method.toUpperCase();
        final isGet = method == 'GET' || method == 'HEAD';
        String html;

        if (isGet) {
          await _ensureOrigin(req.uri, timeout);
          await _navigate(c, req.uri, safeHeaders, timeout);
          if (!await _waitChallengeClear(c, timeout)) {
            return BackstageResult(html: '');
          }
          if (req.delay > Duration.zero) {
            await Future<void>.delayed(req.delay);
          }
          final js = req.javaScript?.trim() ?? '';
          if (js.isNotEmpty) {
            final value = await _evalAsync(c, js, timeout);
            html = value ?? '';
          } else {
            html = await WebViewBridge.html(c) ?? '';
          }
        } else {
          // POST 无法用原生 loadUrl 带 body，走同源 fetch（指纹与 cookie 同源）。
          await _ensureOrigin(req.uri, timeout);
          final res = await _fetchInPage(
            c,
            req.uri,
            method,
            req.headers,
            req.body,
            timeout,
          );
          if (res == null || res['error'] != null) {
            return BackstageResult(html: '');
          }
          final encoded = res['body'] as String? ?? '';
          html = utf8.decode(
            base64Decode(encoded.isEmpty ? '' : encoded),
            allowMalformed: true,
          );
          final js = req.javaScript?.trim() ?? '';
          if (js.isNotEmpty) {
            html = await _evalAsync(c, js, timeout) ?? html;
          }
        }

        final finalUri = Uri.tryParse(
          jsStringValue(await c.evaluateJavascript(source: 'window.location.href')) ??
              req.uri.toString(),
        ) ?? req.uri;
        await _syncCookieToKernel(c, finalUri);
        final cookie = await WebViewBridge.cookies(c, finalUri) ?? '';
        final ua = await WebViewBridge.userAgent(c) ?? '';
        final jar = await WebViewBridge.cookieJar(c, finalUri);
        return BackstageResult(
          html: html,
          cookie: cookie,
          userAgent: ua,
          finalUrl: finalUri,
          jar: jar,
        );
      });

  /// 对齐原版 Cronet 的作用：让已验证域名的后续 HTTP 请求与签发端同栈。
  Future<BackstageHttpResponse?> _transport(
    BackstageTransportRequest req,
  ) =>
      _enqueue(() async {
        final c = await _ensureOrigin(req.uri, req.timeout);
        final res = await _fetchInPage(
          c,
          req.uri,
          req.method.toUpperCase(),
          req.headers,
          req.bodyAsText,
          req.timeout,
        );
        if (res == null || res['error'] != null) return null;
        final status = (res['status'] as num?)?.toInt() ?? 0;
        if (status == 0) return null;
        final encoded = res['body'] as String? ?? '';
        final bytes = encoded.isEmpty ? <int>[] : base64Decode(encoded);
        final finalUri =
            Uri.tryParse(res['url']?.toString() ?? req.uri.toString()) ?? req.uri;
        final headers = <String, List<String>>{};
        final rawHeaders = res['headers'];
        if (rawHeaders is Map) {
          rawHeaders.forEach((k, v) {
            headers['$k'.toLowerCase()] = ['$v'];
          });
        }
        await _syncCookieToKernel(c, finalUri);
        return BackstageHttpResponse(
          statusCode: status,
          headers: headers,
          bodyBytes: bytes,
          finalUri: finalUri,
          cookie: await WebViewBridge.cookies(c, finalUri) ?? '',
          userAgent: await WebViewBridge.userAgent(c) ?? '',
        );
      });
}
