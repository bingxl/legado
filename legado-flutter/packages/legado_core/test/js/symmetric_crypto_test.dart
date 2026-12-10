import 'dart:convert';

import 'package:test/test.dart';

import 'package:legado_core/src/js/java_host.dart';
import 'package:legado_core/src/js/js_exception.dart';
import 'package:legado_core/src/js/symmetric_crypto.dart';
import 'package:legado_core/src/js/values.dart';

import 'helpers.dart';

List<int> hex(String s) => _hexBytes(s);

List<int> _hexBytes(String s) {
  final out = <int>[];
  for (var i = 0; i < s.length; i += 2) {
    out.add(int.parse(s.substring(i, i + 2), radix: 16));
  }
  return out;
}

void main() {
  group('AES 标准向量', () {
    test('AES-128-ECB 加密 (FIPS-197)', () {
      final c = SymmetricCrypto(
        'AES/ECB/NoPadding',
        hex('000102030405060708090a0b0c0d0e0f'),
        const <int>[],
      );
      expect(
        c.encryptHex(hex('00112233445566778899aabbccddeeff')),
        '69c4e0d86a7b0430d8cdb78070b4c55a',
      );
    });

    test('AES-128-ECB 解密往返', () {
      final c = SymmetricCrypto(
        'AES/ECB/PKCS5Padding',
        hex('000102030405060708090a0b0c0d0e0f'),
        const <int>[],
      );
      final plain = utf8.encode('hello 世界 AES');
      expect(c.decrypt(c.encrypt(plain)), plain);
    });

    test('AES-256-ECB 加密 (FIPS-197)', () {
      final c = SymmetricCrypto(
        'AES/ECB/NoPadding',
        hex('000102030405060708090a0b0c0d0e0f'
            '101112131415161718191a1b1c1d1e1f'),
        const <int>[],
      );
      expect(
        c.encryptHex(hex('00112233445566778899aabbccddeeff')),
        '8ea2b7ca516745bfeafc49904b496089',
      );
    });

    test('AES-128-CBC 加密 (NIST SP 800-38A)', () {
      final c = SymmetricCrypto(
        'AES/CBC/NoPadding',
        hex('2b7e151628aed2a6abf7158809cf4f3c'),
        hex('000102030405060708090a0b0c0d0e0f'),
      );
      final pt = hex('6bc1bee22e409f96e93d7e117393172a');
      // NIST 向量第一块只依赖 IV，与后续块无关。
      expect(
        c.encryptHex(pt).substring(0, 32),
        '7649abac8119b246cee98e9b12e9197d',
      );
    });

    test('AES-192 / AES-256 CBC 往返', () {
      for (final keyLen in [24, 32]) {
        final key = List<int>.generate(keyLen, (i) => i + 1);
        final c = SymmetricCrypto(
          'AES/CBC/PKCS7Padding',
          key,
          List<int>.generate(16, (i) => 0xff - i),
        );
        final plain = utf8.encode('a' * 33); // 跨块 + 需补码
        expect(c.decrypt(c.encrypt(plain)), plain);
      }
    });

    test('ZeroPadding 往返', () {
      final c = SymmetricCrypto(
        'AES/CBC/ZeroPadding',
        hex('000102030405060708090a0b0c0d0e0f'),
        hex('000102030405060708090a0b0c0d0e0f'),
      );
      final plain = utf8.encode('abc');
      expect(c.decrypt(c.encrypt(plain)), plain);
    });

    test('非法参数抛清晰错误', () {
      expect(
        () => SymmetricCrypto('AES/CBC/PKCS5Padding', [1, 2, 3], List.filled(16, 0)),
        throwsA(isA<JsException>().having((e) => e.message, 'message', contains('16/24/32'))),
      );
      expect(
        () => SymmetricCrypto('AES/CBC/PKCS5Padding', List.filled(16, 0), [1, 2]),
        throwsA(isA<JsException>().having((e) => e.message, 'message', contains('IV'))),
      );
      expect(
        () => SymmetricCrypto('DES/CBC/PKCS5Padding', List.filled(8, 0), List.filled(8, 0)),
        throwsA(isA<JsException>().having((e) => e.message, 'message', contains('暂不支持'))),
      );
    });
  });

  group('java.createSymmetricCrypto 脚本绑定', () {
    test('decrypt/decryptStr 走字节数组', () async {
      final c = SymmetricCrypto(
        'AES/CBC/PKCS5Padding',
        utf8.encode('5V&RoR%Jf@pJPydF'),
        hex('000102030405060708090a0b0c0d0e0f'),
      );
      final cipher = c.encrypt(utf8.encode('{"images":["a.jpg","b.jpg"]}'));
      final java = createJavaObject();
      final v = await run(
        r'''
        var c = java.createSymmetricCrypto(
          'AES/CBC/PKCS5Padding',
          java.strToBytes('5V&RoR%Jf@pJPydF'),
          java.hexDecodeToByteArray('000102030405060708090a0b0c0d0e0f')
        );
        c.decryptStr(cipher);
        ''',
        bindings: {'java': java, 'cipher': cipher},
      );
      expect(v, '{"images":["a.jpg","b.jpg"]}');
    });

    test('Packages.java.util.Arrays.copyOfRange', () async {
      final v = await run(
        r'''
        var bytes = java.hexDecodeToByteArray('00010203040506070809');
        var iv = Packages.java.util.Arrays.copyOfRange(bytes, 0, 4);
        JSON.stringify(iv);
        ''',
        bindings: {
          'java': createJavaObject(),
          'Packages': createPackagesHost(),
        },
      );
      expect(v, '[0,1,2,3]');
    });

    test('java.Packages 也能访问（规则层只注入 java 的场景）', () async {
      final v = await run(
        r'''
        var bytes = java.hexDecodeToByteArray('00010203040506070809');
        JSON.stringify(java.Packages.java.util.Arrays.copyOf(bytes, 2));
        ''',
        bindings: {'java': createJavaObject()},
      );
      expect(v, '[0,1]');
    });
  });

  group('JS 字面量转义还原', () {
    test('base64Decode 还原 \\/ 与 \\u002b', () async {
      // '{"u":"https:\\/\\/x.test\\u002by"}' 的 base64
      final encoded = base64Encode(utf8.encode(r'{"u":"https:\/\/x.test\u002by"}'));
      final java = createJavaObject();
      final v = await run('java.base64Decode(s)', bindings: {'java': java, 's': encoded});
      expect(v, r'{"u":"https:\/\/x.test\u002by"}');
    });

    test('base64DecodeToByteArray 返回原始字节（非 UTF-8 文本 codeUnits）', () async {
      final raw = List<int>.generate(256, (i) => i);
      final encoded = base64Encode(raw);
      final java = createJavaObject();
      final v = await run(
        'java.base64DecodeToByteArray(s).length',
        bindings: {'java': java, 's': encoded},
      );
      expect(v, 256);
    });
  });
}
