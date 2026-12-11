import 'package:flutter_test/flutter_test.dart';
import 'package:legado/core/widgets/scrambled_reader_image.dart';

/// 图片列表滚动时不闪的前提：同一个「地址 + 带数 + 缓存路径 + 解码宽度」
/// 必须生成**相等**的 provider 实例。
///
/// `Image` 用 provider 的 `==` 判断要不要重新解析，全局 `ImageCache` 也拿它
/// 当键；只要有一项不同（最常见是漏掉 `targetWidth`），滑回来就会重新走一遍
/// 「读盘 → 解码 → 重排」，用户看到的就是内容闪一下。
void main() {
  const url = 'https://cdn.example.com/media/photos/123.jpg';

  test('参数相同即同一个键', () {
    final a = ScrambledImageProvider(
      url: url,
      bands: 7,
      localPath: r'C:\cache\a.jpg',
      targetWidth: 1080,
    );
    final b = ScrambledImageProvider(
      url: url,
      bands: 7,
      localPath: r'C:\cache\a.jpg',
      targetWidth: 1080,
    );
    expect(a, equals(b));
    expect(a.hashCode, b.hashCode);
  });

  test('带数 / 缓存路径 / 解码宽度任一不同都不是同一个键', () {
    final base = ScrambledImageProvider(
      url: url,
      bands: 7,
      localPath: r'C:\cache\a.jpg',
      targetWidth: 1080,
    );
    expect(
      base ==
          ScrambledImageProvider(
            url: url,
            bands: 8,
            localPath: r'C:\cache\a.jpg',
            targetWidth: 1080,
          ),
      isFalse,
    );
    expect(
      base ==
          ScrambledImageProvider(
            url: url,
            bands: 7,
            localPath: r'C:\cache\b.jpg',
            targetWidth: 1080,
          ),
      isFalse,
    );
    // 这条最关键：同一张图按不同宽度解码，缓存里必须是两份，
    // 否则要么糊（拿了小图）、要么白占内存（拿了原图）。
    expect(
      base ==
          ScrambledImageProvider(
            url: url,
            bands: 7,
            localPath: r'C:\cache\a.jpg',
            targetWidth: 720,
          ),
      isFalse,
    );
  });

  test('还原缓存在原始缓存同目录，带版本后缀（v1 几何错误必须失效）', () {
    final provider = ScrambledImageProvider(
      url: url,
      bands: 7,
      localPath: r'C:\cache\a.jpg',
    );
    expect(provider.fixedPath, r'C:\cache\a.jpg.unscrambled.v2.png');
  });

  test('没有本地缓存时不产生还原文件路径', () {
    final provider = ScrambledImageProvider(url: url, bands: 7);
    expect(provider.fixedPath, isNull);
    final empty = ScrambledImageProvider(url: url, bands: 7, localPath: '');
    expect(empty.fixedPath, isNull);
  });
}
