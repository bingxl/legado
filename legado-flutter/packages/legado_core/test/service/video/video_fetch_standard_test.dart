import 'dart:convert';
import 'dart:io';

import 'package:legado_core/src/service/video/video_fetch_service.dart';
import 'package:legado_core/src/service/video/video_source_service.dart';
import 'package:legado_core/src/store/database.dart';
import 'package:legado_core/src/store/store.dart';
import 'package:test/test.dart';

import '../../store/store_test_support.dart';

/// 视频源标准 v1（`docs/视频源字段表.md`）里内核必须守住的点：
/// epId 归一化、非 URL 标识取流不发请求、`streams` 保留 JS 原生结构、
/// `java.put/get` 持久化、`loginCheckJs` 响应变换。
void main() {
  late HttpServer server;
  late String base;
  late LegadoDatabase db;
  late StoreDaos daos;
  late VideoFetchService fetch;
  late VideoSourceService sources;
  var requestCount = 0;

  setUp(() async {
    requestCount = 0;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      requestCount++;
      final path = request.uri.path;
      String body;
      switch (path) {
        case '/work/1':
          body = '''
<html><body>
<h1 class="name">标准测试作品</h1>
<div class="ep" data-group="第一章" data-id="video:1215929612:1320718086">1-01 简介</div>
<div class="ep" data-group="第一章" data-id="/ep/a">1-02 相对地址</div>
<div class="ep" data-group="第二章" data-id="../other/b">2-01 上级相对</div>
</body></html>''';
        case '/play/1':
          body = 'PAGE_BODY';
        case '/hook':
          body = '<html><body><h1 class="name">OLD_NAME</h1></body></html>';
        case '/search':
          body = '<html><body><div class="item"><a href="/work/1">标准测试作品</a></div></body></html>';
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
  });

  tearDown(() async {
    fetch.close();
    db.close();
    await server.close(force: true);
  });

  void saveSource(Map<String, Object?> extra) {
    sources.save(jsonEncode({
      'videoSourceUrl': base,
      'videoSourceName': '标准假站',
      'ruleVideoPlay': {'streams': '[]'},
      ...extra,
    }));
  }

  test('epId：非 URL 标识原样保留；/ 与 ../ 按详情地址绝对化；重复去重', () async {
    saveSource({
      'ruleVideoDetail': {'name': 'h1.name@text'},
      'ruleVideoEpisodes': {
        'list': '.ep',
        'name': 'text',
        'url': 'data-id',
        'group': 'data-group',
      },
    });
    final detail = await fetch.detail(base, '$base/work/1', refresh: true);
    expect(detail.episodes.map((e) => e.epId).toList(), [
      'video:1215929612:1320718086',
      '$base/ep/a',
      '$base/other/b',
    ]);
    expect(detail.episodes.map((e) => e.group).toList(), ['第一章', '第一章', '第二章']);
  });

  test('非 URL epUrl：不发任何请求；注入 workUrl/epUrl；JS 返回原生数组保留结构', () async {
    saveSource({
      'ruleVideoPlay': {
        'streams': '''
@js:
if (epUrl !== 'video:1215929612:1320718086') throw new Error('epUrl 未注入: ' + epUrl);
if (workUrl !== '$base/work/1') throw new Error('workUrl 未注入: ' + workUrl);
return [{ url: 'https://cdn.example.com/raw.m3u8', format: 'hls', label: '原生数组' }];''',
      },
    });
    final result = await fetch.fetchStreams(
      base,
      '$base/work/1',
      'video:1215929612:1320718086',
    );
    expect(requestCount, 0, reason: '非 URL 标识不应触发任何 HTTP 请求');
    expect(result.errors, isEmpty);
    expect(result.streams.single.url, 'https://cdn.example.com/raw.m3u8');
    expect(result.streams.single.label, '原生数组');
  });

  test('URL epUrl：抓取该页作为正文，baseUrl 取最终地址，变量可读', () async {
    saveSource({
      'ruleVideoPlay': {
        'streams': r'''@js:
if (result !== 'PAGE_BODY') throw new Error('正文不对: ' + result);
return [{ url: 'https://cdn.example.com/' + epUrl.split('/').pop() + '.mp4' }];''',
      },
    });
    final result = await fetch.fetchStreams(base, '$base/work/1', '$base/play/1');
    expect(requestCount, 1);
    expect(result.streams.single.url, 'https://cdn.example.com/1.mp4');
    expect(result.streams.single.format, 'mp4');
  });

  test('相对地址候选流按页面最终地址绝对化（非 URL 标识时回退 workUrl）', () async {
    saveSource({
      'ruleVideoPlay': {
        'streams': r'''@js:return '{"streams":[{"url":"v/rel.m3u8"}]}';''',
      },
    });
    final result = await fetch.fetchStreams(base, '$base/play/1', '');
    // workUrl 是 URL → 会抓它；最终地址即 workUrl，相对地址按它解析。
    expect(requestCount, 1);
    expect(result.streams.single.url, '$base/play/v/rel.m3u8');
    expect(result.streams.single.format, 'hls');
  });

  test('java.put/get 变量持久化到 v_video_<videoSourceUrl>_<key>', () async {
    saveSource({
      'ruleVideoPlay': {
        'streams': r'''@js:java.put('tok', 'abc'); return [{url:'https://cdn.example.com/a.m3u8'}];''',
      },
    });
    await fetch.fetchStreams(base, '$base/work/1', 'video:1');
    expect(daos.cache.get('v_video_${base}_tok')?.value, 'abc');

    saveSource({
      'ruleVideoPlay': {
        'streams': r'''@js:
if (java.get('tok') !== 'abc') throw new Error('java.get 读不到持久化变量');
return [{url:'https://cdn.example.com/b.m3u8'}];''',
      },
    });
    final result = await fetch.fetchStreams(base, '$base/work/1', 'video:1');
    expect(result.streams.single.url, 'https://cdn.example.com/b.m3u8');
  });

  test('旧键 v_<videoSourceUrl>_<key> 仍可回落读取，新写入不再覆盖书源变量', () async {
    daos.cache.put('v_${base}_legacy', 'old-val');
    saveSource({
      'ruleVideoPlay': {
        'streams': r'''@js:
if (java.get('legacy') !== 'old-val') throw new Error('旧键未回落');
java.put('fresh', 'new-val');
return [{url:'https://cdn.example.com/c.m3u8'}];''',
      },
    });
    final result = await fetch.fetchStreams(base, '$base/work/1', 'video:1');
    expect(result.streams.single.url, 'https://cdn.example.com/c.m3u8');
    expect(daos.cache.get('v_video_${base}_fresh')?.value, 'new-val');
    expect(daos.cache.get('v_${base}_fresh'), isNull);
  });

  test('loginCheckJs 作为响应体变换钩子（return 新字符串 / 改 result.body）', () async {
    saveSource({
      'loginCheckJs': r'''@js:return result.body.replace('OLD_NAME', 'NEW_NAME');''',
      'ruleVideoDetail': {'name': 'h1.name@text'},
    });
    final detail = await fetch.detail(base, '$base/hook', refresh: true);
    expect(detail.name, 'NEW_NAME');

    saveSource({
      'loginCheckJs': r'''@js:result.body = result.body.replace('NEW_NAME', 'OLD_NAME');''',
      'ruleVideoDetail': {'name': 'h1.name@text'},
    });
    final detail2 = await fetch.detail(base, '$base/hook', refresh: true);
    expect(detail2.name, 'OLD_NAME');
  });

  test('搜索/发现响应也会经过 loginCheckJs', () async {
    saveSource({
      'searchUrl': '$base/search?q={{key}}',
      'loginCheckJs': r'''@js:return result.body.replace('标准测试作品', '变换后的作品');''',
      'ruleVideoSearch': {
        'list': '.item',
        'name': 'a@text',
        'url': 'a@href',
      },
    });
    final list = await fetch.search(base, '任意', 1);
    expect(list.single.name, '变换后的作品');
  });
}
