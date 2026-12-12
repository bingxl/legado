import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:legado_core/src/domain/domain.dart';
import 'package:legado_core/src/kernel/module.dart';
import 'package:legado_core/src/kernel/registry.dart';
import 'package:legado_core/src/service/cache/cache_module.dart';
import 'package:legado_core/src/service/library/library_module.dart';
import 'package:legado_core/src/service/reader/reader_module.dart';
import 'package:legado_core/src/service/setting/settings_module.dart';
import 'package:legado_core/src/service/shelf/shelf_module.dart';
import 'package:legado_core/src/service/source/source_fetch_module.dart';
import 'package:legado_core/src/store/store.dart';
import 'package:test/test.dart';

/// `imageDecode` 全链路：下载 → 按书源规则处理 → 落盘 → GetContent 下发计划。
///
/// 这是原版 `BookHelp.saveImage`（字节解密）与 `ReadManga`（像素变换声明）
/// 在 Flutter 内核里的等价物。三条路径必须分别成立，否则「明文图被误伤」
/// 或「解密失败整页破图」都会出现。
void main() {
  group('imageDecode 管线', () {
    late Directory home;
    late HttpServer server;
    late String base;
    late StoreModule store;
    late ShelfModule shelf;
    late SourceFetchModule fetch;
    late ReaderModule reader;
    late SettingsModule settings;
    late LibraryModule library;
    late CacheModule cacheModule;
    late Registry registry;

    LegadoContext ctx() =>
        LegadoContext(homeDir: home.path, version: 'test', host: 'test');

    setUp(() async {
      home = await Directory.systemTemp.createTemp('legado-image-decode');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      base = 'http://127.0.0.1:${server.port}';
      server.listen((request) async {
        final path = request.uri.path;
        if (path.startsWith('/img/')) {
          request.response.headers.contentType = ContentType.parse('image/png');
          // 每张图给一段可识别的原始字节，便于断言「是否被解密」。
          request.response.add(utf8.encode('RAW:$path'));
        } else {
          request.response.headers.contentType = ContentType.html;
          request.response.write(
            '<div id="content">'
            '<img src="/img/a.png"><img src="/img/b.png">'
            '</div>',
          );
        }
        await request.response.close();
      });

      store = StoreModule();
      await store.migrate(ctx());
      registry = Registry();
      shelf = ShelfModule();
      shelf.register(registry, ctx());
      settings = SettingsModule();
      settings.register(registry, ctx());
      fetch = SourceFetchModule();
      fetch.register(registry, ctx());
      reader = ReaderModule();
      reader.register(registry, ctx());
      library = LibraryModule();
      library.register(registry, ctx());
      cacheModule = CacheModule();
      cacheModule.register(registry, ctx());
    });

    tearDown(() async {
      await cacheModule.close();
      await library.close();
      await reader.close();
      await fetch.close();
      await settings.close();
      await shelf.close();
      await store.close();
      await server.close(force: true);
      if (home.existsSync()) home.deleteSync(recursive: true);
    });

    Future<Map<String, Object?>> callMap(
      String method, [
      List<Object?> args = const [],
    ]) async =>
        (await registry.invoke(method, args) as Map).cast<String, Object?>();

    /// 建一本书 + 一章，返回 bookId。
    int seedBook(String sourceUrl, String ruleContent) {
      store.daos.bookSource.insert(
        BookSource(
          bookSourceUrl: sourceUrl,
          bookSourceName: '测试源',
          enabled: true,
          ruleContent: ruleContent,
        ),
      );
      final bookUrl = '$sourceUrl/b/1';
      store.daos.book.insert(
        Book(
          bookUrl: bookUrl,
          name: '图片样例',
          author: '测试',
          origin: sourceUrl,
          type: BookType.image,
          totalChapterNum: 1,
        ),
      );
      store.daos.chapter.insert(
        BookChapter(url: '$sourceUrl/c/1', bookUrl: bookUrl, index: 0),
      );
      return store.daos.book.idOf(bookUrl)!;
    }

    Future<void> waitJob() async {
      for (var i = 0; i < 300; i++) {
        final jobs = (await registry.invoke('Cache.Jobs', const []) as List)
            .cast<Map<String, Object?>>();
        if (jobs.isNotEmpty && jobs.first['state'] != 'running') return;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      fail('缓存任务 3 秒内没有结束');
    }

    List<File> chapterImages(int bookId) {
      final dir =
          Directory(p.join(home.path, 'cache', 'chapter', '$bookId', '0'));
      if (!dir.existsSync()) return const [];
      return dir.listSync().whereType<File>().toList();
    }

    test('字节解密在落盘前执行：磁盘上是解密后的字节', () async {
      // 反转字节数组，等价于原版 XOR/对称解密「逐字节改写」这一类规则。
      const js = 'var out = [];'
          'for (var i = result.length - 1; i >= 0; i--) out.push(result[i]);'
          'out';
      final bookId = seedBook(
        '$base/s1',
        jsonEncode(<String, Object?>{
          'content': '#content@html',
          'imageDecode': js,
        }),
      );

      await callMap('Cache.Start', [bookId, 'chapters', [0]]);
      await waitJob();

      final files = chapterImages(bookId);
      expect(files, hasLength(2));
      for (final file in files) {
        final text = utf8.decode(file.readAsBytesSync());
        // 原文 `RAW:/img/x.png` 反转后以 `:WAR` 结尾。
        expect(text.endsWith(':WAR'), isTrue, reason: text);
      }

      // 解密只落盘一次：再次缓存不再联网、也不会二次反转。
      final before = files.map((f) => utf8.decode(f.readAsBytesSync())).toList();
      await callMap('Cache.Start', [bookId, 'chapters', [0]]);
      await waitJob();
      final after = chapterImages(bookId)
          .map((f) => utf8.decode(f.readAsBytesSync()))
          .toList();
      expect(after, before);
    });

    test('解密规则抛错时保留原图，不影响整章可读', () async {
      final bookId = seedBook(
        '$base/s2',
        jsonEncode(<String, Object?>{
          'content': '#content@html',
          'imageDecode': "throw 'boom'",
        }),
      );

      await callMap('Cache.Start', [bookId, 'chapters', [0]]);
      await waitJob();

      final files = chapterImages(bookId);
      expect(files, hasLength(2));
      expect(
        files.every((f) => utf8.decode(f.readAsBytesSync()).startsWith('RAW:')),
        isTrue,
      );

      final content = await callMap('Reader.GetContent', [bookId, 0]);
      expect((content['images'] as List), hasLength(2));
      expect((content['imagePaths'] as Map), hasLength(2));
    });

    test('HTML 属性里的图片头：实体写法完整保留，且正文与 images 同串', () async {
      // 书源在 @js: 里拼 `<img src="URL,{&quot;headers&quot;:{…}}">`。
      // 原版 AppPattern.imgPattern 认这种值；内核取 src 必须同样宽松，
      // 否则会在 `,{` 处截断（症状：图片少几张、正文尾部内容被吞）。
      // 同时锁住「正文里的 src 与 images 列表是同一个串」——缓存按原始
      // URL 做 key，两处不同就会「磁盘有图却仍走网络」。
      final body = '<img src="$base/img/a.png,'
          '{&quot;headers&quot;:{&quot;X-Url-Token&quot;:&quot;xyz&quot;}}">';
      final bookId = seedBook(
        '$base/s4',
        jsonEncode(<String, Object?>{
          'content': "@js:return '${body.replaceAll("'", r"\'")}'",
        }),
      );

      final content = await callMap('Reader.GetContent', [bookId, 0]);
      final images = (content['images'] as List).cast<String>();
      expect(images, hasLength(1));
      expect(images.single, startsWith('$base/img/a.png'));
      expect(images.single, contains(',{"headers":{"X-Url-Token":"xyz"}}'));
      // 正文里保留同一串（尾部选项不剥，由 parseImageUrl 统一解析）。
      expect(
        content['html'] as String,
        contains(',{"headers":{"X-Url-Token":"xyz"}}'),
      );
    });

    test('HTML 属性里的图片头：裸引号写法同样完整保留', () async {
      // 原版 imgPattern 为「值里含裸双引号」专门写了可选分支，书源直接写
      // `<img src="URL,{"headers":{…}}">` 是合法语法。属性正则遇到它会在
      // 第一个内层引号处断掉，这里锁住花括号配平扫描的容错。
      final body = '<img src="$base/img/b.png,'
          '{"headers":{"X-Url-Token":"uvw"}}">';
      final bookId = seedBook(
        '$base/s5',
        jsonEncode(<String, Object?>{
          'content': "@js:return '${body.replaceAll("'", r"\'")}'",
        }),
      );

      final content = await callMap('Reader.GetContent', [bookId, 0]);
      final images = (content['images'] as List).cast<String>();
      expect(images.single, contains(',{"headers":{"X-Url-Token":"uvw"}}'));
    });

    test('像素变换只对命中规则的图下发计划，带数由书源脚本算出', () async {
      // 同章混排两类地址：只有 sr:1 需要还原，明文图不能带 plan。
      // 正文用 @js: 直接产出两段 <img>，避免依赖站点 HTML 结构。
      //
      // 需要还原的那张额外带图片请求头选项：`imageDecode` 脚本必须拿到
      // **纯地址**（带 `,{…}` 会让它取错文件名），而下发计划仍用原始串
      // 作 key（App 归一化后匹配）。
      const token = 'YS9iLzAwMDAzLndlYnA';
      final body = "<img src=\"$base/m/wm:0/sr:1/$token.webp,"
              '{"headers":{"X-T":"1"}}">'
          "<img src=\"$base/m/wm:0/sr:0/$token.webp\">";
      // 带数必须由书源自己算（内核不再按地址猜）：这份脚本就是 rouman5 的
      // 实际写法 —— md5(base64 文件名) 末两位十六进制 % 10 + 5。
      const decodeJs = r'''
(function () {
  var u = String(src || '');
  var p = u.split('?')[0].split('#')[0];
  var segs = p.split('/');
  if (segs.indexOf('sr:1') < 0) return '';
  var name = segs[segs.length - 1];
  var dot = name.lastIndexOf('.');
  var token = dot > 0 ? name.substring(0, dot) : name;
  if (!token) return '';
  var path = java.base64Decode(token);
  if (!path) return '';
  var hex = String(java.md5Encode(path));
  var n = parseInt(hex.substring(hex.length - 2), 16);
  if (isNaN(n)) return '';
  return JSON.stringify({op: 'bandUnshuffle', bands: n % 10 + 5});
})()''';
      final bookId = seedBook(
        '$base/s3',
        jsonEncode(<String, Object?>{
          'content': "@js:return '${body.replaceAll("'", r"\'")}'",
          'imageDecode': decodeJs,
        }),
      );

      final content = await callMap('Reader.GetContent', [bookId, 0]);
      final images = (content['images'] as List?)?.cast<String>() ?? const [];
      expect(images, hasLength(2));

      final plans = content['imagePlans'];
      expect(plans, isA<Map>());
      final map = (plans as Map).cast<String, Object?>();
      expect(map, hasLength(1));
      final entry = map.entries.single;
      expect('${entry.key}', contains('/sr:1/'));
      // key 是原始串（带 `,{…}`）：App 对两边都做归一化再匹配。
      expect('${entry.key}', contains(',{"headers"'));
      final value = (entry.value as Map).cast<String, Object?>();
      expect(value['op'], 'bandUnshuffle');
      // 书源脚本按 md5(base64('a/b/00003.webp')) 末两位 0x23 算出 10。
      // 若脚本拿到的是带 `,{…}` 的整串，token 会算错、这条断言就会失败。
      expect(value['bands'], 10);
    });
  });
}
