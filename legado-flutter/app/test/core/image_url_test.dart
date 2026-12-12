import 'package:flutter_test/flutter_test.dart';
import 'package:legado/core/image_url.dart';

void main() {
  group('normalizeImageUrl', () {
    test('协议相对地址补 https，HTML 实体解开', () {
      expect(
        normalizeImageUrl('//cdn.test/a.jpg?x=1&amp;y=2'),
        'https://cdn.test/a.jpg?x=1&y=2',
      );
    });

    test('相对路径与非 http 协议不接受', () {
      expect(normalizeImageUrl('/img/a.jpg'), isNull);
      expect(normalizeImageUrl('data:image/png;base64,AA'), isNull);
      expect(normalizeImageUrl(null), isNull);
    });
  });

  group('imageHeaders', () {
    test('用图片自身的 origin 作 Referer，能过常见 CDN 防盗链', () {
      final headers = imageHeaders('https://p.ananas.chaoxing.com/star3/a.jpg');
      expect(headers['Referer'], 'https://p.ananas.chaoxing.com/');
      expect(headers['User-Agent'], contains('Mozilla/5.0'));
    });

    test('书源在图片 URL 尾部声明的 headers 生效（原版语法）', () {
      final headers = imageHeaders(
          'https://t1.nhentai.net/galleries/1/thumb.webp,'
          '{"headers":{"Referer":"https://nhentai.net/"}}');
      expect(headers['Referer'], 'https://nhentai.net/');
      // 不声明时回退到自身 origin；代码里不再有按站点的覆盖表。
      expect(imageHeaders('https://s1.gimg.top/abc')['Referer'],
          'https://s1.gimg.top/');
    });

    test('同一组头复用同一 Map 实例（NetworkImage 缓存键稳定）', () {
      final a = imageHeaders('https://cdn.test/a.jpg,{"headers":{"Cookie":"a=b"}}');
      final b = imageHeaders('https://cdn.test/b.jpg,{"headers":{"Cookie":"a=b"}}');
      expect(identical(a, b), isTrue);
    });

    test('三层合并：软件默认 < 书源 header 字段 < URL 处 headers', () {
      final headers = imageHeaders(
        'https://cdn.test/a.jpg,{"headers":{"Referer":"https://url-level/"}}',
        baseHeaders: {'Cookie': 'sid=1', 'Referer': 'https://source-level/'},
      );
      // URL 处最高
      expect(headers['Referer'], 'https://url-level/');
      // 书源层新增
      expect(headers['Cookie'], 'sid=1');
      // 软件默认 UA 仍在
      expect(headers['User-Agent'], contains('Mozilla/5.0'));
    });

    test('书源 header 字段覆盖软件默认 Referer（书源层高于默认层）', () {
      final headers = imageHeaders(
        'https://cdn.test/a.jpg',
        baseHeaders: {'Referer': 'https://source-level/'},
      );
      expect(headers['Referer'], 'https://source-level/');
    });

    test('带书源层时缓存实例按头内容区分（不会串用上一本书的头）', () {
      final a = imageHeaders('https://cdn.test/a.jpg', baseHeaders: {'X': '1'});
      final b = imageHeaders('https://cdn.test/a.jpg', baseHeaders: {'X': '2'});
      expect(identical(a, b), isFalse);
      expect(a['X'], '1');
      expect(b['X'], '2');
    });

    test('非法地址也带浏览器 UA，但不伪造 Referer', () {
      final headers = imageHeaders('not a url');
      expect(headers.containsKey('Referer'), isFalse);
      expect(headers['User-Agent'], contains('Mozilla/5.0'));
    });
  });
}
