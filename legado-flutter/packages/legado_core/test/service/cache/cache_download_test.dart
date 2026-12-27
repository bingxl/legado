import 'dart:convert';
import 'dart:io';

import 'package:legado_core/src/domain/domain.dart';
import 'package:legado_core/src/kernel/module.dart';
import 'package:legado_core/src/kernel/registry.dart';
import 'package:legado_core/src/service/cache/cache_service.dart';
import 'package:legado_core/src/service/reader/reader_service.dart';
import 'package:legado_core/src/service/setting/setting_schema.dart';
import 'package:legado_core/src/service/setting/settings_service.dart';
import 'package:legado_core/src/service/setting/settings_storage.dart';
import 'package:legado_core/src/service/shelf/shelf_module.dart';
import 'package:legado_core/src/service/source/source_fetch_module.dart';
import 'package:legado_core/src/store/store.dart';
import 'package:test/test.dart';

/// 缓存任务的下载行为：先读缓存、强制重抓、重试与通知栏进度。
///
/// 对齐原版 `CacheBookModel.download`：命中 `BookHelp.hasContent` 的章不再联网，
/// 只补缺图；失败重试 3 次；总览文案与四项计数同 `CacheBook.downloadSummary`。
void main() {
  late Directory home;
  late HttpServer server;
  late String base;
  late StoreModule store;
  late ShelfModule shelf;
  late SourceFetchModule fetch;
  late int bookId;

  final hits = <String, int>{};
  final failures = <String, int>{};
  var delay = Duration.zero;

  LegadoContext ctx() =>
      LegadoContext(homeDir: home.path, version: 'test', host: 'test');

  setUp(() async {
    home = await Directory.systemTemp.createTemp('legado-cache-download');
    hits.clear();
    failures.clear();
    delay = Duration.zero;

    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      final path = request.uri.path;
      hits[path] = (hits[path] ?? 0) + 1;
      if (delay > Duration.zero) await Future<void>.delayed(delay);
      final remaining = failures[path] ?? 0;
      if (remaining > 0) {
        failures[path] = remaining - 1;
        request.response.statusCode = 500;
        await request.response.close();
        return;
      }
      request.response.headers.contentType = ContentType.html;
      request.response.write('<div id="content">正文$path</div>');
      await request.response.close();
    });

    store = StoreModule();
    await store.migrate(ctx());
    final registry = Registry();
    shelf = ShelfModule();
    shelf.register(registry, ctx());
    fetch = SourceFetchModule();
    fetch.register(registry, ctx());

    store.daos.bookSource.insert(
      BookSource(
        bookSourceUrl: base,
        bookSourceName: '下载源',
        enabled: true,
        ruleContent: jsonEncode({'content': '#content@html'}),
      ),
    );
    store.daos.book.insert(
      Book(
        bookUrl: '$base/b/1',
        name: '下载样例',
        author: '测试',
        origin: base,
        type: BookType.text,
        totalChapterNum: 3,
      ),
    );
    store.daos.chapter.insertAll([
      for (var i = 0; i < 3; i++)
        BookChapter(
          url: '$base/c/${i + 1}',
          bookUrl: '$base/b/1',
          index: i,
          title: '第${i + 1}章',
        ),
    ]);
    bookId = store.daos.book.idOf('$base/b/1')!;
  });

  tearDown(() async {
    await fetch.close();
    await shelf.close();
    await store.close();
    await server.close(force: true);
    if (home.existsSync()) home.deleteSync(recursive: true);
  });

  /// 预取关掉（`cache.preDownloadNum=0`）：只验证缓存任务本身，不受后台预取干扰。
  ReaderService makeReader({bool? readCacheFirst}) {
    final seeded = <String, String>{'cache.preDownloadNum': '0'};
    if (readCacheFirst != null) {
      seeded['cache.downloadReadCache'] = '$readCacheFirst';
    }
    return ReaderService(
      daos: store.daos,
      shelf: shelf.service,
      sourceFetch: fetch.service,
      settings: SettingsService(
        storage: _MemoryStorage(seeded),
        schema: defaultSettingsSchema,
      ),
      homeDir: home.path,
    );
  }

  CacheService makeCache(ReaderService reader) => CacheService(
        daos: store.daos,
        reader: reader,
        shelf: shelf.service,
        homeDir: '',
      );

  Future<void> waitJob(CacheService service, int id) async {
    for (var i = 0; i < 400; i++) {
      final job = service.jobs().firstWhere(
            (item) => item['bookId'] == id,
            orElse: () => const <String, Object?>{},
          );
      if (job.isNotEmpty && job['state'] != 'running') return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('缓存任务 4 秒内没有结束');
  }

  test('先读缓存：命中有效缓存的章不再联网，只记成功', () async {
    final reader = makeReader(readCacheFirst: true);
    final cache = makeCache(reader);
    addTearDown(() async {
      await cache.close();
      await reader.close();
    });

    // 先按「读到的章」写一条自动缓存。
    await reader.getContent(bookId, 0);
    expect(hits['/c/1'], 1);

    final job = cache.start(bookId, 'chapters', [0]);
    await waitJob(cache, bookId);
    expect(job.done, 1);
    expect(job.failed, 0);
    // 关键：默认「下载时先读缓存」，这一章不该再发请求。
    expect(hits['/c/1'], 1);

    // 手动缓存把这一章升级成永久缓存（离线保存）。
    expect(store.daos.chapterCache.get('$base/b/1', 0)!.expiresAt, 0);
  });

  test('关掉开关或显式 refresh 时强制重抓', () async {
    final reader = makeReader(readCacheFirst: true);
    final cache = makeCache(reader);
    final readerFresh = makeReader(readCacheFirst: false);
    final cacheFresh = makeCache(readerFresh);
    addTearDown(() async {
      await cache.close();
      await cacheFresh.close();
      await reader.close();
      await readerFresh.close();
    });

    await reader.getContent(bookId, 0);
    expect(hits['/c/1'], 1);

    // 设置关闭：一律重抓。
    cacheFresh.start(bookId, 'chapters', [0]);
    await waitJob(cacheFresh, bookId);
    expect(hits['/c/1'], 2);

    // 「全部重新缓存」显式 refresh：不看设置。
    cache.start(bookId, 'chapters', [0], refresh: true);
    await waitJob(cache, bookId);
    expect(hits['/c/1'], 3);
  });

  test('进度总览：正在下载/等待中/成功四项，空闲时 active=false', () async {
    final reader = makeReader(readCacheFirst: false);
    final cache = makeCache(reader);
    addTearDown(() async {
      await cache.close();
      await reader.close();
    });

    expect((await cache.progress())['active'], isFalse);

    delay = const Duration(milliseconds: 80);
    cache.start(bookId, 'chapters', [0, 1]);

    final during = await cache.progress();
    expect(during['active'], isTrue);
    expect(during['onDownload'], 1);
    expect(during['waiting'], 1);
    expect(during['text'], contains('正在下载:1|等待中:1'));

    await waitJob(cache, bookId);
    delay = Duration.zero;
    final after = await cache.progress();
    expect(after['active'], isFalse);
    expect(after['success'], 0); // 任务结束后计数归零，不留假进度
  });

  test('单章失败按原版重试 3 次，成功时计入成功而不是失败', () async {
    final reader = makeReader(readCacheFirst: false);
    final cache = makeCache(reader);
    addTearDown(() async {
      await cache.close();
      await reader.close();
    });

    // 前两次 500、第三次成功：缓存任务自己重试，用户不该看到失败。
    failures['/c/2'] = 2;
    final job = cache.start(bookId, 'chapters', [1]);
    await waitJob(cache, bookId);
    expect(hits['/c/2'], 3);
    expect(job.failed, 0);
    expect(job.done, 1);
    expect(store.daos.chapterCache.get('$base/b/1', 1), isNotNull);
  });

  test('阅读预取同样重试 3 次，失败两次后仍能落库', () async {
    // 预取要开着：覆盖 `+2..+N` 的那条链路（`ReadBook.preDownload` 的语义）。
    final reader = ReaderService(
      daos: store.daos,
      shelf: shelf.service,
      sourceFetch: fetch.service,
      settings: SettingsService(
        storage: _MemoryStorage({'cache.preDownloadNum': '10'}),
        schema: defaultSettingsSchema,
      ),
      homeDir: home.path,
    );
    addTearDown(reader.close);

    failures['/c/3'] = 2;
    await reader.getContent(bookId, 0);
    // 预取从 +2 开始（+1 由阅读器自己加载），重试间隔 1 秒 ×2。
    for (var i = 0; i < 300; i++) {
      if (store.daos.chapterCache.get('$base/b/1', 2) != null) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(hits['/c/3'], 3);
    expect(store.daos.chapterCache.get('$base/b/1', 2), isNotNull);
  });
}

class _MemoryStorage implements SettingsStorage {
  _MemoryStorage([Map<String, String>? seed]) : _data = {...?seed};

  final Map<String, String> _data;

  @override
  Map<String, String> getAll() => Map<String, String>.from(_data);

  @override
  String? get(String key) => _data[key];

  @override
  Future<void> putAll(Map<String, String?> patch) async {
    for (final entry in patch.entries) {
      if (entry.value == null) {
        _data.remove(entry.key);
      } else {
        _data[entry.key] = entry.value!;
      }
    }
  }

  @override
  Future<void> removeAll(List<String> keys) async {
    for (final key in keys) {
      _data.remove(key);
    }
  }
}
