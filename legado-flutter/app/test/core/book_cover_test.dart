import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado/core/image_url.dart';
import 'package:legado/core/widgets/book_cover.dart';

void main() {
  group('normalizeImageUrl', () {
    test('http/https 绝对地址原样保留', () {
      expect(
        normalizeImageUrl(' https://p6.ecombdimg.com/a.jpg '),
        'https://p6.ecombdimg.com/a.jpg',
      );
      expect(
        normalizeImageUrl('http://yumanhua.com/static/a.jpg'),
        'http://yumanhua.com/static/a.jpg',
      );
    });

    test('协议相对地址补 https', () {
      expect(normalizeImageUrl('//cdn.example.com/a.jpg'),
          'https://cdn.example.com/a.jpg');
    });

    test('还原 HTML 实体，避免签名参数被截断', () {
      expect(
        normalizeImageUrl('https://cdn.example.com/a.jpg?x=1&amp;y=2'),
        'https://cdn.example.com/a.jpg?x=1&y=2',
      );
    });

    test('空串、相对路径、非 http 协议返回 null', () {
      expect(normalizeImageUrl(null), isNull);
      expect(normalizeImageUrl('  '), isNull);
      expect(normalizeImageUrl('/img/a.jpg'), isNull);
      expect(normalizeImageUrl('a.jpg'), isNull);
      expect(normalizeImageUrl('data:image/png;base64,AAAA'), isNull);
      expect(normalizeImageUrl('file:///tmp/a.jpg'), isNull);
    });
  });

  test('相同 URL 的封面请求复用同一headers实例，避免缓存键漂移', () {
    const url = 'https://cdn.example.com/a.jpg';
    final first = imageHeaders(url);
    final second = imageHeaders(url);

    expect(identical(first, second), isTrue);
    // NetworkImage 的 hashCode 直接对 headers 取哈希；普通 Map 的 hashCode
    // 是身份哈希，实例不同就会让 ImageCache 判成不同图片。
    expect(
      NetworkImage(url, headers: first).hashCode,
      NetworkImage(url, headers: second).hashCode,
    );
  });

  test('封面 provider 跨帧相等 —— 同步绘制缓存才命中', () {
    const url = 'https://cdn.example.com/a.jpg';
    ImageProvider build(int cacheWidth) => ResizeImage.resizeIfNeeded(
      cacheWidth,
      null,
      NetworkImage(url, headers: imageHeaders(url)),
    );

    // 每帧都会重建 provider：只有 == 与 hashCode 都一致，DecodedCoverCache
    // 才拿得到上一次解码出来的那张图，首帧才能不闪兜底图。
    expect(build(160), build(160));
    expect(build(160).hashCode, build(160).hashCode);
  });

  test('解码缓存只认已登记过的 provider', () {
    const url = 'https://cdn.example.com/a.jpg';
    final provider = ResizeImage.resizeIfNeeded(
      160,
      null,
      NetworkImage(url, headers: imageHeaders(url)),
    );
    expect(DecodedCoverCache.contains(provider), isFalse);
    expect(DecodedCoverCache.get(provider), isNull);
  });

  testWidgets('没有可用封面时用书名首字兜底', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: BookCover(name: '斗破苍穹', url: '', width: 80, height: 110),
          ),
        ),
      ),
    );

    expect(find.text('斗'), findsOneWidget);
  });

  group('解码尺寸对齐显示尺寸', () {
    testWidgets('显式 width 时按 width × dpr 解码', (tester) async {
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: BookCover(
                name: '测试',
                url: 'https://cdn.example.com/a.jpg',
                width: 80,
                height: 110,
              ),
            ),
          ),
        ),
      );

      final image = tester.widget<Image>(find.byType(Image));
      final provider = image.image;
      expect(provider, isA<ResizeImage>(),
          reason: '应包装成 ResizeImage 交给引擎降采样');
      expect((provider as ResizeImage).width, 160);
      expect(provider.height, isNull, reason: '只给宽度，高度按宽高比自动算');
    });

    testWidgets('尺寸由父约束决定时（书架 Grid）同样按约束宽度解码', (tester) async {
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 120,
                height: 210,
                // 书架 `_Cover` 传的就是 double.infinity：宽高都交给父级。
                child: BookCover(
                  name: '测试',
                  url: 'https://cdn.example.com/a.jpg',
                  width: double.infinity,
                  height: double.infinity,
                ),
              ),
            ),
          ),
        ),
      );

      final image = tester.widget<Image>(find.byType(Image));
      final provider = image.image;
      expect(provider, isA<ResizeImage>(),
          reason: '无显式尺寸时不得退化成按原图解码');
      // 120dp × 3 = 360px
      expect((provider as ResizeImage).width, 360);
    });

    testWidgets('父约束无界时退回原图解码（不再猜测）', (tester) async {
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: UnconstrainedBox(
              child: BookCover(
                name: '测试',
                url: 'https://cdn.example.com/a.jpg',
              ),
            ),
          ),
        ),
      );

      final image = tester.widget<Image>(find.byType(Image));
      expect(image.image, isA<NetworkImage>(),
          reason: '约束无界时无法估算显示尺寸，交给引擎按原图处理');
    });
  });
}
