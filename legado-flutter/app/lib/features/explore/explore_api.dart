import '../../core/bridge/legado_client.dart';

/// 发现域的控制面方法封装。
///
/// 对应原版 legado 的「发现」两块界面：
///   - `ui/main/explore/ExploreFragment`（一级：书源 + 分类）
///   - `ui/book/explore/ExploreShowActivity`（二级：某个分类下的书单）
///
/// 参数顺序来自 `legado methods Source`，改动前先用 CLI 核对。
class ExploreApi {
  ExploreApi._();

  static LegadoClient get _c => LegadoClient.instance;

  /// 列出开启了「发现」的书源。
  ///
  /// core 的过滤条件是「启用 + 开启发现 + 有 exploreUrl」，
  /// 与原版 `bookSourceDao.flowExplore()` 一致。
  static Future<List<Map<String, dynamic>>> listSources() {
    return _c.callList('Source.ListExploreSources');
  }

  /// 解析书源的发现分类。
  ///
  /// 返回 `ExploreKindView[]{title,url,paged,group,style}`。这一步可能要跑
  /// 书源 JS，耗时不短，原版也是展开时才异步加载。
  ///
  /// `group=true`（`url` 为空）是分组标题：发现页只展示、不可点击；
  /// `style` 是 Flexbox 布局参数（`layout_flexBasisPercent` 等）。
  static Future<List<Map<String, dynamic>>> kinds(int sourceId) {
    return _c.callList('Source.ExploreKinds', [sourceId]);
  }

  /// 拉某个分类下的书单。[page] 从 1 开始。
  ///
  /// [url] 为空时 core 会回落到该源的首个分类。
  static Future<List<Map<String, dynamic>>> explore(
    int sourceId,
    String url,
    int page,
  ) {
    return _c.callList('Source.Explore', [sourceId, url, page]);
  }

  /// 清掉该源的发现分类缓存（内存 + 落盘），随后再调 [kinds] 才是重新解析。
  ///
  /// 对应原版发现页长按菜单的「刷新」：`source.clearExploreKindsCache()`。
  /// JS 形态的 `exploreUrl` 结果会落盘（`md5(源地址 + 规则)` 为键），
  /// 不清内核缓存的话，「刷新」只是重读同一份旧结果，看起来像没反应。
  static Future<void> clearKindsCache(int sourceId) {
    return _c.call('Source.ClearExploreCache', [sourceId]);
  }

  /// 把书源置顶（对应原版长按菜单的「置顶」）。
  static Future<void> moveTop(int id) {
    return _c.call('Source.MoveTop', [
      [id],
    ]);
  }

  /// 删除书源（对应原版长按菜单的「删除」）。
  static Future<void> delete(int id) {
    return _c.call('Source.Delete', [id]);
  }
}
