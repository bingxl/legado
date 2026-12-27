import 'dart:io';

import 'package:flutter/material.dart';
import 'package:legado_core/legado_core.dart';

import '../image_url.dart';
import 'reader_image_error.dart';
import 'scrambled_reader_image.dart';

/// 按图片地址查本地缓存路径；返回 null 表示未缓存，交给网络。
typedef LocalImagePathResolver = String? Function(String url);

/// 按图片地址查内核给的像素变换；返回 null 表示按原图渲染。
typedef ImageTransformResolver = ImageTransform? Function(String url);

/// 横向带倒序还原的操作名，与内核 `ImageDecodeContracts` 的声明保持一致。
const String _bandUnshuffle = 'bandUnshuffle';

/// 已知存在的缓存文件。
///
/// 这个判断原来每次 build 都做一次 `existsSync()`：可见的每张图每帧一次
/// 磁盘 stat，全都落在 UI 线程上。列表滚动时那就是「一帧几十次 IO」，
/// 看着就是滑不动。文件一旦存在就记住，删掉的情况由 `Image.file` 的
/// `errorBuilder` 兜底（缓存目录只在内核清理时被整体删除）。
final Set<String> _knownExisting = <String>{};

/// 解码失败过的本地缓存文件。
///
/// 图片缓存是内核写盘的：下载被中断、写一半被杀进程都会留下「文件在、字节坏」
/// 的残片。这类文件重试多少次都是同一个错误，因此失败一次后本进程内改为走
/// 网络重新拉取这张图 —— 但**不删文件**：内核 `chapter_cache` 里仍记着它，
/// 删了会让离线阅读彻底失去这张图。
final Set<String> _brokenLocal = <String>{};

bool _existsCached(String path) {
  if (_knownExisting.contains(path)) return true;
  if (!File(path).existsSync()) return false;
  if (_knownExisting.length >= 1024) _knownExisting.clear();
  _knownExisting.add(path);
  return true;
}

/// 本地缓存是否可用于渲染（存在且没被标记为坏文件）。
bool _usableLocal(String path) =>
    !_brokenLocal.contains(path) && _existsCached(path);

/// 一次渲染实际使用的图片来源。
class _ImageSource {
  const _ImageSource(this.provider, {required this.resizable, this.localPath});

  final ImageProvider provider;

  /// 是否交给 `Image.cacheWidth` 做降采样。分带还原图自己按原图宽度解码，
  /// 外层再包一层 `ResizeImage` 会把还原几何算错（见 `ScrambledImageProvider`）。
  final bool resizable;

  /// 走本地文件时的路径；重试时据此判定「本地缓存坏了」。
  final String? localPath;
}

/// 阅读器里的图片：命中内核磁盘缓存时读本地文件，否则走网络（带防盗链头）。
///
/// 网络漫画章、正文插图和全屏看图三处都用这一个组件 —— 之前三处各自
/// `Image.network`，缓存图片补齐后会出现「正文插图读本地、看图页还是联网」
/// 这种半截行为。缓存路径由 `Reader.GetContent.imagePaths` 提供，未命中时
/// 传 null，行为与改动前完全一致。
///
/// 加载失败时由 `errorBuilder` 画占位；占位里的「点击重试」会调 [State._retry]：
/// 先把这张图的 `ImageCache` 条目清掉（否则 Flutter 会直接把上一次的错误
/// completer 还给我们，重试等于没做），再用新的 key 重建 `Image` 重新拉取。
class CachedReaderImage extends StatefulWidget {
  const CachedReaderImage({
    super.key,
    required this.url,
    this.localPath,
    this.sourceHeaders = const <String, String>{},
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.filterQuality = FilterQuality.high,
    this.cacheWidth,
    this.semanticLabel,
    this.frameBuilder,
    this.transform,
    this.onImageSize,
    required this.errorBuilder,
  });

  final String url;

  /// 内核返回的已落盘图片绝对路径；null / 不存在时回落到网络。
  final String? localPath;

  /// 书源 `header` 字段（`Reader.GetContent.imageHeaders` 下发）。
  ///
  /// 图片必须与正文请求吃同一套书源头：登录态站点把 token 放在 `header` 里时，
  /// 图片不带就是「正文能看、图全 403」。优先级低于 URL 尾部的
  /// `,{"headers":{...}}`，高于软件默认 UA/Referer。
  final Map<String, String> sourceHeaders;

  /// 内核算好的像素变换（来自 `Reader.GetContent.imagePlans`）。
  ///
  /// 书源 `imageDecode` 声明了什么算法，这里就执行什么 —— App 不再按 URL
  /// 特征猜站点，否则每加一个同类站点都要改 App。
  final ImageTransform? transform;

  final double? width;
  final double? height;
  final BoxFit fit;
  final FilterQuality filterQuality;
  final int? cacheWidth;
  final String? semanticLabel;
  final ImageFrameBuilder? frameBuilder;

  /// 图片原始像素尺寸（按 `cacheWidth` 缩放后的尺寸也算同比例）。
  ///
  /// 漫画连续流要在图片进入布局**之前**知道宽高比，才能先把高度占准；
  /// 这里直接复用同一条 `ImageProvider` 解析，不额外下载，也命中同一份缓存。
  final ValueChanged<Size>? onImageSize;

  /// 失败占位（带重试回调，见 [ReaderImageErrorBuilder]）。
  final ReaderImageErrorBuilder errorBuilder;

  @override
  State<CachedReaderImage> createState() => _CachedReaderImageState();
}

class _CachedReaderImageState extends State<CachedReaderImage> {
  /// 重试代数。作为 `Image` 的 key：地址没变时 provider 是相等的，
  /// `Image` 不会重新解析，只有换 key 才能让新的 `Image` State 重新加载。
  int _attempt = 0;

  /// 防重入：网络慢时用户会连点，重复 evict + 重建没有意义。
  bool _retrying = false;

  ImageStream? _sizeStream;
  ImageStreamListener? _sizeListener;
  String? _sizeSourceKey;
  int _sizeGeneration = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncSizeReporter();
  }

  @override
  void didUpdateWidget(covariant CachedReaderImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 换成另一张图（或换了缓存路径/解密参数）就是一次全新加载，
    // 不能沿用上一张图的重试代数，否则新图会带着旧的失败态开局。
    if (oldWidget.url != widget.url ||
        oldWidget.localPath != widget.localPath ||
        oldWidget.cacheWidth != widget.cacheWidth ||
        !_sameTransform(oldWidget.transform, widget.transform)) {
      _attempt = 0;
    }
    _syncSizeReporter();
  }

  @override
  void dispose() {
    _sizeGeneration++;
    _detachSizeReporter();
    super.dispose();
  }

  /// 只在真正换了图源时重新解析；普通 rebuild 不重复挂 ImageStream。
  void _syncSizeReporter() {
    if (widget.onImageSize == null) {
      _sizeGeneration++;
      _detachSizeReporter();
      _sizeSourceKey = null;
      return;
    }
    final plan = widget.transform;
    final key =
        '${widget.url}|${widget.localPath}|${widget.cacheWidth}|'
        '${plan?.op ?? ''}|${plan?.bands ?? ''}|'
        '${identityHashCode(widget.sourceHeaders)}';
    if (key == _sizeSourceKey) return;
    _sizeSourceKey = key;
    _attachSizeReporter();
  }

  void _detachSizeReporter() {
    final stream = _sizeStream;
    final listener = _sizeListener;
    if (stream != null && listener != null) stream.removeListener(listener);
    _sizeStream = null;
    _sizeListener = null;
  }

  void _attachSizeReporter() {
    _sizeGeneration++;
    _detachSizeReporter();
    final callback = widget.onImageSize;
    if (callback == null) return;
    final source = _source();
    if (source == null) return;
    final provider = source.resizable
        ? ResizeImage.resizeIfNeeded(widget.cacheWidth, null, source.provider)
        : source.provider;
    final generation = _sizeGeneration;
    final stream = provider.resolve(createLocalImageConfiguration(context));
    late final ImageStreamListener listener;
    listener = ImageStreamListener((info, _) {
      if (generation != _sizeGeneration) return;
      final width = info.image.width.toDouble();
      final height = info.image.height.toDouble();
      if (width <= 0 || height <= 0) return;
      final size = Size(width, height);
      // 解析命中内存缓存时监听器会同步回调，此时还在 build / 布局里，
      // 直接通知父级 setState 会触发 "setState during build"。延后到帧末，
      // 父级在真正绘制前完成高度修正。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || generation != _sizeGeneration) return;
        callback(size);
      });
    }, onError: (_, _) {});
    _sizeStream = stream;
    _sizeListener = listener;
    stream.addListener(listener);
  }

  /// 内核下发的带数；<= 1 表示不需要还原。
  int get _bands {
    final plan = widget.transform;
    if (plan == null || plan.op != _bandUnshuffle) return 0;
    return plan.bands ?? 0;
  }

  static bool _sameTransform(ImageTransform? a, ImageTransform? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    return a.op == b.op && a.bands == b.bands;
  }

  /// 当前这张图应该从哪读：分带还原 → 本地缓存 → 网络。
  _ImageSource? _source() {
    final bands = _bands;
    if (bands > 1) {
      return _ImageSource(
        ScrambledImageProvider(
          url: widget.url,
          bands: bands,
          localPath: widget.localPath,
          // 还原同样要按显示宽度解码：整章几十张原图全尺寸解码会把内存打满，
          // 长图（条漫）尤其致命。
          targetWidth: widget.cacheWidth,
          sourceHeaders: widget.sourceHeaders,
        ),
        resizable: false,
      );
    }

    final path = widget.localPath;
    if (path != null && path.isNotEmpty && _usableLocal(path)) {
      return _ImageSource(
        FileImage(File(path)),
        resizable: true,
        localPath: path,
      );
    }

    final src = normalizeImageUrl(widget.url);
    if (src == null) return null;
    return _ImageSource(
      // 图片 CDN 防盗链：不带 Referer 会 403（超星图片尤其明显）。
      // 传原始 url：归一化已剥掉 `,{...}`，书源声明的 headers 只能从原串解析。
      NetworkImage(
        src,
        headers: imageHeaders(widget.url, baseHeaders: widget.sourceHeaders),
      ),
      resizable: true,
    );
  }

  /// 重试：清掉这张图的图片缓存，然后重建 `Image` 重新拉取。
  Future<void> _retry() async {
    if (_retrying) return;
    _retrying = true;
    try {
      final source = _source();
      if (source != null) {
        final key = source.resizable
            ? ResizeImage.resizeIfNeeded(
                widget.cacheWidth,
                null,
                source.provider,
              )
            : source.provider;
        // 失败结果可能以 live image 的形式挂在 ImageCache 上（`evict`
        // 默认连 live 一起清），不清掉的话新 `Image` 会立刻拿到同一个错误。
        await key.evict();
      }
      final path = source?.localPath;
      if (path != null) {
        // 本地文件在但解不开：下一次渲染改走网络重拉。
        if (_brokenLocal.length >= 1024) _brokenLocal.clear();
        _brokenLocal.add(path);
      }
    } on Object {
      // 缓存里没有这个键 / 磁盘异常都无所谓：换个 key 的 `Image` 仍会重新加载。
    } finally {
      _retrying = false;
    }
    if (!mounted) return;
    setState(() => _attempt += 1);
  }

  @override
  Widget build(BuildContext context) {
    final source = _source();
    if (source == null) {
      // 相对路径 / 空串：没有基准地址可补，重试也无从下手。
      return widget.errorBuilder(
        context,
        '无效图片地址: ${widget.url}',
        StackTrace.empty,
        null,
      );
    }

    return Image(
      key: ValueKey<int>(_attempt),
      // `Image` 基类没有 cacheWidth（那是 Image.network / Image.file 的便捷参数），
      // 统一用 ResizeImage 包一层，且必须与 `_retry` 里 evict 的键完全一致。
      image: source.resizable
          ? ResizeImage.resizeIfNeeded(widget.cacheWidth, null, source.provider)
          : source.provider,
      width: widget.width,
      height: widget.height,
      fit: widget.fit,
      filterQuality: widget.filterQuality,
      semanticLabel: widget.semanticLabel,
      frameBuilder: widget.frameBuilder,
      // 重建（换尺寸/换主题）时保留上一帧，不要瞬移成空白。
      gaplessPlayback: true,
      errorBuilder: (context, error, stackTrace) =>
          widget.errorBuilder(context, error, stackTrace, _retry),
    );
  }
}
