import 'package:flutter/material.dart';

import '../reader_controller.dart';
import 'chapter_row.dart';
import 'toc_sheet_scaffold.dart';

/// 目录 BottomSheet。
///
/// 用固定行高（48）而不是自适应高度：章节动辄几千条，固定 extent 让
/// ListView 能精确复用、也能直接按 `index * 48` 定位到当前章，不用先 build。
Future<void> showChapterSheet(
  BuildContext context,
  ReaderController controller,
) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Theme.of(context).colorScheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (_) => _ChapterSheet(controller: controller),
  );
}

class _ChapterSheet extends StatefulWidget {
  const _ChapterSheet({required this.controller});

  final ReaderController controller;

  @override
  State<_ChapterSheet> createState() => _ChapterSheetState();
}

class _ChapterSheetState extends State<_ChapterSheet> {
  /// 进入目录时拉一次已缓存章节快照（对齐原版，不随缓存任务实时刷新）。
  /// null 表示还在查；查完（含失败回落成空集）才渲染标识。
  Set<int>? _cached;

  @override
  void initState() {
    super.initState();
    loadCachedChapterIndexes(widget.controller.bookId).then((indexes) {
      if (!mounted) return;
      setState(() => _cached = indexes);
    });
  }

  void _open(BuildContext context, int index) {
    Navigator.of(context).pop();
    widget.controller.openChapter(index);
  }

  Widget _buildItem(BuildContext context, int index) {
    final chapter = widget.controller.chapters[index];
    return ChapterRow(
      chapter: chapter,
      index: index,
      current: index == widget.controller.chapterIndex,
      cachedIndexes: _cached ?? const <int>{},
      onTap: () => _open(context, index),
    );
  }

  @override
  Widget build(BuildContext context) {
    final chapters = widget.controller.chapters;
    return TocSheetScaffold(
      countLabel: '共 ${chapters.length} 章',
      itemCount: chapters.length,
      itemExtent: 48,
      // 让当前章落在列表偏上，还能看到前后几章。
      initialScrollOffset:
          (widget.controller.chapterIndex * 48 - 120 > 0
                  ? widget.controller.chapterIndex * 48 - 120
                  : 0)
              .toDouble(),
      itemBuilder: _buildItem,
    );
  }
}
