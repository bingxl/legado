import 'dart:convert';
import 'dart:io' show gzip;

part 'chinese_dict_data.dart';

/// 繁简中文互转（与上游 legado 的 `java.t2s` / `java.s2t` 使用同一份字表）。
///
/// 字表内置在 `chinese_dict_data.dart` 中（quick-transfer-core 的 `tc/t2s.txt`、
/// `tc/s2t.txt`，gzip+base64 压缩），首次调用时同步解压并建索引，之后常驻。
/// 匹配规则对齐原版 `BasicDictionary`：
/// - 以「最长前缀」为优先（词组优先于单字，如 `軟體動物` 不会先命中 `軟體`）；
/// - 单字与词组混排在同一张表里，未命中的字符原样保留；
/// - 繁→简额外应用上游 `ChineseUtils.fixT2sDict` 的排除词（命中原样保留）。
class ChineseConverter {
  ChineseConverter._();

  static _ChineseDictionary? _t2s;
  static _ChineseDictionary? _s2t;

  /// 繁转简（Traditional → Simplified）。
  static String t2s(String text) {
    if (text.isEmpty) return text;
    return (_t2s ??= _load(
      chineseT2sGzipBase64,
      exclude: chineseT2sExcludeWords,
    )).convert(text);
  }

  /// 简转繁（Simplified → Traditional）。
  static String s2t(String text) {
    if (text.isEmpty) return text;
    return (_s2t ??= _load(chineseS2tGzipBase64)).convert(text);
  }

  /// 供 JS 宿主等按方向调用的统一入口。
  static String convert(String text, {required bool toSimplified}) =>
      toSimplified ? t2s(text) : s2t(text);

  /// 预热两份字表（可选）。
  ///
  /// 首次 `t2s`/`s2t` 会同步解压并解析字表（约 1.1MB 原文）；App 若在启动后
  /// 有低优先级时机，可以先调一次，避免第一条规则命中时卡在主线程。
  static void preload() {
    _t2s ??= _load(chineseT2sGzipBase64, exclude: chineseT2sExcludeWords);
    _s2t ??= _load(chineseS2tGzipBase64);
  }

  static _ChineseDictionary _load(
    String gzipBase64, {
    List<String> exclude = const [],
  }) {
    final text = utf8.decode(gzip.decode(base64Decode(gzipBase64)));
    final entries = <String, String>{};
    for (final line in const LineSplitter().convert(text)) {
      if (line.isEmpty || line.startsWith('#')) continue;
      final eq = line.indexOf('=');
      if (eq <= 0) continue;
      entries[line.substring(0, eq)] = line.substring(eq + 1);
    }
    // 排除词：单字从字表摘掉；词组写入「原样映射」，最长匹配命中后整词不改。
    for (final word in exclude) {
      if (word.isEmpty) continue;
      if (word.runes.length == 1) {
        entries.remove(word);
      } else {
        entries[word] = word;
      }
    }
    return _ChineseDictionary(entries);
  }
}

/// 繁转简的顶层快捷函数，语义同 [ChineseConverter.t2s]。
String t2s(String text) => ChineseConverter.t2s(text);

/// 简转繁的顶层快捷函数，语义同 [ChineseConverter.s2t]。
String s2t(String text) => ChineseConverter.s2t(text);

/// 繁→简排除词：命中后整词原样保留（对齐上游 `ChineseUtils.fixT2sDict`）。
const List<String> chineseT2sExcludeWords = <String>[
  '槃',
  '划槳',
  '列根',
  '雪梨',
  '雪糕',
  '多士',
  '起司',
  '芝士',
  '沙芬',
  '母音',
  '华乐',
  '民乐',
  '晶元',
  '晶片',
  '映像',
  '明覆',
  '明瞭',
  '新力',
  '新喻',
  '零錢',
  '零钱',
  '離線',
  '碟片',
  '模組',
  '桌球',
  '案頭',
  '機車',
  '電漿',
  '鳳梨',
  '魔戒',
  '載入',
  '菲林',
  '整合',
  '變數',
  '解碼',
  '散钱',
  '插水',
  '房屋',
  '房价',
  '快取',
  '德士',
  '建立',
  '常式',
  '席丹',
  '布殊',
  '布希',
  '巴哈',
  '巨集',
  '夜学',
  '向量',
  '半形',
  '加彭',
  '列印',
  '函式',
  '全形',
  '光碟',
  '介面',
  '乳酪',
  '沈船',
  '永珍',
  '演化',
  '牛油',
  '相容',
  '磁碟',
  '菲林',
  '規則',
  '酵素',
  '雷根',
  '饭盒',
  '路易斯',
  '非同步',
  '出租车',
  '周杰倫',
  '马铃薯',
  '馬鈴薯',
  '機械人',
  '電單車',
  '電扶梯',
  '音效卡',
  '飆車族',
  '點陣圖',
  '個入球',
  '顆進球',
  '沃尓沃',
  '晶片集',
  '斯瓦巴',
  '斜角巷',
  '战列舰',
  '快速面',
  '希特拉',
  '太空梭',
  '吐瓦魯',
  '吉布堤',
  '吉布地',
  '史太林',
  '南冰洋',
  '区域网',
  '波札那',
  '解析度',
  '酷洛米',
  '金夏沙',
  '魔獸紀元',
  '高空彈跳',
  '铁达尼号',
  '太空战士',
  '埃及妖后',
  '吉里巴斯',
  '附加元件',
  '魔鬼終結者',
  '純文字檔案',
  '奇幻魔法Melody',
  '列支敦斯登',
];

class _ChineseDictionary {
  _ChineseDictionary(Map<String, String> entries) {
    final buckets = <int, List<_Entry>>{};
    for (final e in entries.entries) {
      final key = e.key;
      if (key.isEmpty) continue;
      (buckets[key.codeUnitAt(0)] ??= <_Entry>[]).add(_Entry(key, e.value));
    }
    // 同一首字符的候选按长度降序，命中第一个即可（最长前缀）。
    for (final list in buckets.values) {
      list.sort((a, b) => b.key.length.compareTo(a.key.length));
    }
    _buckets = buckets;
    _scratch = StringBuffer();
  }

  late final Map<int, List<_Entry>> _buckets;
  late final StringBuffer _scratch;

  String convert(String text) {
    // 纯 Dart 侧一次转换通常只有标题/短句；字符串拼接交给 StringBuffer，
    // 扫描按 UTF-16 code unit 走，未命中的代理对按完整 rune 写出。
    final out = _scratch..clear();
    var i = 0;
    final len = text.length;
    while (i < len) {
      final candidates = _buckets[text.codeUnitAt(i)];
      if (candidates != null) {
        _Entry? hit;
        for (final entry in candidates) {
          if (text.startsWith(entry.key, i)) {
            hit = entry;
            break;
          }
        }
        if (hit != null) {
          out.write(hit.value);
          i += hit.key.length;
          continue;
        }
      }
      // 未命中的字符原样写出；代理对按完整码点写出，避免拆成半个代理。
      final unit = text.codeUnitAt(i);
      if (unit >= 0xD800 && unit <= 0xDBFF && i + 1 < len) {
        final low = text.codeUnitAt(i + 1);
        if (low >= 0xDC00 && low <= 0xDFFF) {
          out.writeCharCode(0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00));
          i += 2;
          continue;
        }
      }
      out.writeCharCode(unit);
      i += 1;
    }
    return out.toString();
  }
}

class _Entry {
  const _Entry(this.key, this.value);

  final String key;
  final String value;
}
