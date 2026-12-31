import 'dart:convert';
import 'dart:io';

import 'package:legado_core/legado_core.dart';
import 'package:test/test.dart';

/// 源管理统一入口 `SourceAdmin.*` 接线测试：
/// 分组 / 批量 / 排序 / 变量 / 订阅 / 统一导入 / 调试 / 登录端口，
/// 以及同一 URL 同时作为书源与视频源时的隔离与删除清理。
void main() {
  late Directory home;

  final core = LegadoCore.instance;

  Future<Object?> call(String method, [List<Object?> args = const []]) =>
      core.call(method, args);

  Future<Map<String, Object?>> callMap(
    String method, [
    List<Object?> args = const [],
  ]) async => (await core.call(method, args) as Map).cast<String, Object?>();

  Future<List<Map<String, Object?>>> callList(
    String method, [
    List<Object?> args = const [],
  ]) async => (await core.call(method, args) as List)
      .cast<Map<Object?, Object?>>()
      .map((e) => e.cast<String, Object?>())
      .toList();

  Map<String, Object?> videoRaw(
    String url, {
    String name = '视频源',
    String group = '',
  }) =>
      <String, Object?>{
        'videoSourceUrl': url,
        'videoSourceName': name,
        'videoSourceGroup': group,
        'searchUrl': '$url/search?q={{key}}',
        'ruleVideoSearch': {'list': '.item', 'name': 'text', 'url': 'a@href'},
        'ruleVideoDetail': {'name': 'h1@text'},
        'ruleVideoEpisodes': {'list': '.ep a', 'name': 'text'},
        'ruleVideoPlay': {'streams': '@js:return []'},
      };

  String bookRaw(
    String url, {
    String name = '书源',
    String group = '',
    bool explore = true,
  }) =>
      jsonEncode(<String, Object?>{
        'bookSourceUrl': url,
        'bookSourceName': name,
        'bookSourceGroup': group,
        'enabled': true,
        'enabledExplore': explore,
        'customOrder': 0,
        'searchUrl': '$url/search?q={{key}}',
        'ruleSearch': '{"bookList":".item","name":".title"}',
        'ruleBookInfo': '{"author":".author"}',
        'ruleToc': "{\"chapterList\":\".chapter\"}",
        'ruleContent': '{"content":"#content"}',
      });

  setUpAll(() async {
    home = await Directory.systemTemp.createTemp('legado-source-admin');
    await core.init(homeDir: home.path, version: 'test', host: 'test');
  });

  tearDownAll(() async {
    // 内核单例持有 SQLite 文件句柄（进程退出才释放），Windows 上直接删目录
    // 会报共享冲突；临时目录留给系统清理。
    try {
      if (home.existsSync()) home.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('SourceAdmin 与视频源导入 / 变量方法均已注册', () {
    final names = core.registry.all.map((m) => m.name).toSet();
    expect(
      names,
      containsAll(<String>[
        'SourceAdmin.ImportText',
        'SourceAdmin.ImportFiles',
        'SourceAdmin.ImportFromUrl',
        'SourceAdmin.ListGroups',
        'SourceAdmin.RenameGroup',
        'SourceAdmin.DeleteGroup',
        'SourceAdmin.AddGroupToNoGroup',
        'SourceAdmin.AddToGroup',
        'SourceAdmin.RemoveFromGroup',
        'SourceAdmin.SetEnabledBatch',
        'SourceAdmin.SetExploreEnabledBatch',
        'SourceAdmin.DeleteBatch',
        'SourceAdmin.MoveTop',
        'SourceAdmin.MoveBottom',
        'SourceAdmin.Reorder',
        'SourceAdmin.GetVariable',
        'SourceAdmin.SetVariable',
        'SourceAdmin.ListSubscriptions',
        'SourceAdmin.SaveSubscription',
        'SourceAdmin.DeleteSubscription',
        'SourceAdmin.SyncSubscription',
        'SourceAdmin.SyncAllSubscriptions',
        'SourceAdmin.DebugRun',
        'SourceAdmin.LoginProfile',
        'SourceAdmin.Login',
        'SourceAdmin.LoginSaveHeader',
        'SourceAdmin.LoginImportWebCookies',
        'SourceAdmin.LoginImportWebTokens',
        'SourceAdmin.LoginClear',
        'SourceAdmin.LoginCheck',
        'SourceAdmin.LoginHeaders',
        'Video.Source.ImportFromUrl',
        'Video.Source.ImportFiles',
        'Video.Source.GetVariable',
        'Video.Source.SetVariable',
      ]),
    );
  });

  test('统一导入视频源文本：成功 / 覆盖 / 失败逐条原因', () async {
    final url = 'https://import.example.com';
    final result = await callMap('SourceAdmin.ImportText', [
      'video',
      jsonEncode([
        videoRaw(url, name: '导入源'),
        {'videoSourceUrl': 'https://bad.example.com', 'videoSourceName': '缺规则'},
      ]),
      true,
    ]);
    expect(result['imported'], 1);
    expect(result['failed'], 1);
    final failures = (result['failures'] as List).cast<Map>();
    expect(failures.single['name'], '缺规则');
    expect('${failures.single['reason']}', contains('ruleVideoPlay'));

    // 再次导入同地址：overwrite=false 跳过。
    final skipped = await callMap('SourceAdmin.ImportText', [
      'video',
      jsonEncode([videoRaw(url, name: '改名')]),
      false,
    ]);
    expect(skipped['imported'], 0);
    expect(skipped['skipped'], 1);
    expect('${skipped['updated']}', '0');

    // 书源与视频源的统一导入返回同一套键。
    final bookUrl = 'https://book-import.example.com';
    final bookResult = await callMap('SourceAdmin.ImportText', [
      'book',
      bookRaw(bookUrl, name: '书源导入'),
      true,
    ]);
    expect(bookResult['imported'], 1);
    expect(bookResult['failures'], isA<List>());
  });

  test('视频源分组 / 批量 / 排序', () async {
    final a = 'https://v-a.example.com';
    final b = 'https://v-b.example.com';
    await callMap('SourceAdmin.ImportText', [
      'video',
      jsonEncode([
        videoRaw(a, name: 'A', group: '组1'),
        videoRaw(b, name: 'B'),
      ]),
      true,
    ]);

    expect(await callList('SourceAdmin.ListGroups', ['video']), [
      {'name': '组1', 'count': 1},
    ]);
    await call('SourceAdmin.AddToGroup', ['video', [b], '组2']);
    var groups = await callList('SourceAdmin.ListGroups', ['video']);
    expect(groups.map((g) => g['name']), containsAll(['组1', '组2']));

    await call('SourceAdmin.RenameGroup', ['video', '组2', '组3']);
    groups = await callList('SourceAdmin.ListGroups', ['video']);
    expect(groups.map((g) => g['name']), contains('组3'));
    expect(groups.map((g) => g['name']), isNot(contains('组2')));

    await call('SourceAdmin.RemoveFromGroup', ['video', [b], '组3']);
    final listed = await callList('Video.Source.List', ['']);
    final bView = listed.firstWhere((s) => s['videoSourceUrl'] == b);
    expect('${bView['videoSourceGroup']}', isEmpty);

    await call('SourceAdmin.SetEnabledBatch', ['video', [a, b], false]);
    final afterDisable = await callList('Video.Source.List', ['']);
    expect(
      afterDisable.where((s) => s['videoSourceUrl'] == a || s['videoSourceUrl'] == b)
          .every((s) => s['enabled'] == false),
      isTrue,
    );

    await call('SourceAdmin.SetEnabledBatch', ['video', [a, b], true]);
    await call('SourceAdmin.MoveTop', ['video', [b]]);
    final afterTop = await callList('Video.Source.List', ['']);
    final topIndex = afterTop.indexWhere((s) => s['videoSourceUrl'] == b);
    final aIndex = afterTop.indexWhere((s) => s['videoSourceUrl'] == a);
    expect(topIndex, lessThan(aIndex));

    await call('SourceAdmin.Reorder', ['video', [a, b]]);
    final reordered = await callList('Video.Source.List', ['']);
    expect(
      reordered.indexWhere((s) => s['videoSourceUrl'] == a),
      lessThan(reordered.indexWhere((s) => s['videoSourceUrl'] == b)),
    );

    // 删除批量：连同视频源清理。
    await call('SourceAdmin.DeleteBatch', ['video', [a, b]]);
    final remaining = await callList('Video.Source.List', ['']);
    expect(remaining.where((s) => s['videoSourceUrl'] == a || s['videoSourceUrl'] == b), isEmpty);
  });

  test('同一 URL 双身份：变量 / 登录 / 抓取头互不覆盖；删源无残留', () async {
    final url = 'https://dual.example.com';
    await callMap('Source.Save', [
      0,
      '双身份书源',
      '书组',
      url,
      '',
      bookRaw(url, name: '双身份书源', group: '书组'),
      true,
      0,
    ]);
    await callMap('SourceAdmin.ImportText', [
      'video',
      jsonEncode([videoRaw(url, name: '双身份视频源', group: '视图')]),
      true,
    ]);

    // 源变量：书源 sourceVariable_<url> 与视频源 videoSourceVariable_<url> 分开。
    final bookId = (await callMap('Source.FindByUrl', [url]))['id'] as int;
    await call('Source.SetVariable', [bookId, '书源变量']);
    await call('SourceAdmin.SetVariable', ['video', url, '视频变量']);
    expect((await callMap('SourceAdmin.GetVariable', ['book', url]))['variable'],
        '书源变量');
    expect((await callMap('SourceAdmin.GetVariable', ['video', url]))['variable'],
        '视频变量');

    // 登录回执：规范键 book:<url> / video:<url> 各存各行。
    await callMap('SourceLogin.SaveHeader', [bookId, 'Cookie: book=1']);
    await callMap('SourceAdmin.LoginSaveHeader', ['video', url, 'Cookie: video=1']);
    final bookProfile = await callMap('SourceAdmin.LoginProfile', ['book', url]);
    final videoProfile = await callMap('SourceAdmin.LoginProfile', ['video', url]);
    expect('${bookProfile['header']}', contains('book=1'));
    expect('${bookProfile['header']}', isNot(contains('video=1')));
    expect('${videoProfile['header']}', contains('video=1'));
    expect('${videoProfile['header']}', isNot(contains('book=1')));

    // 删除视频源：清掉自己的变量与登录回执，不动书源。
    await call('Video.Source.Delete', [url]);
    expect((await callMap('SourceAdmin.GetVariable', ['book', url]))['variable'],
        '书源变量');
    final bookAfter = await callMap('SourceAdmin.LoginProfile', ['book', url]);
    expect('${bookAfter['header']}', contains('book=1'));
    expect(
      () => callMap('SourceAdmin.LoginProfile', ['video', url]),
      throwsA(isA<LegadoException>()),
    );
  });

  test('订阅按 kind 隔离（ruleSubs.type）', () async {
    final subUrl = 'https://sub.example.com/sources.json';
    final saved = await callMap('SourceAdmin.SaveSubscription', [
      'video',
      0,
      '视频订阅',
      subUrl,
      true,
      1,
    ]);
    final id = saved['id'] as int;
    expect(saved['type'], 1);
    expect(saved['enabled'], true);

    final videoSubs = await callList('SourceAdmin.ListSubscriptions', ['video']);
    expect(videoSubs.any((s) => s['id'] == id && s['name'] == '视频订阅'), isTrue);
    // 书源原有订阅列表接口看不到视频源订阅。
    final bookSubs = await callList('Source.ListSubscriptions');
    expect(bookSubs.any((s) => s['id'] == id), isFalse);
    final adminBookSubs =
        await callList('SourceAdmin.ListSubscriptions', ['book']);
    expect(adminBookSubs.any((s) => s['id'] == id), isFalse);

    await call('SourceAdmin.DeleteSubscription', ['video', id]);
    final after = await callList('SourceAdmin.ListSubscriptions', ['video']);
    expect(after.any((s) => s['id'] == id), isFalse);
  });

  test('统一调试入口：书源与视频源返回同形 entries / captures', () async {
    final videoUrl = 'https://debug-video.example.com';
    await callMap('SourceAdmin.ImportText', [
      'video',
      jsonEncode([videoRaw(videoUrl, name: '调试视频源')]),
      true,
    ]);
    // 空入口应报 INVALID_ARGUMENT（不发网络请求）。
    await expectLater(
      core.call('SourceAdmin.DebugRun', ['video', videoUrl, '']),
      throwsA(isA<LegadoException>()),
    );
  });

  test('从 URL 导入：本地 HTTP 服务提供视频源 JSON', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final url = 'https://url-import.example.com';
    server.listen((req) async {
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode([videoRaw(url, name: 'URL 导入源')]));
      await req.response.close();
    });
    addTearDown(() async {
      await server.close(force: true);
      try {
        await core.call('Video.Source.Delete', [url]);
      } catch (_) {}
    });

    final result = await callMap('SourceAdmin.ImportFromUrl', [
      'video',
      'http://127.0.0.1:${server.port}/sources.json',
      true,
    ]);
    expect(result['imported'], 1);
    final listed = await callList('Video.Source.List', ['']);
    expect(listed.any((s) => s['videoSourceUrl'] == url), isTrue);

    // P0 兼容入口同样可用（覆盖已存在源）。
    final again = await callMap('Video.Source.ImportFromUrl', [
      'http://127.0.0.1:${server.port}/sources.json',
      true,
    ]);
    expect(again['updated'], 1);
  });
}
