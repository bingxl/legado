import 'dart:io';

import 'package:legado_core/src/media/media_cache.dart';
import 'package:test/test.dart';

void main() {
  late Directory home;

  setUp(() async {
    home = await Directory.systemTemp.createTemp('legado-media-cache');
  });

  tearDown(() {
    if (home.existsSync()) home.deleteSync(recursive: true);
  });

  test('分片缓存读写、命中统计与 md5 文件名', () {
    final cache = MediaCache(home.path);
    expect(cache.get('https://cdn.example.com/a.ts'), isNull);
    cache.put('https://cdn.example.com/a.ts', [1, 2, 3, 4]);
    expect(cache.get('https://cdn.example.com/a.ts'), [1, 2, 3, 4]);
    expect(cache.hits, 1);
    expect(cache.misses, 1);
    expect(File('${cache.dirPath}/${MediaCache.nameOf('https://cdn.example.com/a.ts')}')
        .existsSync(), isTrue);
  });

  test('超出预算按最后访问时间淘汰最旧文件', () {
    final cache = MediaCache(home.path, budgetBytes: 14);
    cache.put('https://cdn.example.com/1', List.filled(6, 1));
    cache.put('https://cdn.example.com/2', List.filled(6, 2));
    // 访问 1 让 2 成为最旧。
    expect(cache.get('https://cdn.example.com/1'), isNotNull);
    cache.put('https://cdn.example.com/3', List.filled(6, 3));
    expect(cache.totalBytes, lessThanOrEqualTo(14));
    expect(cache.get('https://cdn.example.com/1'), isNotNull);
    expect(cache.get('https://cdn.example.com/2'), isNull);
  });

  test('重启后扫描目录重建索引并支持 clear', () {
    final first = MediaCache(home.path);
    first.put('https://cdn.example.com/x', [9, 8, 7]);
    final second = MediaCache(home.path);
    expect(second.stats()['files'], 1);
    expect(second.get('https://cdn.example.com/x'), [9, 8, 7]);
    second.clear();
    expect(MediaCache(home.path).stats()['files'], 0);
  });
}
