/// 公网 HTTPS 地址校验（视频源与媒体代理共用）。
///
/// 视频源只产出候选媒体描述，媒体字节由内核代理发出；因此源地址、
/// 流地址与每一跳重定向都必须收敛到公网 HTTPS，防止 SSRF 打到
/// 本机回环代理、局域网设备或云元数据服务（169.254.169.254）。
///
/// 这里只做 URI 字面层校验；真正的 DNS 解析后 IP 校验在媒体代理的
/// 建连阶段完成（V2）。测试用假站可通过 `allowLocal` 参数显式放行，
/// 生产路径一律严格。
library;

/// 判断 [raw] 是否为允许的公网 HTTPS 地址。
///
/// 拒绝：非 http(s)、无主机名、localhost / 内网域名、IPv4 私网与保留段、
/// IPv6 回环 / 唯一本地 / 链路本地 / 组播，以及带用户信息（user:pass@）的地址。
bool isPublicHttpsUrl(String? raw, {bool allowLocal = false}) {
  final text = (raw ?? '').trim();
  if (text.isEmpty) return false;
  // 选项后缀 `,{...}` 不属于地址本身。
  final comma = text.indexOf(',{');
  final address = comma >= 0 ? text.substring(0, comma).trim() : text;
  final uri = Uri.tryParse(address);
  if (uri == null) return false;
  // allowLocal 只额外放行本机回环（本地假站 / 开发验流），不放行局域网或元数据地址。
  if (allowLocal &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      _isLoopback(uri.host.toLowerCase())) {
    return true;
  }
  if (uri.scheme.toLowerCase() != 'https') return false;
  if (uri.userInfo.isNotEmpty) return false;
  final host = uri.host.toLowerCase();
  if (host.isEmpty) return false;

  if (host == 'localhost' ||
      host.endsWith('.localhost') ||
      host.endsWith('.local') ||
      host.endsWith('.internal')) {
    return false;
  }

  final ip = _parseIp(host);
  if (ip != null) return ip;

  // 纯数字/点分但不完整的地址不当作域名放行。
  if (RegExp(r'^\d+(\.\d+)*$').hasMatch(host)) return false;
  return true;
}

bool _isLoopback(String host) {
  final v4 = _parseV4(host);
  if (v4 != null) return v4[0] == 127;
  return host == '::1' || host == '[::1]';
}

/// 返回 `true` 表示 host 是全局可路由 IP，否则为私网/保留地址；非 IP 返回 null。
bool? _parseIp(String host) {
  final v4 = _parseV4(host);
  if (v4 != null) return _isGlobalV4(v4);

  if (!host.contains(':')) return null;
  String normalized = host;
  final zone = normalized.indexOf('%');
  if (zone >= 0) normalized = normalized.substring(0, zone);

  // IPv4-mapped IPv6：按内嵌 IPv4 判定。
  final mapped = _unmapV4(normalized);
  if (mapped != null) return _isGlobalV4(mapped);

  final halves = normalized.split('::');
  if (halves.length > 2) return false;
  final left = halves[0].split(':').where((e) => e.isNotEmpty).toList();
  final right = halves.length == 2
      ? halves[1].split(':').where((e) => e.isNotEmpty).toList()
      : <String>[];
  if (halves.length == 1 && left.length != 8) return false;
  if (halves.length == 2 && left.length + right.length >= 8) return false;
  final words = <int>[
    ...left.map(_parseHex16),
    if (halves.length == 2)
      ...List<int>.filled(8 - left.length - right.length, 0),
    ...right.map(_parseHex16),
  ];
  if (words.length != 8 || words.any((w) => w < 0)) return false;
  return _isGlobalV6(words);
}

List<int>? _parseV4(String host) {
  final parts = host.split('.');
  if (parts.length != 4) return null;
  final out = <int>[];
  for (final part in parts) {
    if (part.isEmpty || part.length > 3) return null;
    final value = int.tryParse(part);
    if (value == null || value < 0 || value > 255) return null;
    out.add(value);
  }
  return out;
}

List<int>? _unmapV4(String host) {
  final lower = host.toLowerCase();
  final idx = lower.lastIndexOf(':');
  if (idx < 0) return null;
  final tail = lower.substring(idx + 1);
  if (!tail.contains('.')) return null;
  if (!(lower.startsWith('::ffff:') || lower.startsWith('0:0:0:0:0:ffff:'))) {
    return null;
  }
  return _parseV4(tail);
}

int _parseHex16(String s) {
  if (s.isEmpty || s.length > 4) return -1;
  return int.tryParse(s, radix: 16) ?? -1;
}

bool _isGlobalV4(List<int> b) {
  final a = b[0], c = b[2];
  if (a == 0 || a == 10 || a == 127 || a >= 224) return false;
  if (a == 100 && c >= 64 && c <= 127) return false; // CGNAT
  if (a == 169 && b[1] == 254) return false; // link-local / metadata
  if (a == 172 && b[1] >= 16 && b[1] <= 31) return false;
  if (a == 192 && b[1] == 168) return false;
  if (a == 192 && b[1] == 0 && c == 0) return false;
  if (a == 198 && (b[1] == 18 || b[1] == 19)) return false;
  return true;
}

bool _isGlobalV6(List<int> w) {
  if (w.take(7).every((x) => x == 0) && (w[7] == 0 || w[7] == 1)) {
    return false; // :: / ::1
  }
  if ((w[0] & 0xfe00) == 0xfc00) return false; // fc00::/7 ULA
  if ((w[0] & 0xffc0) == 0xfe80) return false; // fe80::/10 link-local
  if ((w[0] & 0xff00) == 0xff00) return false; // ff00::/8 multicast
  return true;
}
