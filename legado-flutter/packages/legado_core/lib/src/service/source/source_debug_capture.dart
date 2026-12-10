/// 一次抓取步骤的**原始响应**（书源调试用）。
///
/// 原版 `Debug.log(..., isHtml = true, state = 10/20/30/40)` 把每一步的
/// 响应体交给 `BookSourceDebugModel`，调试页菜单再逐项展示。这里保留同样的
/// 语义：`step` 就是那四个 state 的字符串形态，`body` 是**未经任何规则处理**
/// 的响应原文（`loginCheckJs` 之后、`AnalyzeRule` 之前），
/// 排查「规则为什么没命中」时看的就是它。
class SourceDebugCapture {
  const SourceDebugCapture({
    required this.sourceUrl,
    required this.step,
    required this.label,
    required this.url,
    required this.statusCode,
    required this.body,
    required this.elapsedMs,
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

  Map<String, Object?> toJson() => <String, Object?>{
        'step': step,
        'label': label,
        'url': url,
        'statusCode': statusCode,
        'length': body.length,
        'elapsedMs': elapsedMs,
        'body': body,
      };
}
