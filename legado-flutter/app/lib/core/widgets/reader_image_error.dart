import 'package:flutter/material.dart';

/// 阅读区图片加载失败时的重试回调签名。
///
/// 与 Flutter 的 `ImageErrorWidgetBuilder` 只差最后一项 `retry`：点击占位上的
/// 「点击重试」时调用它，宿主（[CachedReaderImage]）会清掉这一张图的图片缓存并
/// 重新拉取。`retry` 为 null 表示重试也没意义（地址本身非法、相对路径），
/// 占位只显示失败原因，不显示重试入口。
typedef ReaderImageErrorBuilder = Widget Function(
  BuildContext context,
  Object error,
  StackTrace? stackTrace,
  VoidCallback? retry,
);

/// 阅读区统一的图片失败占位：图标 + 「图片加载失败」 + 「点击重试」。
///
/// 正文插图、网络漫画分页、全屏看图三处共用，只由调用方决定尺寸与配色：
/// - 正文插图高度由分页定死，必须原样占位，否则失败会把整段正文挤掉；
/// - 漫画页给一个固定高度的块，避免「失败 → 塌成 0 高 → 下方内容上跳」；
/// - 看图页只要居中的提示，不画边框。
class ReaderImageErrorTile extends StatelessWidget {
  const ReaderImageErrorTile({
    super.key,
    this.onRetry,
    this.message = '图片加载失败',
    this.retryLabel = '点击重试',
    this.color,
    this.accentColor,
    this.width,
    this.height,
    this.iconSize = 22,
    this.fontSize = 12,
    this.margin = EdgeInsets.zero,
    this.borderRadius = 6,
    this.background,
    this.borderColor,
  });

  /// 点击重试；null 表示这张图不可重试，不绘制重试文案。
  final VoidCallback? onRetry;

  final String message;
  final String retryLabel;

  /// 图标与提示文字基色（阅读器按背景色传，深色模式下不能写死黑色）。
  final Color? color;

  /// 重试文案的强调色；不传则用 [color]。
  final Color? accentColor;

  final double? width;
  final double? height;
  final double iconSize;
  final double fontSize;
  final EdgeInsetsGeometry margin;
  final double borderRadius;
  final Color? background;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final tint = color ?? Theme.of(context).colorScheme.onSurface;
    final accent = accentColor ?? tint;

    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.broken_image_outlined,
          size: iconSize,
          color: tint.withValues(alpha: 0.5),
        ),
        const SizedBox(height: 6),
        Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: fontSize, color: tint.withValues(alpha: 0.75)),
        ),
        if (onRetry != null) ...[
          const SizedBox(height: 2),
          Text(
            retryLabel,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: fontSize,
              color: accent.withValues(alpha: 0.85),
              decoration: TextDecoration.underline,
              decorationColor: accent.withValues(alpha: 0.5),
            ),
          ),
        ],
      ],
    );

    final tile = Container(
      width: width,
      height: height,
      margin: margin,
      alignment: Alignment.center,
      decoration: (background == null && borderColor == null)
          ? null
          : BoxDecoration(
              color: background,
              border: borderColor == null ? null : Border.all(color: borderColor!),
              borderRadius: BorderRadius.circular(borderRadius),
            ),
      // 正文插图的高度由分页定死，可能只有一行字那么矮；缩一下总比溢出黄条好。
      child: ClipRect(
        child: FittedBox(fit: BoxFit.scaleDown, child: content),
      ),
    );

    if (onRetry == null) return tile;
    // 整个占位都是点击热区：失败块通常不大，只让两行小字可点会让人点空。
    // 内层 GestureDetector 会比外层的翻页/菜单手势先拿到 tap，重试不会顺带翻页。
    return Semantics(
      button: true,
      label: '$message，$retryLabel',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onRetry,
          child: tile,
        ),
      ),
    );
  }
}
