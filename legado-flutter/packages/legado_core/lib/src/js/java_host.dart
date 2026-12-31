import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../text/chinese_converter.dart';
import 'js_exception.dart';
import 'symmetric_crypto.dart';
import 'values.dart';

/// 构造书源脚本里的 `java` 对象。
///
/// 语义对齐 Kotlin 侧 `AnalyzeRule` + `JsExtensions`：
/// - 纯计算能力（base64/md5/hex/时间/编码/html 去标签）这里直接实现；
/// - 依赖网络与规则层的（`ajax`/`get`/`post`/`connect`/`getString`/
///   `getElements`/`getList`）通过回调注入，回调未注入时给出清晰报错，
///   而不是静默返回 null 让书源作者抓瞎。
///
/// 规则层的典型接法：
/// ```dart
/// final java = createJavaObject(
///   ajax: (url) => net.fetch(url),
///   getString: (rule) => analyzeRule.getString(rule),
///   onLog: logger.info,
/// );
/// engine.eval(script, bindings: {'java': java, 'result': content});
/// ```
JsHostObject createJavaObject({
  Object? Function(String url)? ajax,
  Object? Function(String url, Object? body, Object? headers)? get,
  Object? Function(String url, Object? body, Object? headers)? post,
  Object? Function(String url, Object? body, Object? headers)? connect,
  Object? Function(List<String> urls)? ajaxAll,
  Object? Function(String rule)? getString,
  Object? Function(String rule)? getElements,
  Object? Function(String rule)? getList,
  Object? Function(String? msg)? toast,
  Object? Function(String? msg)? longToast,
  void Function(String msg)? onLog,
  /// `java.getCookie(url[, key])`：读 CookieStore。返回 `''` 表示没有。
  String? Function(String url, String? key)? getCookie,
  /// `java.startBrowser(url, title)`：打开内置浏览器，不等结果（对齐
  /// `SourceVerificationHelp.startBrowser`）。
  Object? Function(String url, String title)? startBrowser,
  /// `java.startBrowserAwait(url, title[, refetchAfterSuccess])`：打开内置浏览器
  /// 并**阻塞等待**用户过验证，返回 `StrResponse`（对齐同名 Kotlin 扩展）。
  Object? Function(String url, String title, bool refetchAfterSuccess)?
  startBrowserAwait,
  /// `java.getVerificationCode(imageUrl)`：弹图片验证码对话框，返回用户输入的串。
  Object? Function(String imageUrl)? getVerificationCode,
  /// 繁简转换（`t2s` 第二参为 true，`s2t` 为 false）。默认走内置字表
  /// （[ChineseConverter]），书源/视频源脚本无需额外配置即可用 `java.t2s` /
  /// `java.s2t`；测试或宿主可传自定义实现覆盖。
  String Function(String text, {required bool toSimplified})? chineseConvert,
  /// 是否注入 `Packages.java.util.Arrays` 等 Rhino 风格的包对象。
  /// 默认 true —— 漫蛙等漫画源的解密脚本用 `Arrays.copyOfRange` 切 IV/密文。
  bool withPackages = true,
  Map<String, Object?>? variables,
  Map<String, Object?>? props,
  Map<String, Object? Function(List<Object?>)>? extraMethods,
  String androidId = '',
  /// `java.put(key, value)` 的持久化写入口。对齐原版
  /// `BaseSource.put` → `CacheManager.put("v_<sourceKey>_<key>", value)`。
  /// 注入后变量跨请求、跨会话保留；未注入时只写内存 [variables]。
  void Function(String key, Object? value)? onPutVariable,
  /// `java.get(key)`（单参，读变量）的持久化读取口。priority 低于内存
  /// [variables]：登录表单里显式传的变量优先于磁盘里旧值。
  Object? Function(String key)? onGetVariable,
}) {
  final store = variables ?? <String, Object?>{};
  final convertChinese = chineseConvert ?? ChineseConverter.convert;

  JsHostObject host() {
    return JsHostObject(
      label: 'java',
      props: {
        ...?props,
        'androidId': androidId,
      },
      methods: {
        'ajax': (args) {
          if (ajax == null) {
            throw JsException('java.ajax 未接入网络层（rules 层需通过 createJavaObject(ajax:) 注入）');
          }
          final url = _firstUrl(args);
          return ajax(url);
        },
        'post': (args) {
          if (post == null) {
            throw JsException('java.post 未接入网络层（rules 层需通过 createJavaObject(post:) 注入）');
          }
          final url = args.isEmpty ? '' : jsToString(args[0]);
          final body = args.length > 1 ? args[1] : null;
          final headers = args.length > 2 ? args[2] : null;
          return post(url, body, headers);
        },
        'connect': (args) {
          if (connect == null) {
            throw JsException('java.connect 未接入网络层（rules 层需通过 createJavaObject(connect:) 注入）');
          }
          final url = _firstUrl(args);
          final body = args.length > 1 ? args[1] : null;
          final headers = args.length > 2 ? args[2] : null;
          return connect(url, body, headers);
        },
        'getString': (args) {
          if (getString == null) {
            throw JsException('java.getString 需要规则层注入（按规则求值，不是读变量）');
          }
          return getString(args.isEmpty ? '' : jsToString(args[0]));
        },
        'ajaxAll': (args) {
          if (ajaxAll == null) {
            throw JsException('java.ajaxAll 未接入网络层');
          }
          final raw = args.isEmpty ? null : args[0];
          final urls = raw is List
              ? [for (final e in raw) jsToString(e)]
              : <String>[if (raw != null) jsToString(raw)];
          return ajaxAll(urls);
        },
        'startBrowser': (args) {
          if (startBrowser == null) {
            throw JsException(
              'java.startBrowser 需要宿主提供内置浏览器（App 端注册验证处理器）',
            );
          }
          final url = args.isEmpty ? '' : jsToString(args[0]);
          final title = args.length > 1 ? jsToString(args[1]) : '';
          return startBrowser(url, title);
        },
        'startBrowserAwait': (args) {
          if (startBrowserAwait == null) {
            throw JsException(
              'java.startBrowserAwait 需要宿主提供内置浏览器（App 端注册验证处理器）',
            );
          }
          final url = args.isEmpty ? '' : jsToString(args[0]);
          final title = args.length > 1 ? jsToString(args[1]) : '';
          // 第三参缺省为 true：与 Kotlin 的 `refetchAfterSuccess: Boolean = true` 一致。
          final refetch = args.length > 2 && args[2] != null
              ? jsToBoolean(args[2])
              : true;
          return startBrowserAwait(url, title, refetch);
        },
        'getVerificationCode': (args) {
          if (getVerificationCode == null) {
            throw JsException(
              'java.getVerificationCode 需要宿主支持图片验证码输入（App 端注册）',
            );
          }
          return getVerificationCode(args.isEmpty ? '' : jsToString(args[0]));
        },
        'getCookie': (args) {
          if (getCookie == null) {
            throw JsException('java.getCookie 需要注入 CookieStore');
          }
          final url = args.isEmpty ? '' : jsToString(args[0]);
          final key = args.length > 1 && args[1] != null
              ? jsToString(args[1])
              : null;
          return getCookie(url, key) ?? '';
        },
        // 繁简转换：对齐原版 quick.transfer 字表（内置数据 + 上游排除词）；
        // 书源拿它做标题/搜索词的字体归一，视频源规则里也可用。
        't2s': (args) =>
            convertChinese(_argStr(args), toSimplified: true),
        's2t': (args) =>
            convertChinese(_argStr(args), toSimplified: false),
        'getElements': (args) {
          if (getElements == null) {
            throw JsException('java.getElements 需要规则层注入');
          }
          return getElements(args.isEmpty ? '' : jsToString(args[0]));
        },
        'getList': (args) {
          if (getList == null) {
            throw JsException('java.getList 需要规则层注入');
          }
          return getList(args.isEmpty ? '' : jsToString(args[0]));
        },
        'base64Encode': (args) {
          final s = args.isEmpty ? '' : jsToString(args[0]);
          return base64Encode(utf8.encode(s));
        },
        'base64Decode': (args) {
          final s = args.isEmpty ? '' : jsToString(args[0]);
          try {
            // 页面内联脚本里的 base64 常写成 JS 字符串字面量（含 `\/`、`\u002b`），
            // 规则层抠出来的是原文，必须先还原字面量才能解出正确字节。
            return _decodeBase64Lenient(unescapeJSString(s));
          } on FormatException {
            return '';
          }
        },
        'base64DecodeToByteArray': (args) {
          final s = args.isEmpty ? '' : jsToString(args[0]);
          try {
            // 注意不能走 base64Decode 再取 codeUnits：那是 UTF-8 解码后的文本，
            // 对二进制密文会损坏字节（>0x7F 被替换）。必须直接返回原始字节。
            return _decodeBase64BytesLenient(unescapeJSString(s));
          } on FormatException {
            return null;
          }
        },
        'createSymmetricCrypto': (args) {
          if (args.isEmpty) {
            throw JsException('java.createSymmetricCrypto 需要 transformation 参数');
          }
          final transformation = jsToString(args[0]);
          final key = argumentBytes(args.length > 1 ? args[1] : null);
          final iv = argumentBytes(args.length > 2 ? args[2] : null);
          final crypto = SymmetricCrypto(transformation, key, iv);
          // 对齐 Hutool SymmetricCrypto 的实例方法；返回的宿主对象既是 callable
          // 又是对象，可直接 `.decrypt(...)`。
          return JsHostObject(
            label: 'SymmetricCrypto',
            props: {
              'algorithm': crypto.algorithm,
              'mode': crypto.mode,
            },
            methods: {
              'decrypt': (a) => crypto.decrypt(cipherBytes(a.isEmpty ? null : a[0])),
              'decryptStr': (a) => crypto.decryptStr(
                    cipherBytes(a.isEmpty ? null : a[0]),
                    a.length > 1 ? jsToString(a[1]) : 'utf-8',
                  ),
              'encrypt': (a) => crypto.encrypt(argumentBytes(a.isEmpty ? null : a[0])),
              'encryptBase64': (a) =>
                  crypto.encryptBase64(argumentBytes(a.isEmpty ? null : a[0])),
              'encryptHex': (a) =>
                  crypto.encryptHex(argumentBytes(a.isEmpty ? null : a[0])),
            },
          );
        },
        'md5Encode': (args) => md5.convert(utf8.encode(_argStr(args))).toString(),
        'md5Encode16': (args) {
          final hex = md5.convert(utf8.encode(_argStr(args))).toString();
          return hex.substring(8, 24);
        },
        // HMAC-SHA256：对齐原版 Hutool `SecureUtil.hmacSha256(key).digestHex(data)`。
        // 哔咔(pica)等签名制站点每请求都要算 signature，属于通用加密原语，
        // 与 md5Encode 同级放这里；密钥/算法等站点知识仍留在书源里。
        // 入参：`hmacSha256Hex(key, data)`，两者都按 UTF-8 原文取字节。
        'hmacSha256Hex': (args) {
          if (args.length < 2) {
            throw JsException('java.hmacSha256Hex 需要 key 和 data 两个参数');
          }
          final key = utf8.encode(_argStr([args[0]]));
          final data = utf8.encode(_argStr([args[1]]));
          return Hmac(sha256, key).convert(data).toString();
        },
        'sha256Hex': (args) =>
            sha256.convert(utf8.encode(_argStr(args))).toString(),
        'hexEncodeToString': (args) {
          final bytes = utf8.encode(_argStr(args));
          return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
        },
        'hexDecodeToByteArray': (args) => _hexDecodeToBytes(_argStr(args)),
        'hexDecodeToString': (args) {
          final bytes = _hexDecodeToBytes(_argStr(args));
          if (bytes == null) return null;
          return utf8.decode(bytes, allowMalformed: true);
        },
        'strToBytes': (args) {
          final s = _argStr(args);
          final enc = args.length > 1 ? jsToString(args[1]).toLowerCase() : 'utf-8';
          if (enc.contains('gbk') || enc.contains('gb2312')) {
            return _latin1Bytes(s);
          }
          return utf8.encode(s);
        },
        'bytesToStr': (args) {
          final list = args.isEmpty ? null : args[0];
          final enc = args.length > 1 ? jsToString(args[1]).toLowerCase() : 'utf-8';
          final bytes = _toBytes(list);
          if (bytes == null) return '';
          if (enc.contains('gbk') || enc.contains('gb2312')) {
            return String.fromCharCodes(bytes);
          }
          return utf8.decode(bytes, allowMalformed: true);
        },
        'timeFormat': (args) {
          final ms = args.isEmpty ? DateTime.now().millisecondsSinceEpoch : jsToNumber(args[0]).toInt();
          final dt = DateTime.fromMillisecondsSinceEpoch(ms);
          return '${dt.year.toString().padLeft(4, '0')}/${_two(dt.month)}/${_two(dt.day)} '
              '${_two(dt.hour)}:${_two(dt.minute)}';
        },
        'timeFormatUTC': (args) {
          final ms = args.isEmpty ? 0 : jsToNumber(args[0]).toInt();
          final format = args.length > 1 ? jsToString(args[1]) : 'yyyy/MM/dd HH:mm';
          final sh = args.length > 2 ? jsToNumber(args[2]).toInt() : 0;
          final dt = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).add(Duration(hours: sh));
          return _formatDateTime(dt, format);
        },
        'encodeURI': (args) {
          final s = _argStr(args);
          final enc = args.length > 1 ? jsToString(args[1]) : 'UTF-8';
          return _urlEncode(s, enc);
        },
        'htmlFormat': (args) => _htmlFormat(_argStr(args)),
        'log': (args) {
          final msg = args.map(jsToString).join(' ');
          onLog?.call(msg);
          return null;
        },
        'toast': (args) {
          toast?.call(args.isEmpty ? null : jsToString(args[0]));
          return null;
        },
        'longToast': (args) {
          longToast?.call(args.isEmpty ? null : jsToString(args[0]));
          return null;
        },
        'put': (args) {
          final key = args.isEmpty ? '' : jsToString(args[0]);
          final value = args.length > 1 ? args[1] : null;
          store[key] = value;
          onPutVariable?.call(key, value);
          return '';
        },
        'get': (args) {
          // Kotlin 里 java.get(url, headers) 是网络请求，java.get(key) 是读变量。
          if (args.length >= 2) {
            if (get == null) {
              throw JsException('java.get(url, headers) 未接入网络层（rules 层需通过 createJavaObject(get:) 注入）');
            }
            // 注入签名统一为 (url, body, headers)；java.get 的第二参是 headers。
            return get(_firstUrl(args), null, args[1]);
          }
          final key = args.isEmpty ? '' : jsToString(args[0]);
          // 内存优先（本次登录表单 / @put 显式值），再回退持久化缓存。
          if (store.containsKey(key)) return store[key];
          return onGetVariable?.call(key);
        },
        'getVariable': (args) {
          final key = args.isEmpty ? '' : jsToString(args[0]);
          if (store.containsKey(key)) return store[key];
          return onGetVariable?.call(key);
        },
        'putVariable': (args) {
          final key = args.isEmpty ? '' : jsToString(args[0]);
          final value = args.length > 1 ? args[1] : null;
          store[key] = value;
          onPutVariable?.call(key, value);
          return null;
        },
        ...?extraMethods,
      },
    );
  }

  final java = host();
  if (withPackages) {
    // 规则层的 bindings 默认只注入 `java`，不少漫画源直接写
    // `java.Packages.java.util.Arrays.copyOfRange`（因为 java 已被 legado 改成
    // 扩展对象，原版 Rhino 里需用 Packages.java.*）。两条路径都给到。
    java.props['Packages'] = createPackagesHost();
  }
  return java;
}

/// 独立的 `Packages` 全局绑定（规则层按需加入 bindings）。
Object? createPackagesHost() {
  final arrays = JsHostObject(
    label: 'Arrays',
    methods: {
      'copyOfRange': (args) {
        final src = argumentBytes(args.isEmpty ? null : args[0]);
        final from = args.length > 1 ? jsToNumber(args[1]).toInt() : 0;
        final to = args.length > 2 ? jsToNumber(args[2]).toInt() : src.length;
        if (from < 0 || to < from) {
          throw JsException('Arrays.copyOfRange 区间非法: $from..$to');
        }
        return src.sublist(from, to > src.length ? src.length : to);
      },
      'copyOf': (args) {
        final src = argumentBytes(args.isEmpty ? null : args[0]);
        final n = args.length > 1 ? jsToNumber(args[1]).toInt() : src.length;
        return List<int>.generate(n, (i) => i < src.length ? src[i] : 0);
      },
      'toString': (args) => argumentBytes(args.isEmpty ? null : args[0]).join(', '),
    },
  );
  return JsHostObject(
    label: 'Packages',
    props: {
      'java': JsHostObject(
        label: 'java',
        props: {
          'util': JsHostObject(label: 'util', props: {'Arrays': arrays}),
        },
      ),
    },
  );
}

String _argStr(List<Object?> args) => args.isEmpty ? '' : jsToString(args[0]);

String _firstUrl(List<Object?> args) {
  if (args.isEmpty) return '';
  final v = args[0];
  if (v is List) return v.isEmpty ? '' : jsToString(v.first);
  return jsToString(v);
}

String _two(int n) => n.toString().padLeft(2, '0');

String _formatDateTime(DateTime dt, String format) {
  var out = format;
  out = out.replaceAll('yyyy', dt.year.toString().padLeft(4, '0'));
  out = out.replaceAll('MM', _two(dt.month));
  out = out.replaceAll('dd', _two(dt.day));
  out = out.replaceAll('HH', _two(dt.hour));
  out = out.replaceAll('mm', _two(dt.minute));
  out = out.replaceAll('ss', _two(dt.second));
  return out;
}

/// 宽松 base64 解码为原始字节：去空白、URL-safe 字符集归一、补齐 padding。
List<int> _decodeBase64BytesLenient(String s) {
  var t = s.trim().replaceAll(RegExp(r'\s'), '');
  t = t.replaceAll('-', '+').replaceAll('_', '/');
  while (t.length % 4 != 0) {
    t += '=';
  }
  return base64Decode(t);
}

String _decodeBase64Lenient(String s) =>
    utf8.decode(_decodeBase64BytesLenient(s), allowMalformed: true);

List<int>? _hexDecodeToBytes(String hex) {
  var h = hex.trim();
  if (h.length.isOdd) h = '0$h';
  final out = <int>[];
  for (var i = 0; i < h.length; i += 2) {
    final b = int.tryParse(h.substring(i, i + 2), radix: 16);
    if (b == null) return null;
    out.add(b);
  }
  return out;
}

List<int>? _toBytes(Object? v) {
  if (v is List) {
    return v.map((e) => jsToNumber(e).toInt() & 0xFF).toList();
  }
  if (v is String) return utf8.encode(v);
  return null;
}

List<int> _latin1Bytes(String s) => s.codeUnits.map((c) => c & 0xFF).toList();

String _urlEncode(String s, String charset) {
  // URLEncoder 语义：空格变 '+'，其他按 UTF-8 百分号编码。
  final encoded = Uri.encodeComponent(s);
  return encoded.replaceAll('%20', '+');
}

String _htmlFormat(String html) {
  var s = html;
  s = s.replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n');
  s = s.replaceAll(RegExp(r'</p\s*>', caseSensitive: false), '\n');
  s = s.replaceAll(RegExp(r'<script[\s\S]*?</script>', caseSensitive: false), '');
  s = s.replaceAll(RegExp(r'<style[\s\S]*?</style>', caseSensitive: false), '');
  s = s.replaceAll(RegExp(r'<[^>]+>'), '');
  s = s
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&amp;', '&');
  return s.trim();
}
