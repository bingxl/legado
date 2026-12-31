/// 书源调试域。
///
/// 对齐原版 `model/Debug.kt` + `ui/book/source/debug/*`：
/// 原版调试不是「跑一遍校验」，而是**按调试入口真跑一条链路**，边跑边打日志，
/// 并把每一步的响应原文留下来供菜单查看（`menu_search_src` / `menu_book_src` /
/// `menu_toc_src` / `menu_content_src`）。这里把同一件事拆成两半：
///
/// - 日志与链路编排在本文件（`SourceDebugService`）；
/// - 原始响应由 [SourceFetchService.debugSink] 在抓取点回吐，避免在规则引擎里
///   塞满调试分支。
///
/// 与 `Source.Validate` 的分工：Validate 只做**静态**字段检查（不联网），
/// 调试要真发请求，两者不能互相替代。
library;

import 'dart:convert';

import '../../domain/domain.dart';
import '../../kernel/errors.dart';
import '../../net/net.dart' show CloudflareChallengeException;
import '../../util/url.dart';
import 'source_debug_capture.dart';
import 'source_fetch_service.dart';

/// 一条调试日志。
class SourceDebugEntry {
  const SourceDebugEntry({
    required this.level,
    required this.stage,
    required this.message,
    required this.timeMs,
    this.elapsedMs,
  });

  /// `info` / `error`。原版用 `state == -1` 标红，这里用 level 表达。
  final String level;

  /// 阶段名：搜索 / 发现 / 详情 / 目录 / 正文 / 调试。
  final String stage;

  final String message;

  /// 相对调试开始的毫秒数（原版 `[mm:ss.SSS]` 前缀）。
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
class SourceDebugResult {
  const SourceDebugResult({
    required this.ok,
    required this.entries,
    required this.captures,
    required this.elapsedMs,
    this.outputs = const {},
  });

  final bool ok;
  final List<SourceDebugEntry> entries;
  final List<SourceDebugCapture> captures;
  final int elapsedMs;

  /// 每一步的**实际输出**（规则求值之后的结构化产物），按 `search`/`explore`/
  /// `info`/`toc`/`content` 分键；与 `captures`（规则求值之前的原始响应）互补。
  final Map<String, Object?> outputs;

  Map<String, Object?> toJson() => <String, Object?>{
        'ok': ok,
        'elapsedMs': elapsedMs,
        'entries': [for (final entry in entries) entry.toJson()],
        'captures': [for (final capture in captures) capture.toJson()],
        // 与 Video.Debug.Run 的 `steps` 同名，便于 agent 统一处理。
        'steps': [for (final capture in captures) capture.toJson()],
        'outputs': outputs,
      };
}

/// 书源调试服务。
class SourceDebugService {
  SourceDebugService({required SourceFetchService fetch}) : _fetch = fetch;

  final SourceFetchService _fetch;

  /// 跑一次调试。
  ///
  /// [key] 的形态决定从哪一步开始（对齐原版 `Debug.startDebug`）：
  /// - 绝对地址 → 详情页；
  /// - `分类::地址` → 发现页；
  /// - `++地址` → 目录页；
  /// - `--地址` → 正文页；
  /// - 其它 → 当搜索关键词。
  Future<SourceDebugResult> run(
    int sourceId,
    String key, {
    bool fullBody = false,
  }) async {
    final source = _fetch.requireSource(sourceId);
    final trimmed = key.trim();
    if (trimmed.isEmpty) {
      throw const LegadoException(ErrorCode.invalid, '调试入口不能为空');
    }

    final watch = Stopwatch()..start();
    final entries = <SourceDebugEntry>[];
    final captures = <SourceDebugCapture>[];
    final outputs = <String, Object?>{};
    var lastStage = '调试';

    void log(
      String stage,
      String message, {
      String level = 'info',
      int? elapsedMs,
    }) {
      lastStage = stage;
      entries.add(SourceDebugEntry(
        level: level,
        stage: stage,
        message: message,
        timeMs: watch.elapsedMilliseconds,
        elapsedMs: elapsedMs,
      ));
    }

    // 只收本次书源的响应：阅读器/预取可能在同时抓别的源。
    final previousSink = _fetch.debugSink;
    final previousLogSink = _fetch.debugLogSink;
    final previousMaxBodyChars = _fetch.debugMaxBodyChars;
    if (fullBody) _fetch.debugMaxBodyChars = null;
    _fetch.debugSink = (capture) {
      if (capture.sourceUrl != source.bookSourceUrl) return;
      captures.add(capture);
    };
    _fetch.debugLogSink = (level, message) {
      entries.add(SourceDebugEntry(
        level: level == 'error' ? 'error' : 'info',
        stage: lastStage,
        message: 'java.log: $message',
        timeMs: watch.elapsedMilliseconds,
      ));
    };

    var ok = true;
    try {
      final runner = _Runner(
        fetch: _fetch,
        source: source,
        sourceId: sourceId,
        log: log,
        outputs: outputs,
      );
      await runner.dispatch(trimmed);
      log('调试', '︽调试完成');
    } on LegadoException catch (e) {
      ok = false;
      log(lastStage, '✗ ${e.message}', level: 'error');
    } on CloudflareChallengeException catch (e) {
      // 挑战异常如果只打原始 toString，用户看到的是一串类名，无从下手。
      ok = false;
      log(
        lastStage,
        '✗ 站点要求人机验证（${e.reason ?? 'cf-mitigated: challenge'}）。'
        '若刚登录过：登录用的 cookie/UA 与抓取请求不一致——'
        '重新走一次「书源登录」的内置浏览器，或先完成一次验证再调试',
        level: 'error',
      );
    } on Object catch (e) {
      ok = false;
      log(lastStage, '✗ $e', level: 'error');
    } finally {
      _fetch.debugSink = previousSink;
      _fetch.debugLogSink = previousLogSink;
      _fetch.debugMaxBodyChars = previousMaxBodyChars;
    }

    return SourceDebugResult(
      ok: ok,
      entries: entries,
      captures: captures,
      outputs: outputs,
      elapsedMs: watch.elapsedMilliseconds,
    );
  }
}

/// 日志回调（stage / message / level / 耗时）。
typedef _Log = void Function(
  String stage,
  String message, {
  String level,
  int? elapsedMs,
});

/// 链路执行器：每步成功就继续下一步，抛异常由 [SourceDebugService.run] 收口。
class _Runner {
  _Runner({
    required this.fetch,
    required this.source,
    required this.sourceId,
    required this.log,
    required this.outputs,
  });

  final SourceFetchService fetch;
  final BookSource source;
  final int sourceId;
  final _Log log;
  final Map<String, Object?> outputs;

  Future<void> dispatch(String key) async {
    if (isAbsUrl(key)) {
      log('详情', '⇒开始访问详情页: $key');
      await info(key);
      return;
    }
    final separator = key.indexOf('::');
    if (separator >= 0) {
      final url = key.substring(separator + 2).trim();
      log('发现', '⇒开始访问发现页: $url');
      await explore(url);
      return;
    }
    if (key.startsWith('++')) {
      final url = key.substring(2).trim();
      log('目录', '⇒开始访问目录页: $url');
      await toc(url, url);
      return;
    }
    if (key.startsWith('--')) {
      final url = key.substring(2).trim();
      log('正文', '⇒开始访问正文页: $url');
      await content(url, url, title: '调试');
      return;
    }
    log('搜索', '⇒开始搜索关键字: $key');
    await search(key);
  }

  Future<void> search(String keyword) async {
    log('搜索', '︾开始解析搜索页');
    final watch = Stopwatch()..start();
    final results = await fetch.search(sourceId, keyword, 1);
    watch.stop();
    log('搜索', '︽搜索页解析完成', elapsedMs: watch.elapsedMilliseconds);
    outputs['search'] = <String, Object?>{
      'keyword': keyword,
      'count': results.length,
      'items': [for (final book in results) book.toJson()],
    };
    if (results.isEmpty) {
      throw const LegadoException(
        ErrorCode.invalid,
        '搜索没有命中任何书籍（关键词不匹配 / 站点反爬 / 需要登录）',
      );
    }
    final first = results.first;
    log('搜索', '⇒命中 ${results.length} 条，取第一条继续：${first.name}');
    await info(
      first.bookUrl,
      variables: _decodeVariables(first.variable),
    );
  }

  Future<void> explore(String url) async {
    log('发现', '︾开始解析发现页');
    final watch = Stopwatch()..start();
    final results = await fetch.explore(sourceId, url, 1);
    watch.stop();
    log('发现', '︽发现页解析完成', elapsedMs: watch.elapsedMilliseconds);
    outputs['explore'] = <String, Object?>{
      'url': url,
      'count': results.length,
      'items': [for (final book in results) book.toJson()],
    };
    if (results.isEmpty) {
      throw const LegadoException(ErrorCode.invalid, '发现页没有解析出书籍');
    }
    final first = results.first;
    log('发现', '⇒命中 ${results.length} 条，取第一条继续：${first.name}');
    await info(
      first.bookUrl,
      variables: _decodeVariables(first.variable),
    );
  }

  Future<void> info(
    String bookUrl, {
    Map<String, String> variables = const {},
  }) async {
    log('详情', '︾开始解析详情页');
    final watch = Stopwatch()..start();
    final info = await fetch.debugInfo(
      source,
      bookUrl,
      variables: variables,
    );
    watch.stop();
    log('详情', '︽详情页解析完成', elapsedMs: watch.elapsedMilliseconds);
    outputs['info'] = <String, Object?>{
      'bookUrl': bookUrl,
      'fields': info,
    };
    log(
      '详情',
      '⇒书名「${info['name'] ?? ''}」 · 作者「${info['author'] ?? ''}」'
      '${'${info['lastChapter'] ?? ''}'.trim().isEmpty ? '' : ' · 最新「${info['lastChapter']}」'}',
    );
    final tocUrl = '${info['tocUrl'] ?? ''}'.trim();
    await toc(tocUrl.isEmpty ? bookUrl : tocUrl, bookUrl);
  }

  Future<void> toc(String tocUrl, String bookUrl) async {
    log('目录', '︾开始解析目录页');
    final watch = Stopwatch()..start();
    final chapters = await fetch.debugToc(source, tocUrl, bookUrl);
    watch.stop();
    log('目录', '︽目录页解析完成', elapsedMs: watch.elapsedMilliseconds);
    outputs['toc'] = <String, Object?>{
      'tocUrl': tocUrl,
      'bookUrl': bookUrl,
      'count': chapters.length,
      'chapters': [for (final chapter in chapters) chapter.toRow()],
    };
    // 原版过滤卷名（`isVolume && url.startsWith(title)`）：那些不是正文章节。
    final body = chapters
        .where((chapter) => !(chapter.isVolume && chapter.url.startsWith(chapter.title)))
        .toList();
    log('目录', '⇒共 ${chapters.length} 章，可读正文 ${body.length} 章');
    if (body.isEmpty) {
      throw const LegadoException(ErrorCode.invalid, '目录里没有正文章节');
    }
    // 原版取第 2 章做正文（第 1 章常被站点换成「最新章节」占位）。
    final next = body.length > 1 ? body[1].url : body.first.url;
    final target = body.first;
    log('目录', '⇒用「${target.title}」做正文实测');
    await content(target.url, bookUrl, title: target.title, nextChapterUrl: next);
  }

  Future<void> content(
    String chapterUrl,
    String bookUrl, {
    String title = '调试',
    String? nextChapterUrl,
  }) async {
    log('正文', '︾开始解析正文页');
    final watch = Stopwatch()..start();
    final content = await fetch.fetchContent(
      source,
      bookUrl,
      chapterUrl,
      chapterTitle: title,
      nextChapterUrl: nextChapterUrl,
    );
    watch.stop();
    log('正文', '︽正文页解析完成', elapsedMs: watch.elapsedMilliseconds);
    final text = _plainText(content.html);
    outputs['content'] = <String, Object?>{
      'chapterUrl': chapterUrl,
      'bookUrl': bookUrl,
      'title': content.title,
      'textLength': text.length,
      'text': text,
      'html': content.html,
      'images': content.images,
    };
    log(
      '正文',
      '⇒正文 ${text.length} 字'
      '${content.images.isEmpty ? '' : ' · 图片 ${content.images.length} 张'}'
      '${content.title == null ? '' : ' · 标题「${content.title}」'}',
    );
    if (text.isNotEmpty) {
      log('正文', text.length > 300 ? '${text.substring(0, 300)}…' : text);
    }
  }

  /// 搜索/发现结果里的 `variable` 是 JSON 串，详情/目录规则可能依赖它。
  Map<String, String> _decodeVariables(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return const {};
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) {
        return {
          for (final entry in decoded.entries)
            '${entry.key}': '${entry.value}',
        };
      }
    } on FormatException {
      // 变量串坏了不该让整条调试链挂掉，忽略即可。
    }
    return const {};
  }

  /// 正文 HTML → 纯文本，只用于日志里的预览。
  String _plainText(String html) => html
      .replaceAll(RegExp(r'<(script|style)[\s\S]*?</\1>', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll(RegExp(r'[ \t]+'), ' ')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
}
