import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:legado_core/src/kernel/errors.dart';
import 'package:legado_core/src/kernel/module.dart';
import 'package:legado_core/src/kernel/registry.dart';
import 'package:legado_core/src/service/export/export_module.dart';
import 'package:legado_core/src/service/reader/reader_module.dart';
import 'package:legado_core/src/service/shelf/shelf_module.dart';
import 'package:legado_core/src/service/source/source_fetch_module.dart';
import 'package:legado_core/src/service/source/source_module.dart';
import 'package:legado_core/src/store/store.dart';
import 'package:test/test.dart';

/// 书架导出链路测试：书源 → 目录 → 正文（含图片）→ EPUB3 包。
void main() {
  late Directory home;
  late StoreModule store;
  late ShelfModule shelf;
  late SourceModule source;
  late SourceFetchModule fetch;
  late ReaderModule reader;
  late ExportModule export;
  late Registry registry;
  late HttpServer server;
  late String base;

  LegadoContext ctx() =>
      LegadoContext(homeDir: home.path, version: 'test', host: 'test');

  setUp(() async {
    home = await Directory.systemTemp.createTemp('legado-export');
    store = StoreModule();
    await store.migrate(ctx());
    registry = Registry();
    shelf = ShelfModule();
    shelf.register(registry, ctx());
    source = SourceModule();
    source.register(registry, ctx());
    fetch = SourceFetchModule();
    fetch.register(registry, ctx());
    reader = ReaderModule();
    reader.register(registry, ctx());
    export = ExportModule();
    export.register(registry, ctx());

    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      final response = request.response;
      final path = request.uri.path;
      const png = <int>[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
      // 防盗链图床：只认「书源 header」里的 X-Src-Token（默认头里没有它）。
      if (path == '/img/guarded.png') {
        if (request.headers.value('X-Src-Token') != 'abc') {
          response.statusCode = HttpStatus.forbidden;
          await response.close();
          return;
        }
        response.headers.contentType = ContentType('image', 'png');
        response.add(png);
        await response.close();
        return;
      }
      // 防盗链图床：只认「图片 URL 尾部 `,{"headers":…}`」里的 X-Url-Token。
      // 这条链以前是坏的（导出自己拼 Referer，忽略书源 header 与 URL 选项）。
      if (path == '/img/urlopt.png') {
        if (request.headers.value('X-Url-Token') != 'xyz') {
          response.statusCode = HttpStatus.forbidden;
          await response.close();
          return;
        }
        response.headers.contentType = ContentType('image', 'png');
        response.add(png);
        await response.close();
        return;
      }
      // 永远 403：用于验证单图失败时保留外链、不影响整本导出。
      if (path == '/img/denied.png') {
        response.statusCode = HttpStatus.forbidden;
        await response.close();
        return;
      }
      if (path == '/cover.jpg' || path == '/img/1.png') {
        response.headers.contentType = ContentType('image', 'png');
        response.add(png);
        await response.close();
        return;
      }
      response.headers.contentType = ContentType('text', 'html', charset: 'utf-8');
      final body = switch (path) {
        '/info' =>
          '<h1 class="name">导出测试书</h1><span>作者甲</span>'
          '<img class="cover" src="/cover.jpg">'
          '<a class="toc" href="/toc">目录</a>',
        '/toc' => '''<ul>
<li><a href="/ch/1">第一章 起</a></li>
<li><a href="/ch/2">第二章 承</a></li></ul>''',
        // 三张图：靠书源 header 过防盗链、靠图片 URL 尾部 `,{"headers":…}`
        // 过防盗链、以及永远 403（确认单图失败只降级成外链，不中断导出）。
        //
        // 页面里必须写 `&quot;`：这是 jsoup 序列化属性值的输出形态，也是
        // 真实书源命中 CSS `@html` 时内核拿到的样子（裸引号由 `@js:`
        // 直接拼 HTML 时才会出现，两条路径都必须支持）。
        '/ch/1' =>
          '<div id="content">正文一'
              '<img src="$base/img/guarded.png">'
              '<img src="$base/img/urlopt.png,'
              '{&quot;headers&quot;:{&quot;X-Url-Token&quot;:&quot;xyz&quot;}}">'
              '<img src="$base/img/denied.png">'
              '</div>',
        '/ch/2' => '<div id="content">正文二<script>bad()</script></div>',
        _ => '<html></html>',
      };
      response.write(body);
      await response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await export.close();
    await reader.close();
    await fetch.close();
    await source.close();
    await shelf.close();
    await store.close();
    if (home.existsSync()) home.deleteSync(recursive: true);
  });

  Future<Object?> call(String method, [List<Object?> args = const []]) =>
      registry.invoke(method, args);

  Future<Map<String, Object?>> callMap(String method,
          [List<Object?> args = const []]) async =>
      (await call(method, args) as Map).cast<String, Object?>();

  Future<int> addSourceAndBook() async {
    final raw = jsonEncode(<String, Object?>{
      'bookSourceUrl': base,
      'bookSourceName': '导出源',
      'bookSourceGroup': '测试',
      'enabled': true,
      // 书源级 header：导出的图片必须吃到它，否则防盗链图床全 403。
      'header': jsonEncode(<String, Object?>{'X-Src-Token': 'abc'}),
      'ruleBookInfo': jsonEncode({
        'name': 'h1.name@text',
        'author': 'span@text',
        'coverUrl': 'img.cover@src',
        'tocUrl': '.toc@href',
      }),
      'ruleToc': jsonEncode({
        'chapterList': 'li',
        'chapterName': 'a@text',
        'chapterUrl': 'a@href',
      }),
      'ruleContent': jsonEncode({'content': '#content@html'}),
    });
    final saved = await callMap('Source.Save', [
      0,
      '导出源',
      '测试',
      base,
      '',
      raw,
      true,
      0,
    ]);
    final sourceId = saved['id'] as int;
    final preview = await callMap('Source.PreviewBook', [
      sourceId,
      '$base/info',
      '',
      '',
      '{}',
    ]);
    expect(preview['error'], isNull);
    final added = await callMap('Source.AddToShelf', [
      sourceId,
      '$base/info',
      '${preview['name']}',
      '${preview['author']}',
      '{}',
      0,
    ]);
    expect(added['error'], isNull);
    return (await call('Shelf.ListBooks', [0]) as List).first['id'] as int;
  }

  test('依赖与两个方法已注册', () {
    expect(export.name, 'export');
    expect(export.dependsOn, containsAll(<String>['store', 'reader']));
    expect(
      registry.all.map((m) => m.name),
      containsAll(<String>['Export.Formats', 'Export.Book']),
    );
  });

  test('Formats 列出 EPUB 已实现、其他格式接口预留', () async {
    final formats = await call('Export.Formats') as List;
    expect(formats.length, greaterThanOrEqualTo(4));
    final byId = {
      for (final f in formats.cast<Map<String, Object?>>())
        '${f['id']}': f['implemented'],
    };
    expect(byId['epub'], isTrue);
    expect(byId['txt'], isFalse);
    expect(byId['pdf'], isFalse);
    expect(byId['mobi'], isFalse);
  });

  test('非 EPUB 格式返回 NOT_IMPLEMENTED 而不是静默空文件', () async {
    final id = await addSourceAndBook();
    for (final format in ['txt', 'pdf', 'mobi']) {
      try {
        await call('Export.Book', [id, format, home.path]);
        fail('格式 $format 应当抛 NOT_IMPLEMENTED');
      } on LegadoException catch (e) {
        expect(e.code, ErrorCode.notImplemented);
      }
    }
  });

  test('导出 EPUB：zip 结构、正文、图片内嵌、目录齐备', () async {
    final id = await addSourceAndBook();
    final result = await callMap('Export.Book', [id, '', '']);
    expect(result['format'], 'epub');
    expect(result['chapters'], 2);

    final file = File('${result['path']}');
    expect(file.existsSync(), isTrue);
    final archive = ZipDecoder().decodeBytes(await file.readAsBytes());

    // mimetype 必须是第一个条目且不压缩。
    expect(archive.files.first.name, 'mimetype');
    expect(archive.files.first.compression, CompressionType.none);
    expect(utf8.decode(archive.files.first.content as List<int>),
        'application/epub+zip');

    final names = archive.files.map((f) => f.name).toList();
    expect(names, contains('META-INF/container.xml'));
    expect(names, contains('OEBPS/content.opf'));
    expect(names, contains('OEBPS/nav.xhtml'));
    expect(names, contains('OEBPS/toc.ncx'));
    expect(names, contains('OEBPS/cover.xhtml'));
    expect(names.where((n) => n.startsWith('OEBPS/images/')).length,
        greaterThanOrEqualTo(2)); // 封面 + 正文图片

    String content(String name) =>
        utf8.decode(archive.files.firstWhere((f) => f.name == name).content as List<int>);

    final opf = content('OEBPS/content.opf');
    expect(opf, contains('version="3.0"'));
    expect(opf, contains('导出测试书'));
    expect(opf, contains('properties="cover-image"'));
    expect(opf, contains('ch0'));
    expect(opf, contains('ch1'));

    final chapter1 = content('OEBPS/text/chapter_0000.xhtml');
    expect(chapter1, contains('正文一'));
    expect(chapter1, contains('../images/img_'));
    final chapter2 = content('OEBPS/text/chapter_0001.xhtml');
    expect(chapter2, contains('正文二'));
    // 网页脚本不应被带进离线 EPUB。
    expect(chapter2, isNot(contains('bad()')));
    expect(chapter2, isNot(contains('<script')));

    final nav = content('OEBPS/nav.xhtml');
    expect(nav, contains('第一章 起'));
    expect(nav, contains('第二章 承'));
  });

  test('导出插图吃书源 header 与图片 URL 尾部 headers，单图失败只降级成外链', () async {
    final id = await addSourceAndBook();
    final result = await callMap('Export.Book', [id, '', '']);
    final archive =
        ZipDecoder().decodeBytes(await File('${result['path']}').readAsBytes());

    // 封面 + guarded + urlopt 两张插图；永远 403 的那张不入包。
    final images = archive.files
        .map((f) => f.name)
        .where((n) => n.startsWith('OEBPS/images/'))
        .toList();
    expect(images, hasLength(3));

    final chapter = utf8.decode(
      archive.files
          .firstWhere((f) => f.name == 'OEBPS/text/chapter_0000.xhtml')
          .content as List<int>,
    );
    // 两张图都改成了包内路径 = 都下载成功：一张靠书源 `header` 的
    // X-Src-Token，一张靠图片 URL 尾部 `,{"headers":…}` 的 X-Url-Token。
    expect('../images/img_'.allMatches(chapter).length, 2);
    // 403 那张保留原始外链：单图失败只降级，不中断整本导出。
    expect(chapter, contains('denied.png'));
  });

  test('未知书 ID 返回 NOT_FOUND', () async {
    try {
      await call('Export.Book', [99999, 'epub', '']);
      fail('应当抛 NOT_FOUND');
    } on LegadoException catch (e) {
      expect(e.code, ErrorCode.notFound);
    }
  });
}
