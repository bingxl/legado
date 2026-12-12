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
    this.sourceHeaders = const <String, String>{},
  });

  final String url;

  /// 带数（由书源声明或内核按地址推算），必须 > 1 才有意义。
  final int bands;

  /// 书源 `header` 字段（书源层请求头），优先级低于 URL 处的 `headers`。
  final Map<String, String> sourceHeaders;

  /// 请求头的稳定字符串键：Map 是身份哈希，直接进 `hashCode` 会让同内容的
  /// 两个 provider 各自重新下载。
  String get _sourceHeaderKey {
    final keys = sourceHeaders.keys.toList()..sort();
    return keys.map((k) => '$k:${sourceHeaders[k]}').join('\n');
  }

  /// 内核已落盘的原始（仍是乱序的）图片路径；有它就先读本地，断网也能还原。
  final String? localPath;

  /// 解码宽度上限（像素）。列表里图片按屏幕宽显示，按原图尺寸解码纯属浪费：
  /// 一张 1080×16000 的条漫原图 69MB，降采样后只有 7MB 左右。
  final int? targetWidth;

  /// 还原结果的文件名。
  ///
  /// 必须带版本号：v1 缓存是「先降采样、再按缩放高度分带」的产物，几何已经
  /// 错了（见 `bandSlices` 的说明）。沿用旧文件名会让升级后的用户继续看到
  /// 错位图，而且永远不会重算。
  String? get fixedPath {
    final path = localPath;
    if (path == null || path.isEmpty) return null;
    return '$path.unscrambled.v2.png';
  }

  /// 旧版还原缓存的路径，升级后顺手删掉（几何错误，留着只占空间）。
  String? get _legacyFixedPath {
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
      final legacy = key._legacyFixedPath;
      if (legacy != null) unawaited(_deleteQuietly(legacy));
      final restored = await _readFixed(fixedPath, decode);
      if (restored != null) return ImageInfo(image: restored);
    }

    // 2) 原始字节 → 解码（按显示宽度降采样）→ 逐带重排。
    final bytes = await _sourceBytes(key);
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    // 降采样前必须记住原图尺寸：带几何定义在原图坐标里，缩放后只能等比映射，
    // 不能拿缩放高度重新整除（那会让每条带的边界偏移 1~4px）。
    ui.Size? intrinsicSize;
    final codec = await _instantiate(
      key,
      decode,
      buffer,
      onIntrinsicSize: (size) => intrinsicSize = size,
    );
    final ui.Image source;
    try {
      final frame = await codec.getNextFrame();
      source = frame.image;
    } finally {
      codec.dispose();
    }

    final ui.Image fixed;
    try {
      fixed = await unscrambleBands(
        source,
        key.bands,
        intrinsicSize: intrinsicSize,
      );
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
    ui.ImmutableBuffer buffer, {
    void Function(ui.Size size)? onIntrinsicSize,
  }) {
    final target = key.targetWidth;
    if (target == null || target <= 0) return decode(buffer);
    return decode(
      buffer,
      getTargetSize: (int intrinsicWidth, int intrinsicHeight) {
        onIntrinsicSize?.call(
          ui.Size(intrinsicWidth.toDouble(), intrinsicHeight.toDouble()),
        );
        final width = target < intrinsicWidth ? target : intrinsicWidth;
        return ui.TargetImageSize(width: width);
      },
    );
  }

  static Future<void> _deleteQuietly(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } on Object {
      // 删不掉只是多占一点空间。
    }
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
      // 传原始 url：归一化已剥掉 `,{...}`，书源声明的 headers 只能从原串解析。
      imageHeaders(key.url, baseHeaders: key.sourceHeaders)
          .forEach(request.headers.set);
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
        other.targetWidth == targetWidth &&
        other._sourceHeaderKey == _sourceHeaderKey;
  }

  @override
  int get hashCode => Object.hash(
        url,
        bands,
        localPath,
        targetWidth,
        _sourceHeaderKey,
      );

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
    this.sourceHeaders = const <String, String>{},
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

  /// 书源 `header` 字段（来自 `Reader.GetContent.imageHeaders`）。
  final Map<String, String> sourceHeaders;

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
        sourceHeaders: sourceHeaders,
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

/// 一条带的重排参数：目标区间与源区间（左闭右开，坐标系同一个）。
@immutable
class BandSlice {
  const BandSlice(this.dstTop, this.dstBottom, this.srcTop, this.srcBottom);

  final int dstTop;
  final int dstBottom;
  final int srcTop;
  final int srcBottom;

  int get dstHeight => dstBottom - dstTop;
  int get srcHeight => srcBottom - srcTop;

  @override
  String toString() =>
      'BandSlice(dst=$dstTop..$dstBottom, src=$srcTop..$srcBottom)';
}

/// 计算分带几何：`bands` 条带从源图底部往上取，依次画到顶部往下。
///
/// 站点语义：`q = H ~/ bands`、`g = H % bands`，**余数归第一条带**
/// （目标最上方那条，源图最下方那条），其余每条高 `q`。目标边界是
/// `D[i] = i*q + (i>0 ? g : 0)`，源边界是 `S[j] = j*q`（最后一条补到 `H`）。
///
/// **几何必须定义在原图坐标里**：图片会按显示宽度降采样，缩放后的高度与原图
/// 高度不成整数倍。若直接拿缩放高度重新 `~/ bands` 分带，每条带的边界都会
/// 相对原图偏移 1~4px（缩放比越大偏得越多），表现为「画面中间一条一条的
/// 横向错位」。这里先把边界算在原图坐标，再等比映射并取整，缩放前后几何一致。
///
/// [intrinsicHeight] 为解码前的原图高度；为 null 表示没有降采样。
/// 返回空列表表示无需还原（带数非法或图比带数还矮）。
List<BandSlice> bandSlices({
  required int height,
  required int bands,
  int? intrinsicHeight,
}) {
  if (height <= 0 || bands <= 1) return const [];
  final h = (intrinsicHeight != null && intrinsicHeight > 0)
      ? intrinsicHeight
      : height;
  if (h < bands) return const [];
  final q = h ~/ bands;
  final g = h % bands;
  final scale = height / h;
  int edge(int y) => (y * scale).round();

  final dstEdges = [
    for (var i = 0; i <= bands; i++) edge(i * q + (i > 0 ? g : 0)),
  ];
  final srcEdges = [for (var j = 0; j < bands; j++) edge(j * q), edge(h)];

  final out = <BandSlice>[];
  for (var i = 0; i < bands; i++) {
    final dstTop = dstEdges[i];
    final dstBottom = dstEdges[i + 1];
    if (dstBottom <= dstTop) continue;
    out.add(
      BandSlice(
        dstTop,
        dstBottom,
        srcEdges[bands - 1 - i],
        srcEdges[bands - i],
      ),
    );
  }
  return out;
}

/// 按站点算法把倒序带重排：从底部往上取带，画到顶部往下。
///
/// 抽成顶层函数是为了能单测：`bands <= 1` 或尺寸非法时原样返回，调用方自己
/// 负责 dispose。
Future<ui.Image> unscrambleBands(
  ui.Image source,
  int bands, {
  ui.Size? intrinsicSize,
}) async {
  final width = source.width;
  final height = source.height;
  if (width <= 0 || height <= 0 || bands <= 1) return source;

  final slices = bandSlices(
    height: height,
    bands: bands,
    intrinsicHeight: intrinsicSize?.height.round(),
  );
  if (slices.isEmpty) return source;

  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final paint = Paint()..filterQuality = FilterQuality.medium;

  for (final slice in slices) {
    canvas.drawImageRect(
      source,
      Rect.fromLTWH(
        0,
        slice.srcTop.toDouble(),
        width.toDouble(),
        slice.srcHeight.toDouble(),
      ),
      Rect.fromLTWH(
        0,
        slice.dstTop.toDouble(),
        width.toDouble(),
        slice.dstHeight.toDouble(),
      ),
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
