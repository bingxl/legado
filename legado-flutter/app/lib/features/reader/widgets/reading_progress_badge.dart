import 'package:flutter/material.dart';

import '../progress.dart';

/// 阅读页右下角的进度角标：`当前项/本章项数` + `全书进度百分比`。
///
/// 为什么单独做一层而不是画进页脚：页脚属于「页」——分页模式下每页各画一份，
/// 翻页动画会把页码一起带走；滚动模式下页脚虽然固定，却和正文同属一个排版
/// 容器。角标是**跨模式、跨章节恒定存在于屏幕右下角**的信息，只有脱离排版
/// 容器单独叠一层才能做到。
///
/// 它取代了页脚的页码（见 `ReaderPageFooter.showPageNumber`）：同一个位置、
/// 同一组数字，多出来的只有全书百分比。因此调用方在启用角标时要把页脚的
/// 页码关掉，并用 [insetWithItemCount] / [insetPercentOnly] 在页脚右端留出
/// 等宽空白，长章节名才不会钻到角标底下。
///
/// 不接收点击：`IgnorePointer` 包住，任何点击照旧落到翻页/滚动分区上。
class ReadingProgressBadge extends StatelessWidget {
  const ReadingProgressBadge({
    super.key,
    required this.itemIndex,
    required this.itemCount,
    required this.bookPercent,
    required this.foreground,
    this.chipColor,
    this.showItemCount = true,
    this.alignment = Alignment.bottomRight,
    this.margin = EdgeInsets.zero,
  });

  /// 当前项下标（0-based）：文字章是页号，漫画章是图片序号。
  final int itemIndex;

  /// 本章总项数。<=0 时只显示百分比。
  final int itemCount;

  /// 全书进度（0~1）。
  final double bookPercent;

  /// 文字/百分比的基准色，一般传当前主题的正文色。
  final Color foreground;

  /// 角标底色；不传时按 [foreground] 的低透明度自动推算。
  ///
  /// 漫画/PDF 的页面是整屏图片，浅色 chip 落在图上会糊，调用方改传一个
  /// 深色半透明底（配白色文字）即可。
  final Color? chipColor;

  /// 是否显示 `当前项/本章项数`。跟随设置里的「显示页码」开关。
  final bool showItemCount;

  final Alignment alignment;

  final EdgeInsets margin;

  /// 页脚右端需要预留的宽度（带页码时）——估算值，宁宽勿窄。
  ///
  /// 实测（10.5px 黑体，`1235/5678  100%` 这种四位数 + 100%）chip 宽 96.5，
  /// 所以给到 104：预留比实际宽几像素只是章节名早一点省略，反过来就会压字。
  static const double insetWithItemCount = 104;

  /// 页脚右端需要预留的宽度（只显示百分比时）。
  static const double insetPercentOnly = 52;

  /// 按当前是否显示页码取对应的页脚预留宽度。
  static double footerInset({required bool showItemCount}) =>
      showItemCount ? insetWithItemCount : insetPercentOnly;

  @override
  Widget build(BuildContext context) {
    final parts = <String>[
      if (showItemCount && itemCount > 0)
        '${itemIndex.clamp(0, itemCount - 1) + 1}/$itemCount',
      formatReadPercent(bookPercent),
    ];
    final chip = chipColor ?? foreground.withValues(alpha: 0.10);
    // 文字不能比页脚章节名（0.42）更淡：页脚是装饰，这里是要看清的读数。
    // 0.72 在纸黄底上实测对比度约 5:1，10.5px 小字也够。
    final textColor = chipColor == null
        ? foreground.withValues(alpha: 0.72)
        : Colors.white.withValues(alpha: 0.92);
    return Align(
      alignment: alignment,
      child: Padding(
        padding: margin,
        // 文字要能被选中/看清，但点击不能停在角标上：翻页分区必须照常响应。
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: chip,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(
                color: foreground.withValues(alpha: chipColor == null ? 0.14 : 0.0),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              child: Text(
                parts.join('  '),
                // 角标不跟随系统字体缩放：它会挤到正文上面去。
                textScaler: TextScaler.noScaling,
                style: TextStyle(
                  fontSize: 10.5,
                  height: 1.15,
                  color: textColor,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
