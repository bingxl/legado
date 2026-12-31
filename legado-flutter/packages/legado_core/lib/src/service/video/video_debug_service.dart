/// 视频源调试域：`Video.Debug.Run`。
///
/// 与书源 `SourceDebug.Run` 同精神：按调试入口**真跑一条链路**（列表 → 详情
/// 含选集 → 首集取流），边跑边记日志，并把每一步的原始响应留下来
/// （[VideoFetchService.debugSink] 在抓取点回吐，规则引擎里不塞调试分支）。
library;

import '../../domain/domain.dart';
import '../../kernel/errors.dart';
import '../../net/net.dart' show CloudflareChallengeException;
import '../../util/url.dart';
import 'video_debug_capture.dart';
import 'video_fetch_service.dart';

/// 一条调试日志。
class VideoDebugEntry {
  const VideoDebugEntry({
    required this.level,
    required this.stage,
    required this.message,
    required this.timeMs,
    this.elapsedMs,
  });

  /// `info` / `error`。
  final String level;

  /// 阶段名：搜索 / 发现 / 详情 / 选集 / 取流 / 调试。
  final String stage;

  final String message;

  /// 相对调试开始的毫秒数。
  final int timeMs;

  /// 该步骤耗时；只有「完成」类日志带。
  final int? elapsedMs;

  Map<String, Object?> toJson() => <String, Object?>{
        'level': level,
        'stage': stage,
        'message': message,
        'timeMs': timeMs,
        if (elapsedMs != null) 'elapsedMs': elapsedMs,
      };
}

/// 一次调试的完整结果。
class VideoDebugResult {
  const VideoDebugResult({
    required this.ok,
    required this.key,
    required this.entries,
    required this.captures,
    required this.elapsedMs,
    this.result,
    this.outputs = const {},
  });

  final bool ok;
  final String key;
  final List<VideoDebugEntry> entries;
  final List<VideoDebugCapture> captures;
  final int elapsedMs;

  /// 最后一步的结构化结果（列表 / 详情 / 取流）。
  final Object? result;

  /// 每一步的**实际输出**（规则求值之后的结构化产物），按 `search`/`explore`/
  /// `detail`/`episodes`/`play` 分键；与 `steps`（原始响应）互补。
  final Map<String, Object?> outputs;

  Map<String, Object?> toJson() => <String, Object?>{
        'ok': ok,
        'key': key,
        'elapsedMs': elapsedMs,
        'entries': [for (final entry in entries) entry.toJson()],
        'steps': [for (final capture in captures) capture.toJson()],
        'captures': [for (final capture in captures) capture.toJson()],
        'outputs': outputs,
        'result': result,
      };
}

/// 视频源调试服务。
class VideoDebugService {
  VideoDebugService({required VideoFetchService fetch}) : _fetch = fetch;

  final VideoFetchService _fetch;

  /// `key` 形态：
  /// - `http(s)://…` → 详情（含选集）→ 首集取流；
  /// - `play:<workUrl>|<epUrl>` 或 `play:<epUrl>` → 取流；
  /// - `explore:<分类地址>` 或 `分类::地址` → 发现列表 → 第一条详情 → 首集取流；
  /// - `search:<关键词>` 或普通词 → 搜索 → 第一条详情 → 首集取流。
  Future<VideoDebugResult> run(
    String sourceUrl,
    String key, {
    bool fullBody = false,
  }) async {
    final source = _fetch.requireSource(sourceUrl);
    final trimmed = key.trim();
    if (trimmed.isEmpty) {
      throw const LegadoException(ErrorCode.invalid, '调试入口不能为空');
    }

    final watch = Stopwatch()..start();
    final entries = <VideoDebugEntry>[];
    final captures = <VideoDebugCapture>[];
    final outputs = <String, Object?>{};
    Object? result;
    var lastStage = '调试';

    void log(
      String stage,
      String message, {
      String level = 'info',
      int? elapsedMs,
    }) {
      lastStage = stage;
      entries.add(VideoDebugEntry(
        level: level,
        stage: stage,
        message: message,
        timeMs: watch.elapsedMilliseconds,
        elapsedMs: elapsedMs,
      ));
    }

    final previousSink = _fetch.debugSink;
    final previousMaxBodyChars = _fetch.debugMaxBodyChars;
    if (fullBody) _fetch.debugMaxBodyChars = null;
    _fetch.debugSink = (capture) {
      if (capture.sourceUrl != source.videoSourceUrl) return;
      captures.add(capture);
    };

    var ok = true;
    try {
      Future<void> detailAndPlay(String workUrl) async {
        log('详情', '︾开始解析详情页与选集: $workUrl');
        final w = Stopwatch()..start();
        final detail = await _fetch.detail(
          source.videoSourceUrl,
          workUrl,
          refresh: true,
        );
        w.stop();
        log(
          '详情',
          '︽详情页解析完成',
          elapsedMs: w.elapsedMilliseconds,
        );
        log(
          '详情',
          '⇒名称「${detail.name}」'
          '${detail.actor.isEmpty ? '' : ' · 讲师「${detail.actor}」'}'
          ' · 选集 ${detail.episodes.length} 条',
        );
        result = detail.toJson();
        outputs['detail'] = detail.toJson();
        outputs['episodes'] = <String, Object?>{
          'count': detail.episodes.length,
          'items': [for (final ep in detail.episodes) ep.toJson()],
        };
        if (detail.episodes.isEmpty) {
          log('选集', '✗ 选集为空（检查 ruleVideoEpisodes.list）', level: 'error');
          ok = false;
          return;
        }
        final first = detail.episodes.first;
        log('取流', '︾开始取流: ${first.name}（${first.epId}）');
        final p = Stopwatch()..start();
        final streams = await _fetch.fetchStreams(
          source.videoSourceUrl,
          detail.workUrl,
          first.epId,
        );
        p.stop();
        log('取流', '︽取流完成', elapsedMs: p.elapsedMilliseconds);
        result = streams.toJson();
        outputs['play'] = streams.toJson();
        log(
          '取流',
          '⇒候选流 ${streams.streams.length} 条'
          '${streams.errors.isEmpty ? '' : ' · 跳过 ${streams.errors.length} 条（${streams.errors.first}）'}',
        );
        if (streams.streams.isEmpty) {
          log('取流', '✗ 没有可用候选流', level: 'error');
          ok = false;
        }
      }

      Future<void> listThenDetail(List<VideoWorkView> list, String label) async {
        final output = <String, Object?>{
          'count': list.length,
          'list': [for (final w in list) w.toJson()],
        };
        outputs[label] = output;
        if (list.isEmpty) {
          throw LegadoException(
            ErrorCode.invalid,
            '$label没有命中任何作品（关键词不匹配 / 站点反爬 / 需要登录）',
          );
        }
        log(label, '⇒命中 ${list.length} 条，取第一条继续：${list.first.name}');
        result = output;
        await detailAndPlay(list.first.workUrl);
      }

      if (isAbsUrl(trimmed)) {
        await detailAndPlay(trimmed);
      } else if (trimmed.startsWith('play:')) {
        final rest = trimmed.substring(5).trim();
        final parts = rest.split('|');
        final work = parts.length >= 2 ? parts[0].trim() : '';
        final ep = parts.length >= 2 ? parts[1].trim() : rest;
        log('取流', '⇒取流入口 workUrl=「$work」 epUrl=「$ep」');
        final p = Stopwatch()..start();
        final streams = await _fetch.fetchStreams(
          source.videoSourceUrl,
          work,
          ep,
        );
        p.stop();
        log('取流', '︽取流完成', elapsedMs: p.elapsedMilliseconds);
        result = streams.toJson();
        outputs['play'] = streams.toJson();
        log(
          '取流',
          '⇒候选流 ${streams.streams.length} 条'
          '${streams.errors.isEmpty ? '' : ' · 跳过 ${streams.errors.length} 条（${streams.errors.first}）'}',
        );
        if (streams.streams.isEmpty) {
          log('取流', '✗ 没有可用候选流', level: 'error');
          ok = false;
        }
      } else if (trimmed.startsWith('explore:')) {
        final url = trimmed.substring(8).trim();
        log('发现', '⇒开始访问发现页: $url');
        final w = Stopwatch()..start();
        final list = await _fetch.explore(source.videoSourceUrl, url, 1);
        w.stop();
        log('发现', '︽发现页解析完成', elapsedMs: w.elapsedMilliseconds);
        await listThenDetail(list, '发现');
      } else if (trimmed.contains('::')) {
        final url = trimmed.substring(trimmed.indexOf('::') + 2).trim();
        log('发现', '⇒开始访问发现页: $url');
        final w = Stopwatch()..start();
        final list = await _fetch.explore(source.videoSourceUrl, url, 1);
        w.stop();
        log('发现', '︽发现页解析完成', elapsedMs: w.elapsedMilliseconds);
        await listThenDetail(list, '发现');
      } else {
        final keyword = trimmed.startsWith('search:')
            ? trimmed.substring(7).trim()
            : trimmed;
        log('搜索', '⇒开始搜索关键字: $keyword');
        final w = Stopwatch()..start();
        final list = await _fetch.search(source.videoSourceUrl, keyword, 1);
        w.stop();
        log('搜索', '︽搜索页解析完成', elapsedMs: w.elapsedMilliseconds);
        await listThenDetail(list, '搜索');
      }
      log('调试', '︽调试完成');
    } on LegadoException catch (e) {
      ok = false;
      log(lastStage, '✗ ${e.message}', level: 'error');
    } on CloudflareChallengeException catch (e) {
      ok = false;
      log(
        lastStage,
        '✗ 站点要求人机验证（${e.reason ?? 'cf-mitigated: challenge'}）。'
        '若刚登录过：登录用的 cookie/UA 与抓取请求不一致——'
        '重新走一次「视频源登录」的内置浏览器，或先完成一次验证再调试',
        level: 'error',
      );
    } on Object catch (e) {
      ok = false;
      log(lastStage, '✗ $e', level: 'error');
    } finally {
      _fetch.debugSink = previousSink;
      _fetch.debugMaxBodyChars = previousMaxBodyChars;
    }

    return VideoDebugResult(
      ok: ok,
      key: trimmed,
      entries: entries,
      captures: captures,
      outputs: outputs,
      elapsedMs: watch.elapsedMilliseconds,
      result: result,
    );
  }
}
