import 'package:legado_core/legado_core.dart' show rewriteImgTags, scanImgTags;
import 'package:test/test.dart';

void main() {
  group('scanImgTags：对齐原版 AppPattern.imgPattern 的宽松取 src', () {
    test('裸引号 + JSON 选项：整段值不被内层引号截断', () {
      const html = '<img src="https://a.com/x.png,'
          '{"headers":{"Referer":"https://a.com/"}}">';
      final hits = scanImgTags(html);
      expect(hits, hasLength(1));
      expect(
        hits.single.src,
        'https://a.com/x.png,{"headers":{"Referer":"https://a.com/"}}',
      );
      expect(hits.single.attrName, 'src');
      expect(hits.single.start, 0);
      expect(hits.single.end, html.length);
    });

    test('实体形式（jsoup 序列化的输出）：值原样保留', () {
      const html = '<img src="https://a.com/x.png,'
          '{&quot;headers&quot;:{&quot;X-Url-Token&quot;:&quot;xyz&quot;}}">';
      final hits = scanImgTags(html);
      expect(hits.single.src, contains('&quot;X-Url-Token&quot;'));
    });

    test('普通地址：取到收尾引号即停', () {
      const html = '<img class="a" src="https://a.com/x.png" alt="x">';
      final hits = scanImgTags(html);
      expect(hits.single.src, 'https://a.com/x.png');
    });

    test('懒加载：按出现顺序取第一个非空值', () {
      const html = '<img data-src="https://a.com/lazy.png" src="">';
      expect(scanImgTags(html).single.src, 'https://a.com/lazy.png');
      expect(scanImgTags(html).single.attrName, 'data-src');

      const html2 = '<img src="https://a.com/real.png" data-src="https://a.com/lazy.png">';
      expect(scanImgTags(html2).single.src, 'https://a.com/real.png');
    });

    test('无引号值：读到空白或 > 为止', () {
      const html = '<img src=https://a.com/x.png >';
      expect(scanImgTags(html).single.src, 'https://a.com/x.png');
    });

    test('值为空 / 无 src 的标签不返回', () {
      expect(scanImgTags('<img src="" class="a">'), isEmpty);
      expect(scanImgTags('<img class="a">'), isEmpty);
      expect(scanImgTags('没有图片'), isEmpty);
    });

    test('引号未闭合（半截 JSON）：跳过该标签，不产生半截地址', () {
      const html = '<img src="https://a.com/x.png,{"headers">';
      expect(scanImgTags(html), isEmpty);
    });

    test('多张图按原文顺序定位', () {
      const html = 'A<img src="https://a.com/1.png">B'
          '<img src="https://a.com/2.png,{"headers":{"a":"b"}}">C';
      final hits = scanImgTags(html);
      expect(hits, hasLength(2));
      expect(hits[0].src, 'https://a.com/1.png');
      expect(hits[1].src, 'https://a.com/2.png,{"headers":{"a":"b"}}');
      expect(html.substring(hits[0].start, hits[0].end),
          '<img src="https://a.com/1.png">');
      expect(html.substring(hits[1].start, hits[1].end),
          '<img src="https://a.com/2.png,{"headers":{"a":"b"}}">');
    });

    test('嵌套一层的 JSON 头也能吃下（原版正则只到这里）', () {
      const html = '<img src="https://a.com/x.png,'
          '{"headers":{"a":{"b":"c"}}}">';
      expect(scanImgTags(html).single.src, endsWith('}}}'));
    });
  });

  group('rewriteImgTags', () {
    test('替换命中、保留未命中与前后文本', () {
      const html = 'x<img src="https://a.com/1.png">y<img class="b">z';
      final out = rewriteImgTags(
        html,
        scanImgTags(html),
        (hit) => '<img src="ABS">',
      );
      expect(out, 'x<img src="ABS">y<img class="b">z');
    });

    test('返回空串表示删掉该标签', () {
      const html = 'a<img src="https://a.com/1.png">b';
      expect(
        rewriteImgTags(html, scanImgTags(html), (_) => ''),
        'ab',
      );
    });

    test('没有命中时原样返回', () {
      const html = '<p>纯文本</p>';
      expect(rewriteImgTags(html, scanImgTags(html), (_) => 'X'), html);
    });
  });
}
