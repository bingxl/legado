import 'package:sqlite3/sqlite3.dart';

import '../../domain/domain.dart';

/// `video_sources` 表访问。
class VideoSourceDao {
  VideoSourceDao(this._db);

  final Database _db;

  static const String _table = VideoSource.tableVideoSources;

  static const List<String> _columns = [
    'videoSourceUrl',
    'videoSourceName',
    'videoSourceGroup',
    'enabled',
    'enabledExplore',
    'customOrder',
    'header',
    'jsLib',
    'loginUrl',
    'loginUi',
    'loginCheckJs',
    'concurrentRate',
    'searchUrl',
    'exploreUrl',
    'ruleVideoSearch',
    'ruleVideoDetail',
    'ruleVideoEpisodes',
    'ruleVideoPlay',
    'videoSourceComment',
    'variableComment',
    'lastUpdateTime',
    'respondTime',
  ];

  static final String _insertSql = 'INSERT OR REPLACE INTO `$_table` '
      '(${_columns.map((c) => '`$c`').join(', ')}) '
      'VALUES (${List.filled(_columns.length, '?').join(', ')})';

  List<Object?> _params(VideoSource source) {
    final row = source.toRow();
    return [for (final column in _columns) row[column]];
  }

  List<VideoSource> get all => _db
      .select('SELECT * FROM `$_table` ORDER BY customOrder, videoSourceName')
      .map((r) => VideoSource.fromRow(r))
      .toList();

  List<VideoSource> get enabled => _db
      .select('SELECT * FROM `$_table` WHERE enabled = 1 '
          'ORDER BY customOrder, videoSourceName')
      .map((r) => VideoSource.fromRow(r))
      .toList();

  List<VideoSource> get exploreSources => _db
      .select('SELECT * FROM `$_table` '
          "WHERE enabled = 1 AND enabledExplore = 1 AND exploreUrl IS NOT NULL "
          "AND trim(exploreUrl) <> '' "
          'ORDER BY customOrder, videoSourceName')
      .map((r) => VideoSource.fromRow(r))
      .toList();

  VideoSource? getByUrl(String url) {
    final rows = _db.select('SELECT * FROM `$_table` WHERE videoSourceUrl = ?', [url]);
    return rows.isEmpty ? null : VideoSource.fromRow(rows.first);
  }

  void upsert(VideoSource source) => _db.execute(_insertSql, _params(source));

  void delete(String url) =>
      _db.execute('DELETE FROM `$_table` WHERE videoSourceUrl = ?', [url]);

  void setEnabled(String url, bool enabled) => _db.execute(
        'UPDATE `$_table` SET enabled = ? WHERE videoSourceUrl = ?',
        [boolToInt(enabled), url],
      );

  void setExploreEnabled(String url, bool enabled) => _db.execute(
        'UPDATE `$_table` SET enabledExplore = ? WHERE videoSourceUrl = ?',
        [boolToInt(enabled), url],
      );
}
