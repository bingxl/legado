/// 图片地址归一化与请求头。
///
/// 解析本身在纯 Dart 内核 `legado_core/src/util/image_url.dart`，与内核的
/// 图片下载器共用一份实现（原版 `AnalyzeUrl` 的 `,{...}` 选项语义）：
/// - `//cdn.example.com/a.jpg`：协议相对地址，补 `https:`；
/// - `https://a/b.jpg?x=1&amp;y=2`：HTML 实体没解开；
/// - 尾部 `,{"headers":{"Referer":"..."}}`：书源为单张图片声明请求头；
/// - 相对路径（`/img/a.jpg`）：没有基准地址，交给兜底图。
///
/// 默认 Referer 由图片自身 origin 生成（浏览器行为，不泄漏书站 Cookie），
/// 站点专属取值一律写进书源的 `headers`，代码里不再维护按域名的覆盖表。
library;

import 'package:legado_core/legado_core.dart' as image;

export 'package:legado_core/legado_core.dart' show normalizeImageUrl;

/// 同一组头复用同一个 Map 实例。
///
/// Flutter 的 `NetworkImage` 用 `Object.hash(url, scale, headers)` 做 ImageCache
/// 键，而普通 Map 的 hashCode 是身份哈希；每次构建新 Map 会让 `==` 为 true 的
/// 两个请求落到不同哈希桶，列表项滚出再滚入就必须重新下载。按头内容缓存实例
/// 即可（实例数极少，通常只有几个不同 Referer）。
final Map<String, Map<String, String>> _headersByKey =
    <String, Map<String, String>>{};

/// 请求图片时附带的头。三层优先级（低 → 高）：
/// 1. 软件默认：默认 UA + 图片自身 origin 的 Referer；
/// 2. [baseHeaders]：书源 `header` 字段（内核 `Reader.GetContent.imageHeaders`
///    下发，含 `@js:` 求值结果）；
/// 3. URL 尾部 `,{"headers":{...}}`：书源在地址处声明的头。
Map<String, String> imageHeaders(
  String url, {
  Map<String, String> baseHeaders = const <String, String>{},
}) {
  final parsed = image.parseImageUrl(url, baseHeaders: baseHeaders);
  return _headersByKey.putIfAbsent(
    parsed.headerKey,
    () => parsed.headers,
  );
}
