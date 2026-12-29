import 'package:sqlite3/sqlite3.dart';

import '../../domain/domain.dart';

/// `video_episodes` 表访问（选集缓存）。
class VideoEpisodeDao {
  VideoEpisodeDao(this._db);

  final Database _db;

  static const String _table = VideoEpisodeEntry.tableVideoEpisodes;

  static final String _insertSql = 'INSERT OR REPLACE INTO `$_table` '
      '(`sourceUrl`, `workId`, `epId`, `idx`, `name`, `groupName`, `updatedAt`) '
      'VALUES (?, ?, ?, ?, ?, ?, ?)';

  List<VideoEpisodeEntry> list(String sourceUrl, String workId) => _db
      .select(
        'SELECT * FROM `$_table` WHERE sourceUrl = ? AND workId = ? ORDER BY idx',
        [sourceUrl, workId],
      )
      .map((r) => VideoEpisodeEntry.fromRow(r))
      .toList();

  void upsert(VideoEpisodeEntry entry) => _db.execute(_insertSql, [
        entry.sourceUrl,
        entry.workId,
        entry.epId,
        entry.idx,
        entry.name,
        entry.groupName,
        entry.updatedAt,
      ]);

  void replaceAll(String sourceUrl, String workId, List<VideoEpisodeEntry> entries) {
    _db.execute('DELETE FROM `$_table` WHERE sourceUrl = ? AND workId = ?', [
      sourceUrl,
      workId,
    ]);
    for (final entry in entries) {
      upsert(entry);
    }
  }

  void deleteBySource(String sourceUrl) =>
      _db.execute('DELETE FROM `$_table` WHERE sourceUrl = ?', [sourceUrl]);

  void deleteByWork(String sourceUrl, String workId) => _db.execute(
        'DELETE FROM `$_table` WHERE sourceUrl = ? AND workId = ?',
        [sourceUrl, workId],
      );
}
