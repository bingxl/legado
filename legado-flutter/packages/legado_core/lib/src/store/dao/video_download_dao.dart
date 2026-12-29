import 'package:sqlite3/sqlite3.dart';

import '../../domain/domain.dart';

/// `video_downloads` 表访问（V4 启用）。
class VideoDownloadDao {
  VideoDownloadDao(this._db);

  final Database _db;

  static const String _table = VideoDownloadEntry.tableVideoDownloads;

  static final String _insertSql = 'INSERT INTO `$_table` '
      '(`sourceUrl`, `workId`, `epId`, `title`, `format`, `status`, '
      '`totalBytes`, `doneBytes`, `path`, `error`, `createdAt`, `updatedAt`) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)';

  List<VideoDownloadEntry> get all => _db
      .select('SELECT * FROM `$_table` ORDER BY createdAt DESC')
      .map((r) => VideoDownloadEntry.fromRow(r))
      .toList();

  VideoDownloadEntry? getById(int id) {
    final rows = _db.select('SELECT * FROM `$_table` WHERE id = ?', [id]);
    return rows.isEmpty ? null : VideoDownloadEntry.fromRow(rows.first);
  }

  int insert(VideoDownloadEntry entry) {
    _db.execute(_insertSql, [
      entry.sourceUrl,
      entry.workId,
      entry.epId,
      entry.title,
      entry.format,
      entry.status,
      entry.totalBytes,
      entry.doneBytes,
      entry.path,
      entry.error,
      entry.createdAt,
      entry.updatedAt,
    ]);
    return _db.lastInsertRowId;
  }

  void update(VideoDownloadEntry entry) => _db.execute(
        'UPDATE `$_table` SET `status` = ?, `totalBytes` = ?, `doneBytes` = ?, '
        '`path` = ?, `error` = ?, `updatedAt` = ? WHERE id = ?',
        [
          entry.status,
          entry.totalBytes,
          entry.doneBytes,
          entry.path,
          entry.error,
          entry.updatedAt,
          entry.id,
        ],
      );

  void delete(int id) =>
      _db.execute('DELETE FROM `$_table` WHERE id = ?', [id]);
}
