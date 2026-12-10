import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../image_url.dart';

/// 落盘延后多久：图片已经能显示之后再编码 PNG，避免和滚动抢同一线程
/// （一张长图 PNG 编码要几百毫秒，落在滚动中途就是明显掉帧）。
const Duration kScrambledPersistDelay = Duration(milliseconds: 900);

/// 分带倒序图（URL 路径含 `/sr:1/`）的还原。
///
/// 这类图在服务端被切成 N 条横向带**倒序**下发，网页端由 canvas 逐带重绘还原
/// （算法与带数推导见内核 `ImageScramble` 的注释）。直接显示原始字节就是用户
/// 看到的「整页错位、图层重复」——那不是书源里的图片顺序错了，而是单张图本身
/// 是乱序的。
///
/// 还原放在宿主而不是书源规则里：规则跑在 QuickJS 里，没有图像解码能力；
/// 内核又禁止依赖 Flutter，拿不到 `dart:ui`。
///
/// **为什么做成 ImageProvider 而不是自己 setState 管 `ui.Image`**：
/// 1. provider 实例就是全局 `ImageCache` 的键 —— 列表把一页滑出视口回收掉，
///    再滑回来时能从缓存**同步**取到已解码的图，不会先白一帧再出现；
/// 2. 解码结果的释放交给 `ImageCache` 统一淘汰，跟 widget 生命周期解耦，
///    不会因为「Builder 重建 → State 重跑 _load」反复解码同一张图；
/// 3. 只有真正缓存未命中才会走一遍「读盘 → 解码 → 重排」，滚动时不再排队。
class ScrambledImageProvider extends ImageProvider<ScrambledImageProvider> {
  const ScrambledImageProvider({
    required this.url,
    required this.bands,
    this.localPath,
    this.targetWidth,
  });

  final String url;

  /// 带数（由书源声明或内核按地址推算），必须 > 1 才有意义。
  final int bands;

  /// 内核已落盘的原始（仍是乱序的）图片路径；有它就先读本地，断网也能还原。
  final String? localPath;

  /// 解码宽度上限（像素）。列表里图片按屏幕宽显示，按原图尺寸解码纯属浪费：
  /// 一张 1080×16000 的条漫原图 69MB，降采样后只有 7MB 左右。
  final int? targetWidth;

  /// 还原结果的文件名。与上一版实现保持一致，旧缓存继续可用。
  String? get fixedPath {
    final path = localPath;
    if (path == null || path.isEmpty) return null;
    return '$path.unscrambled.png';
  }

  @override
  Future<ScrambledImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<ScrambledImageProvider>(this);

  @override
  ImageStreamCompleter loadImage(
    ScrambledImageProvider key,
    ImageDecoderCallback decode,
  ) {
    final completer = OneFrameImageStreamCompleter(_loadAsync(key, decode));
    assert(() {
      completer.debugLabel = 'ScrambledImage(${key.url}, bands=${key.bands})';
      return true;
    }());
    return completer;
  }

  Future<ImageInfo> _loadAsync(
    ScrambledImageProvider key,
    ImageDecoderCallback decode,
  ) async {
    // 1) 上次已经还原过的文件：直接解码，省掉重排。
    final fixedPath = key.fixedPath;
    if (fixedPath != null) {
      final restored = await _readFixed(fixedPath, decode);
      if (restored != null) return ImageInfo(image: restored);
    }

    // 2) 原始字节 → 解码（按显示宽度降采样）→ 逐带重排。
    final bytes = await _sourceBytes(key);
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final codec = await _instantiate(key, decode, buffer);
    final ui.Image source;
    try {
      final frame = await codec.getNextFrame();
      source = frame.image;
    } finally {
      codec.dispose();
    }

    final ui.Image fixed;
    try {
      fixed = await unscrambleBands(source, key.bands);
    } catch (_) {
      source.dispose();
      rethrow;
    }
    if (!identical(fixed, source)) source.dispose();

    // 落盘只是「下次冷启动更快」的加速缓存，写失败完全不影响本次显示。
    // 用 clone 保住底层句柄：ImageCache 随时可能淘汰原始 image 并 dispose 它。
    if (fixedPath != null) {
      final keep = fixed.clone();
      unawaited(_persistLater(keep, fixedPath));
    }
    return ImageInfo(image: fixed);
  }

  Future<ui.Image?> _readFixed(String path, ImageDecoderCallback decode) async {
    final file = File(path);
    try {
      if (!await file.exists() || await file.length() == 0) return null;
      final bytes = await file.readAsBytes();
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      final codec = await decode(buffer);
      try {
        final frame = await codec.getNextFrame();
        return frame.image;
      } finally {
        codec.dispose();
      }
    } on Object {
      // 还原缓存损坏（写到一半被杀、磁盘异常）：删掉重算，
      // 别让用户对着「加载失败」却无从修复。
      try {
        await file.delete();
      } on Object {
        // 删不掉也无所谓，下面会重新算一遍并尝试覆盖。
      }
      return null;
    }
  }

  Future<ui.Codec> _instantiate(
    ScrambledImageProvider key,
    ImageDecoderCallback decode,
    ui.ImmutableBuffer buffer,
  ) {
    final target = key.targetWidth;
    if (target == null || target <= 0) return decode(buffer);
    return decode(
      buffer,
      getTargetSize: (int intrinsicWidth, int intrinsicHeight) {
        final width = target < intrinsicWidth ? target : intrinsicWidth;
        return ui.TargetImageSize(width: width);
      },
    );
  }

  /// 原始字节：优先内核缓存文件，其次网络（带防盗链头）。
  Future<Uint8List> _sourceBytes(ScrambledImageProvider key) async {
    final path = key.localPath;
    if (path != null && path.isNotEmpty) {
      final file = File(path);
      if (file.existsSync() && file.lengthSync() > 0) return file.readAsBytes();
    }

    final src = normalizeImageUrl(key.url);
    if (src == null) {
      throw StateError('无效图片地址: ${key.url}');
    }
    final client = HttpClient();
    try {
      final request = await client.getUrl(Uri.parse(src));
      imageHeaders(src).forEach(request.headers.set);
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('HTTP ${response.statusCode}', uri: Uri.parse(src));
      }
      return await consolidateHttpClientResponseBytes(response);
    } finally {
      client.close(force: true);
    }
  }

  static Future<void> _persistLater(ui.Image image, String path) async {
    try {
      await Future<void>.delayed(kScrambledPersistDelay);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) return;
      final file = File(path);
      await file.parent.create(recursive: true);
      await file.writeAsBytes(data.buffer.asUint8List(), flush: false);
    } on Object {
      // 还原结果只是加速缓存，写不进去就下次再算。
    } finally {
      image.dispose();
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ScrambledImageProvider &&
        other.url == url &&
        other.bands == bands &&
        other.localPath == localPath &&
        other.targetWidth == targetWidth;
  }

  @override
  int get hashCode => Object.hash(url, bands, localPath, targetWidth);

  @override
  String toString() =>
      'ScrambledImageProvider($url, bands=$bands, w=$targetWidth)';
}

/// 阅读器里可直接使用的分带倒序图组件。
///
/// 内部就是一个 `Image`：缓存、占位、错误回调全部走 Flutter 的图片管线，
/// 这样和 `Image.file` / `Image.network` 的行为（含 `gaplessPlayback`、
/// `frameBuilder` 的 `wasSynchronouslyLoaded`）保持一致。
class ScrambledReaderImage extends StatelessWidget {
  const ScrambledReaderImage({
    super.key,
    required this.url,
    required this.bands,
    this.localPath,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.filterQuality = FilterQuality.high,
    this.cacheWidth,
    this.semanticLabel,
    this.frameBuilder,
    required this.errorBuilder,
  });

  final String url;

  /// 内核给出的带数（2..20）。
  final int bands;

  /// 内核已落盘的原始（仍是乱序的）图片路径；有它就先读本地，断网也能还原。
  final String? localPath;

  final double? width;
  final double? height;
  final BoxFit fit;
  final FilterQuality filterQuality;

  /// 解码宽度上限（像素），与 `Image` 的 `cacheWidth` 同义。
  final int? cacheWidth;

  final String? semanticLabel;
  final ImageFrameBuilder? frameBuilder;
  final ImageErrorWidgetBuilder errorBuilder;

  @override
  Widget build(BuildContext context) {
    return Image(
      image: ScrambledImageProvider(
        url: url,
        bands: bands,
        localPath: localPath,
        targetWidth: cacheWidth,
      ),
      width: width,
      height: height,
      fit: fit,
      filterQuality: filterQuality,
      semanticLabel: semanticLabel,
      frameBuilder: frameBuilder,
      // 重建（换尺寸/换主题）时保留上一帧，不要瞬移成空白。
      gaplessPlayback: true,
      errorBuilder: errorBuilder,
    );
  }
}

/// 按站点算法把倒序带重排：从底部往上取带，画到顶部往下。
///
/// 与 `viewport` chunk 的分支一一对应：第 `i` 条带从源图 `height - (i+1)*bh - g`
/// 取，画到目标 `i*bh + g`；`g = height % bands` 的余数归到第一条（源图最底那条）。
/// 这里用浮点矩形交给 `drawImageRect` 采样，不手工搬像素。
///
/// 抽成顶层函数是为了能单测：`bands <= 1` 或尺寸非法时原样返回，调用方自己
/// 负责 dispose。
Future<ui.Image> unscrambleBands(ui.Image source, int bands) async {
  final width = source.width;
  final height = source.height;
  if (width <= 0 || height <= 0 || bands <= 1) return source;

  final remainder = height % bands;
  final bandHeight = height ~/ bands;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final paint = Paint()..filterQuality = FilterQuality.medium;

  for (var i = 0; i < bands; i++) {
    var h = bandHeight;
    var dy = bandHeight * i;
    final sy = height - bandHeight * (i + 1) - remainder;
    if (i == 0) {
      h += remainder;
    } else {
      dy += remainder;
    }
    canvas.drawImageRect(
      source,
      Rect.fromLTWH(0, sy.toDouble(), width.toDouble(), h.toDouble()),
      Rect.fromLTWH(0, dy.toDouble(), width.toDouble(), h.toDouble()),
      paint,
    );
  }

  final picture = recorder.endRecording();
  try {
    // toImageSync 直接把 Picture 记成 GPU 纹理，不需要「光栅化 → 回读」那一步；
    // toImage 的 readback 在滚动中每张图要几十毫秒，是滑不动的直接原因。
    final image = picture.toImageSync(width, height);
    picture.dispose();
    return image;
  } on Object {
    // 个别后端（软件渲染、部分测试环境）不支持同步出图，退回异步路径。
    try {
      return await picture.toImage(width, height);
    } finally {
      picture.dispose();
    }
  }
}
