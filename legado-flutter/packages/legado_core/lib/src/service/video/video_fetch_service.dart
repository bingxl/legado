import 'dart:convert';
import 'dart:io';

import '../../domain/domain.dart';
import '../../js/java_host.dart';
import '../../js/values.dart';
import '../../js/js_engine.dart';
import '../../js/js_engine_factory.dart';
import '../../kernel/errors.dart';
import '../../net/net.dart';
import '../../rules/analyze_rule.dart';
import '../../rules/rule.dart';
import '../../rules/url_rule.dart';
import '../../rules/video_source_rules.dart';
import '../../store/store.dart';
import '../../util/net_guard.dart';
import '../../util/url.dart';
import '../service_args.dart' as args_util;
import 'video_debug_capture.dart';
import 'video_explore_kinds.dart';

export '../../domain/video_source.dart' show videoLoginKey;

/// 视频源抓取链路：发现 / 搜索 / 详情 / 选集 / 取流。
///
/// 复用现有规则引擎（`AnalyzeRule` / `UrlRuleAnalyzer` / `SimpleRuleContext`）
/// 与网络层（`NetClient` / `CookieStore` / `SourceRateGate`），但**不改动书源
/// `SourceFetchService` 的任何行为**。源实体绑定为 `VideoSource`，JS 里可读
/// `source.videoSourceUrl`、`java.ajax` 等与书源同语义的宿主能力。
class VideoFetchService {
  VideoFetchService({
    required StoreDaos daos,
    bool allowLocal = false,
    JsEngine? js,
    NetClient? net,
  })  : _daos = daos,
        _allowLocal = allowLocal,
        _js = js ?? createJsEngine(),
        _net = net ?? NetClient(),
        _ownsNet = net == null,
        _kindCache = VideoKindCache(daos.cache),
        _kindMemo = <String, List<VideoExploreKindView>>{},
        _rateGates = SourceRateGateRegistry();

  final StoreDaos _daos;
  final bool _allowLocal;
  final JsEngine _js;
  final NetClient _net;
  final bool _ownsNet;
  final VideoKindCache _kindCache;
  final Map<String, List<VideoExploreKindView>> _kindMemo;
  final SourceRateGateRegistry _rateGates;

  void close() {
    _js.dispose();
    if (_ownsNet) _net.close();
  }

  /// 网络层（登录域复用同一个实例：cookie 存在它自带的 CookieStore 里）。
  NetClient get net => _net;

  /// 脚本引擎（登录脚本与抓取链路同语义）。
  JsEngine get js => _js;

  /// 按源地址取实体；不存在抛 NOT_FOUND。
  VideoSource requireSource(String url) => _requireSource(url);

  /// 调试打点：非空时各步抓到的原始响应交给它（`Video.Debug.Run` 用）。
  void Function(VideoDebugCapture capture)? debugSink;

  /// 调试捕获里响应正文的截断长度；默认 8192（UI 用），null 表示完整输出。
  int? debugMaxBodyChars = 8192;

  void _emitCapture({
    required VideoSource source,
    required String stage,
    required String label,
    required HttpResponse response,
    required String body,
    required int elapsedMs,
  }) {
    final sink = debugSink;
    if (sink == null) return;
    sink(VideoDebugCapture(
      sourceUrl: source.videoSourceUrl,
      stage: stage,
      label: label,
      url: response.finalUri.toString(),
      statusCode: response.statusCode,
      body: body,
      elapsedMs: elapsedMs,
      requestMethod: response.requestMethod,
      requestUrl: (response.requestUri ?? response.finalUri).toString(),
      requestHeaders: response.requestHeaders,
      requestBody: response.requestBody == null || response.requestBody!.isEmpty
          ? ''
          : utf8.decode(response.requestBody!, allowMalformed: true),
      responseHeaders: response.headers,
      maxBodyChars: debugMaxBodyChars,
    ));
  }

  /// 供媒体代理使用：合并源静态与动态请求头（不含凭据类头，由 CookieStore 按域注入）。
  Future<Map<String, String>> sourceHeadersOf(String sourceUrl) async {
    final source = _requireSource(sourceUrl);
    return {...await _dynamicHeaders(source), ..._sourceHeaders(source)};
  }

  /// 执行候选流声明的响应解密钩子（`streams[].decrypt.manifest/key`）。
  ///
  /// 媒体代理拉到上游清单 / 密钥后调用：[input] 作为 `result` 绑定（上游原文），
  /// [url] 既作 `baseUrl` 也作 `url` 变量；钩子规则串通常形如 `@js:…`，
  /// 返回原始 JS 结果（字符串，或 `key` 钩子可返回字节数组）。
  Future<Object?> evalStreamHook(
    String sourceUrl,
    String rule,
    String input,
    String url,
  ) async {
    final source = _requireSource(sourceUrl);
    final analyze = AnalyzeRule(_contextOf(
      source,
      baseUrl: url,
      variables: {'url': url},
    ));
    return analyze.getRaw(rule, input);
  }

  /// 完整请求头：动态 `@js:` 头 + 静态 JSON + 粘贴请求头（登录页/域名校验复用）。
  Future<Map<String, String>> headersOfAsync(VideoSource source) async => {
        ...await _dynamicHeaders(source),
        ..._sourceHeaders(source),
      };

  /// 构造带网络能力的 `java` 宿主（登录脚本要 `java.ajax/post`）。
  Object javaHostOf(VideoSource source, {Map<String, String>? variables}) =>
      _javaHost(source, variables: variables);

  /// 按已解析的 URL 规则发请求（登录域的 `url,{"method":...}` 形态复用）。
  Future<HttpResponse> requestAnalyzed(
    VideoSource source,
    AnalyzedUrl analyzed,
  ) =>
      _request(analyzed, source: source);

  /// 登录 / 探测用的通用请求：GET 或表单 POST，自动叠加源请求头。
  Future<HttpResponse> requestUrl(
    VideoSource source,
    String url, {
    String method = 'GET',
    Map<String, String>? form,
    Map<String, String>? headers,
  }) async {
    await restoreCookies();
    final uri = Uri.tryParse(url);
    if (uri == null) {
      throw LegadoException(ErrorCode.invalid, '非法请求地址: $url');
    }
    if (!isPublicHttpsUrl(uri.toString(), allowLocal: _allowLocal)) {
      throw LegadoException(ErrorCode.invalid, '视频源请求地址必须为公网 HTTPS: $url');
    }
    final merged = <String, String>{
      ...await headersOfAsync(source),
      ...?headers,
    };
    final client = merged.isEmpty ? _net : _net.withHeaders(merged);
    Future<HttpResponse> send() {
      if (method.toUpperCase() == 'POST') {
        return client.postForm(uri, form ?? const <String, String>{});
      }
      return client.get(uri, label: source.videoSourceName);
    }

    final gate = _rateGates.gateOf(source.videoSourceUrl, source.concurrentRate);
    return gate == null ? send() : gate.run(send);
  }

  List<VideoSourceView> listExploreSources() => [
        for (final s in _daos.videoSource.exploreSources) VideoSourceView.of(s),
      ];

  /// 发现分类。缓存按 `video_explore_<md5(videoSourceUrl + exploreUrl)>`。
  Future<List<VideoExploreKindView>> exploreKinds(String sourceUrl) async {
    final source = _requireSource(sourceUrl);
    var raw = (source.exploreUrl ?? '').trim();
    if (raw.isEmpty) return const [];
    final key = VideoKindCache.keyOf(source.videoSourceUrl, raw);
    final memo = _kindMemo[key];
    if (memo != null) return memo;

    final lower = raw.toLowerCase();
    if (lower.startsWith('<js>') || lower.startsWith('@js:')) {
      final cached = _kindCache.read(key);
      if (cached != null) {
        raw = cached;
      } else {
        final code = lower.startsWith('@js:')
            ? raw.substring(4)
            : raw.substring(
                4,
                RegExp(r'</js>\s*$', caseSensitive: false)
                        .firstMatch(raw)
                        ?.start ??
                    raw.length,
              );
        try {
          final value = await _contextOf(source).evalJs(code, null);
          final text = (value?.toString() ?? '').trim();
          if (text.isEmpty) return const [];
          _kindCache.write(key, text);
          raw = text;
        } catch (e) {
          return [VideoExploreKindView(title: 'ERROR:$e', url: e.toString())];
        }
      }
    }
    final kinds = parseVideoExploreKinds(raw);
    if (_kindMemo.length >= 64 && !_kindMemo.containsKey(key)) {
      _kindMemo.remove(_kindMemo.keys.first);
    }
    _kindMemo[key] = kinds;
    return kinds;
  }

  void clearExploreCache(String sourceUrl) {
    final source = _daos.videoSource.getByUrl(sourceUrl.trim());
    if (source == null || source.exploreUrl == null) return;
    final key = VideoKindCache.keyOf(source.videoSourceUrl, source.exploreUrl!.trim());
    _kindMemo.remove(key);
    _kindCache.clear(key);
  }

  Future<List<VideoWorkView>> explore(String sourceUrl, String url, int page) async {
    final source = _requireSource(sourceUrl);
    var target = url.trim();
    if (target.isEmpty) {
      final usable = (await exploreKinds(sourceUrl)).where((k) => !k.isGroup).toList();
      if (usable.isEmpty) return const [];
      target = usable.first.url;
    }
    return _fetchList(source, target, '', page, useExploreRule: true);
  }

  Future<List<VideoWorkView>> search(String sourceUrl, String keyword, int page) async {
    final source = _requireSource(sourceUrl);
    final ruleUrl = (source.searchUrl ?? '').trim();
    if (ruleUrl.isEmpty) return const [];
    return _fetchList(source, ruleUrl, keyword, page, useExploreRule: false);
  }

  Future<List<VideoWorkView>> searchAll(String keyword, int page, String scope) async {
    final s = scope.trim();
    final sources = _daos.videoSource.enabled
        .where((source) => (source.searchUrl ?? '').trim().isNotEmpty)
        .where((source) {
      if (s.isEmpty) return true;
      if (s.startsWith('http') || s.contains(',')) {
        return s.split(',').map((e) => e.trim()).contains(source.videoSourceUrl);
      }
      return source.groups.contains(s);
    }).toList();
    final results = await Future.wait<List<VideoWorkView>>(
      sources.map(
        (source) async {
          try {
            return await search(source.videoSourceUrl, keyword, page);
          } catch (_) {
            return const <VideoWorkView>[];
          }
        },
      ),
    );
    return [for (final batch in results) ...batch];
  }

  /// 作品详情与选集。选集命中 `video_episodes` 缓存时直接复用，`refresh=true` 强制重抓。
  Future<VideoDetailView> detail(
    String sourceUrl,
    String workUrl, {
    bool refresh = false,
  }) async {
    final source = _requireSource(sourceUrl);
    final normalizedWork = _stripFragment(workUrl.trim());
    if (normalizedWork.isEmpty) {
      throw const LegadoException(ErrorCode.invalid, '缺少作品地址');
    }
    final detailRule = VideoDetailRule.fromJsonText(source.ruleVideoDetail);

    final context = _contextOf(source, baseUrl: normalizedWork);
    final detailWatch = Stopwatch()..start();
    var content = await _fetchPage(normalizedWork, source: source, context: context);
    detailWatch.stop();
    var body = content.text();
    _emitCapture(
      source: source,
      stage: 'detail',
      label: '详情页',
      response: content,
      body: body,
      elapsedMs: detailWatch.elapsedMilliseconds,
    );
    if (detailRule.init.isNotEmpty) {
      final initResult = await AnalyzeRule(
        _contextOf(source,
            baseUrl: content.finalUri.toString(),
            variables: context.variables),
      ).getString(detailRule.init, body);
      final initText = initResult.trim();
      if (isAbsUrl(initText)) {
        final initWatch = Stopwatch()..start();
        content = await _fetchPage(initText, source: source, context: context);
        initWatch.stop();
        body = content.text();
        _emitCapture(
          source: source,
          stage: 'detailInit',
          label: '详情预处理',
          response: content,
          body: body,
          elapsedMs: initWatch.elapsedMilliseconds,
        );
      } else if (initText.isNotEmpty) {
        body = initText;
      }
    }
    final analyze = AnalyzeRule(
      _contextOf(source,
          baseUrl: content.finalUri.toString(),
          variables: context.variables),
    );
    final name = (await _first(analyze, detailRule.name, body)).trim();
    final cover = await _first(analyze, detailRule.cover, body, isUrl: true);
    final intro = await _first(analyze, detailRule.intro, body);
    final tags = (await analyze.getStringList(detailRule.tags, body)).join(',');
    final actor = (await analyze.getStringList(detailRule.actor, body)).join(',');
    final director = (await analyze.getStringList(detailRule.director, body)).join(',');
    final year = await _first(analyze, detailRule.year, body);
    final area = await _first(analyze, detailRule.area, body);
    final remark = await _first(analyze, detailRule.remark, body);

    List<VideoEpisodeView> episodes;
    if (!refresh) {
      episodes = _cachedEpisodes(source.videoSourceUrl, normalizedWork);
    } else {
      episodes = const [];
    }
    if (episodes.isEmpty) {
      episodes = await _fetchEpisodes(
        source,
        content.finalUri.toString(),
        body,
        analyze,
      );
      if (episodes.isNotEmpty) {
        _saveEpisodes(source.videoSourceUrl, normalizedWork, episodes);
      }
    }

    return VideoDetailView(
      sourceUrl: source.videoSourceUrl,
      sourceName: source.videoSourceName,
      workUrl: normalizedWork,
      name: name.isEmpty ? normalizedWork : name,
      cover: cover,
      intro: intro,
      tags: tags,
      actor: actor,
      director: director,
      year: year,
      area: area,
      remark: remark,
      episodes: episodes,
    );
  }

  /// 每次调用重新执行 `ruleVideoPlay.streams`，不缓存直链。
  ///
  /// `epUrl` 语义见 `docs/视频源字段表.md` §4.4：
  /// - `http(s)://` 或 `/`、`./`、`../` 开头 → 抓取该页作为求值正文；
  /// - 其它（如 `video:1215929612:1320718086`）→ 源内稳定标识，**不发请求**，
  ///   正文为空串，基准地址回退 `workUrl`（若它是 URL）或 `videoSourceUrl`。
  ///
  /// 同时把 `workUrl` / `epUrl` 作为变量注入（`{{workUrl}}` / JS 直接读）。
  Future<VideoStreamFetchResult> fetchStreams(
    String sourceUrl,
    String workUrl,
    String epUrl,
  ) async {
    final source = _requireSource(sourceUrl);
    final rule = VideoPlayRule.fromJsonText(source.ruleVideoPlay);
    if (rule.streams.isEmpty) {
      throw const LegadoException(ErrorCode.sourceEmpty, '视频源未配置 ruleVideoPlay.streams');
    }
    final work = workUrl.trim();
    final ep = epUrl.trim();
    final variables = <String, String>{
      'workUrl': work,
      'epUrl': ep,
    };

    String target;
    String baseUrl;
    if (ep.isEmpty) {
      target = work;
      baseUrl = isAbsUrl(work) ? work : source.videoSourceUrl;
    } else if (_isUrlLikeId(ep)) {
      target = isAbsUrl(ep)
          ? ep
          : getAbsoluteUrl(isAbsUrl(work) ? work : source.videoSourceUrl, ep);
      baseUrl = target;
    } else {
      target = '';
      baseUrl = isAbsUrl(work) ? work : source.videoSourceUrl;
    }

    String body = '';
    if (target.isNotEmpty) {
      final context = _contextOf(source, baseUrl: target, variables: variables);
      final watch = Stopwatch()..start();
      final content = await _fetchPage(target, source: source, context: context);
      watch.stop();
      body = content.text();
      baseUrl = content.finalUri.toString();
      _emitCapture(
        source: source,
        stage: 'play',
        label: '取流页',
        response: content,
        body: body,
        elapsedMs: watch.elapsedMilliseconds,
      );
    }

    final analyze = AnalyzeRule(
      _contextOf(source, baseUrl: baseUrl, variables: variables),
    );
    // getRaw：@js: 直接 return 数组/对象时保留 Dart 结构，不被 toString 失真。
    final raw = await analyze.getRaw(rule.streams, body);
    return normalizeStreams(
      decodeStreamMaps(raw),
      baseUrl: baseUrl,
      allowLocal: _allowLocal,
    );
  }

  // ---- 内部：列表 / 选集 / 流归一化 ------------------------------------

  Future<List<VideoWorkView>> _fetchList(
    VideoSource source,
    String ruleUrl,
    String keyword,
    int page, {
    required bool useExploreRule,
  }) async {
    final context = _contextOf(source);
    final analyzed = await UrlRuleAnalyzer(context, key: keyword, page: page)
        .analyze(ruleUrl, baseUrl: source.videoSourceUrl);
    final watch = Stopwatch()..start();
    var response = await _request(analyzed, source: source);
    response = await _applyLoginCheckJs(source, response);
    watch.stop();
    final body = response.text();
    _emitCapture(
      source: source,
      stage: useExploreRule ? 'explore' : 'search',
      label: useExploreRule ? '发现页' : '搜索页',
      response: response,
      body: body,
      elapsedMs: watch.elapsedMilliseconds,
    );

    var rule = VideoSearchRule.fromJsonText(source.ruleVideoSearch);
    // 发现规则没写 list 时回退搜索规则（与书源一致）。
    if (useExploreRule && rule.list.isEmpty) {
      rule = VideoSearchRule.fromJsonText(source.ruleVideoSearch);
    }
    if (rule.list.isEmpty) return const [];

    final analyze = AnalyzeRule(
      _contextOf(source,
          baseUrl: response.finalUri.toString(),
          variables: context.variables),
    );
    if (rule.checkKeyWord.isNotEmpty && keyword.isNotEmpty) {
      final check = await analyze.getString(rule.checkKeyWord, body);
      if (check.trim().isEmpty) return const [];
    }
    final items = await analyze.getElements(rule.list, body);
    final out = <VideoWorkView>[];
    final seen = <String>{};
    for (final element in items) {
      final name = (await _first(analyze, rule.name, element)).trim();
      if (name.isEmpty) continue;
      final rawUrl = (await _first(analyze, rule.url, element, isUrl: true)).trim();
      final workUrl = _stripFragment(getAbsoluteUrl(response.finalUri.toString(), rawUrl));
      if (workUrl.isEmpty || !seen.add(workUrl)) continue;
      out.add(VideoWorkView(
        sourceUrl: source.videoSourceUrl,
        sourceName: source.videoSourceName,
        workUrl: workUrl,
        name: name,
        cover: await _first(analyze, rule.cover, element, isUrl: true),
        intro: await _first(analyze, rule.intro, element),
        tags: (await analyze.getStringList(rule.tags, element)).join(','),
        remark: await _first(analyze, rule.remark, element),
      ));
    }
    return out;
  }

  Future<List<VideoEpisodeView>> _fetchEpisodes(
    VideoSource source,
    String baseUrl,
    String body,
    AnalyzeRule analyze,
  ) async {
    final rule = VideoEpisodesRule.fromJsonText(source.ruleVideoEpisodes);
    if (rule.list.isEmpty) return const [];
    final items = await analyze.getElements(rule.list, body);
    final out = <VideoEpisodeView>[];
    final seen = <String>{};
    for (var i = 0; i < items.length; i++) {
      final element = items[i];
      final name = rule.name.isEmpty
          ? element.toString().replaceAll(RegExp(r'<[^>]*>'), '').trim()
          : (await _first(analyze, rule.name, element)).trim();
      // 不传 isUrl：epId 允许是非 URL 稳定标识（`video:...` / 数字串），
      // 提前绝对化会把它拼成 `https://host/xxx`，取流时就再也认不出来了。
      final rawUrl = rule.url.isEmpty
          ? '$i'
          : (await _first(analyze, rule.url, element)).trim();
      final normalized = _normalizeEpId(rawUrl, baseUrl);
      final epId = normalized.isEmpty ? '$i' : normalized;
      if (!seen.add(epId)) continue;
      final groupText = rule.group.isEmpty
          ? ''
          : (await _first(analyze, rule.group, element)).trim();
      final group = groupText.isEmpty ? '默认' : groupText;
      out.add(VideoEpisodeView(
        epId: epId,
        name: name.isEmpty ? '第 ${i + 1} 集' : name,
        group: group,
        index: i,
      ));
    }
    return out;
  }

  List<VideoEpisodeView> _cachedEpisodes(String sourceUrl, String workUrl) => [
        for (final e in _daos.videoEpisode.list(sourceUrl, workUrl))
          VideoEpisodeView(
            epId: e.epId,
            name: e.name ?? '',
            group: e.groupName ?? '默认',
            index: e.idx,
          ),
      ];

  void _saveEpisodes(
    String sourceUrl,
    String workUrl,
    List<VideoEpisodeView> episodes,
  ) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _daos.db.execute('BEGIN');
    try {
      _daos.videoEpisode.replaceAll(
        sourceUrl,
        workUrl,
        [
          for (final e in episodes)
            VideoEpisodeEntry(
              sourceUrl: sourceUrl,
              workId: workUrl,
              epId: e.epId,
              idx: e.index,
              name: e.name,
              groupName: e.group,
              updatedAt: now,
            ),
        ],
      );
      _daos.db.execute('COMMIT');
    } catch (e) {
      _daos.db.execute('ROLLBACK');
      rethrow;
    }
  }

  // ---- 内部：上下文 / 网络 ---------------------------------------------

  SimpleRuleContext _contextOf(
    VideoSource source, {
    String baseUrl = '',
    Map<String, String>? variables,
    bool withJava = true,
  }) {
    final stored = _daos.cache.get('videoSourceVariable_${source.videoSourceUrl}')?.value ?? '';
    Map<String, String> decoded = const {};
    if (stored.trim().isNotEmpty) {
      try {
        final obj = jsonDecode(stored);
        if (obj is Map) {
          decoded = {for (final e in obj.entries) '${e.key}': '${e.value}'};
        }
      } on FormatException {
        decoded = const {};
      }
    }
    final merged = <String, String>{...decoded, ...?variables};
    return SimpleRuleContext(
      js: _js,
      baseUrl: baseUrl.isEmpty ? source.videoSourceUrl : baseUrl,
      variables: merged,
      source: source.toJson(),
      jsLib: source.jsLib ?? '',
      javaHost: withJava
          ? _javaHost(source, baseUrl: baseUrl, variables: merged)
          : null,
      extraBindings: {
        'cookie': _cookieObject(),
        'cache': _cacheObject(),
      },
    );
  }

  Object _cookieObject() => JsHostObject(
        label: 'cookie',
        methods: {
          'getCookie': (a) {
            final uri = Uri.tryParse(args_util.asText(a.isEmpty ? null : a[0]));
            return uri == null ? '' : (_net.cookies.getCookieHeader(uri) ?? '');
          },
          'getKey': (a) {
            final uri = Uri.tryParse(args_util.asText(a.isEmpty ? null : a[0]));
            return uri == null || a.length < 2
                ? ''
                : (_net.cookies.cookieValue(uri, '${a[1]}') ?? '');
          },
          'setCookie': (a) {
            final uri = Uri.tryParse(args_util.asText(a.isEmpty ? null : a[0]));
            if (uri != null && a.length > 1) {
              _net.cookies.importCookieHeader(uri, '${a[1]}');
            }
            return null;
          },
        },
      );

  Object _cacheObject() => JsHostObject(
        label: 'cache',
        methods: {
          'get': (a) => a.isEmpty
              ? ''
              : (_daos.cache.get(args_util.asText(a[0]))?.value ?? ''),
          'put': (a) {
            if (a.length >= 2) {
              final sec = a.length > 2 ? args_util.asInt(a[2]) : 0;
              final now = DateTime.now().millisecondsSinceEpoch;
              _daos.cache.put(
                args_util.asText(a[0]),
                args_util.asText(a[1]),
                deadline: sec > 0 ? now + sec * 1000 : 0,
              );
            }
            return null;
          },
          'delete': (a) {
            if (a.isNotEmpty) _daos.cache.delete(args_util.asText(a[0]));
            return null;
          },
        },
      );

  Object _javaHost(
    VideoSource source, {
    String baseUrl = '',
    Map<String, String>? variables,
  }) {
    final vars = variables ?? <String, String>{};
    final effectiveBase = baseUrl.isEmpty ? source.videoSourceUrl : baseUrl;
    Future<HttpResponse?> fetchRaw(
      String rawUrl, {
      Map<String, String> extraHeaders = const {},
    }) async {
      try {
        final analyzer = UrlRuleAnalyzer(
          _contextOf(source,
              baseUrl: effectiveBase, variables: vars, withJava: false),
        );
        final analyzed = await analyzer.analyze(rawUrl, baseUrl: effectiveBase);
        return await _request(analyzed, extraHeaders: extraHeaders, source: source);
      } catch (_) {
        return null;
      }
    }

    // 与书源同一形态：`body()/url()/statusCode()/headers()/toString()`。
    Object? responseObject(HttpResponse? response) {
      if (response == null) return null;
      return JsHostObject(
        label: 'StrResponse',
        methods: {
          'body': (a) => response.text(),
          'url': (a) => response.finalUri.toString(),
          'statusCode': (a) => response.statusCode,
          'headers': (a) => <String, Object?>{
                for (final e in response.headers.entries)
                  e.key: e.value.join(', '),
              },
          'toString': (a) => response.text(),
        },
      );
    }

    AnalyzeRule analyzerOf() => AnalyzeRule(
          _contextOf(source,
              baseUrl: effectiveBase, variables: vars, withJava: false),
        );

    return createJavaObject(
      ajax: (url) async => (await fetchRaw(url))?.text(),
      ajaxAll: (urls) async => [
        for (final url in urls) (await fetchRaw(url))?.text() ?? '',
      ],
      get: (url, _, headers) async => responseObject(
        await fetchRaw(url, extraHeaders: _headersOf(headers)),
      ),
      post: (url, body, headers) async {
        final rule = body == null
            ? (url.contains('{"') ? url : '$url,{"method":"POST"}')
            : '$url,{"method":"POST","body":${jsonEncode(body.toString())}}';
        return responseObject(
          await fetchRaw(rule, extraHeaders: _headersOf(headers)),
        );
      },
      connect: (url, headers, _) async => responseObject(
        await fetchRaw(url, extraHeaders: _headersOf(headers)),
      ),
      getCookie: (url, key) {
        final uri = Uri.tryParse(url);
        if (uri == null) return '';
        try {
          return (key != null && key.isNotEmpty)
              ? (_net.cookies.cookieValue(uri, key) ?? '')
              : (_net.cookies.getCookieHeader(uri) ?? '');
        } catch (_) {
          return '';
        }
      },
      getString: (rule) async => analyzerOf().getString(rule),
      getElements: (rule) async => analyzerOf().getElements(rule),
      getList: (rule) async => analyzerOf().getStringList(rule),
      // java.put/get 持久化：键 `v_video_<videoSourceUrl>_<key>`（与书源
      // `v_<url>_<key>` 分命名空间）；读取回落 v1 的旧键。
      onPutVariable: (key, value) {
        final cacheKey = videoVarKey(source.videoSourceUrl, key);
        final legacyKey = videoVarLegacyKey(source.videoSourceUrl, key);
        if (value == null) {
          _daos.cache.delete(cacheKey);
          _daos.cache.delete(legacyKey);
        } else {
          _daos.cache.put(cacheKey, '$value');
        }
      },
      onGetVariable: (key) {
        final value =
            _daos.cache.get(videoVarKey(source.videoSourceUrl, key))?.value;
        if (value != null) return value;
        return _daos.cache.get(videoVarLegacyKey(source.videoSourceUrl, key))
            ?.value;
      },
      variables: vars,
      props: source.toJson(),
    );
  }

  Map<String, String> _headersOf(Object? raw) {
    if (raw == null) return const {};
    Object? value = raw;
    if (value is String) {
      try {
        value = jsonDecode(value);
      } on FormatException {
        return const {};
      }
    }
    if (value is! Map) return const {};
    return {
      for (final e in value.entries)
        '${e.key}': '${e.value}',
    };
  }

  /// 源静态请求头 + 用户粘贴的请求头（后者优先级更高，与书源一致）。
  Map<String, String> _sourceHeaders(VideoSource source) {
    final out = <String, String>{..._headersOf(source.header)};
    final pasted =
        _daos.sourceLogin.get(videoLoginKey(source.videoSourceUrl))?.header ?? '';
    if (pasted.trim().isNotEmpty) {
      out.addAll(_parseHeaderText(pasted));
    }
    return out;
  }

  /// 解析粘贴的请求头文本（`Key: Value` 每行一条）；裸 Cookie 串不算请求头。
  static Map<String, String> _parseHeaderText(String text) {
    final out = <String, String>{};
    for (final line in text.split(RegExp(r'\r?\n'))) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      final idx = trimmed.indexOf(':');
      if (idx <= 0) continue;
      final key = trimmed.substring(0, idx).trim().toLowerCase();
      final value = trimmed.substring(idx + 1).trim();
      if (key.isEmpty || value.isEmpty || key.startsWith(':')) continue;
      out[key] = value;
    }
    return out;
  }

  Future<Map<String, String>> _dynamicHeaders(VideoSource source) async {
    final raw = (source.header ?? '').trim();
    final lower = raw.toLowerCase();
    if (!(lower.startsWith('@js:') || lower.startsWith('<js>'))) {
      return const {};
    }
    final code = lower.startsWith('@js:')
        ? raw.substring(4)
        : raw.substring(
            4,
            RegExp(r'</js>\s*$', caseSensitive: false).firstMatch(raw)?.start ??
                raw.length,
          );
    try {
      final value = await _contextOf(source, withJava: false).evalJs(code, null);
      return _headersOf(value);
    } catch (_) {
      return const {};
    }
  }

  Future<HttpResponse> _fetchPage(
    String url, {
    required VideoSource source,
    required SimpleRuleContext context,
  }) async {
    final analyzed = await UrlRuleAnalyzer(context).analyze(url, baseUrl: source.videoSourceUrl);
    var response = await _request(analyzed, source: source);
    response = await _applyLoginCheckJs(source, response);
    return response;
  }

  Future<HttpResponse> _request(
    AnalyzedUrl analyzed, {
    Map<String, String> extraHeaders = const {},
    VideoSource? source,
  }) async {
    // 首次请求前把持久化的 cookie / UA 覆盖表载入（幂等）：与书源一致，
    // 登录态跨进程保留不能只押在 `onReady` 的后台加载上（CLI 或刚启动后
    // 立刻抓取时它可能还没读完，表现为「明明登录过却按游客取流」）。
    await restoreCookies();
    final uri = Uri.tryParse(analyzed.url);
    if (uri == null) {
      throw LegadoException(ErrorCode.invalid, '非法视频源请求地址: ${analyzed.url}');
    }
    if (!isPublicHttpsUrl(uri.toString(), allowLocal: _allowLocal)) {
      throw LegadoException(ErrorCode.invalid, '视频源请求地址必须为公网 HTTPS: ${analyzed.url}');
    }
    final dynamicHeaders = source == null ? const <String, String>{} : await _dynamicHeaders(source);
    final headers = <String, String>{
      ...dynamicHeaders,
      ...(source == null ? const <String, String>{} : _sourceHeaders(source)),
      ...extraHeaders,
      ...analyzed.headers,
    };
    final client = headers.isEmpty ? _net : _net.withHeaders(headers);
    Future<HttpResponse> send() {
      if (analyzed.method.toUpperCase() == 'POST') {
        return client.post(
          uri,
          body: _postBody(analyzed),
          headers: _postHeaders(analyzed),
          charset: analyzed.charset,
          label: source?.videoSourceName ?? '',
        );
      }
      return client.get(
        uri,
        charset: analyzed.charset,
        label: source?.videoSourceName ?? '',
      );
    }

    final gate = source == null
        ? null
        : _rateGates.gateOf(source.videoSourceUrl, source.concurrentRate);
    Future<HttpResponse> sendLimited() => gate == null ? send() : gate.run(send);

    var response = await sendLimited();
    for (var i = 0; i < analyzed.retry && !response.isSuccess; i++) {
      response = await sendLimited();
    }
    return response;
  }

  /// POST 请求体：与书源 `_postBody` 同语义。
  ///
  /// - 规则显式声明了 `Content-Type`：body 按目标编码原样发送；
  /// - JSON 形态 body：交回网络层（自带 `application/json`）；
  /// - 其余按表单：`&`/`=` 百分号转义并按 `charset` 编码。
  Object? _postBody(AnalyzedUrl analyzed) {
    final body = analyzed.body;
    if (body == null || body.isEmpty) return null;
    final charset = analyzed.charset;
    if (_declaredContentType(analyzed) != null) {
      return encode(body, charset: charset);
    }
    if (isJsonLikeBody(body)) {
      return body;
    }
    return encodeFormBody(body, charset: charset);
  }

  Map<String, String> _postHeaders(AnalyzedUrl analyzed) {
    if (_declaredContentType(analyzed) != null) return const {};
    final body = analyzed.body;
    if (body == null || body.isEmpty) return const {};
    if (isJsonLikeBody(body)) return const {};
    final charset = analyzed.charset;
    return {
      'Content-Type':
          'application/x-www-form-urlencoded; charset=${charset ?? 'UTF-8'}',
    };
  }

  String? _declaredContentType(AnalyzedUrl analyzed) {
    for (final entry in analyzed.headers.entries) {
      if (entry.key.toLowerCase() == 'content-type') return entry.value;
    }
    return null;
  }

  /// `loginCheckJs` 作为响应体变换钩子（对齐书源语义）。
  ///
  /// 脚本通过 `result` 拿到 `StrResponse` 风格对象（`body/url/code/isSuccess`），
  /// 可直接改 `result.body`，或返回新字符串 / 带 `body` 字段的对象。
  /// 未配置、脚本抛错、返回空时一律原样返回（检测登录态属于增强）。
  Future<HttpResponse> _applyLoginCheckJs(
    VideoSource source,
    HttpResponse response,
  ) async {
    final raw = (source.loginCheckJs ?? '').trim();
    if (raw.isEmpty) return response;
    final script = _stripJsWrapper(raw);
    if (script.isEmpty) return response;
    final original = response.text();
    final result = JsHostObject(
      label: 'StrResponse',
      props: <String, Object?>{
        'body': original,
        'url': response.finalUri.toString(),
        'code': response.statusCode,
        'isSuccess': response.isSuccess,
      },
    );
    try {
      final returned = await _contextOf(
        source,
        baseUrl: response.finalUri.toString(),
      ).evalJs(script, result);
      final body = _bodyOfJsResult(returned) ?? '${result.props['body'] ?? ''}';
      if (body.isEmpty || body == original) return response;
      return HttpResponse(
        statusCode: response.statusCode,
        headers: response.headers,
        bodyBytes: utf8.encode(body),
        finalUri: response.finalUri,
        charsetHint: 'utf-8',
        elapsed: response.elapsed,
      );
    } catch (_) {
      return response;
    }
  }

  static String _stripJsWrapper(String raw) {
    final lower = raw.toLowerCase();
    if (lower.startsWith('@js:')) return raw.substring(4).trim();
    if (lower.startsWith('<js>')) {
      final close = RegExp(r'</js>\s*$', caseSensitive: false).firstMatch(raw);
      return raw.substring(4, close?.start ?? raw.length).trim();
    }
    return raw;
  }

  static String? _bodyOfJsResult(Object? returned) {
    if (returned == null) return null;
    if (returned is String) return returned;
    if (returned is JsHostObject) {
      final body = returned.props['body'];
      return body == null ? null : '$body';
    }
    if (returned is Map) {
      final body = returned['body'];
      return body == null ? null : '$body';
    }
    return null;
  }

  VideoSource _requireSource(String url) {
    final source = _daos.videoSource.getByUrl(url.trim());
    if (source == null) {
      throw LegadoException(ErrorCode.notFound, '视频源不存在: $url');
    }
    return source;
  }

  /// 数据目录，供 cookie 持久化使用；由模块构造时注入。
  String _home = '';

  void setHomeDir(String home) => _home = home;

  String get _cookiePath => _home.isEmpty ? '' : '$_home/cookies.json';

  Future<void>? _cookiesLoaded;

  /// 载入 cookie 与 UA 覆盖表（幂等；失败不阻塞抓取）。
  ///
  /// 记下首次的 Future：`_request` 每次请求前 await 它，读盘只发生一次，
  /// 之后调用立即完成。
  Future<void> restoreCookies() {
    if (_cookiePath.isEmpty) return Future<void>.value();
    return _cookiesLoaded ??= _restoreCookies();
  }

  Future<void> _restoreCookies() async {
    final file = File(_cookiePath);
    try {
      if (!await file.exists()) return;
      final text = await file.readAsString();
      if (text.trim().isEmpty) return;
      final decoded = jsonDecode(text);
      if (decoded is! Map) return;
      final root = decoded.cast<String, Object?>();
      _net.cookies.fromJson(root);
      final uas = root['userAgents'];
      if (uas is Map) {
        uas.forEach((host, ua) {
          if (ua is String && ua.trim().isNotEmpty) {
            _net.guard.state.setUserAgent('$host', ua);
          }
        });
      }
    } catch (_) {
      // 损坏的 cookie 文件不能挡住抓取：宁可当作没有登录态。
    }
  }

  /// cookie 与 UA 覆盖表一起落盘（与书源 `persistCookies` 同一份文件结构）。
  Future<void> saveCookies() async {
    if (_cookiePath.isEmpty) return;
    try {
      final file = File(_cookiePath);
      final dir = file.parent;
      if (!await dir.exists()) await dir.create(recursive: true);
      final root = <String, Object?>{
        ..._net.cookies.toJson(),
        'userAgents': _net.guard.state.userAgentOverrides,
      };
      await file.writeAsString(const JsonEncoder.withIndent('  ').convert(root));
    } catch (_) {}
  }

  Future<void> persistCookies() => saveCookies();

  static String _stripFragment(String url) {
    final idx = url.indexOf('#');
    return idx >= 0 ? url.substring(0, idx) : url;
  }

  /// `epId` 归一化（视频源标准 §4.3）：
  /// 绝对 URL 去 fragment 保留；`/`、`./`、`../` 开头按详情地址绝对化；
  /// 其它视为源内稳定标识原样保留。
  static String _normalizeEpId(String raw, String baseUrl) {
    final text = raw.trim();
    if (text.isEmpty) return '';
    if (isAbsUrl(text)) return _stripFragment(text);
    if (text.startsWith('/') ||
        text.startsWith('./') ||
        text.startsWith('../')) {
      return _stripFragment(getAbsoluteUrl(baseUrl, text));
    }
    return text;
  }

  static bool _isUrlLikeId(String id) =>
      isAbsUrl(id) ||
      id.startsWith('/') ||
      id.startsWith('./') ||
      id.startsWith('../');

  static Future<String> _first(
    AnalyzeRule analyze,
    String rule,
    Object? content, {
    bool isUrl = false,
  }) async {
    final list = await analyze.getStringList(rule.isEmpty ? null : rule, content, isUrl);
    for (final item in list) {
      final text = item.trim();
      if (text.isNotEmpty) return text;
    }
    return '';
  }
}

/// `VideoFetchService.fetchStreams` 的结果与归一化诊断信息。
class VideoStreamFetchResult {
  const VideoStreamFetchResult({
    required this.streams,
    this.errors = const [],
  });

  final List<VideoStream> streams;
  final List<String> errors;

  Map<String, Object?> toJson() => {
        'streams': [for (final s in streams) s.toJson()],
        'errors': errors,
      };
}

/// 候选流归一化：公网 HTTPS、头白名单、mirrors、keys 上限与排序。
VideoStreamFetchResult normalizeStreams(
  List<Map<String, Object?>> rawMaps, {
  required String baseUrl,
  bool allowLocal = false,
}) {
  final errors = <String>[];
  final streams = <VideoStream>[];
  for (final map in rawMaps) {
    final rawUrl = '${map['url'] ?? ''}'.trim();
    if (rawUrl.isEmpty) continue;
    final absolute = getAbsoluteUrl(baseUrl, rawUrl);
    if (!isPublicHttpsUrl(absolute, allowLocal: allowLocal)) {
      errors.add('MEDIA_SOURCE_INVALID: 非公网 HTTPS 地址已跳过');
      continue;
    }
    final rawFormat = '${map['format'] ?? ''}'.trim().toLowerCase();
    String format;
    if (rawFormat == 'hls' || rawFormat == 'm3u8') {
      format = 'hls';
    } else if (rawFormat == 'mp4') {
      format = 'mp4';
    } else if (rawFormat == 'flv') {
      errors.add('MEDIA_UNSUPPORTED_FORMAT: flv 暂不支持');
      continue;
    } else if (rawFormat.isEmpty) {
      final path = Uri.tryParse(absolute)?.path.toLowerCase() ?? '';
      if (path.endsWith('.flv')) {
        errors.add('MEDIA_UNSUPPORTED_FORMAT: flv 暂不支持');
        continue;
      }
      format = (path.endsWith('.m3u8') || path.endsWith('.m3u')) ? 'hls' : 'mp4';
    } else {
      errors.add('MEDIA_UNSUPPORTED_FORMAT: 未知格式 $rawFormat');
      continue;
    }

    final headers = <String, String>{};
    final rawHeaders = map['headers'];
    if (rawHeaders is Map) {
      for (final e in rawHeaders.entries) {
        final key = '${e.key}';
        final value = '${e.value}'.trim();
        if (_isAllowedHeader(key) && value.isNotEmpty && headers.length < 8) {
          headers[key.toLowerCase()] = value;
        }
      }
    }

    final mirrors = <String>[];
    final rawMirrors = map['mirrors'];
    if (rawMirrors is List) {
      for (final item in rawMirrors) {
        if (mirrors.length >= 8) break;
        final mirror = getAbsoluteUrl(baseUrl, '$item'.trim());
        if (isPublicHttpsUrl(mirror, allowLocal: allowLocal) && !mirrors.contains(mirror)) {
          mirrors.add(mirror);
        }
      }
    }

    Map<String, String>? keys;
    final rawKeys = map['keys'];
    if (rawKeys is Map && rawKeys.isNotEmpty) {
      keys = <String, String>{};
      for (final e in rawKeys.entries) {
        if (keys.length >= 32) break;
        final value = '${e.value}'.trim();
        try {
          final bytes = base64Decode(value);
          if (bytes.length == 16) keys['${e.key}'] = value;
        } on FormatException {
          errors.add('MEDIA_KEY_ERROR: 密钥不是合法 Base64');
        }
      }
      if (keys.isEmpty) keys = null;
    }

    var manifestDecrypt = '';
    var keyDecrypt = '';
    final rawDecrypt = map['decrypt'];
    if (rawDecrypt != null) {
      if (rawDecrypt is Map) {
        for (final hookKey in const ['manifest', 'key']) {
          final value = rawDecrypt[hookKey];
          if (value == null) continue;
          if (value is! String || value.trim().isEmpty) {
            errors.add('MEDIA_DECRYPT_INVALID: decrypt.$hookKey 必须是非空规则串，已忽略');
            continue;
          }
          if (value.trim().length > maxDecryptRuleLength) {
            errors.add('MEDIA_DECRYPT_INVALID: decrypt.$hookKey 超过 $maxDecryptRuleLength 字符，已忽略');
            continue;
          }
          if (hookKey == 'manifest') {
            manifestDecrypt = value.trim();
          } else {
            keyDecrypt = value.trim();
          }
        }
      } else {
        errors.add('MEDIA_DECRYPT_INVALID: decrypt 必须是对象，已忽略');
      }
    }

    streams.add(VideoStream(
      url: absolute,
      format: format,
      label: map['label'] == null ? null : '${map['label']}',
      quality: map['quality'] == null ? null : args_util.asInt(map['quality']),
      preferred: args_util.asBool(map['preferred']),
      headers: headers,
      mirrors: mirrors,
      keys: keys,
      iv: map['iv'] == null ? null : '${map['iv']}',
      manifestDecrypt: manifestDecrypt,
      keyDecrypt: keyDecrypt,
    ));
  }

  // 稳定排序：preferred → quality 降序 → 原始顺序。
  final order = List<int>.generate(streams.length, (i) => i);
  order.sort((a, b) {
    final x = streams[a], y = streams[b];
    if (x.preferred != y.preferred) return x.preferred ? -1 : 1;
    final qx = x.quality ?? 0, qy = y.quality ?? 0;
    if (qx != qy) return qy.compareTo(qx);
    return a.compareTo(b);
  });
  return VideoStreamFetchResult(
    streams: [for (final i in order) streams[i]],
    errors: errors,
  );
}

bool _isAllowedHeader(String key) {
  final lower = key.toLowerCase();
  return lower == 'referer' ||
      lower == 'user-agent' ||
      lower == 'origin' ||
      lower.startsWith('x-');
}
