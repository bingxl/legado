import 'dart:convert';
import 'dart:io';

import 'package:legado_core/src/kernel/module.dart';
import 'package:legado_core/src/kernel/registry.dart';
import 'package:legado_core/src/service/reader/reader_module.dart';
import 'package:legado_core/src/service/shelf/shelf_module.dart';
import 'package:legado_core/src/service/source/source_fetch_module.dart';
import 'package:legado_core/src/service/source/source_module.dart';
import 'package:legado_core/src/store/store.dart';
import 'package:test/test.dart';

/// 动态 header（`header` 字段写成 `@js:`）端到端测试。
///
/// 对齐原版 `BaseSource.getHeaderMap`：alicesw 这类站点把登录态放在
/// localStorage 的 Bearer token，header 规则用 `java.get('access_token')`
/// 拼出 `Authorization`；服务必须在每次请求前重新求值并注入。
void main() {
  late Directory home;
  late StoreModule store;
  late ShelfModule shelf;
  late SourceModule module;
  late SourceFetchModule fetchModule;
  late Registry registry;
  late HttpServer server;
  late String base;

  /// 最近一次请求收到的 Authorization 头。
  String? lastAuthorization;

  LegadoContext ctx() =>
      LegadoContext(homeDir: home.path, version: 'test', host: 'test');

  Future<Object?> call(String method, [List<Object?> args = const []]) =>
      registry.invoke(method, args);

  Future<List<Map<String, Object?>>> callList(
    String method, [
    List<Object?> args = const [],
  ]) async => (await call(method, args) as List).cast<Map<String, Object?>>();

  Future<int> addSource({required String header}) async {
    final rules = {
      'bookList': '.item',
      'name': '.title@text',
      'author': '.author@text',
      'intro': '.intro@text',
      'bookUrl': '.title@href',
    };
    final raw = jsonEncode(<String, Object?>{
      'bookSourceUrl': base,
      'bookSourceName': '动态头测试源',
      'bookSourceGroup': '小说',
      'enabled': true,
      'enabledExplore': true,
      'header': header,
      'searchUrl': '$base/search?q={{key}}&page={{page}}',
      'exploreUrl': jsonEncode([
        {'title': '热门', 'url': '$base/explore?page={{page}}'},
      ]),
      'ruleSearch': jsonEncode(rules),
      'ruleExplore': jsonEncode(rules),
    });
    final view = await call('Source.Save', [
      0,
      '动态头测试源',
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
    home = await Directory.systemTemp.createTemp('legado-dyn-header');
    store = StoreModule();
    await store.migrate(ctx());
    registry = Registry();
    shelf = ShelfModule();
    shelf.register(registry, ctx());
    module = SourceModule();
    module.register(registry, ctx());
    fetchModule = SourceFetchModule();
    fetchModule.register(registry, ctx());
    ReaderModule().register(registry, ctx());

    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      lastAuthorization = request.headers.value('authorization');
      request.response.headers.contentType = ContentType('text', 'html', charset: 'utf-8');
      request.response.write('<html><body><div class="item"><a class="title" href="/book/1">测试书</a><span class="author">作者</span></div></body></html>');
      await request.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await fetchModule.close();
    await module.close();
    await shelf.close();
    await store.close();
    if (home.existsSync()) home.deleteSync(recursive: true);
  });

  test('header 为 @js: 时，java.get 读到的 token 被注入为 Bearer', () async {
    store.daos.cache.put('v_${base}_access_token', 'tok-in-disk');
    final id = await addSource(header: r'''
@js:(function(){
  var h={'User-Agent':'Mozilla/5.0'};
  var t=java.get('access_token');
  if(t){h['Authorization']='Bearer '+t;}
  return JSON.stringify(h);
})()
''');

    final results = await callList('Source.Explore', [id, '', 1]);

    expect(results, isNotEmpty);
    expect(lastAuthorization, 'Bearer tok-in-disk');
  });

  test('无 token 时 header @js: 不带 Authorization', () async {
    final id = await addSource(header: r'''
@js:(function(){
  var h={'User-Agent':'Mozilla/5.0'};
  var t=java.get('access_token');
  if(t){h['Authorization']='Bearer '+t;}
  return JSON.stringify(h);
})()
''');

    final results = await callList('Source.Explore', [id, '', 1]);

    expect(results, isNotEmpty);
    expect(lastAuthorization, isNull);
  });

  test('静态 JSON header 仍照常工作（未破坏旧行为）', () async {
    final id = await addSource(header: '{"User-Agent":"UA-STATIC","X-Test":"yes"}');

    final results = await callList('Source.Explore', [id, '', 1]);

    expect(results, isNotEmpty);
    expect(lastAuthorization, isNull);
  });
}
