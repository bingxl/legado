import 'dart:convert';
import 'dart:typed_data';

import '../../domain/book_source.dart';
import '../../rules/source_rules.dart';

/// 图片二次处理计划。
///
/// 对齐原版 `ImageUtils.decode`：书源的 `ruleContent.imageDecode`（正文/漫画图）
/// 与 `coverDecodeJs`（封面）是一段 JS，输入图片原始字节、输出处理后的字节。
/// 差别在于本实现把「返回字节」拆成两种计划：
///
/// - [ImageBytesDecode]：真正的字节解密（AES、XOR 等），在下载落盘前执行；
/// - [ImageTransform]：JS 只声明**像素级变换**（如分带倒序还原），像素操作
///   必须由宿主用 `dart:ui` 完成 —— 内核禁止依赖 Flutter，QuickJS 也没有图像库。
///
/// 判定完全由 JS 返回值决定（见 [ImageDecodeContracts.outcomeOf]）：
/// 返回数字数组 = 字节；返回含 `op` 的 JSON 字符串 = 变换声明。
sealed class ImageDecodePlan {
  const ImageDecodePlan();
}

/// 字节级解密：`rule` 是书源里的 JS 原文，由 service 层在规则上下文中执行。
final class ImageBytesDecode extends ImageDecodePlan {
  const ImageBytesDecode(this.rule);

  final String rule;

  @override
  String toString() => 'ImageBytesDecode(${rule.length} chars)';
}

/// 像素级变换声明。
///
/// `op` 目前只约定 `bandUnshuffle`（横向带倒序还原）；未知 op 会原样透传，
/// 宿主不认识就按原图渲染 —— 不阻断阅读，也方便以后加新算法。
final class ImageTransform extends ImageDecodePlan {
  const ImageTransform(this.op, {this.bands});

  final String op;

  /// 带数，由书源声明。
  ///
  /// `null` 表示书源只写了 `op` 没给参数 —— 宿主无法还原（带数是多少是站点
  /// 私有算法，只有书源知道），按原图渲染。不要在这里按地址猜：那等于把
  /// 某个图床的签名规则写进软件。
  final int? bands;

  Map<String, Object?> toJson() => <String, Object?>{
        'op': op,
        if (bands != null) 'bands': bands,
      };

  @override
  String toString() => 'ImageTransform($op, bands: $bands)';
}

/// 解密执行结果：最终字节 + 需要在显示阶段做的变换。
class ImageDecodeOutcome {
  const ImageDecodeOutcome(this.bytes, {this.transform});

  final Uint8List bytes;
  final ImageTransform? transform;
}

/// `imageDecode` / `coverDecodeJs` 的契约解析（纯计算，好测）。
///
/// 为什么契约解析单独一层：JS 执行要规则上下文（变量、jsLib、cookie），
/// 那属于 service；而「返回值到底表示字节还是变换」是纯字符串/数组判断，
/// 放内核纯函数里可以脱离网络与 QuickJS 单测。
abstract final class ImageDecodeContracts {
  /// 取书源当前生效的解密规则原文；空串按「没有规则」处理（对齐 Kotlin
  /// `isNullOrBlank()` —— 书源里 `""` 常表示用默认值）。
  static String? ruleOf(BookSource source, {bool isCover = false}) {
    if (isCover) return _nonBlank(source.coverDecodeJs);
    final raw = source.ruleContent;
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return _nonBlank(
        ContentRule.fromJson(decoded.cast<String, Object?>()).imageDecode,
      );
    } on FormatException {
      // 坏规则 JSON 当作没有规则：不能因为一个字段拖垮整章图片。
      return null;
    }
  }

  /// 静态变换声明：`imageDecode` 整段就是一个 JSON 对象时不必执行 JS。
  ///
  /// 为什么允许静态写法：像素变换类站点（分带倒序）如果只能靠执行 JS 才知道
  /// 返回什么，`Reader.GetContent` 就得对每张图跑一次脚本（一话上百张），
  /// 而这条规则其实只依赖图片地址。静态声明把 plan 变成 O(1) 可判定，
  /// 与 JS 返回值共用同一份 JSON 契约，不影响原版语义（原版对这段字符串
  /// 执行 JS 会报错并落到「不解密」，行为上是退化为原图）。
  ///
  /// 注意静态写法没法逐图给不同带数：一段 JSON 对全章统一生效。带数随图片
  /// 变化的站点（用文件名 md5 算带数的那类）必须写 `@js:`，在脚本里自己算。
  static ImageTransform? staticTransformOf(String? rule) {
    final text = rule?.trim();
    if (text == null || !text.startsWith('{')) return null;
    return _transformOfJson(text);
  }

  /// 书源当前生效的静态变换声明（含封面分支）。
  static ImageTransform? staticTransformFor(
    BookSource source, {
    bool isCover = false,
  }) =>
      staticTransformOf(ruleOf(source, isCover: isCover));

  /// 解析 JS 返回值。
  ///
  /// [original] 是下载到的原始字节；返回 `null` 表示**解密失败**（对齐原版
  /// `ImageUtils.decode` 的 null 语义，调用方应记日志并保留原图，不要让
  /// 一本书直接变成破图）。
  static ImageDecodeOutcome? outcomeOf(
    Object? value,
    Uint8List original,
  ) {
    if (value == null) return ImageDecodeOutcome(original);
    if (value is String) {
      final text = value.trim();
      // 空串 = 规则判断「这张图不用处理」，与「解密失败」必须区分开：
      // 前者很常见（同章里明文图与密文图混排），后者要记日志。
      if (text.isEmpty) return ImageDecodeOutcome(original);
      final transform = _transformOfJson(text);
      if (transform != null) {
        return ImageDecodeOutcome(original, transform: transform);
      }
      return null;
    }
    final bytes = bytesOf(value);
    if (bytes == null) return null;
    if (bytes.isEmpty) return ImageDecodeOutcome(original);
    return ImageDecodeOutcome(bytes);
  }

  /// 把 JS 的数字数组（或 `Uint8Array` 经桥接后的 Map）转成字节。
  static Uint8List? bytesOf(Object? value) {
    if (value is List) {
      final out = Uint8List(value.length);
      for (var i = 0; i < value.length; i++) {
        final n = value[i];
        if (n is num) {
          out[i] = n.toInt() & 0xff;
        } else if (n is String) {
          final parsed = int.tryParse(n);
          if (parsed == null) return null;
          out[i] = parsed & 0xff;
        } else {
          return null;
        }
      }
      return out;
    }
    // QuickJS 桥把 `new Uint8Array([...])` 带回来是 `{'0':..,'1':..}` 形式的
    // Map（实测），书源里正常写普通数组即可；这里兜一层避免第三方书源踩坑。
    if (value is Map) {
      final entries = value.entries;
      if (entries.isEmpty) return Uint8List(0);
      final indexed = <int, int>{};
      for (final e in entries) {
        final key = int.tryParse('${e.key}');
        final v = e.value;
        if (key == null || v is! num) return null;
        indexed[key] = v.toInt() & 0xff;
      }
      final keys = indexed.keys.toList()..sort();
      final out = Uint8List(keys.length);
      for (var i = 0; i < keys.length; i++) {
        if (keys[i] != i) return null;
        out[i] = indexed[keys[i]]!;
      }
      return out;
    }
    return null;
  }

  /// 解析 `{"op":"bandUnshuffle","bands":13}` 形式的变换声明。
  ///
  /// `bands` 只从书源声明里取，绝不按 `url` 猜测：带数算法是站点私有知识
  /// （例如用文件名 md5 末两位取模），写在这里就等于给某一个图床开后门。
  static ImageTransform? _transformOfJson(String text) {
    if (!text.startsWith('{')) return null;
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      return null;
    }
    if (decoded is! Map) return null;
    final op = decoded['op'];
    if (op is! String || op.trim().isEmpty) return null;
    final rawBands = decoded['bands'];
    final bands = rawBands is num
        ? rawBands.toInt()
        : int.tryParse('${rawBands ?? ''}'.trim());
    return ImageTransform(op.trim(), bands: bands);
  }

  static String? _nonBlank(String? raw) {
    final text = raw?.trim();
    return text == null || text.isEmpty ? null : text;
  }
}
