import 'dart:convert';
import 'dart:typed_data';

import 'package:legado_core/src/domain/book_source.dart';
import 'package:legado_core/src/service/cache/image_decode.dart';
import 'package:test/test.dart';

/// `imageDecode` / `coverDecodeJs` 的返回值契约。
///
/// 三种返回形态必须严格区分，否则会出现「整章图变成破图」或「该还原的没还原」：
/// - 数字数组 → 解密后的字节；
/// - 含 `op` 的 JSON → 像素变换声明（字节原样落盘）；
/// - 空串 / null → 这张图不用处理；
/// - 其它 → 解密失败（调用方保留原图并记日志）。
void main() {
  final src =
      'https://v1.example.xyz/m/Kpwm_GkMSE/wm:0/sr:1/YS9iLzAwMDAzLndlYnA.webp';
  final original = Uint8List.fromList(<int>[0xff, 0xd8, 0xff, 0xe0]);

  group('ImageDecodeContracts.ruleOf', () {
    test('正文规则取 ruleContent.imageDecode', () {
      final source = BookSource(
        ruleContent: jsonEncode(<String, Object?>{
          'content': '#article@html',
          'imageDecode': "return java.base64DecodeToByteArray('AQID')",
        }),
      );
      expect(
        ImageDecodeContracts.ruleOf(source),
        "return java.base64DecodeToByteArray('AQID')",
      );
    });

    test('空串与缺失字段都按「没有规则」处理', () {
      expect(ImageDecodeContracts.ruleOf(BookSource()), isNull);
      expect(
        ImageDecodeContracts.ruleOf(
          BookSource(ruleContent: jsonEncode(<String, Object?>{'imageDecode': ''})),
        ),
        isNull,
      );
      expect(
        ImageDecodeContracts.ruleOf(BookSource(ruleContent: 'not json')),
        isNull,
      );
    });

    test('封面只认 coverDecodeJs', () {
      final source = BookSource(
        coverDecodeJs: 'xor()',
        ruleContent: jsonEncode(<String, Object?>{'imageDecode': 'body()'}),
      );
      expect(ImageDecodeContracts.ruleOf(source, isCover: true), 'xor()');
      expect(ImageDecodeContracts.ruleOf(source, isCover: false), 'body()');
      expect(
        ImageDecodeContracts.ruleOf(BookSource(), isCover: true),
        isNull,
      );
    });
  });

  group('ImageDecodeContracts.outcomeOf', () {
    test('数字数组按字节替换', () {
      final out = ImageDecodeContracts.outcomeOf(<Object?>[1, 2, 3], original);
      expect(out, isNotNull);
      expect(out!.bytes, <int>[1, 2, 3]);
      expect(out.transform, isNull);
    });

    test('空数组与空串表示「不用处理」，保留原图', () {
      for (final value in <Object?>[<Object?>[], '', '   ', null]) {
        final out = ImageDecodeContracts.outcomeOf(value, original);
        expect(out, isNotNull, reason: '$value');
        expect(out!.bytes, original, reason: '$value');
        expect(out.transform, isNull, reason: '$value');
      }
    });

    test('JSON 变换声明：显式带数', () {
      final out = ImageDecodeContracts.outcomeOf(
        '{"op":"bandUnshuffle","bands":13}',
        original,
        url: src,
      );
      expect(out, isNotNull);
      expect(out!.bytes, original);
      expect(out.transform!.op, 'bandUnshuffle');
      expect(out.transform!.bands, 13);
    });

    test('JSON 变换声明：缺省带数时按地址推算', () {
      final out = ImageDecodeContracts.outcomeOf(
        '{"op":"bandUnshuffle"}',
        original,
        url: src,
      );
      expect(out!.transform!.bands, 10);
    });

    test('未知 op 照样透传，交给宿主决定', () {
      final out = ImageDecodeContracts.outcomeOf(
        '{"op":"futureAlgo"}',
        original,
        url: src,
      );
      expect(out!.transform!.op, 'futureAlgo');
    });

    test('非法字符串与非字节结构按失败处理', () {
      expect(
        ImageDecodeContracts.outcomeOf('not-a-json', original),
        isNull,
      );
      expect(
        ImageDecodeContracts.outcomeOf(<Object?>[1, 'x'], original),
        isNull,
      );
      expect(ImageDecodeContracts.outcomeOf(42, original), isNull);
    });

    test('Uint8Array 经桥接后的 Map 也能还原成字节', () {
      final out = ImageDecodeContracts.outcomeOf(
        <Object?, Object?>{'0': 9, '1': 8, '2': 7},
        original,
      );
      expect(out!.bytes, <int>[9, 8, 7]);
    });
  });
}
