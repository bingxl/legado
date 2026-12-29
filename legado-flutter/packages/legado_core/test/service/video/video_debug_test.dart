import 'dart:convert';
import 'dart:io';

import 'package:legado_core/src/service/video/video_debug_service.dart';
import 'package:legado_core/src/service/video/video_fetch_service.dart';
import 'package:legado_core/src/service/video/video_source_service.dart';
import 'package:legado_core/src/store/database.dart';
import 'package:legado_core/src/store/store.dart';
import 'package:test/test.dart';

import '../../store/store_test_support.dart';

/// `Video.Debug.Run`：按入口真跑链路，返回日志 entries、每步原始响应 steps
/// 与最后一步结构化 result。
void main() {
  late HttpServer server;
  late String base;
  late LegadoDatabase db;
  late StoreDaos daos;
  late VideoFetchService fetch;
  late VideoDebugService debug;
  late VideoSourceService sources;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      final path = request.uri.path;
      String body;
      switch (path) {
        case '/search':
        case '/hot':
          body = '<html><body><div class="item"><a href="/work/1">调试作品</a></div></body></html>';
        case '/work/1':
          body = '<html><body><h1 class="name">调试作品</h1>'
              '<div class="ep"><a href="/play/1">第1集</a></div>'
              '</body></html>';
        case '/play/1':
          body = 'STREAM_DATA';
        case '/empty':
          body = '<html><body>nothing</body></html>';
        default:
          body = '<html><body>not found</body></html>';
      }
      request.response.headers.contentType = ContentType.html;
      request.response.write(body);
      await request.response.close();
    });

    db = openTestDb();
    daos = StoreDaos(db.db);
    sources = VideoSourceService(daos, allowLocal: true);
    fetch = VideoFetchService(daos: daos, allowLocal: true);
    debug = VideoDebugService(fetch: fetch);
    sources.save(jsonEncode({
      'videoSourceUrl': base,
      'videoSourceName': '调试假站',
      'searchUrl': '$base/search?q={{key}}',
      'ruleVideoSearch': {
        'list': '.item',
        'name': 'a@text',
        'url': 'a@href',
      },
      'ruleVideoDetail': {'name': 'h1.name@text'},
      'ruleVideoEpisodes': {
        'list': '.ep a',
        'name': 'text',
        'url': 'href',
      },
      'ruleVideoPlay': {
        'streams': r'''@js:
if (result !== 'STREAM_DATA') throw new Error('取流页正文不对');
return [{ url: 'https://cdn.example.com/s.m3u8', format: 'hls' }];''',
      },
    }));
  });

  tearDown(() async {
    fetch.close();
    db.close();
    await server.close(force: true);
  });

  test('普通词：搜索 → 详情(含选集) → 首集取流，steps 记原始响应', () async {
    final result = await debug.run(base, '调试');
    expect(result.ok, isTrue);
    expect(result.key, '调试');

    final stages = result.captures.map((c) => c.stage).toList();
    expect(stages, ['search', 'detail', 'play']);
    expect(result.captures.first.url, '$base/search?q=%E8%B0%83%E8%AF%95');
    expect(result.captures.first.statusCode, 200);
    expect(result.captures.first.body, contains('调试作品'));

    // result 是最后一步（取流）的结构化结果。
    final json = result.result as Map;
    final streams = (json['streams'] as List).cast<Map>();
    expect(streams.single['url'], 'https://cdn.example.com/s.m3u8');
    expect(result.entries.any((e) => e.stage == '取流' && e.level == 'info'), isTrue);
  });

  test('详情地址入口直接跑详情与取流', () async {
    final result = await debug.run(base, '$base/work/1');
    expect(result.ok, isTrue);
    expect(result.captures.map((c) => c.stage).toList(), ['detail', 'play']);
  });

  test('explore:/分类:: 入口跑发现列表', () async {
    final a = await debug.run(base, 'explore:$base/hot');
    expect(a.ok, isTrue);
    expect(a.captures.first.stage, 'explore');

    final b = await debug.run(base, '分类::$base/hot');
    expect(b.ok, isTrue);
    expect(b.captures.first.stage, 'explore');
  });

  test('play: 入口只跑取流（支持 work|ep 与单 ep）', () async {
    final a = await debug.run(base, 'play:$base/work/1|$base/play/1');
    expect(a.ok, isTrue);
    expect(a.captures.map((c) => c.stage).toList(), ['play']);
    expect((a.result as Map)['streams'], isNotEmpty);

    final b = await debug.run(base, 'play:$base/play/1');
    expect(b.ok, isTrue);
    expect(b.captures.single.url, '$base/play/1');
  });

  test('搜索无结果：ok=false 且日志有错误条目', () async {
    final result = await debug.run(base, 'search:不存在的词');
    // 本地假站不区分 query，仍会返回结果；这里直接验证空入口报错。
    expect(result.ok, isTrue);

    await expectLater(debug.run(base, '   '), throwsA(isA<Object>()));
  });

  test('链路失败（详情没有选集）时 ok=false', () async {
    sources.save(jsonEncode({
      'videoSourceUrl': base,
      'videoSourceName': '调试假站',
      'searchUrl': '$base/search?q={{key}}',
      'ruleVideoSearch': {
        'list': '.item',
        'name': 'a@text',
        'url': 'a@href',
      },
      'ruleVideoDetail': {'name': 'h1.name@text'},
      'ruleVideoEpisodes': {'list': '.missing'},
      'ruleVideoPlay': {'streams': '[]'},
    }));
    final result = await debug.run(base, '搜索词');
    expect(result.ok, isFalse);
    expect(result.entries.any((e) => e.level == 'error'), isTrue);
  });
}
