/// 网络代理：配置模型 + 全局注册表 + `HttpOverrides` 安装。
///
/// ## 为什么是全局的
///
/// 内核服务虽然在生产装配时共用 `StoreModule.sharedNet`，但各自仍可独立
/// 构造 `NetClient`（单测、CLI、未注入场景）。代理若走构造参数，就得逐个
/// 调用点透传，且「改设置即时生效」根本做不到。所以照 `CloudflareGuard`
/// 已确立的做法：**全局注册表，调用时解析**
/// （`findProxy` 是每次建连才回调的同步函数，正好能在回调里读当前配置）。
///
/// ## 为什么装 `HttpOverrides.global`
///
/// App 里的封面与正文插图走 `Image.network` / `NetworkImage`，它们内部自己
/// `HttpClient()`，不经过 `LegadoHttpClient`。逐个改 7 个图片调用点既啰嗦又
/// 容易漏（以后新增一处就漏一处）。`HttpOverrides.global` 一处接管所有
/// `dart:io` 的 HttpClient，内核 HTTP 与图片同时生效。
///
/// 边界：**WebView 不受影响**（原生层，走系统网络栈）；`package:http` 里
/// 显式 `IOClient(自己 new 的 HttpClient)` 仍会经过这里，因为 HttpClient
/// 本身就是在 overrides 下创建的。
library;

import 'dart:async';
import 'dart:io';

import 'system_proxy.dart';

/// 代理模式。
enum ProxyMode {
  /// 跟随系统：每次启动检测一次，系统没设代理时等价直连。
  system('system'),

  /// 手动填地址。
  manual('manual'),

  /// 明确不使用代理。
  none('none');

  const ProxyMode(this.wire);

  /// JSON / 设置存储里的字符串，必须与 UI 的 select 取值一致。
  final String wire;

  /// 解析线上值。**未知值一律回落 [system]**（= 默认值），
  /// 与 `SettingsService` 「不认识的值退回默认」的读路径策略一致。
  ///
  /// 大小写不敏感：手工改库、旧版本写入的 `MANUAL` 也该认。
  static ProxyMode parse(String? raw) {
    final text = raw?.trim().toLowerCase();
    for (final mode in values) {
      if (mode.wire == text) return mode;
    }
    return system;
  }
}

/// 一个解析好的代理端点。
class ProxyEndpoint {
  const ProxyEndpoint(this.host, this.port);

  final String host;
  final int port;

  /// `findProxy` 里的 `host:port` 形态；IPv6 要加方括号，否则 dart:io
  /// 会把地址里的冒号当端口分隔符。
  String get authority {
    final formatted = host.contains(':') ? '[$host]' : host;
    return '$formatted:$port';
  }

  @override
  bool operator ==(Object other) =>
      other is ProxyEndpoint && other.host == host && other.port == port;

  @override
  int get hashCode => Object.hash(host, port);

  @override
  String toString() => authority;
}

final RegExp _schemePattern = RegExp(r'^([a-zA-Z][a-zA-Z0-9+.\-]*)://');

/// 把用户/系统给的地址解析成端点；无法解析返回 null（等价"直连"）。
///
/// 接受的形态：`127.0.0.1:7890`、`http://127.0.0.1:7890`、`http://u:p@h:1/`、
/// `[::1]:7890`。
///
/// 明确拒绝：`socks5://…`（`dart:io` 的 `findProxy` 只支持 HTTP CONNECT）、
/// 不带端口的裸主机名（代理必然要端口，猜一个默认值更危险）。
ProxyEndpoint? parseProxyEndpoint(String? raw) {
  var text = raw?.trim() ?? '';
  if (text.isEmpty) return null;

  final scheme = _schemePattern.firstMatch(text);
  if (scheme != null) {
    final name = scheme.group(1)!.toLowerCase();
    // 只认 HTTP 代理；socks 系列在 dart:io 里没有实现，硬转成 PROXY 会让
    // 请求以一个看不出原因的方式全部失败。
    if (name != 'http' && name != 'https') return null;
    text = text.substring(scheme.end);
  }

  // 去掉路径与 userinfo：findProxy 只认 host:port，认证在 dart:io 里不支持
  // （407 需要调用方自己重试，IOClient 不做）。
  final slash = text.indexOf('/');
  if (slash >= 0) text = text.substring(0, slash);
  final at = text.lastIndexOf('@');
  if (at >= 0) text = text.substring(at + 1);
  if (text.isEmpty) return null;

  String host;
  int? port;
  if (text.startsWith('[')) {
    final close = text.indexOf(']');
    if (close < 0) return null;
    host = text.substring(1, close);
    final rest = text.substring(close + 1);
    if (!rest.startsWith(':')) return null;
    port = int.tryParse(rest.substring(1));
  } else {
    final colon = text.lastIndexOf(':');
    if (colon <= 0) return null;
    host = text.substring(0, colon);
    port = int.tryParse(text.substring(colon + 1));
  }

  if (host.isEmpty || port == null || port < 1 || port > 65535) return null;
  return ProxyEndpoint(host, port);
}

/// 代理配置（纯值对象，不做任何 IO）。
class ProxyConfig {
  const ProxyConfig({this.mode = ProxyMode.system, this.manual = ''});

  final ProxyMode mode;

  /// 手动模式下用户填的原始串。保留原样（不规范化），
  /// 这样输入框回显的就是用户写的内容。
  final String manual;

  /// 默认跟随系统：需求主线是"检测到就用"，没检测到等价直连。
  static const ProxyConfig defaults = ProxyConfig();

  /// 手动地址解析结果；空或非法为 null。
  ProxyEndpoint? get manualEndpoint => parseProxyEndpoint(manual);

  @override
  bool operator ==(Object other) =>
      other is ProxyConfig && other.mode == mode && other.manual == manual;

  @override
  int get hashCode => Object.hash(mode, manual);
}

/// 全局代理注册表。
///
/// 所有读写都是同步的（`findProxy` 回调不能异步），所以「系统代理检测」的结果
/// 必须**提前探好并缓存**：启动时一次，切到 system 模式时再一次。
class ProxyRegistry {
  const ProxyRegistry._();

  static ProxyConfig _config = ProxyConfig.defaults;
  static ProxyEndpoint? _system;
  static String? _systemRaw;
  static bool _systemChecked = false;
  static bool _installed = false;
  static SystemProxyResolver? _resolver;

  /// 当前配置。
  static ProxyConfig get config => _config;

  /// 系统代理检测结果（已解析）；null 表示没有或未检测到。
  static ProxyEndpoint? get systemEndpoint => _system;

  /// 系统代理检测的原始串，供设置页原样显示（解析失败时也能看出填了什么）。
  static String? get systemRaw => _systemRaw;

  /// 是否已经跑过一次检测。区分「没代理」和「还没检测」用。
  static bool get systemChecked => _systemChecked;

  /// 宿主注入平台实现。
  ///
  /// App 在 `main()` 里注入 Android 的通道实现；CLI / 桌面不注入，
  /// 直接用 [SystemProxyDetector.detect]（环境变量 / Windows 注册表）。
  static void setSystemResolver(SystemProxyResolver? resolver) {
    _resolver = resolver;
  }

  /// 应用一份配置。切到 system 时顺带重新探测一次（用户可能刚开了代理客户端）。
  static void apply(ProxyConfig config) {
    _config = config;
    install();
    if (config.mode == ProxyMode.system) unawaited(refreshSystem());
  }

  /// 从设置项的两个字符串应用（`network.proxyMode` / `network.proxyUrl`）。
  static void applyFromSetting(String? mode, String? manual) {
    apply(ProxyConfig(mode: ProxyMode.parse(mode), manual: manual?.trim() ?? ''));
  }

  /// 重新探测系统代理。失败按"没有代理"处理，**不抛给调用方**：
  /// 代理不可用时应用仍应能用直连启动。
  static Future<void> refreshSystem() async {
    _systemChecked = true;
    try {
      final raw = await (_resolver?.call() ?? SystemProxyDetector.detect());
      _systemRaw = raw;
      _system = parseProxyEndpoint(raw);
    } catch (_) {
      _systemRaw = null;
      _system = null;
    }
  }

  /// 当前实际生效的端点；null = 直连。
  static ProxyEndpoint? get effective {
    switch (_config.mode) {
      case ProxyMode.none:
        return null;
      case ProxyMode.manual:
        return _config.manualEndpoint;
      case ProxyMode.system:
        return _system;
    }
  }

  /// `dart:io` 的 `findProxy` 回调。**必须同步**，所以只读缓存。
  static String findProxyFor(Uri uri) {
    // 本机回环地址（含本地 MCP 服务）永远直连，不能被系统代理劫持。
    final host = uri.host.toLowerCase();
    if (host == '127.0.0.1' || host == 'localhost' || host == '::1') {
      return 'DIRECT';
    }
    final endpoint = effective;
    return endpoint == null ? 'DIRECT' : 'PROXY ${endpoint.authority}';
  }

  /// 安装 `HttpOverrides`。幂等；宿主已经装了别的 overrides 时不抢
  /// （`flutter_test` 会装一个禁网的 mock，覆盖它会让测试真的出网）。
  static void install() {
    if (_installed) return;
    if (HttpOverrides.current != null) return;
    _installed = true;
    HttpOverrides.global = _ProxyHttpOverrides();
    unawaited(refreshSystem());
  }

  /// 设置页展示用的快照。
  static Map<String, Object?> status() {
    final endpoint = effective;
    return <String, Object?>{
      'mode': _config.mode.wire,
      'manual': _config.manual,
      // 空串是合法状态（等于不用代理），只有「填了但解析不了」才算非法。
      'manualValid': _config.manual.isEmpty || _config.manualEndpoint != null,
      'systemChecked': _systemChecked,
      'systemProxy': _systemRaw,
      'effective': endpoint?.authority,
    };
  }

  /// 测试用：恢复出厂状态并卸掉 overrides。
  static void resetForTest() {
    _config = ProxyConfig.defaults;
    _system = null;
    _systemRaw = null;
    _systemChecked = false;
    _installed = false;
    _resolver = null;
    if (HttpOverrides.current is _ProxyHttpOverrides) {
      HttpOverrides.global = null;
    }
  }
}

/// 给每个新建的 HttpClient 装上代理回调。
class _ProxyHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.findProxy = ProxyRegistry.findProxyFor;
    return client;
  }
}
