import 'package:flutter/material.dart';

import '../../../core/bridge/api.dart';
import '../../../core/bridge/legado_client.dart';
import '../../tools/tools_api.dart';

/// 目录行的两种呈现：阅读器目录带序号与固定行高；详情页目录更紧凑，卷名单独成行。
enum ChapterRowStyle { reader, detail }

/// 进入目录时拉一次已缓存章节索引快照。
///
/// 对齐原版 `ChapterListAdapter.cacheFileNames`：未缓存的章节显示云朵图标。
/// 查询失败（core 暂不可用 / 书不在库）不阻断目录，回落成「全部未缓存」。
Future<Set<int>> loadCachedChapterIndexes(int bookId) async {
  try {
    final rows = await ToolsApi.cacheChapters(bookId);
    return <int>{for (final row in rows) (row['index'] as num?)?.toInt() ?? -1}
      ..remove(-1);
  } on Object {
    return <int>{};
  }
}

/// 当前阅读章序号。详情页目录用它补「当前章」标识，对齐阅读器目录。
/// 没有进度 / core 暂不可用时返回 null，不阻断目录。
Future<int?> loadCurrentChapterIndex(int bookId) async {
  try {
    final data = await LegadoClient.instance.call(Api.readerGetProgress, [
      bookId,
    ]);
    if (data is Map) return (data['chapterIndex'] as num?)?.toInt();
  } on Object {
    // 新书没有进度、或 core 尚未就绪。
  }
  return null;
}

/// bookUrl 是本地文件路径（以 / 或盘符开头）时整本书视为已缓存。
bool isLocalBookUrl(String url) =>
    url.startsWith('/') || RegExp(r'^[A-Za-z]:[\\/]').hasMatch(url);

/// 章节目录行：阅读器目录与书籍详情页目录共用。
///
/// 重合逻辑（标题省略、付费/VIP 标记、云朵/勾选缓存标识、卷处理）只此一份，
/// 差异通过 [style] 注入：阅读器带序号与 48 固定行高，详情页更紧凑且卷名
/// 单独成行。缓存标识语义对齐原版 `ChapterListAdapter.upHasCache`：
/// 当前章显示勾选、未缓存显示云朵、已缓存隐藏图标；本地书与卷名视为已缓存。
class ChapterRow extends StatelessWidget {
  const ChapterRow({
    super.key,
    required this.chapter,
    required this.index,
    required this.onTap,
    this.current = false,
    this.cachedIndexes = const <int>{},
    this.isLocalBook = false,
    this.style = ChapterRowStyle.reader,
  });

  final Map<String, dynamic> chapter;
  final int index;
  final VoidCallback? onTap;
  final bool current;
  final Set<int> cachedIndexes;
  final bool isLocalBook;
  final ChapterRowStyle style;

  bool get _isVolume => chapter['isVolume'] == true;

  bool get _cached {
    if (isLocalBook || _isVolume) return true;
    return cachedIndexes.contains(index);
  }

  List<Widget> _markers(ColorScheme scheme) {
    final markers = <Widget>[];
    final isPay = chapter['isPay'] == true;
    final isVip = chapter['isVip'] == true;
    final iconSize = style == ChapterRowStyle.reader ? 14.0 : 13.0;

    if (isPay) {
      markers.add(
        Padding(
          padding: const EdgeInsets.only(left: 6),
          child: Tooltip(
            message: '付费章节',
            child: Icon(
              Icons.shopping_cart_outlined,
              size: iconSize,
              color: scheme.error,
            ),
          ),
        ),
      );
    } else if (isVip) {
      markers.add(
        Padding(
          padding: const EdgeInsets.only(left: 6),
          child: Tooltip(
            message: 'VIP 章节',
            child: Icon(
              Icons.lock_outline,
              size: iconSize,
              color: scheme.outline,
            ),
          ),
        ),
      );
    }

    // 原版 upHasCache：当前章 → 勾选；其余未缓存 → 云朵；已缓存 → 隐藏。
    if (current) {
      markers.add(
        Padding(
          padding: const EdgeInsets.only(left: 6),
          child: Tooltip(
            message: '当前阅读章',
            child: Icon(Icons.check, size: iconSize + 2, color: scheme.primary),
          ),
        ),
      );
    } else if (!_cached) {
      markers.add(
        Padding(
          padding: const EdgeInsets.only(left: 6),
          child: Tooltip(
            message: '未缓存，缓存后可离线阅读',
            child: Icon(
              Icons.cloud_outlined,
              size: iconSize + 2,
              color: scheme.outline,
            ),
          ),
        ),
      );
    }
    return markers;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final title = '${chapter['title'] ?? ''}';
    final compact = style == ChapterRowStyle.reader;

    // 详情页的卷名是独立分节行，不占目录项、也不显示任何标记。
    if (_isVolume && !compact) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
        child: Text(
          title,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: scheme.primary,
          ),
        ),
      );
    }

    return InkWell(
      onTap: _isVolume ? null : onTap,
      child: Container(
        color: current ? scheme.primary.withValues(alpha: 0.08) : null,
        padding: compact
            ? const EdgeInsets.symmetric(horizontal: 16)
            : const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
        child: Row(
          children: [
            if (compact)
              SizedBox(
                width: 44,
                child: Text(
                  '${index + 1}',
                  style: TextStyle(
                    fontSize: 12,
                    color: current ? scheme.primary : scheme.outline,
                  ),
                ),
              ),
            if (_isVolume)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Icon(
                  Icons.folder_outlined,
                  size: 14,
                  color: scheme.outline,
                ),
              ),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: compact ? 14 : 13.5,
                  fontWeight: current ? FontWeight.w600 : FontWeight.w400,
                  color: current ? scheme.primary : scheme.onSurface,
                ),
              ),
            ),
            if (!_isVolume) ..._markers(scheme),
          ],
        ),
      ),
    );
  }
}
