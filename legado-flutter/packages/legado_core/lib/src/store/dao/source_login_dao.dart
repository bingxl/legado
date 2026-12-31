import 'package:sqlite3/sqlite3.dart';

import '../../domain/source_kind.dart';
import '../../domain/source_login.dart';

/// `source_login` 表访问。
class SourceLoginDao {
  SourceLoginDao(this._db);

  final Database _db;

  static const String _table = SourceLoginRecord.tableSourceLogins;

  SourceLoginRecord? get(String bookSourceUrl) {
    final rows = _db.select(
      'SELECT * FROM `$_table` WHERE `bookSourceUrl` = ?',
      [bookSourceUrl],
    );
    return rows.isEmpty ? null : SourceLoginRecord.fromRow(rows.first);
  }

  /// 按 `(kind, url)` 读取：先查规范键 `<kind>:<url>`，再回落旧键
  /// （书源裸 `url`；视频源 `video:<url>` 与规范键相同）。
  SourceLoginRecord? getFor(SourceKind kind, String url) {
    final canonical = sourceLoginKey(kind, url);
    final record = get(canonical);
    if (record != null) return record;
    final legacy = legacySourceLoginKey(kind, url);
    if (legacy == canonical) return null;
    return get(legacy);
  }

  void put(SourceLoginRecord record) {
    _db.execute(
      'INSERT OR REPLACE INTO `$_table` (`bookSourceUrl`, `header`, `info`, `updatedAt`) '
      'VALUES (?, ?, ?, ?)',
      [record.bookSourceUrl, record.header, record.info, record.updatedAt],
    );
  }

  void delete(String bookSourceUrl) {
    _db.execute('DELETE FROM `$_table` WHERE `bookSourceUrl` = ?', [bookSourceUrl]);
  }

  /// 删除 `(kind, url)` 的规范键与旧键，确保不残留。
  void deleteFor(SourceKind kind, String url) {
    final canonical = sourceLoginKey(kind, url);
    delete(canonical);
    final legacy = legacySourceLoginKey(kind, url);
    if (legacy != canonical) delete(legacy);
  }

  /// 只清登录回执，保留粘贴的请求头（`Clear(withForm=false)` 用）。
  void clearInfo(String bookSourceUrl) {
    _db.execute(
      'UPDATE `$_table` SET `info` = \'\', `updatedAt` = ? WHERE `bookSourceUrl` = ?',
      [DateTime.now().millisecondsSinceEpoch, bookSourceUrl],
    );
  }
}
