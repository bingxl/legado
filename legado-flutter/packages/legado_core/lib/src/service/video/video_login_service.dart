/// 视频源登录域。
///
/// 与书源登录域 [LoginService] 同一套语义与契约（三种 `loginUrl` 形态 +
/// `header` 兜底 + 内置浏览器回导四件套 + `loginCheckJs` 探测），差别只有两点：
/// 1. 源主键是 `videoSourceUrl`（字符串）而不是书源自增 id；
/// 2. 登录态与抓取链路共用同一个 [NetClient]（同一 CookieStore / UA 覆盖表 /
///    `cookies.json`），否则内置浏览器登录完视频源仍然抓不到。
///
/// 粘贴的请求头与登录回执复用 `source_login` 表，键见 [videoLoginKey]。
library;

import 'dart:convert';

import 'package:logging/logging.dart';

import '../../domain/domain.dart' hide Cookie;
import '../../kernel/errors.dart';
import '../../net/net.dart';
import '../../rules/rules.dart';
import '../../store/store.dart';
import '../login/login_service.dart';
import 'video_fetch_service.dart';

final Logger _log = Logger('legado.video.login');

/// 视频源登录服务。
class VideoLoginService {
  VideoLoginService({required StoreDaos daos, required VideoFetchService fetch})
      : _daos = daos,
        _fetch = fetch;

  final StoreDaos _daos;
  final VideoFetchService _fetch;

  // ----------------------------------------------------------------------
  // 读
  // ----------------------------------------------------------------------

  LoginProfileView profile(String sourceUrl) {
    final source = _fetch.requireSource(sourceUrl);
    final record = _daos.sourceLogin.get(videoLoginKey(source.videoSourceUrl));
    final loginUrl = (source.loginUrl ?? '').trim();
    final hasCookie = _hasCookie(source);
    return LoginProfileView(
      // 视频源没有自增 id 与类型枚举；契约里保留字段以复用同一视图结构。
      sourceId: 0,
      sourceName: source.videoSourceName,
      sourceUrl: source.videoSourceUrl,
      sourceType: 0,
      kind: _kindOf(loginUrl),
      loginUrl: loginUrl,
      fields: _fieldsOf(source.loginUi),
      info: record?.info ?? '',
      hasCookie: hasCookie,
      cookieMask: _cookieMask(source),
      header: record?.header ?? '',
      checkJs: (source.loginCheckJs ?? '').trim(),
      updatedAt: record?.updatedAt ?? 0,
    );
  }

  String header(String sourceUrl) =>
      _daos.sourceLogin
          .get(videoLoginKey(_fetch.requireSource(sourceUrl).videoSourceUrl))
          ?.header ??
      '';

  /// 加载网页登录页时应带的请求头（源 `header` + 用户粘贴的请求头），
  /// 已剔除 Cookie/UA 等浏览器自己管的头。
  Future<Map<String, String>> loginHeaders(String sourceUrl) async =>
      browserSafeHeaders(
        await _fetch.headersOfAsync(_fetch.requireSource(sourceUrl)),
      );

  // ----------------------------------------------------------------------
  // 写
  // ----------------------------------------------------------------------

  /// 登录。按 `loginUrl` 形态分派（`js` / `request` / `page` / `header`）。
  Future<LoginResultView> login(String sourceUrl, Map<String, String> form) async {
    final source = _fetch.requireSource(sourceUrl);
    final loginUrl = (source.loginUrl ?? '').trim();
    if (loginUrl.isEmpty) {
      return LoginResultView(
        ok: false,
        loggedIn: _hasCookie(source),
        message: '该视频源没有配置登录地址，请粘贴浏览器请求头',
        cookieMask: _cookieMask(source),
      );
    }
    switch (_kindOf(loginUrl)) {
      case 'js':
        return _runScript(source, _scriptOf(loginUrl), form);
      case 'request':
        return _loginByRequest(source, loginUrl, form);
      default:
        return LoginResultView(
          ok: true,
          loggedIn: false,
          message: '该视频源需要网页登录：在内置浏览器打开下面地址登录后，点「完成」保存 cookie',
          openUrl: _absolute(loginUrl, source.videoSourceUrl),
          cookieMask: _cookieMask(source),
        );
    }
  }

  /// 保存手动粘贴的请求头；传空串表示清除。
  Future<LoginResultView> saveHeader(String sourceUrl, String header) async {
    final source = _fetch.requireSource(sourceUrl);
    final url = source.videoSourceUrl;
    final key = videoLoginKey(url);
    final text = header.trim();
    if (text.isEmpty) {
      _daos.sourceLogin.delete(key);
      return LoginResultView(
        ok: true,
        loggedIn: _hasCookie(source),
        message: '已清除粘贴的请求头',
        cookieMask: _cookieMask(source),
      );
    }
    final uri = Uri.tryParse(url);
    if (uri == null) {
      throw LegadoException(ErrorCode.invalid, '视频源地址非法: $url');
    }
    final cookieValue = _extractCookie(text);
    if (cookieValue.isNotEmpty) {
      try {
        _fetch.net.cookies.importCookieHeader(uri, cookieValue);
        await _fetch.persistCookies();
      } on Object catch (e) {
        _log.warning('导入 cookie 失败: $e');
      }
    }
    _daos.sourceLogin.put(
      SourceLoginRecord(
        bookSourceUrl: key,
        header: text,
        info: '手动粘贴请求头',
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    final loggedIn = _hasCookie(source);
    return LoginResultView(
      ok: true,
      loggedIn: loggedIn,
      message: loggedIn
          ? '已保存请求头并导入 cookie'
          : '已保存请求头，但没有解析出 cookie（请确认包含 Cookie: 行）',
      cookieMask: _cookieMask(source),
    );
  }

  /// 内置浏览器登录完成后，把读回的 cookie 与 UA 导入内核（四件套见
  /// `docs/视频源字段表.md` §6.2）。
  Future<LoginResultView> importWebCookies(
    String sourceUrl,
    String cookie,
    String userAgent, {
    String jarJson = '',
  }) async {
    final source = _fetch.requireSource(sourceUrl);
    final siteUri = Uri.tryParse(source.videoSourceUrl);
    if (siteUri == null || siteUri.host.isEmpty) {
      throw LegadoException(
        ErrorCode.invalid,
        '视频源地址非法: ${source.videoSourceUrl}',
      );
    }
    final jar = _parseJar(jarJson);
    final text = cookie.trim();
    if (jar.isEmpty && text.isEmpty) {
      return LoginResultView(
        ok: false,
        loggedIn: _hasCookie(source),
        message: '浏览器没有返回 cookie，请确认已登录后再点「完成」',
        cookieMask: _cookieMask(source),
      );
    }

    // 1. 浏览器是权威来源：先清掉本站（含父子域）旧 cookie。
    _fetch.net.cookies.removeAll(siteUri);
    var usedJar = false;
    if (jar.isNotEmpty) {
      for (final item in jar) {
        _fetch.net.cookies.put(item);
      }
      usedJar = true;
    }
    if (text.isNotEmpty && !_jarCovers(jar, siteUri.host)) {
      _fetch.net.cookies.importCookieHeader(siteUri, text, path: '/');
      usedJar = false;
    }

    // 2. UA 与登录会话一致。
    final ua = userAgent.trim();
    if (ua.isNotEmpty) {
      final hosts = <String>{
        siteUri.host.toLowerCase(),
        for (final c in jar) c.domain.toLowerCase(),
      };
      for (final host in hosts) {
        if (host.isNotEmpty) _fetch.net.guard.state.setUserAgent(host, ua);
      }
    }

    // 3. 粘贴头里的旧 Cookie 行必须删掉。
    _dropPastedCookieLine(source);
    await _fetch.persistCookies();

    final loggedIn = _hasCookie(source);
    final key = videoLoginKey(source.videoSourceUrl);
    _daos.sourceLogin.put(
      SourceLoginRecord(
        bookSourceUrl: key,
        header: _daos.sourceLogin.get(key)?.header ?? '',
        info: loggedIn ? '网页登录完成' : '网页登录已导入 cookie',
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    return LoginResultView(
      ok: true,
      loggedIn: loggedIn,
      message: loggedIn
          ? '登录成功，cookie 与 UA 已保存'
          : (usedJar
              ? 'cookie 已保存，但没有一条命中视频源地址（登录可能发生在子域/跳板页）'
              : 'cookie 已保存，但未检测到登录态'),
      cookieMask: _cookieMask(source),
    );
  }

  /// 导入浏览器 localStorage 里的凭证，落到 `v_<videoSourceUrl>_<key>`，
  /// 供 `header` 的 `@js:` 用 `java.get('<key>')` 读取。
  Future<LoginResultView> importWebTokens(
    String sourceUrl,
    Map<String, String> tokens,
  ) async {
    final source = _fetch.requireSource(sourceUrl);
    for (final entry in tokens.entries) {
      final key = entry.key.trim();
      if (key.isEmpty) continue;
      final value = entry.value.trim();
      final cacheKey = videoVarKey(source.videoSourceUrl, key);
      if (value.isEmpty) {
        _daos.cache.delete(cacheKey);
        _daos.cache.delete(videoVarLegacyKey(source.videoSourceUrl, key));
      } else {
        _daos.cache.put(cacheKey, value);
      }
    }
    final hasToken = tokens.values.any((v) => v.trim().isNotEmpty);
    final rowKey = videoLoginKey(source.videoSourceUrl);
    final record = _daos.sourceLogin.get(rowKey) ??
        SourceLoginRecord(bookSourceUrl: rowKey);
    record.bookSourceUrl = rowKey;
    record.info = hasToken ? '网页登录完成（含 token）' : '网页登录已导入 cookie';
    record.updatedAt = DateTime.now().millisecondsSinceEpoch;
    _daos.sourceLogin.put(record);
    return LoginResultView(
      ok: true,
      loggedIn: hasToken || _hasCookie(source),
      message: hasToken ? '登录凭证已保存' : '本地凭证已清除',
      cookieMask: _cookieMask(source),
    );
  }

  /// 清登录态。[withForm]=true 连粘贴的请求头一起删。
  Future<void> clear(String sourceUrl, bool withForm) async {
    final source = _fetch.requireSource(sourceUrl);
    final uri = Uri.tryParse(source.videoSourceUrl);
    if (uri != null) {
      _fetch.net.cookies.removeAll(uri);
      await _fetch.persistCookies();
    }
    final key = videoLoginKey(source.videoSourceUrl);
    if (withForm) {
      _daos.sourceLogin.delete(key);
    } else {
      _daos.sourceLogin.clearInfo(key);
    }
  }

  // ----------------------------------------------------------------------
  // 探测
  // ----------------------------------------------------------------------

  /// 探测当前账号是否需要登录。
  ///
  /// 有 `loginCheckJs` 以脚本为准（返回 true = 需要登录）；否则退化为
  /// 「请求失败或没有 cookie」。
  Future<LoginProbeView> check(String sourceUrl, String probeUrl) async {
    final source = _fetch.requireSource(sourceUrl);
    final url = probeUrl.trim().isEmpty
        ? source.videoSourceUrl
        : _absolute(probeUrl.trim(), source.videoSourceUrl);

    HttpResponse response;
    try {
      response = await _fetch.requestUrl(source, url);
    } on Object catch (e) {
      return LoginProbeView(
        needLogin: true,
        detail: '请求失败: $e',
        statusCode: 0,
        url: url,
      );
    }

    final checkJs = _scriptOf((source.loginCheckJs ?? '').trim());
    if (checkJs.isNotEmpty) {
      final body = response.text();
      try {
        final context = SimpleRuleContext(
          js: _fetch.js,
          baseUrl: response.finalUri.toString(),
          source: source.toJson(),
          jsLib: source.jsLib ?? '',
          javaHost: _fetch.javaHostOf(source),
          extraBindings: <String, Object?>{
            'src': body,
            'result': body,
            'title': '',
          },
        );
        final value = await context.evalJs(checkJs, body);
        final needLogin = value == true || '$value'.trim().toLowerCase() == 'true';
        return LoginProbeView(
          needLogin: needLogin,
          detail: 'loginCheckJs 判定：$value',
          statusCode: response.statusCode,
          url: url,
        );
      } on Object catch (e) {
        return LoginProbeView(
          needLogin: !_hasCookie(source),
          detail: 'loginCheckJs 执行失败（$e），按 cookie 是否存在判断',
          statusCode: response.statusCode,
          url: url,
        );
      }
    }

    final hasCookie = _hasCookie(source);
    final needLogin = !response.isSuccess || !hasCookie;
    return LoginProbeView(
      needLogin: needLogin,
      detail: response.isSuccess
          ? (hasCookie
              ? 'HTTP ${response.statusCode}，已有 cookie'
              : 'HTTP ${response.statusCode}，但没有登录 cookie')
          : 'HTTP ${response.statusCode}',
      statusCode: response.statusCode,
      url: url,
    );
  }

  // ----------------------------------------------------------------------
  // 内部
  // ----------------------------------------------------------------------

  String _kindOf(String loginUrl) {
    final trimmed = loginUrl.trim();
    if (trimmed.isEmpty) return 'header';
    if (trimmed.contains('<js>') ||
        trimmed.toLowerCase().startsWith('@js:')) {
      return 'js';
    }
    if (RegExp(r',\s*\{').hasMatch(trimmed)) return 'request';
    return 'page';
  }

  String _scriptOf(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return '';
    final jsBlock = RegExp(r'<js>([\s\S]*?)</js>', caseSensitive: false)
        .firstMatch(text);
    if (jsBlock != null) return jsBlock.group(1)?.trim() ?? '';
    if (text.toLowerCase().startsWith('@js:')) {
      return text.substring(4).trim();
    }
    return text;
  }

  Future<LoginResultView> _runScript(
    VideoSource source,
    String script,
    Map<String, String> form,
  ) async {
    if (script.isEmpty) {
      return LoginResultView(
        ok: false,
        loggedIn: _hasCookie(source),
        message: '登录规则里没有可执行的脚本',
        cookieMask: _cookieMask(source),
      );
    }
    final aliases = <String, Object?>{...form};
    aliases.putIfAbsent('form', () => form);
    for (final entry in form.entries) {
      final lower = entry.key.toLowerCase();
      if (lower.contains('账') || lower.contains('user') || lower.contains('mail')) {
        aliases.putIfAbsent('key', () => entry.value);
        aliases.putIfAbsent('username', () => entry.value);
      } else if (lower.contains('密') || lower.contains('pass') || lower.contains('pwd')) {
        aliases.putIfAbsent('password', () => entry.value);
      }
    }
    aliases['login'] = (List<Object?> args) {
      throw StateError('该登录脚本调用 login()，需要网页登录，请改用 page 方式或粘贴请求头');
    };

    final context = SimpleRuleContext(
      js: _fetch.js,
      baseUrl: source.videoSourceUrl,
      variables: form,
      source: source.toJson(),
      jsLib: source.jsLib ?? '',
      javaHost: _fetch.javaHostOf(source, variables: form),
      extraBindings: aliases,
    );

    final key = videoLoginKey(source.videoSourceUrl);
    try {
      final value = await context.evalJs(script, null);
      await _fetch.persistCookies();
      final loggedIn = _hasCookie(source);
      final output = value == null ? '' : '$value';
      _daos.sourceLogin.put(
        SourceLoginRecord(
          bookSourceUrl: key,
          header: _daos.sourceLogin.get(key)?.header ?? '',
          info: loggedIn ? '脚本登录成功' : '脚本已执行，未检测到 cookie',
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      return LoginResultView(
        ok: true,
        loggedIn: loggedIn,
        message: loggedIn
            ? '登录成功'
            : '脚本执行完成，但没有新的登录 cookie（站点可能返回了失败页）',
        output: output,
        cookieMask: _cookieMask(source),
      );
    } on Object catch (e) {
      return LoginResultView(
        ok: false,
        loggedIn: _hasCookie(source),
        message: '登录脚本执行失败: $e',
        cookieMask: _cookieMask(source),
      );
    }
  }

  Future<LoginResultView> _loginByRequest(
    VideoSource source,
    String loginUrl,
    Map<String, String> form,
  ) async {
    final key = videoLoginKey(source.videoSourceUrl);
    try {
      final context = SimpleRuleContext(
        js: _fetch.js,
        baseUrl: source.videoSourceUrl,
        variables: form,
        source: source.toJson(),
        jsLib: source.jsLib ?? '',
        javaHost: _fetch.javaHostOf(source, variables: form),
      );
      final analyzer = UrlRuleAnalyzer(context);
      final analyzed = await analyzer.analyze(
        loginUrl,
        baseUrl: source.videoSourceUrl,
      );
      final response = await _fetch.requestAnalyzed(source, analyzed);
      await _fetch.persistCookies();
      final loggedIn = _hasCookie(source);
      final ok = response.isSuccess && loggedIn;
      _daos.sourceLogin.put(
        SourceLoginRecord(
          bookSourceUrl: key,
          header: _daos.sourceLogin.get(key)?.header ?? '',
          info: ok ? '接口登录成功' : '接口登录返回 HTTP ${response.statusCode}',
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      return LoginResultView(
        ok: response.isSuccess,
        loggedIn: loggedIn,
        message: ok
            ? '登录成功'
            : 'HTTP ${response.statusCode}，${loggedIn ? '已拿到登录 cookie' : '没有拿到登录 cookie'}',
        cookieMask: _cookieMask(source),
      );
    } on Object catch (e) {
      return LoginResultView(
        ok: false,
        loggedIn: _hasCookie(source),
        message: '登录请求失败: $e',
        cookieMask: _cookieMask(source),
      );
    }
  }

  String _extractCookie(String text) {
    for (final line in text.split(RegExp(r'\r?\n'))) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      final idx = trimmed.indexOf(':');
      if (idx > 0 && trimmed.substring(0, idx).trim().toLowerCase() == 'cookie') {
        return trimmed.substring(idx + 1).trim();
      }
    }
    final single = text.trim();
    if (!single.contains('\n') && !single.contains(':') && single.contains('=')) {
      return single;
    }
    return '';
  }

  bool _jarCovers(List<Cookie> jar, String host) {
    final target = host.toLowerCase();
    for (final c in jar) {
      final d = c.domain.toLowerCase();
      if (d.isEmpty) continue;
      if (d == target ||
          target.endsWith('.$d') ||
          d.endsWith('.$target')) {
        return true;
      }
    }
    return false;
  }

  List<Cookie> _parseJar(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return const [];
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      return const [];
    }
    if (decoded is! List) return const [];
    final out = <Cookie>[];
    for (final item in decoded) {
      if (item is! Map) continue;
      final name = '${item['name'] ?? ''}'.trim();
      if (name.isEmpty) continue;
      final rawDomain = '${item['domain'] ?? ''}'.trim().toLowerCase();
      final domain = rawDomain.startsWith('.')
          ? rawDomain.substring(1)
          : rawDomain;
      if (domain.isEmpty) continue;
      final rawPath = '${item['path'] ?? ''}'.trim();
      final expiresMs = item['expiresMs'];
      final expires = expiresMs is num && expiresMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(expiresMs.toInt())
          : null;
      final sameSite = item['sameSite'];
      out.add(Cookie(
        name: name,
        value: '${item['value'] ?? ''}',
        domain: domain,
        hostOnly: item['hostOnly'] == true,
        path: rawPath.startsWith('/') ? rawPath : '/',
        expires: expires,
        secure: item['secure'] == true,
        httpOnly: item['httpOnly'] == true,
        sameSite: sameSite is String && sameSite.trim().isNotEmpty
            ? sameSite.trim()
            : null,
      ));
    }
    return out;
  }

  void _dropPastedCookieLine(VideoSource source) {
    final key = videoLoginKey(source.videoSourceUrl);
    final record = _daos.sourceLogin.get(key);
    if (record == null) return;
    final kept = <String>[];
    var dropped = false;
    for (final line in record.header.split(RegExp(r'\r?\n'))) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      final idx = trimmed.indexOf(':');
      final head = idx <= 0 ? '' : trimmed.substring(0, idx).trim().toLowerCase();
      if (head == 'cookie') {
        dropped = true;
        continue;
      }
      kept.add(trimmed);
    }
    if (!dropped) return;
    _daos.sourceLogin.put(
      SourceLoginRecord(
        bookSourceUrl: key,
        header: kept.join('\n'),
        info: record.info,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  bool _hasCookie(VideoSource source) {
    final uri = Uri.tryParse(source.videoSourceUrl);
    if (uri == null) return false;
    return _fetch.net.cookies.cookiesFor(uri).isNotEmpty;
  }

  String _cookieMask(VideoSource source) {
    final uri = Uri.tryParse(source.videoSourceUrl);
    if (uri == null) return '';
    final cookies = _fetch.net.cookies.cookiesFor(uri);
    if (cookies.isEmpty) return '';
    final names = cookies.map((c) => '${c.name}=***').join('; ');
    return names.length > 160 ? '${names.substring(0, 157)}...' : names;
  }

  List<LoginFieldView> _fieldsOf(String? loginUi) {
    final raw = (loginUi ?? '').trim();
    if (raw.isEmpty) return const [];
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return const [];
    }
    final List? rows = switch (decoded) {
      final List v => v,
      final Map m when m['chars'] is List => m['chars'] as List,
      _ => null,
    };
    if (rows == null) return const [];
    return [
      for (final item in rows)
        if (item is Map)
          LoginFieldView(
            name: '${item['name'] ?? ''}',
            type: '${item['type'] ?? 'text'}',
            action: '${item['action'] ?? ''}',
          ),
    ];
  }

  String _absolute(String url, String base) {
    final uri = Uri.tryParse(url);
    if (uri != null && uri.hasScheme) return url;
    final baseUri = Uri.tryParse(base);
    if (baseUri == null) return url;
    return baseUri.resolve(url).toString();
  }
}
