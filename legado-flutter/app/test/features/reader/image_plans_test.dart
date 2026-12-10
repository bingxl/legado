import 'package:flutter_test/flutter_test.dart';
import 'package:legado/features/reader/reader_controller.dart';

/// `Reader.GetContent.imagePlans` 的解析契约。
///
/// 内核只下发「需要像素变换的图」，App 不能因为一条坏数据把整章图变成破图，
/// 所以解析层要能容忍缺字段、未知 op 与非 Map 值。
void main() {
  group('parseImagePlans', () {
    test('解析带 op/bands 的计划，并按归一化地址建键', () {
      final plans = parseImagePlans(<String, Object?>{
        'https://a.example/x.jpg': <String, Object?>{
          'op': 'bandUnshuffle',
          'bands': 13,
        },
      });
      expect(plans, hasLength(1));
      final plan = plans['https://a.example/x.jpg']!;
      expect(plan.op, 'bandUnshuffle');
      expect(plan.bands, 13);
    });

    test('bands 缺省保留 null，交给渲染层决定', () {
      final plans = parseImagePlans(<String, Object?>{
        'https://a.example/x.jpg': <String, Object?>{'op': 'bandUnshuffle'},
      });
      expect(plans['https://a.example/x.jpg']!.bands, isNull);
    });

    test('缺 op / 非 Map / 非 Map 整体都安全忽略', () {
      expect(parseImagePlans(null), isEmpty);
      expect(parseImagePlans('nonsense'), isEmpty);
      expect(
        parseImagePlans(<String, Object?>{
          'https://a.example/x.jpg': <String, Object?>{'bands': 3},
          'https://a.example/y.jpg': 'not-a-map',
        }),
        isEmpty,
      );
    });

    test('未知 op 原样保留，兼容内核以后新增算法', () {
      final plans = parseImagePlans(<String, Object?>{
        'https://a.example/x.jpg': <String, Object?>{'op': 'futureAlgo'},
      });
      expect(plans['https://a.example/x.jpg']!.op, 'futureAlgo');
    });
  });
}
