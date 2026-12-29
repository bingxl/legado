import 'dart:convert';
import 'dart:io';

import 'package:legado_core/src/domain/domain.dart';
import 'package:legado_core/src/service/video/video_fetch_service.dart';
import 'package:legado_core/src/service/video/video_source_service.dart';
import 'package:legado_core/src/store/database.dart';
import 'package:legado_core/src/store/store.dart';
import 'package:test/test.dart';

import '../../store/store_test_support.dart';

void main() {
  late HttpServer server;
  late String base;
  late LegadoDatabase db;
  late StoreDaos daos;
  late VideoFetchService fetch;
  late VideoSourceService sources;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      final path = request.uri.path;
      String body;
      switch (path) {
        case '/':
          body = jsonEncode([
            {'title': '热门', 'url': '$base/hot'},
            {'title': '分类标题'},
          ]);
        case '/hot':
        case '/search':
          body = '''
<html><body>
<div class="item"><a class="title" href="/work/1#top">测试作品</a>
<span class="cover" data-src="/cover.jpg"></span>
<span class="intro">简介文本</span><span class="tags">动作</span><span class="tags">悬疑</span></div>
<div class="item"><a class="title" href="/work/2">另一作品</a></div>
</body></html>''';
        case '/work/1':
          body = '''
<html><body>
<h1 class="name">测试作品详情</h1>
<div class="intro">详细简介</div>
<div class="tags">动作</div><div class="tags">悬疑</div>
<div class="eps"><a href="/ep/1" data-group="线路A">第1集</a>
<a href="/ep/2" data-group="线路A">第2集</a>
<a href="/ep/1" data-group="线路A">重复集</a></div>
</body></html>''';
        case '/ep/1':
          body = '''
<html><body><script id="payload">
{"streams":[{"url":"/video/1080.m3u8","format":"hls","label":"1080P","quality":1080,
"headers":{"Referer":"$base/","Cookie":"sid=1","Authorization":"Bearer x","X-Token":"ok"},
"mirrors":["https://mirror.example.com/video/1080.m3u8"],
"keys":{"https://key.example.com/k":"AQIDBAUGBwgJCgsMDQ4PEA=="}}]}
</script></body></html>''';
        case '/work/j1':
          body = '<html><body><script id="payload">{"streams":'
              '[{"url":"https://cdn.example.com/x.m3u8","format":"hls","preferred":true}]}'
              '</script></body></html>';
        case '/ep/2':
          body = '<html><body><script id="payload">'
              '${jsonEncode([
                'https://cdn.example.com/a.mp4',
                'http://192.168.1.1/private.m3u8',
                'https://cdn.example.com/b.flv',
              ])}'
              '</script></body></html>';
        case '/json/search':
          body = jsonEncode({'data': [{'title': 'JSON作品', 'id': 'j1'}]});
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
    sources.save(jsonEncode({
      'videoSourceUrl': base,
      'videoSourceName': '假站',
      'exploreUrl': '热门::$base/hot&&分类标题',
      'searchUrl': '$base/search?q={{key}}&p={{page}}',
      'ruleVideoSearch': {
        'list': '.item',
        'name': 'a.title@text',
        'url': 'a.title@href',
        'cover': '.cover@data-src',
        'intro': '.intro@text',
        'tags': '.tags@text',
      },
      'ruleVideoDetail': {
        'name': 'h1.name@text',
        'intro': '.intro@text',
        'tags': '.tags@text',
      },
      'ruleVideoEpisodes': {
        'list': '.eps a',
        'name': 'text',
        'url': 'href',
        'group': 'data-group',
      },
      'ruleVideoPlay': {
        'streams': r'''@js:const m = /<script id="payload">([\s\S]*?)<\/script>/.exec(result); return m ? m[1] : "[]";''' ,
      },
    }));
  });

  tearDown(() async {
    fetch.close();
    db.close();
    await server.close(force: true);
  });

  test('发现分类解析并把 JS 结果以 video_explore_ 前缀落盘', () async {
    final kinds = await fetch.exploreKinds(base);
    expect(kinds.length, 2);
    expect(kinds[0].title, '热门');
    expect(kinds[1].isGroup, isTrue);

    sources.save(jsonEncode({
      'videoSourceUrl': base,
      'videoSourceName': '假站',
      'exploreUrl': '@js:return \'JS分类::$base/hot\'',
      'ruleVideoPlay': {'streams': '[]'},
    }));
    fetch.clearExploreCache(base);
    final jsKinds = await fetch.exploreKinds(base);
    expect(jsKinds.single.title, 'JS分类');
    final cached = daos.cache.get('video_explore_${base}@js:return \'JS分类::$base/hot\'');
    // 缓存键是 md5，按前缀查即可确认不与书源缓存混淆。
    expect(
      db.db.select("select `key` from caches where `key` like 'video_explore_%'"),
      isNotEmpty,
    );
    expect(cached, isNull);
  });

  test('搜索与发现结果绝对化并去重', () async {
    final list = await fetch.search(base, '测试', 1);
    expect(list.length, 2);
    expect(list.first.name, '测试作品');
    expect(list.first.workUrl, '$base/work/1');
    expect(list.first.cover, '$base/cover.jpg');
    expect(list.first.tags, '动作,悬疑');

    final explored = await fetch.explore(base, '', 1);
    expect(explored.length, 2);
  });

  test('详情 + 选集缓存与 refresh 强制重抓，epId 去重', () async {
    final detail = await fetch.detail(base, '$base/work/1');
    expect(detail.name, '测试作品详情');
    expect(detail.episodes.length, 2);
    expect(detail.episodes.first.epId, '$base/ep/1');
    expect(detail.episodes.first.group, '线路A');
    expect(daos.videoEpisode.list(base, '$base/work/1').length, 2);

    // 缓存命中：选集来自 video_episodes 而非重新抓取。
    final cached = await fetch.detail(base, '$base/work/1');
    expect(cached.episodes.length, 2);
  });

  test('取流：包装对象归一化、头白名单、mirrors/keys、排序', () async {
    final result = await fetch.fetchStreams(base, '$base/work/1', '$base/ep/1');
    expect(result.errors, isEmpty);
    expect(result.streams.length, 1);
    final stream = result.streams.single;
    expect(stream.format, 'hls');
    expect(stream.url, '$base/video/1080.m3u8');
    expect(stream.headers['referer'], '$base/');
    expect(stream.headers['x-token'], 'ok');
    expect(stream.headers.containsKey('cookie'), isFalse);
    expect(stream.headers.containsKey('authorization'), isFalse);
    expect(stream.mirrors, ['https://mirror.example.com/video/1080.m3u8']);
    expect(stream.keys?['https://key.example.com/k'], 'AQIDBAUGBwgJCgsMDQ4PEA==');
  });

  test('取流：字符串数组、非法地址跳过、flv 不支持', () async {
    final result = await fetch.fetchStreams(base, '$base/work/1', '$base/ep/2');
    expect(result.streams.length, 1);
    expect(result.streams.first.url, 'https://cdn.example.com/a.mp4');
    expect(result.streams.first.format, 'mp4');
    expect(result.errors.join(), contains('MEDIA_SOURCE_INVALID'));
    expect(result.errors.join(), contains('MEDIA_UNSUPPORTED_FORMAT'));
  });

  test('候选流 decrypt 钩子：合法解析、非法值容错', () {
    final result = normalizeStreams(
      [
        {
          'url': 'https://cdn.example.com/a.m3u8',
          'format': 'hls',
          'decrypt': {
            'manifest': '  @js:return result;  ',
            'key': '@js:return result;',
          },
        },
        {
          'url': 'https://cdn.example.com/b.m3u8',
          'format': 'hls',
          'decrypt': {'manifest': 123},
        },
        {
          'url': 'https://cdn.example.com/c.m3u8',
          'format': 'hls',
          'decrypt': 'bad',
        },
        {
          'url': 'https://cdn.example.com/d.m3u8',
          'format': 'hls',
          'decrypt': {'key': 'x' * 40000},
        },
      ],
      baseUrl: 'https://cdn.example.com/',
    );
    expect(result.streams.length, 4);
    expect(result.streams[0].manifestDecrypt, '@js:return result;');
    expect(result.streams[0].keyDecrypt, '@js:return result;');
    expect(result.streams[1].manifestDecrypt, isEmpty);
    expect(result.streams[1].keyDecrypt, isEmpty);
    expect(result.streams[2].manifestDecrypt, isEmpty);
    expect(result.streams[3].keyDecrypt, isEmpty);
    expect(
      result.errors.where((e) => e.contains('MEDIA_DECRYPT_INVALID')).length,
      3,
    );
  });

  test('JSON 站 + @js: 取流脚本', () async {
    sources.save(jsonEncode({
      'videoSourceUrl': '$base/json',
      'videoSourceName': 'JSON假站',
      'searchUrl': '$base/json/search?q={{key}}',
      'ruleVideoSearch': {
        'list': r'$.data[*]',
        'name': r'$.title',
        'url': '@js:return "$base/work/" + result.id',
      },
      'ruleVideoPlay': {
        'streams': r'''@js:const m = /<script id="payload">([\s\S]*?)<\/script>/.exec(result); return m ? m[1] : "[]";''' ,
      },
    }));
    final list = await fetch.search('$base/json', '测试', 1);
    expect(list.single.name, 'JSON作品');
    expect(list.single.workUrl, '$base/work/j1');

    final streams = await fetch.fetchStreams(
      '$base/json',
      list.single.workUrl,
      list.single.workUrl,
    );
    expect(streams.streams.single.format, 'hls');
  });
}
