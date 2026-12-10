import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 调试原始内容查看页。
///
/// 对应原版调试菜单里的 `menu_search_src` / `menu_book_src` / `menu_toc_src` /
/// `menu_content_src`（`TextDialog("html", src)`）：展示某一步抓到的**响应原文**，
/// 不做任何规则处理，用来回答「规则为什么没命中」。
///
/// 响应动辄几百 KB，`SelectableText` 一次排版整段会明显卡顿，所以超过
/// [maxChars] 只渲染前一段并提示；「复制」仍然复制完整内容。
class SourceDebugRawPage extends StatelessWidget {
  const SourceDebugRawPage({
    super.key,
    required this.title,
    required this.body,
    this.url = '',
    this.statusCode = 0,
    this.elapsedMs,
    this.maxChars = 120000,
  });

  final String title;
  final String body;
  final String url;
  final int statusCode;
  final int? elapsedMs;

  /// 单次渲染上限（字符数）。
  final int maxChars;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final truncated = body.length > maxChars;
    final shown = truncated ? body.substring(0, maxChars) : body;

    return Scaffold(
      appBar: AppBar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: '复制全部',
            icon: const Icon(Icons.copy_all_outlined),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: body));
              if (!context.mounted) return;
              ScaffoldMessenger.of(context)
                ..clearSnackBars()
                ..showSnackBar(const SnackBar(content: Text('已复制完整内容')));
            },
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: scheme.surfaceContainerHighest,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  children: [
                    _meta('HTTP', '$statusCode'),
                    _meta('大小', '${body.length} 字'),
                    if (elapsedMs != null) _meta('耗时', '${elapsedMs}ms'),
                  ],
                ),
                if (url.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: SelectableText(
                      url,
                      style: TextStyle(fontSize: 11, color: scheme.outline),
                    ),
                  ),
              ],
            ),
          ),
          if (truncated)
            Container(
              color: scheme.errorContainer.withValues(alpha: 0.4),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Text(
                '内容较长，仅显示前 $maxChars 字；「复制全部」可拿到完整内容。',
                style: TextStyle(fontSize: 11, color: scheme.onErrorContainer),
              ),
            ),
          Expanded(
            child: Scrollbar(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: SelectableText(
                  shown,
                  style: const TextStyle(
                    fontSize: 12,
                    fontFamily: 'monospace',
                    height: 1.45,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _meta(String label, String value) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('$label ', style: const TextStyle(fontSize: 11)),
        Text(
          value,
          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}
