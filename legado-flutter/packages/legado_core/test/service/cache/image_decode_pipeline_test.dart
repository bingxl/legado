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

    test('像素变换只对命中规则的图下发计划，带数由地址推算', () async {
      // 同章混排两类地址：只有 sr:1 需要还原，明文图不能带 plan。
      // 正文用 @js: 直接产出两段 <img>，避免依赖站点 HTML 结构。
      const token = 'YS9iLzAwMDAzLndlYnA';
      final body = "<img src=\"$base/m/wm:0/sr:1/$token.webp\">"
          "<img src=\"$base/m/wm:0/sr:0/$token.webp\">";
      final bookId = seedBook(
        '$base/s3',
        jsonEncode(<String, Object?>{
          'content': "@js:return '${body.replaceAll("'", r"\'")}'",
          'imageDecode': "src.indexOf('/sr:1/') >= 0"
              " ? '{\"op\":\"bandUnshuffle\"}' : ''",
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
      final value = (entry.value as Map).cast<String, Object?>();
      expect(value['op'], 'bandUnshuffle');
      // token 的 md5 末两位决定带数，与 ImageScramble 的期望值一致。
      expect(value['bands'], 10);
    });
  });
}
