import 'package:flutter/material.dart';
import 'package:legado_core/legado_core.dart' show ImageTransform;

import '../../../core/widgets/cached_reader_image.dart';
import '../../../core/widgets/reader_image_error.dart';
import '../pagination.dart';
import '../reader_style.dart';

/// 单页正文渲染。
///
/// 关键点：这里**必须**用和分页时完全一致的宽度、字号、行高、段距，
/// 否则分页算出来的行数与实际渲染会对不上（表现为页尾被裁字或留白）。
/// 因此正文放在 `OverflowBox` 里按自然高度排版，再整体裁切——
/// 漏出的一两像素宁可裁掉，也不要触发 Column 的溢出黄条。
///
/// [chrome] 为 false 时只画正文块本身（不套页边距、不画页脚），高度随内容自然
/// 撑开：滚动模式按「页的自然高度」把多页首尾相接地堆起来（原版
/// `ContentTextView.drawPage`），页脚由外层单独固定画在版心下方。
class ReaderPageContent extends StatelessWidget {
  const ReaderPageContent({
    super.key,
    required this.page,
    required this.style,
    required this.pageCount,
    required this.chapterTitle,
    this.chrome = true,
    this.footerTrailingInset = 0,
    this.onImageTapUp,
    this.onImageDoubleTap,
    this.localImagePath,
    this.imageTransform,
    this.imageSourceHeaders,
  });

  final PageSlice page;
  final ReaderStyle style;
  final int pageCount;
  final String chapterTitle;

  /// 是否带页边距与页脚（分页模式 true；滚动模式 false，见类注释）。
  final bool chrome;

  /// 页脚右端预留宽度：屏幕右下角有进度角标时传它的估算宽度。
  ///
  /// 角标取代了页脚页码（`showPageNumber = false`），若不预留，章节名会一路
  /// 排到页面最右侧、被角标压住半截字。0 表示不预留。
  final double footerTrailingInset;

  /// 点到正文插图时的单击：透传全局坐标，交给外层按 3×3 分区翻页。
  /// 不传则图片点击被吞掉（仅在没有翻页器的场合）。
  final ValueChanged<Offset>? onImageTapUp;

  /// 双击正文插图：打开全屏看图。
  final ValueChanged<String>? onImageDoubleTap;

  /// 插图本地缓存路径查询；未缓存传 null 走网络。
  final LocalImagePathResolver? localImagePath;

  /// 插图的像素变换查询（书源声明的分带倒序等）。
  ///
  /// 正文插图与漫画章共用同一个绘制层，漏传这一项会导致「漫画页已还原、
  /// 正文里的同一张图却还是乱序」——用户看到的就是滚动过程中图片忽正忽乱。
  final ImageTransformResolver? imageTransform;

  /// 插图的书源层请求头（`Reader.GetContent.imageHeaders`）。
  ///
  /// 与 [imageTransform] 同理：正文插图与漫画页共用绘制层，漏传会让
  /// 「漫画页能看、正文同一张图 403」。
  final Map<String, String> Function(String url)? imageSourceHeaders;

  @override
  Widget build(BuildContext context) {
    final background = style.background;
    final textStyle = style.textStyle(background.textColor);
    // 用 LayoutBuilder 拿真实版心宽度：分页时用的是同一个宽度，
    // 调用方不必再重复算一遍，也避免两处宽度不一致导致折行错位。
    return LayoutBuilder(
      builder: (context, constraints) {
        if (!chrome) {
          // 滚动模式：只出正文，高度就是内容自然高度（外层按它堆叠页面）。
          final width = constraints.maxWidth;
          return SizedBox(
            width: width,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: _blocks(textStyle, width),
            ),
          );
        }
        final width = constraints.maxWidth - style.pagePadding.horizontal;
        return Padding(
          padding: style.pagePadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ClipRect(
                  child: OverflowBox(
                    alignment: Alignment.topLeft,
                    minWidth: 0,
                    maxWidth: double.infinity,
                    minHeight: 0,
                    maxHeight: double.infinity,
                    child: SizedBox(
                      width: width,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: _blocks(textStyle, width),
                      ),
                    ),
                  ),
                ),
              ),
              SizedBox(
                height: ReaderStyle.footerHeight,
                child: ReaderPageFooter(
                  style: style,
                  background: background,
                  chapterTitle: chapterTitle,
                  pageIndex: page.index,
                  pageCount: pageCount,
                  trailingInset: footerTrailingInset,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  List<Widget> _blocks(TextStyle textStyle, double width) {
    final children = <Widget>[];
    final blocks = page.blocks;
    for (var i = 0; i < blocks.length; i++) {
      final block = blocks[i];
      if (block.isImage) {
        children.add(
          _InlineImage(
            url: block.imageUrl!,
            localPath: localImagePath?.call(block.imageUrl!),
            transform: imageTransform?.call(block.imageUrl!),
            sourceHeaders:
                imageSourceHeaders?.call(block.imageUrl!) ??
                    const <String, String>{},
            color: textStyle.color,
            width: width,
            height: block.imageHeight ?? style.fontSize * 8,
            onTapUp: onImageTapUp == null
                ? null
                : (details) => onImageTapUp!(details.globalPosition),
            onDoubleTap: onImageDoubleTap == null
                ? null
                : () => onImageDoubleTap!(block.imageUrl!),
          ),
        );
      } else {
        children.add(
          Text(
            block.text,
            style: textStyle,
            // 与分页测量用同一个对齐方式（见 ReaderTypography.justify）。
            textAlign: style.align,
            // 阅读器有自己的字号设置，不再叠加系统字体缩放，否则分页必然错位。
            textScaler: TextScaler.noScaling,
          ),
        );
      }
      // 页尾不画段距：分页阶段算页高时已经把它扣掉了（见 _PageBuilder._flush）。
      if (block.endsParagraph && i != blocks.length - 1) {
        children.add(SizedBox(height: style.paragraphSpacing));
      }
    }
    return children;
  }
}

/// 页脚：章节名 + 页码。
///
/// 分页模式把它放在每页底部；滚动模式放在版心下方固定不动（原版滚动翻页时
/// 页脚是 `PageView` 里独立的一行，不随内容滚动）。
class ReaderPageFooter extends StatelessWidget {
  const ReaderPageFooter({
    super.key,
    required this.style,
    required this.background,
    required this.chapterTitle,
    required this.pageIndex,
    required this.pageCount,
    this.trailingInset = 0,
  });

  final ReaderStyle style;
  final ReaderBackground background;
  final String chapterTitle;

  /// 从 0 开始的页号；页数为 0 时只显示章节名。
  final int pageIndex;
  final int pageCount;

  /// 右端预留宽度（角标取代页码时，见 [ReaderPageContent.footerTrailingInset]）。
  final double trailingInset;

  @override
  Widget build(BuildContext context) {
    final muted = background.textColor.withValues(alpha: 0.42);
    final label = pageCount > 0
        ? '${pageIndex.clamp(0, pageCount - 1) + 1}/$pageCount'
        : '';
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Text(
            chapterTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11, color: muted),
            textScaler: TextScaler.noScaling,
          ),
        ),
        if (style.showPageNumber)
          Text(
            label,
            style: TextStyle(fontSize: 11, color: muted),
            textScaler: TextScaler.noScaling,
          ),
        if (trailingInset > 0) SizedBox(width: trailingInset),
      ],
    );
  }
}

/// 正文中的内联图片。
///
/// 高度由分页阶段定死，这里只负责按同一高度显示；失败时给一个明确占位，
/// 不能让一张挂掉的图片把整段正文从版面上抹掉。占位可点击重试：漫画/图床
/// 常见的是「这一张的签名过期」或瞬时 5xx，重新拉取通常就好了。
class _InlineImage extends StatelessWidget {
  const _InlineImage({
    required this.url,
    this.localPath,
    this.transform,
    this.sourceHeaders = const <String, String>{},
    required this.color,
    required this.width,
    required this.height,
    this.onTapUp,
    this.onDoubleTap,
  });

  final String url;
  final String? localPath;
  final ImageTransform? transform;
  final Map<String, String> sourceHeaders;

  /// 正文文字色：占位要跟随阅读主题（白底黑字 / 黑底白字）。
  final Color? color;

  final double width;
  final double height;
  final ValueChanged<TapUpDetails>? onTapUp;
  final VoidCallback? onDoubleTap;

  @override
  Widget build(BuildContext context) {
    // 同一 GestureDetector 内声明 onTapUp + onDoubleTap，Flutter 会先判双击：
    // 双击时只走 onDoubleTap（打开看图），单击仍走 onTapUp（透传给外层翻页）。
    // 若分开成内外两层 detector，外层 Tap 会先认领，双击永远触发不到。
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: onTapUp,
      onDoubleTap: onDoubleTap,
      child: SizedBox(
        width: width,
        height: height,
        child: CachedReaderImage(
          url: url,
          localPath: localPath,
          transform: transform,
          sourceHeaders: sourceHeaders,
          fit: BoxFit.contain,
          width: width,
          height: height,
          filterQuality: FilterQuality.high,
          errorBuilder: (context, error, stack, retry) => _placeholder(retry),
        ),
      ),
    );
  }

  Widget _placeholder(VoidCallback? onRetry) => SizedBox(
    width: width,
    height: height,
    child: Center(
      child: ReaderImageErrorTile(
        onRetry: onRetry,
        color: color,
        iconSize: 22,
        // 高度可能只有一行字那么矮，占位的两行文案不能把版面撑破。
        height: height < 64 ? height : null,
      ),
    ),
  );
}
