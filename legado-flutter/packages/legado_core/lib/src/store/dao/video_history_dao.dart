import 'package:sqlite3/sqlite3.dart';

import '../../domain/domain.dart';

/// `video_history` 表访问。
class VideoHistoryDao {
  VideoHistoryDao(this._db);

  final Database _db;

  static const String _table = VideoHistoryEntry.tableVideoHistory;

  static final String _upsertSql = 'INSERT OR REPLACE INTO `$_table` '
      '(`sourceUrl`, `workId`, `title`, `cover`, `epId`, `epTitle`, '
      '`positionSec`, `durationSec`, `updatedAt`) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)';

  List<VideoHistoryEntry> list([int limit = 100]) {
    final rows = _db.select(
      'SELECT * FROM `$_table` ORDER BY updatedAt DESC LIMIT ?',
      [limit <= 0 ? 100 : limit],
    );
    return [for (final row in rows) VideoHistoryEntry.fromRow(row)];
  }

  VideoHistoryEntry? get(String sourceUrl, String workId) {
    final rows = _db.select(
      'SELECT * FROM `$_table` WHERE sourceUrl = ? AND workId = ?',
      [sourceUrl, workId],
    );
    return rows.isEmpty ? null : VideoHistoryEntry.fromRow(rows.first);
  }

  void upsert(VideoHistoryEntry entry) => _db.execute(_upsertSql, [
        entry.sourceUrl,
        entry.workId,
        entry.title,
        entry.cover,
        entry.epId,
        entry.epTitle,
        entry.positionSec,
        entry.durationSec,
        entry.updatedAt,
      ]);

  void delete(String sourceUrl, String workId) => _db.execute(
        'DELETE FROM `$_table` WHERE sourceUrl = ? AND workId = ?',
        [sourceUrl, workId],
      );

  void clear() => _db.execute('DELETE FROM `$_table`');
}
