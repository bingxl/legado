/// 一次视频源抓取步骤的**原始请求与原始响应**（`Video.Debug.Run` 用）。
///
/// 与书源 `SourceDebugCapture` 同语义：`body` 是未经规则处理的响应原文
/// （`loginCheckJs` 之后、`AnalyzeRule` 之前），排查「规则没命中」还是
/// 「登录/接口失败」时看的就是它。为了让调试结果不至于太大，[toJson]
/// 默认只输出前 [maxBodyChars] 个字符并标记 `truncated`；agent 二进制调试
/// 时把 `maxBodyChars` 置 null 即可拿到完整原文。
class VideoDebugCapture {
  const VideoDebugCapture({
    required this.sourceUrl,
    required this.stage,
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
    this.maxBodyChars = 8192,
  });

  /// 产生这次响应的视频源（并发抓取时按它过滤，避免混入别的源）。
  final String sourceUrl;

  /// `search` / `explore` / `detail` / `detailInit` / `play`。
  final String stage;

  /// 给人看的阶段名，如「搜索页」「详情页」「取流页」。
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

  /// 调试输出里正文最多保留的字符数；null 表示不截断。
  final int? maxBodyChars;

  String get _outBody => maxBodyChars == null || body.length <= maxBodyChars!
      ? body
      : body.substring(0, maxBodyChars!);

  Map<String, Object?> toJson() => <String, Object?>{
        'stage': stage,
        'label': label,
        'url': url,
        'statusCode': statusCode,
        'length': body.length,
        'truncated': maxBodyChars != null && body.length > maxBodyChars!,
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
        'body': _outBody,
      };
}
