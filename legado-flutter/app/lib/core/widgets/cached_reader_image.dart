import 'dart:io';

import 'package:flutter/material.dart';
import 'package:legado_core/legado_core.dart';

import '../image_url.dart';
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

bool _existsCached(String path) {
  if (_knownExisting.contains(path)) return true;
  if (!File(path).existsSync()) return false;
  if (_knownExisting.length >= 1024) _knownExisting.clear();
  _knownExisting.add(path);
  return true;
}

/// 阅读器里的图片：命中内核磁盘缓存时读本地文件，否则走网络（带防盗链头）。
///
/// 网络漫画章、正文插图和全屏看图三处都用这一个组件 —— 之前三处各自
/// `Image.network`，缓存图片补齐后会出现「正文插图读本地、看图页还是联网」
/// 这种半截行为。缓存路径由 `Reader.GetContent.imagePaths` 提供，未命中时
/// 传 null，行为与改动前完全一致。
class CachedReaderImage extends StatelessWidget {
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
  final ImageErrorWidgetBuilder errorBuilder;

  @override
  Widget build(BuildContext context) {
    // 像素级变换：书源声明 `bandUnshuffle` 时由这里还原。判定完全来自内核的
    // plan，App 不认识任何站点 —— 带数由书源写死或内核按地址推算。
    final plan = transform;
    if (plan != null && plan.op == _bandUnshuffle) {
      final bands = plan.bands ?? 0;
      if (bands > 1) {
        return ScrambledReaderImage(
          url: url,
          bands: bands,
          localPath: localPath,
          sourceHeaders: sourceHeaders,
          width: width,
          height: height,
          fit: fit,
          filterQuality: filterQuality,
          // 还原同样要按显示宽度解码：整章几十张原图全尺寸解码会把内存打满，
          // 长图（条漫）尤其致命。
          cacheWidth: cacheWidth,
          semanticLabel: semanticLabel,
          frameBuilder: frameBuilder,
          errorBuilder: errorBuilder,
        );
      }
    }

    final path = localPath;
    if (path != null && path.isNotEmpty) {
      if (_existsCached(path)) {
        return Image.file(
          File(path),
          width: width,
          height: height,
          fit: fit,
          filterQuality: filterQuality,
          cacheWidth: cacheWidth,
          semanticLabel: semanticLabel,
          frameBuilder: frameBuilder,
          errorBuilder: errorBuilder,
          gaplessPlayback: true,
        );
      }
    }

    final src = normalizeImageUrl(url);
    if (src == null) {
      return errorBuilder(context, '无效图片地址: $url', StackTrace.empty);
    }
    return Image.network(
      src,
      // 图片 CDN 防盗链：不带 Referer 会 403（超星图片尤其明显）。
      // 传原始 url：归一化已剥掉 `,{...}`，书源声明的 headers 只能从原串解析。
      headers: imageHeaders(url, baseHeaders: sourceHeaders),
      width: width,
      height: height,
      fit: fit,
      filterQuality: filterQuality,
      cacheWidth: cacheWidth,
      semanticLabel: semanticLabel,
      frameBuilder: frameBuilder,
      errorBuilder: errorBuilder,
      gaplessPlayback: true,
    );
  }
}
