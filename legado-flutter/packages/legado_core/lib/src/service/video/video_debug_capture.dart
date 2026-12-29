/// 一次视频源抓取步骤的原始响应（`Video.Debug.Run` 用）。
///
/// 与书源 `SourceDebugCapture` 同语义：`body` 是未经规则处理的响应原文
/// （`loginCheckJs` 之后、`AnalyzeRule` 之前），排查「规则没命中」还是
/// 「登录/接口失败」时看的就是它。为了让调试结果不至于太大，[toJson]
/// 只输出前 [maxBodyChars] 个字符并标记 `truncated`。
class VideoDebugCapture {
  const VideoDebugCapture({
    required this.sourceUrl,
    required this.stage,
    required this.label,
    required this.url,
    required this.statusCode,
    required this.body,
    required this.elapsedMs,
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

  /// 调试输出里正文最多保留的字符数。
  static const int maxBodyChars = 8192;

  Map<String, Object?> toJson() => <String, Object?>{
        'stage': stage,
        'label': label,
        'url': url,
        'statusCode': statusCode,
        'length': body.length,
        'truncated': body.length > maxBodyChars,
        'elapsedMs': elapsedMs,
        'body': body.length > maxBodyChars
            ? body.substring(0, maxBodyChars)
            : body,
      };
}
