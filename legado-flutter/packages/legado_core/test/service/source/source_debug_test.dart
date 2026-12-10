import 'dart:convert';
import 'dart:io';

import 'package:legado_core/src/kernel/module.dart';
import 'package:legado_core/src/kernel/registry.dart';
import 'package:legado_core/src/service/shelf/shelf_module.dart';
import 'package:legado_core/src/service/source/source_debug_module.dart';
import 'package:legado_core/src/service/source/source_fetch_module.dart';
import 'package:legado_core/src/service/source/source_module.dart';
import 'package:legado_core/src/store/store.dart';
import 'package:test/test.dart';

/// 书源调试链路接线测试：本地 HTTP 服务模拟搜索/详情/目录/正文，
/// 验证日志条目、各步原始响应，以及失败时的中止语义。
void main() {
  late Directory home;
  late StoreModule store;
  late ShelfModule shelf;
  late SourceModule sourceModule;
  late SourceFetchModule fetchModule;
  late Registry registry;
  late HttpServer server;
  late String base;

  LegadoContext ctx() =>
      LegadoContext(homeDir: home.path, version: 'test', host: 'test');

  final searchHtml = '''
<html><body>
<div class="item"><a class="title" href="/book/1">调试书名</a>
<span class="author">调试作者</span><span class="intro">简介</span></div>
<div class="item"><a class="title" href="/book/2">第二本</a>
<span class="author">作者乙</span></div>
</body></html>''';

  final infoHtml = '''
<html><body><h1 class="bookname">详情书名</h1>
<span class="author">详情作者</span><div class="intro">详情简介</div>
<a class="toc" href="/toc/1">目录</a></body></html>''';

  final tocHtml = '''
<html><body><ul>
<li><a href="/ch/1">第一章 开始</a></li>
<li><a href="/ch/2">第二章 后来</a></li>
</ul></body></html>''';

  Future<Object?> call(String method, [List<Object?> args = const []]) =>
      registry.invoke(method, args);

  Future<int> addSource({String name = '调试源'}) async {
    final raw = jsonEncode(<String, Object?>{
      'bookSourceUrl': base,
      'bookSourceName': name,
      'bookSourceGroup': '小说',
      'enabled': true,
      'enabledExplore': true,
      'customOrder': 0,
      'searchUrl': '$base/search?q={{key}}&page={{page}}',
      'ruleSearch': jsonEncode({
        'bookList': '.item',
        'name': '.title@text',
        'author': '.author@text',
        'intro': '.intro@text',
        'bookUrl': '.title@href',
      }),
      'ruleBookInfo': jsonEncode({
        'name': '.bookname@text',
        'author': '.author@text',
        'intro': '.intro@text',
        'tocUrl': '.toc@href',
      }),
      'ruleToc': jsonEncode({
        'chapterList': 'li',
        'chapterName': 'a@text',
        'chapterUrl': 'a@href',
      }),
      'ruleContent': jsonEncode({'content': '#content@html'}),
    });
    final view = await call('Source.Save', [
      0,
      name,
      '小说',
      base,
      '',
      raw,
      true,
      0,
    ]) as Map<String, Object?>;
    return view['id'] as int;
  }

  setUp(() async {
    home = await Directory.systemTemp.createTemp('legado-source-debug');
    store = StoreModule();
    await store.migrate(ctx());
    registry = Registry();
    shelf = ShelfModule();
    shelf.register(registry, ctx());
    sourceModule = SourceModule();
    sourceModule.register(registry, ctx());
    fetchModule = SourceFetchModule();
    fetchModule.register(registry, ctx());
    SourceDebugModule().register(registry, ctx());

    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      request.response.headers.contentType = ContentType(
        'text',
        'html',
        charset: 'utf-8',
      );
      final path = request.uri.path;
      final body = switch (path) {
        '/search' => request.uri.queryParameters['q'] == '空结果'
            ? '<html><body></body></html>'
            : searchHtml,
        '/book/1' => infoHtml,
        '/toc/1' => tocHtml,
        '/ch/1' => '<div id="content">第一章正文</div>',
        '/ch/2' => '<div id="content">第二章正文</div>',
        _ => '<html><body>404</body></html>',
      };
      request.response.write(body);
      await request.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await fetchModule.close();
    await sourceModule.close();
    await shelf.close();
    await store.close();
    if (home.existsSync()) home.deleteSync(recursive: true);
  });

  test('SourceDebug.Run 已注册，依赖 sourcefetch', () {
    expect(registry.all.map((m) => m.name), contains('SourceDebug.Run'));
  });

  test('关键词入口：搜索→详情→目录→正文，日志齐全且四步原始响应都在', () async {
    final id = await addSource();
    final result = await call('SourceDebug.Run', [id, '调试书名'])
        as Map<String, Object?>;

    expect(result['ok'], isTrue);

    final entries = (result['entries'] as List).cast<Map<String, Object?>>();
    final stages = entries.map((e) => '${e['stage']}').toSet();
    expect(stages, containsAll(<String>['搜索', '详情', '目录', '正文']));
    // 每步都应有「开始解析」与「解析完成」两条。
    for (final stage in const ['搜索', '详情', '目录', '正文']) {
      final messages = entries
          .where((e) => e['stage'] == stage)
          .map((e) => '${e['message']}')
          .toList();
      expect(messages.any((m) => m.contains('︾开始解析')), isTrue,
          reason: '$stage 缺少开始日志');
      expect(messages.any((m) => m.contains('︽')), isTrue,
          reason: '$stage 缺少完成日志');
    }
    // 完成日志带耗时。
    expect(
      entries.where((e) => e['elapsedMs'] != null),
      isNotEmpty,
    );

    final captures = (result['captures'] as List).cast<Map<String, Object?>>();
    final steps = captures.map((c) => '${c['step']}').toList();
    expect(steps, containsAll(<String>['search', 'info', 'toc', 'content']));
    // 原始响应是未处理过的页面源码。
    final search = captures.firstWhere((c) => c['step'] == 'search');
    expect('${search['body']}', contains('class="title"'));
    expect(search['statusCode'], 200);
    expect(search['url'], contains('/search'));
    final content = captures.firstWhere((c) => c['step'] == 'content');
    expect('${content['body']}', contains('第一章正文'));
  });

  test('绝对地址入口：直接从详情页开始，没有搜索步骤', () async {
    final id = await addSource();
    final result = await call('SourceDebug.Run', [id, '$base/book/1'])
        as Map<String, Object?>;

    expect(result['ok'], isTrue);
    final steps = (result['captures'] as List)
        .cast<Map<String, Object?>>()
        .map((c) => '${c['step']}')
        .toList();
    expect(steps, isNot(contains('search')));
    expect(steps, containsAll(<String>['info', 'toc', 'content']));
  });

  test('搜索无结果：ok=false，错误日志，且不再抓详情', () async {
    final id = await addSource();
    final result = await call('SourceDebug.Run', [id, '空结果'])
        as Map<String, Object?>;

    expect(result['ok'], isFalse);
    final entries = (result['entries'] as List).cast<Map<String, Object?>>();
    final errors = entries.where((e) => e['level'] == 'error').toList();
    expect(errors, hasLength(1));
    expect('${errors.first['message']}', contains('搜索没有命中'));
    final steps = (result['captures'] as List)
        .cast<Map<String, Object?>>()
        .map((c) => '${c['step']}')
        .toList();
    expect(steps, <String>['search']);
  });

  test('空调试入口直接报错', () async {
    final id = await addSource();
    expect(
      () => call('SourceDebug.Run', [id, '   ']),
      throwsA(isA<Object>()),
    );
  });
}
