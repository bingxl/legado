import 'dart:io';

import 'package:legado_core/src/store/database.dart';
import 'package:legado_core/src/store/schema.dart';
import 'package:test/test.dart';

import 'store_test_support.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('legado-video-migration');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('新库 v4 建出 4 张视频表与索引，且对齐 dataTableNames', () {
    final db = openTestDb();
    addTearDown(db.close);
    expect(db.version, 4);
    expect(db.tableNames(), containsAll([
      'video_sources',
      'video_history',
      'video_episodes',
      'video_downloads',
    ]));
    expect(db.tableNames().toSet(), dataTableNames.toSet());
    final indexes = db.db
        .select("select name from sqlite_master where type = 'index'")
        .map((r) => r['name'])
        .toList();
    expect(indexes, contains('index_video_sources_group'));
    expect(indexes, contains('index_video_history_updatedAt'));
  });

  test('v3 老库升级到 v4 保留旧数据并补齐视频表', () async {
    final path = '${tempDir.path}/v3.db';
    final old = await LegadoDatabase.open(
      path,
      migrations: [...defaultMigrations.take(3)],
    );
    old.db.execute(
      "INSERT INTO book_sources (bookSourceUrl, bookSourceName, bookSourceType, "
      "lastUpdateTime, respondTime, weight) VALUES ('https://old.example', '老书源', 0, 1, 180000, 0)",
    );
    old.close();

    final upgraded = await LegadoDatabase.open(path);
    addTearDown(upgraded.close);
    expect(upgraded.version, schemaVersion);
    expect(upgraded.tableNames(), containsAll([
      'video_sources',
      'video_history',
      'video_episodes',
      'video_downloads',
    ]));
    final rows = upgraded.db.select('select bookSourceName from book_sources');
    expect(rows.single['bookSourceName'], '老书源');
  });
}
