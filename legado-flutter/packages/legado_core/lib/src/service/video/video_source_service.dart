import 'dart:convert';

import '../../domain/domain.dart';
import '../../kernel/errors.dart';
import '../../rules/video_source_rules.dart';
import '../../store/store.dart';
import '../../util/net_guard.dart';

/// 视频源本地管理：增删改查、校验、导入导出、开关。
class VideoSourceService {
  VideoSourceService(this._daos, {this.allowLocal = false});

  final StoreDaos _daos;

  /// 仅用于本地假站单测 / 开发验流；生产路径恒为 false。
  final bool allowLocal;

  List<VideoSourceView> list(String group) {
    var sources = _daos.videoSource.all;
    final g = group.trim();
    if (g.isNotEmpty) {
      sources = sources.where((s) => s.groups.contains(g)).toList();
    }
    return [for (final s in sources) VideoSourceView.of(s)];
  }

  /// 返回整源 JSON 字符串（`Video.Source.Get`）。不存在抛 [ErrorCode.notFound]。
  String get(String url) {
    final source = _require(url);
    return jsonEncode(source.toJson());
  }

  VideoSourceView save(String raw) {
    final source = _parse(raw);
    final errors = validateSource(source);
    if (errors.isNotEmpty) {
      throw LegadoException(ErrorCode.invalid, errors.join('; '));
    }
    source.lastUpdateTime = DateTime.now().millisecondsSinceEpoch;
    _daos.videoSource.upsert(source);
    return VideoSourceView.of(source);
  }

  void delete(String url) {
    _require(url);
    _daos.db.execute('BEGIN');
    try {
      _daos.videoSource.delete(url);
      _daos.videoEpisode.deleteBySource(url);
      _daos.db.execute('COMMIT');
    } catch (e) {
      _daos.db.execute('ROLLBACK');
      rethrow;
    }
  }

  void setEnabled(String url, bool enabled) {
    _require(url);
    _daos.videoSource.setEnabled(url, enabled);
  }

  void setExploreEnabled(String url, bool enabled) {
    _require(url);
    _daos.videoSource.setExploreEnabled(url, enabled);
  }

  VideoValidationResult validate(String raw) {
    try {
      final source = _parse(raw);
      final errors = validateSource(source);
      return VideoValidationResult(ok: errors.isEmpty, errors: errors);
    } on LegadoException catch (e) {
      return VideoValidationResult(ok: false, errors: [e.message]);
    }
  }

  /// 检查规则块 JSON 可解析、源地址为公网 HTTPS、`ruleVideoPlay.streams` 非空。
  List<String> validateSource(VideoSource source) {
    final errors = <String>[];
    if (source.videoSourceUrl.isEmpty) {
      errors.add('缺少 videoSourceUrl');
    } else if (!isPublicHttpsUrl(source.videoSourceUrl, allowLocal: allowLocal)) {
      errors.add('videoSourceUrl 必须是公网 HTTPS 地址');
    }
    for (final entry in {
      'ruleVideoSearch': source.ruleVideoSearch,
      'ruleVideoDetail': source.ruleVideoDetail,
      'ruleVideoEpisodes': source.ruleVideoEpisodes,
      'ruleVideoPlay': source.ruleVideoPlay,
    }.entries) {
      if (entry.value == null || entry.value!.trim().isEmpty) continue;
      final text = entry.value!.trim();
      if (!(text.startsWith('{') && text.endsWith('}'))) {
        errors.add('${entry.key} 必须是 JSON 对象');
        continue;
      }
      try {
        final decoded = jsonDecode(text);
        if (decoded is! Map) errors.add('${entry.key} 必须是 JSON 对象');
      } on FormatException {
        errors.add('${entry.key} JSON 解析失败');
      }
    }
    final play = VideoPlayRule.fromJsonText(source.ruleVideoPlay);
    if (play.streams.trim().isEmpty) {
      errors.add('ruleVideoPlay.streams 不能为空');
    }
    return errors;
  }

  VideoImportResult importBase64(String data) {
    final bytes = base64Decode(data.trim());
    final decoded = jsonDecode(utf8.decode(bytes));
    final items = <Map<String, Object?>>[];
    if (decoded is List) {
      for (final item in decoded) {
        if (item is Map) items.add(item.cast<String, Object?>());
      }
    } else if (decoded is Map) {
      if (decoded['videoSources'] is List) {
        for (final item in decoded['videoSources'] as List) {
          if (item is Map) items.add(item.cast<String, Object?>());
        }
      } else {
        items.add(decoded.cast<String, Object?>());
      }
    } else {
      throw const LegadoException(ErrorCode.invalid, '导入内容必须是视频源数组或对象');
    }

    var added = 0, updated = 0, failed = 0;
    final errors = <String>[];
    final now = DateTime.now().millisecondsSinceEpoch;
    _daos.db.execute('BEGIN');
    try {
      for (var i = 0; i < items.length; i++) {
        try {
          final source = VideoSource.fromJson(items[i]);
          final validation = validateSource(source);
          if (validation.isNotEmpty) {
            throw LegadoException(ErrorCode.invalid, validation.join('; '));
          }
          final exists = _daos.videoSource.getByUrl(source.videoSourceUrl) != null;
          source.lastUpdateTime = now;
          _daos.videoSource.upsert(source);
          if (exists) {
            updated++;
          } else {
            added++;
          }
        } catch (e) {
          failed++;
          errors.add('第 ${i + 1} 条: $e');
        }
      }
      _daos.db.execute('COMMIT');
    } catch (e) {
      _daos.db.execute('ROLLBACK');
      rethrow;
    }
    return VideoImportResult(added: added, updated: updated, failed: failed, errors: errors);
  }

  /// 导出逗号分隔的源；空串表示全部。返回 base64 的 JSON 数组。
  String export(String urls) {
    final all = _daos.videoSource.all;
    final wanted = urls
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet();
    final picked =
        wanted.isEmpty ? all : all.where((s) => wanted.contains(s.videoSourceUrl)).toList();
    return base64Encode(utf8.encode(jsonEncode([for (final s in picked) s.toJson()])));
  }

  VideoSource getByUrlOrThrow(String url) => _require(url);

  VideoSource _require(String url) {
    final source = _daos.videoSource.getByUrl(url.trim());
    if (source == null) {
      throw LegadoException(ErrorCode.notFound, '视频源不存在: $url');
    }
    return source;
  }

  VideoSource _parse(String raw) {
    final text = raw.trim();
    if (text.isEmpty) {
      throw const LegadoException(ErrorCode.invalid, '视频源 JSON 不能为空');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException catch (e) {
      throw LegadoException(ErrorCode.invalid, '视频源 JSON 解析失败: ${e.message}');
    }
    if (decoded is! Map) {
      throw const LegadoException(ErrorCode.invalid, '视频源 JSON 必须是对象');
    }
    return VideoSource.fromJson(decoded.cast<String, Object?>());
  }
}
