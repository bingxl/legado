import 'dart:convert';

import '../../domain/import_failure.dart';
import '../../kernel/errors.dart';
import '../../net/net.dart';

export '../../domain/import_failure.dart' show ImportFailure;

/// 一段文本解析后的结果（尚未落库）。
class ParsedImportText {
  const ParsedImportText({
    this.maps = const [],
    this.failures = const [],
    this.skippedUrlLines = 0,
  });

  /// 解析出的源对象列表（单条是对象、数组、包装对象、逐行 URL 都归一到这里）。
  final List<Map<String, Object?>> maps;

  /// 解析阶段的失败记录（JSON 坏了、数组项不是对象、非 URL 行等）。
  final List<ImportFailure> failures;

  /// 逐行输入里被识别为 http(s) 地址、留给「订阅」处理的 URL 行数。
  final int skippedUrlLines;
}

/// 书源与视频源共用的导入文本解析器。
///
/// 只做「文本 → 源对象列表」这一段，不含任何 kind 专属逻辑：
/// 落库、去重、overwrite 策略由各自的 service 负责。共用这一段是为了让视频源
/// 与书源拥有同一套容错能力：BOM / 行注释 / 尾逗号 / 包装键 / 逐条失败不拖垮整批。
class SourceTextParser {
  SourceTextParser._();

  /// 书源的包装键：`{"sources":[...]}` 与 Legado 备份文件 `{"bookSource":[...]}`。
  static const List<String> bookWrapperKeys = ['bookSource', 'sources'];

  /// 视频源的包装键：`{"videoSources":[...]}` 与通用 `{"sources":[...]}`。
  static const List<String> videoWrapperKeys = ['videoSources', 'sources'];

  /// 解析一段文本。
  ///
  /// 形态识别顺序：
  /// 1. 首个非空白字符是 `{` / `[` → 按宽松 JSON 解析；
  /// 2. 否则按「逐行」处理：`//`、`#` 开头是注释，http(s) 行计入
  ///    [ParsedImportText.skippedUrlLines]，其余行记为失败（原版导入行为）。
  static ParsedImportText parseOne(
    String text, {
    String label = '',
    List<String> wrapperKeys = const ['sources'],
  }) {
    final local = <ImportFailure>[];
    final out = <Map<String, Object?>>[];
    final trimmed = stripBomAndLeadingComments(text).trim();
    var skipped = 0;

    if (trimmed.isEmpty) {
      local.add(const ImportFailure(reason: '输入为空'));
    } else {
      final first = trimmed.codeUnitAt(0);
      if (first == 0x7B /* { */ || first == 0x5B /* [ */) {
        Object? decoded;
        try {
          decoded = jsonDecode(lenientJson(trimmed));
        } on FormatException catch (e) {
          local.add(ImportFailure(reason: 'JSON 解析失败: ${e.message}'));
        }
        if (decoded != null) _collect(decoded, out, local, wrapperKeys);
      } else {
        skipped = _collectFromLines(trimmed, local);
      }
    }

    final failures = <ImportFailure>[
      for (final failure in local)
        label.isEmpty || failure.name.isNotEmpty
            ? failure
            : ImportFailure(
                name: label,
                url: failure.url,
                reason: failure.reason,
              ),
    ];
    return ParsedImportText(
      maps: out,
      failures: failures,
      skippedUrlLines: skipped,
    );
  }

  /// 解析多段文本（多文件导入），每段独立解析、结果合并。
  ///
  /// [labels] 与 [texts] 同序；未给标签且多段时按「第 N 个文件」兜底。
  static ParsedImportText parseMany(
    List<String> texts, {
    List<String> labels = const [],
    List<String> wrapperKeys = const ['sources'],
  }) {
    final maps = <Map<String, Object?>>[];
    final failures = <ImportFailure>[];
    var skipped = 0;
    for (var i = 0; i < texts.length; i++) {
      final raw = i < labels.length ? labels[i].trim() : '';
      final label = raw.isEmpty && texts.length > 1 ? '第 ${i + 1} 个文件' : raw;
      final parsed = parseOne(texts[i], label: label, wrapperKeys: wrapperKeys);
      maps.addAll(parsed.maps);
      failures.addAll(parsed.failures);
      skipped += parsed.skippedUrlLines;
    }
    return ParsedImportText(
      maps: maps,
      failures: failures,
      skippedUrlLines: skipped,
    );
  }

  static void _collect(
    Object? decoded,
    List<Map<String, Object?>> out,
    List<ImportFailure> failures,
    List<String> wrapperKeys,
  ) {
    if (decoded is List) {
      _appendList(decoded, out, failures, '第 %d 项不是对象');
      return;
    }
    if (decoded is Map) {
      final map = decoded.cast<String, Object?>();
      // 包装对象：只取第一个命中的包装键，其余键（备份文件里的其它内容）忽略。
      for (final key in wrapperKeys) {
        final wrapped = map[key];
        if (wrapped is List) {
          _appendList(wrapped, out, failures, '$key 第 %d 项不是对象');
          return;
        }
      }
      out.add(map);
      return;
    }
    failures.add(const ImportFailure(reason: '顶层不是对象或数组'));
  }

  static void _appendList(
    List<dynamic> list,
    List<Map<String, Object?>> out,
    List<ImportFailure> failures,
    String reasonPattern,
  ) {
    for (var i = 0; i < list.length; i++) {
      final item = list[i];
      if (item is Map) {
        out.add(item.cast<String, Object?>());
      } else {
        failures.add(ImportFailure(
          reason: reasonPattern.replaceFirst('%d', '${i + 1}'),
        ));
      }
    }
  }

  static int _collectFromLines(String text, List<ImportFailure> failures) {
    var skipped = 0;
    final lines = text.split(RegExp(r'\r?\n'));
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty) continue;
      if (line.startsWith('//') || line.startsWith('#')) continue;
      if (looksLikeUrl(line)) {
        skipped++;
        continue;
      }
      failures.add(ImportFailure(
        url: line,
        reason: '第 ${i + 1} 行不是合法书源或 URL',
      ));
    }
    return skipped;
  }

  static bool looksLikeUrl(String line) {
    final lower = line.toLowerCase();
    return lower.startsWith('http://') || lower.startsWith('https://');
  }
}

/// 从 HTTP(S) 地址拉取源文本（`Source.ImportFromURL` / `SourceAdmin.ImportFromUrl` 共用）。
///
/// 校验协议、响应成功与正文大小上限；失败统一抛 [LegadoException]。
Future<String> fetchSourceTextFromUrl(
  NetClient net,
  String rawUrl, {
  int maxBytes = 8 * 1024 * 1024,
}) async {
  final url = rawUrl.trim();
  if (!SourceTextParser.looksLikeUrl(url)) {
    throw LegadoException(ErrorCode.invalid, '非法订阅地址: $rawUrl');
  }
  final response = await net.get(Uri.parse(url));
  if (!response.isSuccess) {
    throw LegadoException(
      ErrorCode.netTimeout,
      '拉取书源失败: HTTP ${response.statusCode}',
    );
  }
  final text = response.text();
  if (text.length > maxBytes) {
    throw LegadoException(
      ErrorCode.invalid,
      '源文件过大（超过 ${maxBytes ~/ (1024 * 1024)} MB）',
    );
  }
  return text;
}

/// 去掉 BOM 与文件开头的整行注释（`//` / `#`）。
String stripBomAndLeadingComments(String input) {
  var text = input;
  if (text.startsWith('\uFEFF')) {
    text = text.substring(1);
  }
  while (true) {
    final left = text.trimLeft();
    if (!left.startsWith('//') && !left.startsWith('#')) {
      return left;
    }
    final newline = left.indexOf('\n');
    if (newline < 0) return '';
    text = left.substring(newline + 1);
  }
}

/// 宽松 JSON 预处理。
///
/// 真实源文件里确实存在三类脏数据：
/// - UTF-8 BOM
/// - 尾部多余逗号 `,}` / `,]`
/// - `//` 行注释
///
/// 逐字符扫描而不是正则：必须先知道「当前是否在字符串里」，
/// 否则 `https://...` 里的 `//` 会被当成注释，整份文件直接解析失败。
String lenientJson(String input) {
  var text = input;
  if (text.isNotEmpty && text.codeUnitAt(0) == 0xFEFF) {
    text = text.substring(1);
  }

  final buffer = StringBuffer();
  var inString = false;
  var escaped = false;
  var i = 0;
  while (i < text.length) {
    final ch = text[i];

    if (inString) {
      buffer.write(ch);
      if (escaped) {
        escaped = false;
      } else if (ch == r'\') {
        escaped = true;
      } else if (ch == '"') {
        inString = false;
      }
      i++;
      continue;
    }

    if (ch == '"') {
      inString = true;
      buffer.write(ch);
      i++;
      continue;
    }

    if (ch == '/' && i + 1 < text.length && text[i + 1] == '/') {
      while (i < text.length && text[i] != '\n') {
        i++;
      }
      continue;
    }

    if (ch == ',') {
      var j = i + 1;
      while (j < text.length && _isJsonSpace(text[j])) {
        j++;
      }
      if (j < text.length && (text[j] == ']' || text[j] == '}')) {
        i++; // 丢掉尾部逗号
        continue;
      }
    }

    buffer.write(ch);
    i++;
  }
  return buffer.toString();
}

bool _isJsonSpace(String ch) =>
    ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n';
