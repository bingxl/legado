import 'package:legado_core/src/util/image_url.dart';
import 'package:test/test.dart';

void main() {
  group('parseImageUrl / normalizeImageUrl', () {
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

    test('原版 `,{...}` 选项被剥离，URL 仍是纯地址', () {
      expect(
        normalizeImageUrl('https://cdn.test/a.jpg,{"headers":{"Referer":"https://x/"}}'),
        'https://cdn.test/a.jpg',
      );
    });
  });

  group('图片请求头', () {
    test('默认 Referer = 图片自身 origin，带浏览器 UA', () {
      final p = parseImageUrl('https://p.ananas.chaoxing.com/star3/a.jpg');
      expect(p.headers['Referer'], 'https://p.ananas.chaoxing.com/');
      expect(p.headers['User-Agent'], contains('Mozilla/5.0'));
    });

    test('书源 headers 覆盖默认 Referer，并可加任意头（原版语法）', () {
      final p = parseImageUrl(
        'https://t1.nhentai.net/galleries/1/thumb.webp,'
        '{"headers":{"Referer":"https://nhentai.net/","Cookie":"a=b;"}}',
      );
      expect(p.url, 'https://t1.nhentai.net/galleries/1/thumb.webp');
      expect(p.headers['Referer'], 'https://nhentai.net/');
      expect(p.headers['Cookie'], 'a=b;');
      expect(p.headers['User-Agent'], contains('Mozilla/5.0'));
    });

    test('漫蛙图床由书源声明来源站 Referer，代码里无覆盖表', () {
      final p = parseImageUrl(
        'https://s1.gimg.top/abc,{"headers":{"Referer":"https://manwame.com/"}}',
      );
      expect(p.headers['Referer'], 'https://manwame.com/');
      // 同一图床若不声明，则回退到自身 origin（不再硬编码站点）。
      final bare = parseImageUrl('https://s1.gimg.top/abc');
      expect(bare.headers['Referer'], 'https://s1.gimg.top/');
    });

    test('非法地址仍带 UA，但不伪造 Referer', () {
      final p = parseImageUrl('not a url');
      expect(p.url, isNull);
      expect(p.headers.containsKey('Referer'), isFalse);
      expect(p.headers['User-Agent'], contains('Mozilla/5.0'));
    });

    test('headerKey 只由头内容决定（同内容不同顺序键稳定）', () {
      final a = parseImageUrl('https://cdn.test/a.jpg,{"headers":{"Referer":"https://x/","Cookie":"a=b"}}');
      final b = parseImageUrl('https://cdn.test/a.jpg,{"headers":{"Cookie":"a=b","Referer":"https://x/"}}');
      expect(a.headerKey, b.headerKey);
    });

    test('三层合并：软件默认 < 书源 header 字段 < 图片 URL 处 headers', () {
      final url = 'https://cdn.test/a.jpg,{"headers":{"X-From-Url":"yes"}}';
      final p = parseImageUrl(url, baseHeaders: {
        'Cookie': 'sid=1',
        'Referer': 'https://source.example/',
      });
      // 第 2 层覆盖第 1 层的 Referer
      expect(p.headers['Referer'], 'https://source.example/');
      // 第 2 层新增的头
      expect(p.headers['Cookie'], 'sid=1');
      // 第 3 层新增的头
      expect(p.headers['X-From-Url'], 'yes');
      // 第 1 层的 UA 仍在
      expect(p.headers['User-Agent'], contains('Mozilla/5.0'));
    });

    test('第 3 层覆盖第 2 层（同一逻辑头，URL 处最高）', () {
      final p = parseImageUrl(
        'https://cdn.test/a.jpg,{"headers":{"Referer":"https://url-level/"}}',
        baseHeaders: {'Referer': 'https://source-level/'},
      );
      expect(p.headers['Referer'], 'https://url-level/');
    });

    test('大小写不敏感合并：书源写 referer 不会与默认 Referer 并存', () {
      final p = parseImageUrl(
        'https://cdn.test/a.jpg',
        baseHeaders: {'referer': 'https://lower/', 'user-agent': 'CustomUA'},
      );
      expect(p.headers['referer'], 'https://lower/');
      expect(p.headers['user-agent'], 'CustomUA');
      expect(p.headers.containsKey('Referer'), isFalse);
      expect(p.headers.containsKey('User-Agent'), isFalse);
    });
  });
}
