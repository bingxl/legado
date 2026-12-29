import 'dart:convert';

import 'package:legado_core/src/domain/domain.dart';
import 'package:legado_core/src/kernel/errors.dart';
import 'package:legado_core/src/service/video/video_source_service.dart';
import 'package:legado_core/src/store/database.dart';
import 'package:legado_core/src/store/store.dart';
import 'package:test/test.dart';

import '../../store/store_test_support.dart';

Map<String, Object?> sampleSource({
  String url = 'http://127.0.0.1:18080',
  String name = '示例视频源',
  String? group = '演示,测试',
}) => {
      'videoSourceUrl': url,
      'videoSourceName': name,
      'videoSourceGroup': group,
      'header': {'Referer': '$url/'},
      'searchUrl': '$url/search?q={{key}}',
      'exploreUrl': [
        {'title': '热门', 'url': '$url/hot'},
        {'title': '分组标题'},
      ],
      'ruleVideoSearch': {
        'list': '.item',
        'name': 'a@text',
        'url': 'a@href',
      },
      'ruleVideoDetail': {'name': 'h1@text'},
      'ruleVideoEpisodes': {'list': '.ep a', 'name': 'text'},
      'ruleVideoPlay': {'streams': '@js:return []'},
    };

void main() {
  late LegadoDatabase db;
  late StoreDaos daos;
  late VideoSourceService service;

  setUp(() {
    db = openTestDb();
    daos = StoreDaos(db.db);
    service = VideoSourceService(daos, allowLocal: true);
  });

  tearDown(() => db.close());

  test('保存 / 查询 / 开关 / 删除，规则块 JSON round-trip', () {
    final view = service.save(jsonEncode(sampleSource()));
    expect(view.videoSourceName, '示例视频源');
    expect(view.hasExploreUrl, isTrue);
    expect(view.hasSearchUrl, isTrue);
    expect(view.videoSourceGroup, '演示,测试');

    final raw = jsonDecode(service.get('http://127.0.0.1:18080'))
        as Map<String, Object?>;
    expect(raw['ruleVideoSearch'], isA<Map>());
    expect((raw['exploreUrl'] as List).length, 2);

    expect(service.list('演示').length, 1);
    expect(service.list('不存在').length, 0);

    service.setEnabled('http://127.0.0.1:18080', false);
    expect(service.list('').single.enabled, isFalse);
    service.setExploreEnabled('http://127.0.0.1:18080', false);
    expect(service.list('').single.enabledExplore, isFalse);

    // 连带清理选集缓存。
    daos.videoEpisode.upsert(VideoEpisodeEntry(
      sourceUrl: 'http://127.0.0.1:18080',
      workId: 'work-1',
      epId: 'ep-1',
      idx: 0,
      updatedAt: 1,
    ));
    service.delete('http://127.0.0.1:18080');
    expect(daos.videoEpisode.list('http://127.0.0.1:18080', 'work-1'), isEmpty);
    expect(() => service.get('http://127.0.0.1:18080'),
        throwsA(isA<LegadoException>().having((e) => e.code, 'code', ErrorCode.notFound)));
  });

  test('校验拒绝非 HTTPS / 私网 / 非法规则 JSON', () {
    final strict = VideoSourceService(daos);
    final invalidUrl = strict.validate(jsonEncode(sampleSource()));
    expect(invalidUrl.ok, isFalse);
    expect(invalidUrl.errors.join(), contains('公网 HTTPS'));

    final badRule = sampleSource()
      ..['ruleVideoPlay'] = {'streams': ''};
    final invalidRule = service.validate(jsonEncode(badRule));
    expect(invalidRule.ok, isFalse);
    expect(invalidRule.errors.join(), contains('streams'));

    final brokenJson = service.validate('{not json');
    expect(brokenJson.ok, isFalse);
    expect(() => service.save('{not json'),
        throwsA(isA<LegadoException>().having((e) => e.code, 'code', ErrorCode.invalid)));
  });

  test('公网 HTTPS 源在严格模式下可保存', () {
    final strict = VideoSourceService(daos);
    final view = strict.save(jsonEncode(sampleSource(
      url: 'https://video.example.com',
      name: '公网源',
    )));
    expect(view.videoSourceUrl, 'https://video.example.com');
  });

  test('ImportJson 批量导入与部分失败，Export round-trip', () {
    final a = sampleSource(url: 'http://127.0.0.1:18081', name: 'A');
    final b = sampleSource(url: 'http://127.0.0.1:18082', name: 'B');
    final bad = {'videoSourceUrl': 'http://127.0.0.1:18083'};
    final payload = base64Encode(utf8.encode(jsonEncode([a, b, bad])));

    final result = service.importBase64(payload);
    expect(result.added, 2);
    expect(result.failed, 1);
    expect(service.list('').length, 2);

    // 再次导入相同内容应更新而不是新增。
    final again = service.importBase64(payload);
    expect(again.updated, 2);
    expect(again.added, 0);

    final exported = service.export('http://127.0.0.1:18081');
    final decoded = jsonDecode(utf8.decode(base64Decode(exported))) as List;
    expect(decoded.length, 1);
    expect(decoded.first['videoSourceName'], 'A');

    final all = jsonDecode(utf8.decode(base64Decode(service.export('')))) as List;
    expect(all.length, 2);
  });
}
