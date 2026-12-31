/// 一次抓取步骤的**原始请求与原始响应**（书源调试用）。
///
/// 原版 `Debug.log(..., isHtml = true, state = 10/20/30/40)` 把每一步的
/// 响应体交给 `BookSourceDebugModel`，调试页菜单再逐项展示。这里保留同样的
/// 语义：`step` 就是那四个 state 的字符串形态，`body` 是**未经任何规则处理**
/// 的响应原文（`loginCheckJs` 之后、`AnalyzeRule` 之前），
/// 排查「规则为什么没命中」时看的就是它。
///
/// 额外的 `request` / `response` 段记录**实际发出的请求**（方法、最终地址、
/// 合并后的请求头与请求体）与响应头，使 agent 仅凭调试输出即可复现该次请求。
class SourceDebugCapture {
  const SourceDebugCapture({
    required this.sourceUrl,
    required this.step,
    required this.label,
    required this.url,
    required this.statusCode,
    required this.body,
    required this.elapsedMs,
    this.requestMethod = 'GET',
    this.requestUrl = '',
    this.requestHeaders = const {},
    this.requestBody = '',
    this.responseHeaders = const {},
    this.maxBodyChars,
  });

  /// 产生这次响应的书源（并发抓取时用来过滤，避免混入别的源）。
  final String sourceUrl;

  /// `search` / `explore` / `info` / `toc` / `content`。
  final String step;

  /// 给人看的阶段名，如「搜索页」「目录页（第 2 页）」。
  final String label;

  /// 实际请求地址（重定向后）。
  final String url;

  final int statusCode;

  /// 原始响应正文。
  final String body;

  /// 本次请求耗时（毫秒）。
  final int elapsedMs;

  /// 实际发出的 HTTP 方法。
  final String requestMethod;

  /// 实际发出的请求地址（重定向后的最终地址）。
  final String requestUrl;

  /// 实际发出的请求头（含默认头、书源头、Cookie）。
  final Map<String, String> requestHeaders;

  /// 实际发出的请求体（按 UTF-8 解码，宽松容错）。
  final String requestBody;

  /// 原始响应头，key 小写，value 保留多值。
  final Map<String, List<String>> responseHeaders;

  /// 非 null 时 toJson 的正文截到该长度；默认 null 表示完整输出。
  final int? maxBodyChars;

  String get _outBody => maxBodyChars == null || body.length <= maxBodyChars!
      ? body
      : body.substring(0, maxBodyChars!);

  Map<String, Object?> toJson() => <String, Object?>{
        'step': step,
        'label': label,
        'url': url,
        'statusCode': statusCode,
        'length': body.length,
        'elapsedMs': elapsedMs,
        'request': <String, Object?>{
          'method': requestMethod,
          'url': requestUrl.isEmpty ? url : requestUrl,
          'headers': requestHeaders,
          'body': requestBody,
        },
        'response': <String, Object?>{
          'statusCode': statusCode,
          'headers': responseHeaders,
          'length': body.length,
          'truncated': maxBodyChars != null && body.length > maxBodyChars!,
          'body': _outBody,
        },
        // 兼容旧字段：UI 调试页按 `body` 读取原文。
        'body': _outBody,
      };
}
