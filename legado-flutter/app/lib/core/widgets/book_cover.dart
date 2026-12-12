import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../image_url.dart';

/// 书籍封面。
///
/// 书源的 `coverUrl` 可能是绝对地址、协议相对地址，也可能根本没解析出来；
/// 因此这里统一做三件事：能请求就显示网络图，加载中/失败都回落到首字色块，
/// 且外框尺寸由调用方给定——列表滚动时不会因为图片尺寸变化而跳动。
///
/// 另外还留了一份「已解码图像」缓存：[DecodedCoverCache]。原版 `CoverImageView`
/// 用 Glide，命中内存缓存时在**同一帧**把 Bitmap 交给 ImageView，所以从别的页
/// 返回书架不会先闪一下占位封面。Flutter 的 `ImageCache` 命中也会同步交付，
/// 但书架一屏几十本封面（详情页还有大图）很容易把 LRU 顶爆；一旦条目被淘汰，
/// 重建时首帧只能画兜底图，图片解码完成后才切过去 —— 用户看到的就是「先首字、
/// 再封面」。自己持有一份 `ui.Image` 引用后，重建首帧直接画出来。
class BookCover extends StatelessWidget {
  const BookCover({
    super.key,
    required this.name,
    this.url,
    this.width,
    this.height,
    this.radius = 6,
    this.fontSize = 16,
    this.placeholderColor,
    this.textColor,
  });

  /// 书名，用于兜底色块里的首字与无障碍描述。
  final String name;

  /// 封面地址（core 的 `cover` 字段）。
  final String? url;

  final double? width;
  final double? height;
  final double radius;
  final double fontSize;
  final Color? placeholderColor;
  final Color? textColor;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fallback = _LetterCover(
      name: name,
      fontSize: fontSize,
      color: placeholderColor ?? scheme.primaryContainer,
      textColor: textColor ?? scheme.onPrimaryContainer,
    );
    final src = normalizeImageUrl(url);
    final dpr = MediaQuery.devicePixelRatioOf(context);

    if (src == null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: SizedBox(width: width, height: height, child: fallback),
      );
    }

    // 列表封面通常只有几十到一百多 dp，按原始尺寸解码会迅速挤爆 ImageCache；
    // 只给宽度（有宽度时）让引擎保持宽高比，BoxFit.cover 再做裁剪。
    //
    // 尺寸来源有两条：调用方显式给的 width/height，或（更常见）宽度为 null
    // 由父约束决定（书架 Grid 的 `size: double.infinity`）。后者过去会退化成
    // 按原图解码——一屏 100 本封面就够把 200MB 的 ImageCache 撑爆，从其它页
    // 返回时封面全被 LRU 淘汰、必须重新下载，于是先闪一帧首字色块。
    // 这里统一从父约束推出缓存宽度，保证解码尺寸对齐显示尺寸。
    Widget buildImage(int? cacheWidth, int? cacheHeight, Size? bounds) {
      // 与 `Image.network(..., cacheWidth:)` 完全等价的对象构造方式：
      // `ResizeImage` 的 == 比较 provider + 宽高，所以跨帧命中同一个缓存键。
      final provider = ResizeImage.resizeIfNeeded(
        cacheWidth,
        cacheHeight,
        // 传原始 url：归一化已剥掉 `,{...}`，书源声明的 headers 只能从原串解析。
        NetworkImage(src, headers: imageHeaders(url ?? src)),
      );
      double? boxSize(double? explicit, double? bound) {
        if (explicit != null && explicit.isFinite && explicit > 0) return explicit;
        if (bound != null && bound.isFinite && bound > 0) return bound;
        return null;
      }

      return _CoverImage(
        provider: provider,
        fallback: fallback,
        semanticLabel: name.isEmpty ? '封面' : '$name 封面',
        width: boxSize(width, bounds?.width),
        height: boxSize(height, bounds?.height),
      );
    }

    Widget wrap(Widget child) => ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(width: width, height: height, child: child),
    );

    final fixedWidth = width != null && width!.isFinite && width! > 0;
    final fixedHeight = height != null && height!.isFinite && height! > 0;
    if (fixedWidth) {
      return wrap(buildImage((width! * dpr).round(), null, null));
    }
    if (fixedHeight) {
      return wrap(buildImage(null, (height! * dpr).round(), null));
    }

    // 宽高都交给父约束：取实际可用宽度估算解码宽度。
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        final maxHeight = constraints.maxHeight;
        final int? cacheWidth = maxWidth.isFinite && maxWidth > 0
            ? (maxWidth * dpr).round()
            : null;
        return wrap(
          buildImage(
            cacheWidth,
            null,
            Size(
              maxWidth.isFinite && maxWidth > 0 ? maxWidth : 0,
              maxHeight.isFinite && maxHeight > 0 ? maxHeight : 0,
            ),
          ),
        );
      },
    );
  }
}

/// 封面已解码图像的同步绘制缓存。
///
/// 只存封面这种小图，键是 [ImageProvider]（`ResizeImage` 已经把「按显示尺寸
/// 降采样」编进键里，同一张图的不同尺寸不会串）。容量按条目数限制，淘汰时
/// `dispose()` 掉自己 clone 出来的引用，不会把引擎里的图像泄漏出去。
class DecodedCoverCache {
  DecodedCoverCache._();

  static const int _maxEntries = 120;

  /// Dart 的 LinkedHashMap 保持插入顺序，重新 put 会移到末尾 —— 够用的近似 LRU。
  /// 存的是 clone 出来的 [ImageInfo]（自带引用计数），淘汰时 dispose 掉。
  static final Map<ImageProvider, ImageInfo> _entries =
      <ImageProvider, ImageInfo>{};

  static ui.Image? get(ImageProvider provider) => _entries[provider]?.image;

  static bool contains(ImageProvider provider) => _entries.containsKey(provider);

  static void put(ImageProvider provider, ImageInfo info) {
    final clone = info.clone();
    _entries.remove(provider)?.dispose();
    _entries[provider] = clone;
    while (_entries.length > _maxEntries) {
      final oldest = _entries.keys.first;
      _entries.remove(oldest)?.dispose();
    }
  }
}

/// 真正干活的图片控件：异步加载用 `Image`，同步命中走 [DecodedCoverCache]。
class _CoverImage extends StatefulWidget {
  const _CoverImage({
    required this.provider,
    required this.fallback,
    required this.semanticLabel,
    this.width,
    this.height,
  });

  final ImageProvider provider;
  final Widget fallback;
  final String semanticLabel;
  final double? width;
  final double? height;

  @override
  State<_CoverImage> createState() => _CoverImageState();
}

class _CoverImageState extends State<_CoverImage> {
  ImageStream? _stream;
  ImageStreamListener? _listener;
  bool _failed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant _CoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.provider != widget.provider) {
      _failed = false;
      _resolve();
    }
  }

  @override
  void dispose() {
    _detach();
    super.dispose();
  }

  void _detach() {
    final listener = _listener;
    if (listener != null) _stream?.removeListener(listener);
  }

  /// 订阅一次图像流，只为把解码结果抄进 [DecodedCoverCache]。
  ///
  /// 抄完就断开：多留一个 listener 会让 completer 一直活着，
  /// ImageCache 淘汰了条目也释放不掉那几张图。
  void _resolve() {
    final stream = widget.provider.resolve(
      createLocalImageConfiguration(context),
    );
    if (_stream?.key == stream.key) return;
    _detach();
    _listener ??= ImageStreamListener(_onImage, onError: _onError);
    _stream = stream..addListener(_listener!);
  }

  void _onImage(ImageInfo info, bool synchronousCall) {
    if (!DecodedCoverCache.contains(widget.provider)) {
      DecodedCoverCache.put(widget.provider, info);
    }
    _detach();
  }

  void _onError(Object error, StackTrace? stackTrace) {
    _detach();
    if (!mounted) return;
    setState(() => _failed = true);
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return widget.fallback;
    return Image(
      image: widget.provider,
      // 防盗链 CDN（超星等）必须带 Referer，否则 403 落到兜底图。
      fit: BoxFit.cover,
      width: widget.width,
      height: widget.height,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
      semanticLabel: widget.semanticLabel,
      // 加载完成前显示兜底图：比一片透明更像「正在加载封面」，
      // 也不会让列表里出现高度为 0 的空洞。
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded || frame != null) return child;
        final cached = DecodedCoverCache.get(widget.provider);
        if (cached == null) return widget.fallback;
        // ImageCache 里已经没有它了，但图上一次显示时我们留了引用：
        // 首帧直接画出来，对齐原版 Glide 命中内存缓存的效果。
        return RawImage(
          image: cached,
          fit: BoxFit.cover,
          width: widget.width,
          height: widget.height,
          filterQuality: FilterQuality.medium,
        );
      },
      errorBuilder: (context, error, stackTrace) => widget.fallback,
    );
  }
}

/// 首字色块。没有封面、封面加载中、封面加载失败都落到这里。
class _LetterCover extends StatelessWidget {
  const _LetterCover({
    required this.name,
    required this.fontSize,
    required this.color,
    required this.textColor,
  });

  final String name;
  final double fontSize;
  final Color color;
  final Color textColor;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: color,
      child: Center(
        child: Text(
          name.isEmpty ? '?' : String.fromCharCode(name.runes.first),
          maxLines: 1,
          style: TextStyle(
            fontSize: fontSize,
            color: textColor,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
