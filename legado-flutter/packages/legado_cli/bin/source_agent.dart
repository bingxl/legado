import 'dart:convert';
import 'dart:io';

import 'package:legado_core/legado_core.dart';
import 'package:path/path.dart' as p;

/// 面向 agent 的源校验 / 调试命令实现。
///
/// 只依赖 `legado_core` 的 RPC，不触碰 Flutter；编译进 `legado` 二进制后，
/// agent 仅凭二进制 + 指南即可独立完成书源/视频源的语法校验与全链路调试。
class SourceAgent {
  SourceAgent._();

  /// 静态校验一个源 JSON 文件（不入库、不联网）。
  static Future<int> check(
    LegadoCore core, {
    required String filePath,
    String? kind,
  }) async {
    final raw = _readFile(filePath);
    final resolvedKind = kind ?? _detectKind(raw, filePath);
    final map = _firstSource(raw, resolvedKind);
    final issues = <Map<String, Object?>>[];

    if (resolvedKind == 'video') {
      final result = await core.call('Video.Source.Validate', [raw]);
      if (result is Map) {
        final rawIssues = result['issues'];
        if (rawIssues is List) {
          for (final issue in rawIssues) {
            if (issue is Map) issues.add(issue.cast<String, Object?>());
          }
        }
      }
    } else {
      final result = await core.call('Source.ValidateRaw', [
        raw,
        {
          'Search': true,
          'Info': true,
          'TOC': true,
          'Content': true,
        },
      ]);
      if (result is List) {
        for (final item in result) {
          if (item is Map && item['issues'] is List) {
            for (final issue in item['issues'] as List) {
              if (issue is Map) issues.add(issue.cast<String, Object?>());
            }
          }
        }
      }
      // 规则块 JSON 结构检查：ValidateRaw 只查必填项，这里补查内嵌 JSON 语法。
      _checkRuleBlocks(map, issues);
    }

    final errors =
        issues.where((issue) => issue['level'] == 'error').length;
    final out = <String, Object?>{
      'ok': errors == 0,
      'file': p.absolute(filePath),
      'kind': resolvedKind,
      'source': _sourceBrief(map, resolvedKind),
      'errorCount': errors,
      'issues': issues,
    };
    _print(out);
    return errors == 0 ? 0 : 1;
  }

  /// 真跑一条调试链，输出原始请求、原始响应与每步实际输出。
  static Future<int> debug(
    LegadoCore core, {
    required String filePath,
    required String key,
    String? kind,
    String? outDir,
  }) async {
    final raw = _readFile(filePath);
    final resolvedKind = kind ?? _detectKind(raw, filePath);
    final map = _firstSource(raw, resolvedKind);
    final sourceUrl = (resolvedKind == 'video'
            ? map['videoSourceUrl']
            : map['bookSourceUrl']) ??
        '';
    if (sourceUrl.toString().trim().isEmpty) {
      _print(<String, Object?>{
        'ok': false,
        'error': '源 JSON 缺少 ${resolvedKind == 'video' ? 'videoSourceUrl' : 'bookSourceUrl'}',
      });
      return 1;
    }

    final debugMethod = resolvedKind == 'video' ? 'Video.Debug.Run' : 'SourceDebug.Run';
    final options = <String, Object?>{'fullBody': true};

    if (resolvedKind == 'video') {
      await core.call('Video.Source.Save', [raw]);
    } else {
      final imported = await core.call('Source.Import', [
        base64.encode(utf8.encode(raw)),
        true,
      ]);
      if (imported is Map && imported['failures'] is List &&
          (imported['failures'] as List).isNotEmpty) {
        _print(<String, Object?>{
          'ok': false,
          'stage': 'import',
          'error': '书源导入失败',
          'import': imported,
        });
        return 1;
      }
    }

    final result = await core.call(debugMethod, [
      if (resolvedKind == 'video') sourceUrl else await _bookSourceId(core, sourceUrl.toString()),
      key,
      options,
    ]);
    final payload = result is Map<String, Object?>
        ? result
        : <String, Object?>{'result': result};
    final ok = payload['ok'] == true;

    if (outDir == null) {
      _print(<String, Object?>{
        'ok': ok,
        'kind': resolvedKind,
        'method': debugMethod,
        'sourceUrl': sourceUrl,
        ...payload,
      });
      return ok ? 0 : 1;
    }

    final files = _writeDebugArtifacts(outDir, payload);
    _print(<String, Object?>{
      'ok': ok,
      'kind': resolvedKind,
      'method': debugMethod,
      'sourceUrl': sourceUrl,
      'elapsedMs': payload['elapsedMs'],
      'entries': payload['entries'],
      'outputs': payload['outputs'],
      'artifacts': files,
      'hint': '用 Read 查看 steps/*.http（原始请求）、steps/*.body（原始返回）与 steps/*.output.json（每步实际输出）',
    });
    return ok ? 0 : 1;
  }

  static Future<int> _bookSourceId(LegadoCore core, String url) async {
    final found = await core.call('Source.FindByUrl', [url]);
    if (found is Map && found['id'] != null) {
      return (found['id'] as num).toInt();
    }
    final list = await core.call('Source.List', ['']);
    if (list is List) {
      for (final item in list) {
        if (item is Map && item['bookSourceUrl'] == url && item['id'] != null) {
          return (item['id'] as num).toInt();
        }
      }
    }
    throw StateError('导入后找不到书源 id: $url');
  }

  static Map<String, Object?> _writeDebugArtifacts(
    String outDir,
    Map<String, Object?> payload,
  ) {
    final root = Directory(p.absolute(outDir))..createSync(recursive: true);
    final stepsDir = Directory(p.join(root.path, 'steps'))
      ..createSync(recursive: true);
    final files = <String, Object?>{
      'result': p.absolute(p.join(root.path, 'result.json')),
      'outputs': p.absolute(p.join(root.path, 'outputs.json')),
      'steps': <Map<String, Object?>>[],
    };
    File(files['result']! as String).writeAsStringSync(_pretty(payload));
    File(files['outputs']! as String)
        .writeAsStringSync(_pretty(payload['outputs'] ?? const {}));

    final steps = payload['steps'] is List
        ? payload['steps'] as List
        : (payload['captures'] is List ? payload['captures'] as List : const []);
    final outputs = payload['outputs'] is Map<String, Object?>
        ? payload['outputs'] as Map<String, Object?>
        : <String, Object?>{};
    final stepFiles = <Map<String, Object?>>[];

    for (var i = 0; i < steps.length; i++) {
      final step = steps[i];
      if (step is! Map) continue;
      final stage = '${step['step'] ?? step['stage'] ?? 'step'}';
      final base = '${(i + 1).toString().padLeft(2, '0')}-$stage';
      final request = step['request'] is Map
          ? step['request'] as Map
          : <String, Object?>{};
      final response = step['response'] is Map
          ? step['response'] as Map
          : <String, Object?>{};

      final reqFile = p.join(stepsDir.path, '$base.http');
      final bodyFile = p.join(stepsDir.path, '$base.body');
      final outFile = p.join(stepsDir.path, '$base.output.json');

      final reqBuf = StringBuffer()
        ..writeln('${request['method'] ?? 'GET'} ${request['url'] ?? step['url'] ?? ''}')
        ..writeln('HTTP/1.1');
      if (request['headers'] is Map) {
        (request['headers'] as Map).forEach((k, v) => reqBuf.writeln('$k: $v'));
      }
      reqBuf.writeln();
      reqBuf.write(request['body'] ?? '');
      File(reqFile).writeAsStringSync(reqBuf.toString());
      File(bodyFile).writeAsStringSync('${response['body'] ?? step['body'] ?? ''}');

      final outputForStep = outputs[stage];
      if (outputForStep != null) {
        File(outFile).writeAsStringSync(_pretty(outputForStep));
      }

      stepFiles.add(<String, Object?>{
        'index': i + 1,
        'stage': stage,
        'label': step['label'],
        'url': step['url'],
        'statusCode': step['statusCode'],
        'length': step['length'],
        'elapsedMs': step['elapsedMs'],
        'request': reqFile,
        'response': bodyFile,
        'responseHeaders': response['headers'] ?? step['responseHeaders'],
        if (outputForStep != null) 'output': outFile,
      });
    }
    files['steps'] = stepFiles;
    return files;
  }

  static String _readFile(String filePath) {
    final file = File(filePath);
    if (!file.existsSync()) {
      throw FileSystemException('源 JSON 文件不存在', filePath);
    }
    return file.readAsStringSync();
  }

  static String _detectKind(String raw, String filePath) {
    final lower = raw.toLowerCase();
    if (lower.contains('"videosourceurl"') ||
        lower.contains('"rulevideosearch"') ||
        lower.contains('"rulevideoplay"')) {
      return 'video';
    }
    if (lower.contains('"booksourceurl"') ||
        lower.contains('"rulesearch"') ||
        lower.contains('"rulebookinfo"')) {
      return 'book';
    }
    return filePath.toLowerCase().contains('video') ? 'video' : 'book';
  }

  static Map<String, Object?> _firstSource(String raw, String kind) {
    final trimmed = raw.trim();
    if (trimmed.startsWith('{')) {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map) {
        for (final key in kind == 'video'
            ? const ['videoSources', 'sources', 'videoSource']
            : const ['bookSource', 'sources']) {
          final nested = decoded[key];
          if (nested is List && nested.isNotEmpty && nested.first is Map) {
            return (nested.first as Map).cast<String, Object?>();
          }
        }
        return decoded.cast<String, Object?>();
      }
    }
    final decoded = jsonDecode(trimmed);
    if (decoded is List && decoded.isNotEmpty && decoded.first is Map) {
      return (decoded.first as Map).cast<String, Object?>();
    }
    throw const FormatException('没有找到源对象（支持单对象、数组或 bookSource/videoSources 包装）');
  }

  static void _checkRuleBlocks(
    Map<String, Object?> map,
    List<Map<String, Object?>> issues,
  ) {
    const blocks = [
      'ruleSearch',
      'ruleBookInfo',
      'ruleToc',
      'ruleContent',
      'ruleExplore',
    ];
    for (final field in blocks) {
      final value = map[field];
      if (value is! String || value.trim().isEmpty) continue;
      final trimmed = value.trim();
      if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) continue;
      try {
        jsonDecode(trimmed);
      } on FormatException catch (e) {
        issues.add(<String, Object?>{
          'level': 'error',
          'field': field,
          'message': '规则块 JSON 语法错误: ${e.message}',
        });
      }
    }
    for (final field in const ['header', 'variable', 'bookSourceComment']) {
      final value = map[field];
      if (value is! String || value.trim().isEmpty) continue;
      final trimmed = value.trim();
      if (!trimmed.startsWith('{') || !trimmed.endsWith('}')) continue;
      try {
        jsonDecode(trimmed);
      } on FormatException catch (e) {
        issues.add(<String, Object?>{
          'level': 'error',
          'field': field,
          'message': '内嵌 JSON 语法错误: ${e.message}',
        });
      }
    }
  }

  static Map<String, Object?> _sourceBrief(Map<String, Object?> map, String kind) {
    final urlKey = kind == 'video' ? 'videoSourceUrl' : 'bookSourceUrl';
    final nameKey = kind == 'video' ? 'videoSourceName' : 'bookSourceName';
    return <String, Object?>{
      urlKey: map[urlKey],
      nameKey: map[nameKey],
      if (kind == 'book') 'bookSourceType': map['bookSourceType'],
      'keys': map.keys.toList(),
    };
  }

  static String _pretty(Object? value) =>
      const JsonEncoder.withIndent('  ').convert(value);

  static void _print(Object? value) => stdout.writeln(_pretty(value));
}
