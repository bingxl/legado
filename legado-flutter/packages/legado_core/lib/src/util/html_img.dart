/// 正文 `<img>` 标签扫描（对齐原版 `AppPattern.imgPattern` 的宽松语义）。
///
/// 为什么不能直接用属性正则（`src="([^"]*)"`）：
/// 原版 legado 支持图片地址尾部带请求头选项
/// `<img src="URL,{"headers":{...}}">`（见 `ruleHelp.md`「图片链接支持修改 headers」），
/// 值里含**裸双引号**。属性正则会在第一个 `"` 处停下，把 `URL,{` 当成地址，
/// 后面的 `"headers":…` 变成垃圾属性，甚至把紧接着的 `<img>` 一起吞掉
/// （症状是「图片少几张」「正文末尾内容缺失」）。
///
/// 原版为此写了两条专用正则：
/// - `AppPattern.imgPattern = "<img[^>]*src=['\"]([^'\"]*(?:['\"][^>]+\\})?)['\"][^>]*>"`
/// - `HtmlFormatter.formatImagePattern` 的 `src` 带参数分支（只允许一层嵌套）
///
/// 这里改用「引号 + 花括号配平」扫描，效果与原版一致且多支持一层嵌套：
/// 只有花括号配平到 0 之后遇到的同种引号才算属性收尾，JSON 内部的引号全部
/// 被当作值的一部分。同时保留 `data-src` / `specialdata-src` 的懒加载兼容。
library;

/// 一次 `<img>` 命中。
class ImgTagHit {
  const ImgTagHit({
    required this.start,
    required this.end,
    required this.tag,
    required this.attrName,
    required this.src,
  });

  /// 标签起点（`<img` 的 `<`）。
  final int start;

  /// 标签终点（`>` 之后）。
  final int end;

  /// 整段标签原文（[start]..[end]）。
  final String tag;

  /// 命中的属性名（小写）：`src` / `data-src` / `specialdata-src`。
  final String attrName;

  /// 属性原值。可能带 `,{"headers":{...}}` 选项，也可能是 HTML 实体形式
  /// （`&quot;`）—— 两者都由调用方决定后续处理（绝对化 / 还原实体）。
  final String src;
}

const int _lt = 0x3C;
const int _gt = 0x3E;
const int _quote = 0x22;
const int _apos = 0x27;
const int _lbrace = 0x7B;
const int _rbrace = 0x7D;

final RegExp _imgStart = RegExp(r'<img\b', caseSensitive: false);

/// 属性名必须独占一个词：前面是空白或引号，避免把 `data-src` 里的 `src` 误配。
final RegExp _srcAttr = RegExp(
  '''(?:^|[\\s"'])(src|data-src|specialdata-src)\\s*=\\s*''',
  caseSensitive: false,
);

/// 扫描 HTML 片段里的全部 `<img>`。按原文顺序返回，未命中的标签不出现。
List<ImgTagHit> scanImgTags(String html) {
  if (html.isEmpty) return const <ImgTagHit>[];
  // 先做一次廉价预判，避免对大段无图正文反复跑正则。
  if (html.toLowerCase().indexOf('<img') < 0) return const <ImgTagHit>[];

  final hits = <ImgTagHit>[];
  for (final m in _imgStart.allMatches(html)) {
    final start = m.start;
    // 与原版 `[^>]*>` 同语义：标签到第一个 `>` 为止。
    final close = html.indexOf('>', m.end);
    final end = close < 0 ? html.length : close + 1;
    final tag = html.substring(start, end);
    final attr = _findSrc(tag);
    if (attr == null) continue;
    if (attr.value.trim().isEmpty) continue;
    hits.add(
      ImgTagHit(
        start: start,
        end: end,
        tag: tag,
        attrName: attr.name,
        src: attr.value,
      ),
    );
  }
  return hits;
}

/// 按 [scanImgTags] 的结果重写标签：每个命中交给 [build] 生成替换文本。
///
/// [build] 返回空串表示整段删除该标签。
String rewriteImgTags(
  String html,
  List<ImgTagHit> hits,
  String Function(ImgTagHit hit) build,
) {
  if (hits.isEmpty) return html;
  final buf = StringBuffer();
  var pos = 0;
  for (final hit in hits) {
    if (hit.start > pos) buf.write(html.substring(pos, hit.start));
    buf.write(build(hit));
    pos = hit.end;
  }
  if (pos < html.length) buf.write(html.substring(pos));
  return buf.toString();
}

({String name, String value})? _findSrc(String tag) {
  for (final m in _srcAttr.allMatches(tag)) {
    final name = (m.group(1) ?? '').toLowerCase();
    final value = _readValue(tag, m.end);
    if (value == null) continue;
    if (value.trim().isEmpty) continue;
    return (name: name, value: value);
  }
  return null;
}

/// 从 [at] 处读一个属性值。
///
/// 带引号时按「花括号配平 + 同种引号收尾」扫描，这样
/// `"URL,{"headers":{"Referer":"https://x/"}}"` 不会在第一个内层引号断掉。
/// 无引号时读到空白或 `>` 为止（原版不支持，但书源里确实有这种写法）。
String? _readValue(String s, int at) {
  if (at >= s.length) return null;
  final lead = s.codeUnitAt(at);
  if (lead != _quote && lead != _apos) {
    var i = at;
    while (i < s.length) {
      final c = s.codeUnitAt(i);
      if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == _gt) break;
      i++;
    }
    return s.substring(at, i);
  }

  var depth = 0;
  var i = at + 1;
  while (i < s.length) {
    final c = s.codeUnitAt(i);
    if (c == _lbrace) {
      depth++;
    } else if (c == _rbrace) {
      if (depth > 0) depth--;
    } else if (c == lead && depth == 0) {
      return s.substring(at + 1, i);
    }
    i++;
  }
  // 引号没闭合（例如 `,{` 之后就被截断）：当作无效值，标签保持原样。
  return null;
}

/// 是否为 `<img>` 标签起点（供需要自行切片的调用方复用）。
bool isImgTagStart(String html, int index) {
  if (index < 0 || index >= html.length) return false;
  if (html.codeUnitAt(index) != _lt) return false;
  if (index + 4 > html.length) return false;
  return html.substring(index, index + 4).toLowerCase() == '<img';
}
