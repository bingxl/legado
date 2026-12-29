import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../core/bridge/legado_client.dart';
import '../../core/webview/webview_bridge.dart';
import 'source_api.dart';

/// 网页登录完成后回导 cookie/UA 的回调（视频源登录页复用本页时传入）。
typedef WebCookieImporter = Future<Map<String, dynamic>?> Function(
  String cookie,
  String userAgent,
  List<Map<String, Object?>> jar,
);

/// 网页登录完成后回导 localStorage 凭证的回调。
typedef WebTokenImporter = Future<void> Function(Map<String, String> tokens);

/// 通用内置浏览器登录页（`loginUrl` 是普通地址、需人工交互的 `page` 方式）。
///
/// 对齐原版 `WebViewLoginFragment`：用源请求头加载登录页，用户自己登录，
/// 点「完成」后重新加载一次，在加载完成的回调里读浏览器完整 cookie
/// （[WebViewBridge.cookies] 走引擎原生 cookie store，含 HttpOnly）
/// 连同 UA 一起交给内核，再关闭页面。
///
/// 默认回导到书源（[SourceApi]）；视频源登录页通过 [importCookies] /
/// [importTokens] 传入自己的回导回调，其余行为（UA 不改写、结构化 jar、
/// reload 兜底）完全共用。
///
/// 引擎由 `flutter_inappwebview` 统一：Android = 系统 WebView，
/// Windows = WebView2。桌面端因此不再需要「复制地址 + 粘贴请求头」兜底。
class SourceLoginWebViewPage extends StatefulWidget {
  const SourceLoginWebViewPage({
    super.key,
    this.sourceId = 0,
    required this.sourceName,
    required this.loginUrl,
    required this.headers,
    this.importCookies,
    this.importTokens,
  });

  /// 书源自增 id；视频源登录走 [importCookies] / [importTokens]，传 0 即可。
  final int sourceId;
  final String sourceName;

  /// `LoginService.login()` 返回的绝对地址（已相对地址补全）。
  final String loginUrl;

  /// 源 header + 粘贴的请求头（Referer 缺失时部分站点会 403）。
  ///
  /// 已经过 `browserSafeHeaders` 过滤：`Cookie` 由浏览器自己的 jar 管，
  /// `User-Agent` **被剔除**（浏览器的 UA 必须与它的 Client Hints 一致，
  /// 否则 Cloudflare 判定伪装、人机验证死循环）。
  ///
  /// 注意：Android 的 WebView 会带上这些头；Windows 的 WebView2 对
  /// `Navigate` 不接受自定义请求头（inappwebview 当前映射如此），
  /// 桌面端这些头可能被忽略——登录页本身通常不依赖它们，影响有限。
  final Map<String, String> headers;

  /// 自定义 cookie/UA 回导；为空时按 [sourceId] 调 `SourceLogin.ImportWebCookies`。
  final WebCookieImporter? importCookies;

  /// 自定义令牌回导；为空时按 [sourceId] 调 `SourceLogin.ImportWebTokens`。
  final WebTokenImporter? importTokens;

  @override
  State<SourceLoginWebViewPage> createState() => _SourceLoginWebViewPageState();
}

class _SourceLoginWebViewPageState extends State<SourceLoginWebViewPage> {
  InAppWebViewController? _controller;

  int _progress = 0;
  String _url = '';
  String? _error;

  /// 点「完成」后进入：reload 当前页，等 onLoadStop 取最新 cookie。
  bool _checking = false;

  /// 当前页是否还是 Cloudflare 挑战页（只用于提示，不干预加载）。
  bool _challenge = false;

  /// 收尾只能一次：onLoadStop 会连发，重复 pop 会把上一页也弹掉。
  bool _finishing = false;

  /// 点完成瞬间先读一份，reload 失败时用它兜底，避免登录态丢失。
  String? _fallbackCookie;
  List<Map<String, Object?>> _fallbackJar = const [];
  String? _fallbackUa;

  /// 站点把登录态放在 localStorage 而非 cookie 时的凭证。
  /// 键名由各书源自定，软件侧不假设——整页读回后由书源 `@js:` header 决定用哪个键。
  Map<String, String> _fallbackTokens = const {};

  // 登录页**不能**改写浏览器 UA（原版
  // `WebViewLoginFragment` 的 `userAgentString = headerMap[UA]` 在本端被有意弃用）。
  //
  // 原版那样做是为了让 `cf_clearance` 与抓取用的 UA 一致，但换掉 UA 串的同时
  // `Sec-CH-UA` / `Sec-CH-UA-Platform` / `navigator.userAgentData` 仍是引擎真实值
  // （Android 上尤其明显：UA 写成 Windows Chrome，Client Hints 却是 Android
  // WebView）。Cloudflare 交叉校验这两个视图，判定为伪装后**人机验证永远过不去**：
  // 表现为挑战页反复重载，用户手动点完又回到挑战页。
  //
  // 正确做法反着来：浏览器用引擎原生 UA 过验证，登录完成后把这个原生 UA
  // 回填给抓取层（见 [SourceApi.importWebCookies]），`cf_clearance` 依然绑定
  // 同一个串。见 `browserSafeHeaders` 里对 `user-agent` 的说明。

  @override
  void initState() {
    super.initState();
    _url = widget.loginUrl;
  }

  /// 每次主文档加载完成：更新地址；收尾阶段则取最新 cookie 并关闭。
  Future<void> _afterPageLoaded(String url) async {
    final controller = _controller;
    if (controller == null || !mounted || _finishing) return;
    setState(() => _url = url);
    if (!_checking) {
      // 提示用：挑战页停留时间通常几秒，没必要干预（自动 reload 只会加重循环）。
      final challenging = await WebViewBridge.isCloudflareChallenge(controller);
      if (mounted && !_finishing && challenging != _challenge) {
        setState(() => _challenge = challenging);
      }
      return;
    }

    final uri = Uri.tryParse(url) ?? Uri.tryParse(widget.loginUrl);
    final jar = uri == null
        ? const <Map<String, Object?>>[]
        : await WebViewBridge.cookieJar(controller, uri);
    final cookie = jar.isNotEmpty
        ? WebViewBridge.jarToHeader(jar)
        : (uri == null ? null : await WebViewBridge.cookies(controller, uri));
    final userAgent = await WebViewBridge.userAgent(controller);
    final tokens = await WebViewBridge.localStorageEntries(controller);
    if (!mounted || _finishing) return;
    await _importAndClose(cookie, jar, userAgent, tokens);
  }

  /// 点「完成」：先存一份当前 cookie，再 reload，让最后一次跳转写入的
  /// cookie（尤其 HttpOnly 的会话项）也进入结果。
  Future<void> _finish() async {
    if (_checking || _finishing) return;
    final controller = _controller;
    final uri = Uri.tryParse(_url) ?? Uri.tryParse(widget.loginUrl);
    if (controller != null && uri != null) {
      _fallbackJar = await WebViewBridge.cookieJar(controller, uri);
      _fallbackCookie = _fallbackJar.isNotEmpty
          ? WebViewBridge.jarToHeader(_fallbackJar)
          : await WebViewBridge.cookies(controller, uri);
      _fallbackUa = await WebViewBridge.userAgent(controller);
      _fallbackTokens = await WebViewBridge.localStorageEntries(controller);
    }
    if (!mounted) return;
    setState(() {
      _checking = true;
      _challenge = false;
    });
    if (controller == null) {
      await _importAndClose(_fallbackCookie, _fallbackJar, _fallbackUa, _fallbackTokens);
      return;
    }
    try {
      await controller.reload();
    } on Object {
      // reload 本身抛错（页面已销毁等）：直接走兜底。
      if (!_finishing) {
        await _importAndClose(_fallbackCookie, _fallbackJar, _fallbackUa, _fallbackTokens);
      }
    }
  }

  Future<void> _importAndClose(
    String? cookie,
    List<Map<String, Object?>> jar,
    String? userAgent, [
    Map<String, String> tokens = const {},
  ]) async {
    if (_finishing) return;
    _finishing = true;
    Map<String, dynamic>? result;
    try {
      result = widget.importCookies != null
          ? await widget.importCookies!(
              cookie ?? '',
              userAgent ?? '',
              jar,
            )
          : await SourceApi.importWebCookies(
              widget.sourceId,
              cookie ?? '',
              userAgent ?? '',
              jar: jar,
            );
      // localStorage 凭证单独导入：站点用 Bearer token 而非 cookie 鉴权时，
      // 只导 cookie 会「浏览器里能看，回软件抓正文仍 403」。
      if (tokens.isNotEmpty) {
        if (widget.importTokens != null) {
          await widget.importTokens!(tokens);
        } else {
          await SourceApi.importWebTokens(widget.sourceId, tokens);
        }
      }
    } on LegadoError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(SnackBar(content: Text('导入登录态失败：${e.message}')));
      }
    }
    if (mounted) Navigator.of(context).pop(result);
  }

  void _cancel() {
    if (_finishing) return;
    _finishing = true;
    Navigator.of(context).pop();
  }

  Future<void> _copyLink() async {
    await Clipboard.setData(ClipboardData(text: _url));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('链接已复制')));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _cancel();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.sourceName, maxLines: 1, overflow: TextOverflow.ellipsis),
          bottom: _progress < 100
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(2),
                  child: LinearProgressIndicator(
                    value: _progress <= 0 ? null : _progress / 100,
                    minHeight: 2,
                  ),
                )
              : null,
          actions: [
            IconButton(
              tooltip: '刷新',
              icon: const Icon(Icons.refresh),
              onPressed: _finishing ? null : () => _controller?.reload(),
            ),
            IconButton(
              tooltip: '复制链接',
              icon: const Icon(Icons.link),
              onPressed: _copyLink,
            ),
          ],
        ),
        body: Column(
          children: [
            Container(
              width: double.infinity,
              color: scheme.secondaryContainer,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Text(
                _challenge
                    ? '站点正在校验浏览器环境，通过后会自动进入页面，再进行登录。'
                    : '登录完成后点「完成」，应用会保存本次登录的 cookie。',
                style: TextStyle(color: scheme.onSecondaryContainer),
              ),
            ),
            if (_error != null)
              Container(
                width: double.infinity,
                color: scheme.errorContainer,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '加载失败：$_error',
                        style: TextStyle(color: scheme.onErrorContainer),
                      ),
                    ),
                    TextButton(
                      onPressed: () => _controller?.reload(),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: InAppWebView(
                initialUrlRequest: URLRequest(
                  url: WebUri(widget.loginUrl),
                  headers: widget.headers,
                ),
                initialSettings: InAppWebViewSettings(
                  javaScriptEnabled: true,
                  supportZoom: true,
                  mediaPlaybackRequiresUserGesture: false,
                  // 刻意不设 userAgent：UA 用引擎原生值，理由见
                  // `_configuredUserAgent` 处的注释（覆盖 UA 会让 CF 无限挑战）。
                ),
                onWebViewCreated: (controller) => _controller = controller,
                onLoadStart: (controller, url) {
                  if (mounted && url != null) setState(() => _url = url.toString());
                },
                onProgressChanged: (controller, progress) {
                  if (mounted) setState(() => _progress = progress);
                },
                onLoadStop: (controller, url) {
                  if (url == null) return;
                  _afterPageLoaded(url.toString());
                },
                onReceivedError: (controller, request, error) {
                  // 子资源失败很常见，只有主文档失败才算页面错误。
                  if (request.isForMainFrame != true) return;
                  if (mounted) setState(() => _error = error.description);
                  // 收尾阶段的 reload 失败：用点完成前读到的 cookie 兜底关闭。
                  if (_checking && !_finishing) {
                    _importAndClose(_fallbackCookie, _fallbackJar, _fallbackUa, _fallbackTokens);
                  }
                },
              ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _url,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    TextButton(onPressed: _cancel, child: const Text('取消')),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: _checking || _finishing ? null : _finish,
                      child: Text(_checking ? '正在保存…' : '完成'),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
