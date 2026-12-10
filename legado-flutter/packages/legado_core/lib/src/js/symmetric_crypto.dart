import 'dart:convert';

import 'js_exception.dart';
import 'values.dart';

/// 纯 Dart 的对称加解密，对齐 Kotlin/Hutool `SymmetricCrypto` 的常用子集。
///
/// 存在理由：图片型书源（如漫蛙 manwame.com）把整章图片清单用 AES 加密后
/// 放进页面 `params` 里，正文规则必须调用
/// `java.createSymmetricCrypto("AES/CBC/PKCS5Padding", key, iv).decrypt(data)`
/// 才能拿到图片 URL。Flutter 内核此前缺这套 API，导致该类源全部失效。
///
/// 支持范围（有意为之的最小集，覆盖书源实际用法）：
/// - 算法：AES（密钥 16/24/32 字节）
/// - 模式：ECB、CBC（CBC 必须有 IV）
/// - 补码：PKCS5Padding / PKCS7Padding（AES 下等价）、NoPadding、ZeroPadding
/// - GCM/CTR/CFB/OFB 与 DES/3DES 暂不支持，会抛清晰的 JsException。
///
/// 纯计算、无 IO、无 Flutter 依赖 —— 满足 legado_core 的内核约束。

const String _sBoxHex = '637c777bf26b6fc53001672bfed7ab76'
    'ca82c97dfa5947f0add4a2af9ca472c0'
    'b7fd9326363ff7cc34a5e5f171d83115'
    '04c723c31896059a071280e2eb27b275'
    '09832c1a1b6e5aa0523bd6b329e32f84'
    '53d100ed20fcb15b6acbbe394a4c58cf'
    'd0efaafb434d338545f9027f503c9fa8'
    '51a3408f929d38f5bcb6da2110fff3d2'
    'cd0c13ec5f974417c4a77e3d645d1973'
    '60814fdc222a908846eeb814de5e0bdb'
    'e0323a0a4906245cc2d3ac629195e479'
    'e7c8376d8dd54ea96c56f4ea657aae08'
    'ba78252e1ca6b4c6e8dd741f4bbd8b8a'
    '703eb5664803f60e613557b986c11d9e'
    'e1f8981169d98e949b1e87e9ce5528df'
    '8ca1890dbfe6426841992d0fb054bb16';

const String _invSBoxHex = '52096ad53036a538bf40a39e81f3d7fb'
    '7ce339829b2fff87348e4344c4dee9cb'
    '547b9432a6c2233dee4c950b42fac34e'
    '082ea16628d924b2765ba2496d8bd125'
    '72f8f66486689816d4a45ccc5d65b692'
    '6c704850fdedb9da5e154657a78d9d84'
    '90d8ab008cbcd30af7e45805b8b34506'
    'd02c1e8fca3f0f02c1afbd0301138a6b'
    '3a9111414f67dcea97f2cfcef0b4e673'
    '96ac7422e7ad3585e2f937e81c75df6e'
    '47f11a711d29c5896fb7620eaa18be1b'
    'fc563e4bc6d279209adbc0fe78cd5af4'
    '1fdda8338807c731b11210592780ec5f'
    '60517fa919b54a0d2de57a9f93c99cef'
    'a0e03b4dae2af5b0c8ebbb3c83539961'
    '172b047eba77d626e169146355210c7d';

final List<int> _sBox = _hexBytes(_sBoxHex);
final List<int> _invSBox = _hexBytes(_invSBoxHex);

List<int> _hexBytes(String s) {
  final out = <int>[];
  for (var i = 0; i < s.length; i += 2) {
    out.add(int.parse(s.substring(i, i + 2), radix: 16));
  }
  return out;
}

int _xtime(int a) => ((a << 1) ^ ((a & 0x80) != 0 ? 0x1b : 0)) & 0xff;

int _gmul(int a, int b) {
  var r = 0;
  var x = a;
  var y = b;
  for (var i = 0; i < 8; i++) {
    if ((y & 1) != 0) r ^= x;
    x = _xtime(x);
    y >>= 1;
  }
  return r & 0xff;
}

/// 解析后的对称加密器。方法名对齐 Hutool。
class SymmetricCrypto {
  SymmetricCrypto(String transformation, this.key, this.iv)
      : transformation = transformation.trim().isEmpty ? 'AES' : transformation.trim() {
    final parts = this.transformation.split('/');
    algorithm = parts[0].toUpperCase();
    mode = parts.length > 1 ? parts[1].toUpperCase() : 'ECB';
    final pad = parts.length > 2 ? parts[2].toUpperCase() : 'PKCS7PADDING';
    switch (pad) {
      case 'PKCS5PADDING':
      case 'PKCS5':
      case 'PKCS7PADDING':
      case 'PKCS7':
        padding = 'PKCS7PADDING';
        break;
      case 'NOPADDING':
      case 'NONE':
        padding = 'NOPADDING';
        break;
      case 'ZEROPADDING':
        padding = 'ZEROPADDING';
        break;
      default:
        throw JsException('不支持的补码方式: ${parts[2]}');
    }

    if (algorithm != 'AES') {
      throw JsException('暂不支持的对称加密算法: $algorithm（当前仅 AES）');
    }
    if (key.length != 16 && key.length != 24 && key.length != 32) {
      throw JsException('AES 密钥长度必须是 16/24/32 字节，实际 ${key.length}');
    }
    if (mode == 'CBC' && iv.length != 16) {
      throw JsException('CBC 模式需要 16 字节 IV，实际 ${iv.length}');
    }
    if (mode != 'ECB' && mode != 'CBC') {
      throw JsException('暂不支持的加密模式: $mode（当前支持 ECB/CBC）');
    }
    _roundKeys = _expandKey(key);
  }

  final String transformation;
  final List<int> key;
  final List<int> iv;
  late final String algorithm;
  late final String mode;
  late final String padding;
  late final List<List<int>> _roundKeys;

  int get _rounds => _roundKeys.length ~/ 4 - 1;

  List<List<int>> _expandKey(List<int> k) {
    final nk = k.length ~/ 4;
    final rounds = nk + 6;
    final w = List<List<int>>.generate(
      4 * (rounds + 1),
      (_) => <int>[0, 0, 0, 0],
    );
    for (var i = 0; i < nk; i++) {
      w[i] = <int>[k[4 * i], k[4 * i + 1], k[4 * i + 2], k[4 * i + 3]];
    }
    var rcon = 1;
    for (var i = nk; i < 4 * (rounds + 1); i++) {
      var temp = List<int>.from(w[i - 1]);
      if (i % nk == 0) {
        temp = _subWord(<int>[temp[1], temp[2], temp[3], temp[0]]);
        temp[0] ^= rcon;
        rcon = _xtime(rcon);
      } else if (nk > 6 && i % nk == 4) {
        temp = _subWord(temp);
      }
      w[i] = List<int>.generate(4, (j) => w[i - nk][j] ^ temp[j]);
    }
    return w;
  }

  List<int> _subWord(List<int> word) =>
      word.map((b) => _sBox[b]).toList(growable: false);

  void _addRoundKey(List<int> state, int round) {
    for (var c = 0; c < 4; c++) {
      final k = _roundKeys[round * 4 + c];
      for (var r = 0; r < 4; r++) {
        state[r + 4 * c] ^= k[r];
      }
    }
  }

  void _subBytes(List<int> state, List<int> box) {
    for (var i = 0; i < 16; i++) {
      state[i] = box[state[i]];
    }
  }

  /// 行 r 左移 r 列。state 采用列主序：state[r + 4*c]。
  void _shiftRows(List<int> state) {
    for (var r = 1; r < 4; r++) {
      final a = <int>[for (var c = 0; c < 4; c++) state[r + 4 * c]];
      for (var c = 0; c < 4; c++) {
        state[r + 4 * c] = a[(c + r) % 4];
      }
    }
  }

  void _invShiftRows(List<int> state) {
    for (var r = 1; r < 4; r++) {
      final a = <int>[for (var c = 0; c < 4; c++) state[r + 4 * c]];
      for (var c = 0; c < 4; c++) {
        state[r + 4 * c] = a[(c + 4 - (r % 4)) % 4];
      }
    }
  }

  void _mixColumns(List<int> state) {
    for (var c = 0; c < 4; c++) {
      final i = 4 * c;
      final a0 = state[i], a1 = state[i + 1], a2 = state[i + 2], a3 = state[i + 3];
      state[i] = _xtime(a0) ^ (_xtime(a1) ^ a1) ^ a2 ^ a3;
      state[i + 1] = a0 ^ _xtime(a1) ^ (_xtime(a2) ^ a2) ^ a3;
      state[i + 2] = a0 ^ a1 ^ _xtime(a2) ^ (_xtime(a3) ^ a3);
      state[i + 3] = (_xtime(a0) ^ a0) ^ a1 ^ a2 ^ _xtime(a3);
    }
  }

  void _invMixColumns(List<int> state) {
    for (var c = 0; c < 4; c++) {
      final i = 4 * c;
      final a0 = state[i], a1 = state[i + 1], a2 = state[i + 2], a3 = state[i + 3];
      state[i] = _gmul(a0, 14) ^ _gmul(a1, 11) ^ _gmul(a2, 13) ^ _gmul(a3, 9);
      state[i + 1] = _gmul(a0, 9) ^ _gmul(a1, 14) ^ _gmul(a2, 11) ^ _gmul(a3, 13);
      state[i + 2] = _gmul(a0, 13) ^ _gmul(a1, 9) ^ _gmul(a2, 14) ^ _gmul(a3, 11);
      state[i + 3] = _gmul(a0, 11) ^ _gmul(a1, 13) ^ _gmul(a2, 9) ^ _gmul(a3, 14);
    }
  }

  List<int> _encryptBlock(List<int> block) {
    final s = List<int>.from(block);
    _addRoundKey(s, 0);
    for (var round = 1; round < _rounds; round++) {
      _subBytes(s, _sBox);
      _shiftRows(s);
      _mixColumns(s);
      _addRoundKey(s, round);
    }
    _subBytes(s, _sBox);
    _shiftRows(s);
    _addRoundKey(s, _rounds);
    return s;
  }

  List<int> _decryptBlock(List<int> block) {
    final s = List<int>.from(block);
    _addRoundKey(s, _rounds);
    for (var round = _rounds - 1; round >= 1; round--) {
      _invShiftRows(s);
      _subBytes(s, _invSBox);
      _addRoundKey(s, round);
      _invMixColumns(s);
    }
    _invShiftRows(s);
    _subBytes(s, _invSBox);
    _addRoundKey(s, 0);
    return s;
  }

  /// 对齐 Hutool `decrypt(byte[])`：输入密文原始字节，返回明文原始字节。
  List<int> decrypt(List<int> data) {
    if (data.isEmpty) return <int>[];
    if (data.length % 16 != 0 && padding == 'NOPADDING') {
      throw JsException('NoPadding 要求密文长度为 16 的倍数，实际 ${data.length}');
    }
    if (data.length % 16 != 0) {
      throw JsException('密文长度 ${data.length} 不是 16 的倍数');
    }

    final plain = <int>[];
    List<int> prev = List<int>.from(iv);
    for (var off = 0; off < data.length; off += 16) {
      final block = data.sublist(off, off + 16);
      final dec = _decryptBlock(block);
      if (mode == 'CBC') {
        for (var i = 0; i < 16; i++) {
          dec[i] ^= prev[i];
        }
        prev = block;
      }
      plain.addAll(dec);
    }
    return _unpad(plain);
  }

  /// 对齐 Hutool `decryptStr(data[, charset])`：返回解码后的字符串。
  String decryptStr(List<int> data, [String charset = 'utf-8']) =>
      _decodeCharset(decrypt(data), charset);

  /// 对齐 Hutool `encrypt(data)`：返回密文原始字节。
  List<int> encrypt(List<int> data) {
    final padded = _pad(data);
    final out = <int>[];
    List<int> prev = List<int>.from(iv);
    for (var off = 0; off < padded.length; off += 16) {
      final block = padded.sublist(off, off + 16);
      List<int> input = block;
      if (mode == 'CBC') {
        input = List<int>.generate(16, (i) => block[i] ^ prev[i]);
      }
      final enc = _encryptBlock(input);
      out.addAll(enc);
      if (mode == 'CBC') prev = enc;
    }
    return out;
  }

  String encryptBase64(List<int> data) => base64Encode(encrypt(data));

  String encryptHex(List<int> data) =>
      encrypt(data).map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  List<int> _pad(List<int> data) {
    if (padding == 'NOPADDING') return List<int>.from(data);
    if (padding == 'ZEROPADDING') {
      final out = List<int>.from(data);
      while (out.length % 16 != 0) {
        out.add(0);
      }
      // 正好整块时补一整块 0，避免解 padding 时无法区分。
      if (out.isEmpty) out.addAll(List<int>.filled(16, 0));
      return out;
    }
    final n = 16 - (data.length % 16);
    return [...data, ...List<int>.filled(n, n)];
  }

  List<int> _unpad(List<int> data) {
    if (data.isEmpty) return data;
    if (padding == 'NOPADDING') return data;
    if (padding == 'ZEROPADDING') {
      var end = data.length;
      while (end > 0 && data[end - 1] == 0) {
        end--;
      }
      return data.sublist(0, end);
    }
    final n = data.last;
    // PKCS7 解 padding 只能在明文层校验，非法值原样返回，让 JSON.parse 报错，
    // 比抛一个含糊的「padding 错误」更利于定位规则问题。
    if (n < 1 || n > 16 || n > data.length) return data;
    var ok = true;
    for (var i = data.length - n; i < data.length; i++) {
      if (data[i] != n) {
        ok = false;
        break;
      }
    }
    return ok ? data.sublist(0, data.length - n) : data;
  }
}

String _decodeCharset(List<int> bytes, String charset) {
  final c = charset.toLowerCase().replaceAll('_', '-');
  if (c.contains('gbk') || c.contains('gb2312')) {
    // 内核不引 GBK codec 进 JS 层；这里按 Latin-1 兜底，绝大多数书源用 UTF-8。
    return String.fromCharCodes(bytes);
  }
  return utf8.decode(bytes, allowMalformed: true);
}

/// 把书源脚本传进来的 key / iv 参数转成字节。
///
/// Rhino 里 byte[] 是可索引、有 `.length` 的宿主数组；内核统一用数字数组表示。
/// Hutool 的 key/iv 传字符串时按 UTF-8 原文字节（不做 hex 自动解码，否则密钥被悄悄改掉）。
List<int> argumentBytes(Object? v) {
  if (v == null) return <int>[];
  if (v is List) {
    return v.map((e) => jsToNumber(e).toInt() & 0xff).toList(growable: false);
  }
  if (v is String) return utf8.encode(v);
  return <int>[];
}

/// `decrypt(data)` 的入参：数字数组按原始字节；字符串先试 hex，再试 base64。
/// 对齐 Hutool `decrypt(String)` 自动试 hex→base64 的行为。
List<int> cipherBytes(Object? v) {
  if (v is String) {
    final s = v.trim();
    final hex = _hexDecodeOrNull(s);
    if (hex != null) return hex;
    try {
      return base64Decode(s);
    } on FormatException {
      return utf8.encode(s);
    }
  }
  return argumentBytes(v);
}

List<int>? _hexDecodeOrNull(String hex) {
  if (hex.isEmpty || hex.length.isOdd) return null;
  final out = <int>[];
  for (var i = 0; i < hex.length; i += 2) {
    final b = int.tryParse(hex.substring(i, i + 2), radix: 16);
    if (b == null) return null;
    out.add(b);
  }
  return out;
}

/// 把 JS 侧参数先还原字面量转义（页面里的 `params` 常含 `\/`、`\u002b`），
/// 再交给 base64 解码。仅在含反斜杠时处理，不影响正常 base64 串。
String unescapeJSString(String s) {
  if (!s.contains('\\')) return s;
  final out = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    final c = s[i];
    if (c != '\\' || i + 1 >= s.length) {
      out.write(c);
      continue;
    }
    final n = s[i + 1];
    if (n == 'u' && i + 5 < s.length) {
      final cp = int.tryParse(s.substring(i + 2, i + 6), radix: 16);
      if (cp != null) {
        out.writeCharCode(cp);
        i += 5;
        continue;
      }
    }
    if (n == 'x' && i + 3 < s.length) {
      final cp = int.tryParse(s.substring(i + 2, i + 4), radix: 16);
      if (cp != null) {
        out.writeCharCode(cp);
        i += 3;
        continue;
      }
    }
    switch (n) {
      case 'n':
        out.write('\n');
      case 'r':
        out.write('\r');
      case 't':
        out.write('\t');
      case 'b':
        out.write('\b');
      case 'f':
        out.write('\f');
      default:
        out.write(n);
    }
    i++;
  }
  return out.toString();
}
