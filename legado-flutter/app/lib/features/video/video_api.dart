import 'dart:convert';

import '../../core/bridge/legado_client.dart';

/// 视频域控制面封装。
///
/// 方法名与位置参数严格对齐 `legado methods -d Video`；所有动态值（标题、URL、
/// 选项 JSON）只走参数，不在 UI 里解释站点规则。
class VideoApi {
  VideoApi._();

  static LegadoClient get _c => LegadoClient.instance;

  // ---- 源管理 ----

  static Future<List<Map<String, dynamic>>> listSources([String group = '']) =>
      _c.callList('Video.Source.List', [group]);

  static Future<String> getSource(String url) =>
      _c.call('Video.Source.Get', [url]).then((v) => '$v');

  static Future<Map<String, dynamic>> saveSource(String raw) =>
      _c.call('Video.Source.Save', [raw]).then((v) => Map<String, dynamic>.from(v as Map));

  static Future<void> deleteSource(String url) =>
      _c.call('Video.Source.Delete', [url]);

  static Future<void> setSourceEnabled(String url, bool enabled) =>
      _c.call('Video.Source.SetEnabled', [url, enabled]);

  static Future<void> setSourceExploreEnabled(String url, bool enabled) =>
      _c.call('Video.Source.SetExploreEnabled', [url, enabled]);

  static Future<Map<String, dynamic>> validateSource(String raw) =>
      _c.call('Video.Source.Validate', [raw]).then((v) => Map<String, dynamic>.from(v as Map));

  static Future<Map<String, dynamic>> importSources(String base64) =>
      _c.call('Video.Source.ImportJson', [base64]).then((v) => Map<String, dynamic>.from(v as Map));

  static Future<String> exportSources([String urls = '']) =>
      _c.call('Video.Source.Export', [urls]).then((v) => '$v');

  // ---- 发现 / 搜索 / 详情 / 播放 ----

  static Future<List<Map<String, dynamic>>> listExploreSources() =>
      _c.callList('Video.ListExploreSources');

  static Future<List<Map<String, dynamic>>> exploreKinds(String sourceUrl) =>
      _c.callList('Video.ExploreKinds', [sourceUrl]);

  static Future<void> clearExploreCache(String sourceUrl) =>
      _c.call('Video.ClearExploreCache', [sourceUrl]);

  static Future<List<Map<String, dynamic>>> explore(
    String sourceUrl,
    String url,
    int page,
  ) =>
      _c.callList('Video.Explore', [sourceUrl, url, page]);

  static Future<List<Map<String, dynamic>>> search(
    String sourceUrl,
    String keyword,
    int page,
  ) =>
      _c.callList('Video.Search', [sourceUrl, keyword, page]);

  static Future<List<Map<String, dynamic>>> searchAll(
    String keyword,
    int page, [
    String scope = '',
  ]) =>
      _c.callList('Video.SearchAll', [keyword, page, scope]);

  static Future<Map<String, dynamic>> detail(
    String sourceUrl,
    String workUrl, {
    bool refresh = false,
  }) =>
      _c.call('Video.Detail', [sourceUrl, workUrl, refresh])
          .then((v) => Map<String, dynamic>.from(v as Map));

  static Future<Map<String, dynamic>> play(
    String sourceUrl,
    String workUrl,
    String epUrl, {
    int? streamIndex,
  }) async {
    final opts = streamIndex == null
        ? ''
        : '{"streamIndex":$streamIndex}';
    final data = await _c.call('Video.Play', [sourceUrl, workUrl, epUrl, opts]);
    return Map<String, dynamic>.from(data as Map);
  }

  static Future<void> closeSession(String sessionId) =>
      _c.call('Video.Session.Close', [sessionId]);

  static Future<Map<String, dynamic>> sessionStats(String sessionId) =>
      _c.call('Video.Session.Stats', [sessionId])
          .then((v) => Map<String, dynamic>.from(v as Map));

  static Future<void> clearCache() => _c.call('Video.Cache.Clear');

  // ---- 登录（契约见 docs/视频源字段表.md §六）----

  static Future<Map<String, dynamic>> loginProfile(String sourceUrl) =>
      _c.call('Video.Login.Profile', [sourceUrl])
          .then((v) => Map<String, dynamic>.from(v as Map));

  /// 按 loginUrl 形态分派；`page` 方式返回 `openUrl`，由 UI 打开内置浏览器。
  static Future<Map<String, dynamic>> login(
    String sourceUrl,
    Map<String, String> form,
  ) =>
      _c.call('Video.Login.Login', [sourceUrl, form])
          .then((v) => Map<String, dynamic>.from(v as Map));

  /// 加载内置浏览器登录页应带的请求头（已剔除 Cookie/UA）。
  static Future<Map<String, String>> loginHeaders(String sourceUrl) async {
    final data = await _c.call('Video.Login.LoginHeaders', [sourceUrl]);
    if (data == null) return const <String, String>{};
    return (data as Map).map(
      (k, v) => MapEntry<String, String>('$k', '$v'),
    );
  }

  /// 内置浏览器登录完成后回导 cookie 与 UA（结构化 jar 优先）。
  static Future<Map<String, dynamic>> importWebCookies(
    String sourceUrl,
    String cookie,
    String userAgent, {
    List<Map<String, Object?>> jar = const [],
  }) =>
      _c.call('Video.Login.ImportWebCookies', [
        sourceUrl,
        cookie,
        userAgent,
        jar.isEmpty ? '' : jsonEncode(jar),
      ]).then((v) => Map<String, dynamic>.from(v as Map));

  /// 回导 localStorage 凭证到 `v_<videoSourceUrl>_<key>`。
  static Future<Map<String, dynamic>> importWebTokens(
    String sourceUrl,
    Map<String, String> tokens,
  ) =>
      _c.call('Video.Login.ImportWebTokens', [sourceUrl, tokens])
          .then((v) => Map<String, dynamic>.from(v as Map));

  /// 保存粘贴的请求头（提取 Cookie 行导入）；空串=清除。
  static Future<Map<String, dynamic>> saveLoginHeader(
    String sourceUrl,
    String header,
  ) =>
      _c.call('Video.Login.SaveHeader', [sourceUrl, header])
          .then((v) => Map<String, dynamic>.from(v as Map));

  static Future<void> clearLogin(String sourceUrl, bool withForm) =>
      _c.call('Video.Login.Clear', [sourceUrl, withForm]);

  static Future<Map<String, dynamic>> checkLogin(
    String sourceUrl,
    String probeUrl,
  ) =>
      _c.call('Video.Login.Check', [sourceUrl, probeUrl])
          .then((v) => Map<String, dynamic>.from(v as Map));

  // ---- 调试 ----

  /// 按调试入口真跑链路（列表→详情→首集取流），返回 `{ok, entries, steps, result}`。
  static Future<Map<String, dynamic>> debugRun(String sourceUrl, String key) =>
      _c.call('Video.Debug.Run', [sourceUrl, key])
          .then((v) => Map<String, dynamic>.from(v as Map));

  // ---- 观看历史 ----

  static Future<List<Map<String, dynamic>>> history([int limit = 100]) =>
      _c.callList('Video.History.List', [limit]);

  static Future<void> saveHistory({
    required String sourceUrl,
    required String workUrl,
    required String epId,
    String epTitle = '',
    String title = '',
    String cover = '',
    required int positionSec,
    required int durationSec,
  }) =>
      _c.call('Video.History.Save', [
        sourceUrl,
        workUrl,
        epId,
        epTitle,
        title,
        cover,
        positionSec,
        durationSec,
      ]);

  static Future<void> deleteHistory(String sourceUrl, String workUrl) =>
      _c.call('Video.History.Delete', [sourceUrl, workUrl]);

  static Future<void> clearHistory() => _c.call('Video.History.Clear');

  /// 从回环入口推导同源静态资产基址（`http://127.0.0.1:<port>`）。
  static String loopbackBaseOf(String entryUrl) {
    final uri = Uri.tryParse(entryUrl);
    if (uri == null || uri.host.isEmpty || uri.port == 0) return '';
    final scheme = uri.scheme.isEmpty ? 'http' : uri.scheme;
    final defaultPort = scheme == 'https' ? 443 : 80;
    return '$scheme://${uri.host}${uri.port == defaultPort ? '' : ':${uri.port}'}';
  }

  /// 把选集原始 JSON 规整为 Map 列表（缺字段按空串/0 兜底）。
  static List<Map<String, dynamic>> episodeMaps(Object? raw) => raw is List
      ? raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
      : const [];
}
