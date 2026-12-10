import 'dart:convert';

import 'package:crypto/crypto.dart';

/// 分带倒序图（scrambled band）的还原参数。
///
/// 部分漫画站把一张长图切成 `h` 条横向带后**倒序**下发，网页端用 canvas 逐带
/// `drawImage` 还原。特征写在图片地址的路径段里：`/sr:1/`。纯 HTTP 抓下来的
/// 字节是「倒序带」，直接渲染就是整页错位/重复（看起来像「图片顺序错乱」）。
///
/// 站点算法（`viewport` chunk）：
/// ```js
/// const p = md5(atob(token));            // token = 文件名去掉扩展名
/// const h = parseInt(p.slice(-2), 16) % 10 + 5;   // 带数 5..14
/// const g = height % h;
/// for (let w = 0; w < h; w++) {          // 从底部往上取带，画到顶部往下
///   let bh = Math.floor(height / h), dy = bh * w;
///   const sy = height - bh * (w + 1) - g;
///   if (w === 0) bh += g; else dy += g;
///   drawImage(img, 0, sy, width, bh, 0, dy, width, bh);
/// }
/// ```
/// 注意 `p` 是**摘要**而不是解码后的路径正文 —— 直接按路径末两位取十六进制会
/// 拿到 `bp`/`pg` 之类的扩展名尾巴，算出 `NaN`，这正是照抄「末段页码」思路
/// 还原失败的原因。
///
/// 内核只做纯计算（[isScrambled] / [bandCount]），像素还原必须由宿主用
/// `dart:ui` 完成 —— 内核禁止依赖 Flutter。
abstract final class ImageScramble {
  /// 地址是分带倒序图时返回带数（5..14），否则返回 `null`。
  ///
  /// 带数算不出来（token 非法、非 base64）同样返回 `null`：宁可不还原，
  /// 也不要按错误的带数去切图，那比不处理更难看。
  static int? bandCount(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.pathSegments.isEmpty) return null;
    if (!uri.pathSegments.contains(_marker)) return null;

    final fileName = uri.pathSegments.last;
    final dot = fileName.lastIndexOf('.');
    final token = dot <= 0 ? fileName : fileName.substring(0, dot);
    if (token.isEmpty) return null;

    final String path;
    try {
      path = latin1.decode(_decodeBase64Url(token));
    } on Object {
      return null;
    }
    if (path.isEmpty) return null;

    final hex = md5.convert(latin1.encode(path)).toString();
    final tail = hex.substring(hex.length - 2);
    final value = int.tryParse(tail, radix: 16);
    if (value == null) return null;
    return value % 10 + 5;
  }

  /// 是否为分带倒序图（只判路径段，避免 `?sr:1` 之类的查询串误判）。
  static bool isScrambled(String url) => bandCount(url) != null;

  /// 路径段标记。站点按「每张图各自决定是否倒序」发这个段：同一章里
  /// `sr:0` 与 `sr:1` 混排，只有 `sr:1` 才需要还原。
  static const String _marker = 'sr:1';

  /// 宽松 base64url 解码：token 不带 `=` 补位，且可能含 `-`/`_`。
  static List<int> _decodeBase64Url(String token) {
    final normalized = token.replaceAll('-', '+').replaceAll('_', '/');
    final pad = (4 - normalized.length % 4) % 4;
    return base64.decode(normalized + '=' * pad);
  }
}
