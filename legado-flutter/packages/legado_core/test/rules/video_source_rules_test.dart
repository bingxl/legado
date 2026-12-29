import 'dart:convert';

import 'package:legado_core/src/rules/video_source_rules.dart';
import 'package:test/test.dart';

void main() {
  group('视频源规则块宽松解析', () {
    test('缺失字段按空串处理', () {
      final rule = VideoSearchRule.fromJsonText('{"list":".item"}');
      expect(rule.list, '.item');
      expect(rule.name, isEmpty);
      expect(rule.cover, isEmpty);
      expect(rule.checkKeyWord, isEmpty);
    });

    test('数字与布尔按 Gson 语义转字符串', () {
      final rule = VideoSearchRule.fromJsonText(jsonEncode({
        'list': '.card',
        'name': 123,
        'cover': true,
      }));
      expect(rule.name, '123');
      expect(rule.cover, 'true');
    });

    test('非对象与非法 JSON 回落为空规则', () {
      expect(VideoSearchRule.fromJsonText('not json').list, isEmpty);
      expect(VideoDetailRule.fromJsonText('[1,2,3]').name, isEmpty);
      expect(VideoEpisodesRule.fromJsonText('null').list, isEmpty);
      expect(VideoPlayRule.fromJsonText('{"streams":123}').streams, '123');
    });

    test('四个规则块导出 JSON 不含 null，且 round-trip 一致', () {
      final blocks = [
        VideoSearchRule(list: '.a', name: 'h2@text'),
        VideoDetailRule(init: '@js:1', name: 'h1@text'),
        VideoEpisodesRule(list: 'a.ep', group: '线路'),
        VideoPlayRule(streams: '@js:return []'),
      ];
      for (final block in blocks) {
        final json = block.toJsonWithoutNulls();
        expect(json.values, isNot(contains(null)));
        expect(jsonEncode(json), isNotEmpty);
      }
      expect(VideoSearchRule.fromJson(blocks.first.toJson()).list, '.a');
      expect(VideoDetailRule.fromJson(blocks[1].toJson()).init, '@js:1');
      expect(VideoEpisodesRule.fromJson(blocks[2].toJson()).group, '线路');
      expect(VideoPlayRule.fromJson(blocks[3].toJson()).streams, '@js:return []');
    });
  });
}
