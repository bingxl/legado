import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../store/dao/cache_dao.dart';

/// 发现分类的**文本级**落盘缓存。
///
/// 对齐 Kotlin `BookSourceExtensions.exploreKinds` 用的 `ACache.get("explore")`：
/// 只缓存 JS 形态（`<js>` / `@js:`）的**输出文本**——
/// * 静态文本 / JSON 原文本身就是结果，再存一份只多占空间；
/// * JS 会发网络请求（动态拼分类地址），且站点改版后必须能重新执行。
///
/// key 是 `md5(bookSourceUrl + exploreUrl)`：书源地址或分类规则一改 key 就变，
/// 旧缓存自然失效。这正是原版注释写的
/// 「采用 md5 作为 key 可以在分类修改后自动重新计算，不需要手动刷新」。
///
/// 落盘位置是 `caches` 表（`deadline = 0` 永不过期），与源变量、章节缓存同库，
/// 备份/清理/诊断走同一条链路；原版用 ACache 文件目录，语义等价。
class ExploreKindCache {
  ExploreKindCache(this._cache);

  final CacheDao _cache;

  /// 键前缀。`caches` 表是全局命名空间，加前缀避免与 `v_` / `userInfo_` 撞键。
  static const String prefix = 'explore_';

  /// `md5(bookSourceUrl + exploreUrl)`，与原版 `getExploreKindsKey()` 一致。
  static String keyOf(String bookSourceUrl, String exploreUrl) =>
      '$prefix${md5.convert(utf8.encode('$bookSourceUrl$exploreUrl'))}';

  /// 读缓存。空串视为未命中（原版 `isNullOrBlank()` 同义）。
  String? read(String key) {
    final text = _cache.getValid(key, DateTime.now().millisecondsSinceEpoch);
    return (text == null || text.isEmpty) ? null : text;
  }

  void write(String key, String text) => _cache.put(key, text);

  void clear(String key) => _cache.delete(key);

  /// 清理某个书源在 [exploreUrls] 里各规则对应的缓存。
  ///
  /// 书源编辑时要把**变更前后**两个 URL 都传进来：只清新 URL 的话，
  /// 旧规则那条会一直留在库里，改回来时读到的是过期结果。
  void clearAll(String bookSourceUrl, Iterable<String?> exploreUrls) {
    for (final url in exploreUrls) {
      if (url == null) continue;
      clear(keyOf(bookSourceUrl, url));
    }
  }
}
