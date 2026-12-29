import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:legado_core/legado_core.dart' show VideoModule, VideoPlayService;

import '../../../core/bridge/legado_client.dart';
import '../../../core/widgets/app_toast.dart';
import '../video_api.dart';
import '../video_bridge_protocol.dart';
import 'video_player_state.dart';

/// WebView 视频播放页（v1 统一播放实现）。
///
/// 播放页从内核回环服务以同源路径 `/player/player.html` 加载，媒体入口也只来自
/// 内核下发的 `http://127.0.0.1:<port>/<token>/...`。页面内控件与 JS 桥协议见
/// `assets/video_player/` 与 [video_bridge_protocol.dart]。
class VideoPlayerPage extends StatefulWidget {
  const VideoPlayerPage({
    super.key,
    required this.sourceUrl,
    required this.workUrl,
    required this.epId,
    this.title = '',
    this.cover = '',
    this.episodes = const [],
    this.startAtSec = 0,
    this.streamIndex,
  });

  final String sourceUrl;
  final String workUrl;
  final String epId;
  final String title;
  final String cover;
  final List<Map<String, dynamic>> episodes;
  final double startAtSec;
  final int? streamIndex;

  static VideoPlayerPage fromRouteArguments(Object? args) {
    final map = args is Map ? args : const <String, Object?>{};
    final rawEpisodes = map['episodes'];
    return VideoPlayerPage(
      sourceUrl: '${map['sourceUrl'] ?? ''}',
      workUrl: '${map['workUrl'] ?? ''}',
      epId: '${map['epId'] ?? ''}',
      title: '${map['title'] ?? ''}',
      cover: '${map['cover'] ?? ''}',
      episodes: rawEpisodes is List
          ? rawEpisodes
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList()
          : const [],
      startAtSec: (map['startAtSec'] as num?)?.toDouble() ?? 0,
      streamIndex: (map['streamIndex'] as num?)?.toInt(),
    );
  }

  @override
  State<VideoPlayerPage> createState() => _VideoPlayerPageState();
}

class _VideoPlayerPageState extends State<VideoPlayerPage> {
  InAppWebViewController? _controller;
  String? _sessionId;
  String? _entryUrl;
  String? _format;
  double _positionSec = 0;
  double _durationSec = 0;
  double _startAtSec = 0;
  int _streamIndex = 0;
  bool _historySaving = false;
  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _pendingLoad;

  @override
  void initState() {
    super.initState();
    _startAtSec = widget.startAtSec;
    _streamIndex = widget.streamIndex ?? 0;
    _configureOrientation();
    _openPlayback();
  }

  @override
  void dispose() {
    _saveHistoryNow();
    final sessionId = _sessionId;
    _sessionId = null;
    if (sessionId != null && sessionId.isNotEmpty) {
      VideoApi.closeSession(sessionId).catchError((Object _) {});
    }
    if (Platform.isAndroid || Platform.isIOS) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    super.dispose();
  }

  Future<void> _configureOrientation() async {
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    if (Platform.isAndroid || Platform.isIOS) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
  }

  /// 把播放页资产注册到回环服务，使页面与媒体分片同源。
  static Future<void> registerAssets(VideoPlayService play) async {
    const files = <String, String>{
      '/player/player.html': 'assets/video_player/player.html',
      '/player/player.css': 'assets/video_player/player.css',
      '/player/player.js': 'assets/video_player/player.js',
      '/player/hls.min.js': 'assets/video_player/hls.min.js',
    };
    for (final entry in files.entries) {
      final bytes = await rootBundle.load(entry.value);
      final mime = switch (entry.key) {
        '/player/player.html' => 'text/html; charset=utf-8',
        '/player/player.css' => 'text/css; charset=utf-8',
        _ => 'application/javascript; charset=utf-8',
      };
      play.registerStaticAsset(entry.key, bytes.buffer.asUint8List(), mime);
    }
  }

  Future<void> _openPlayback({bool keepPosition = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final play = VideoModule.instance?.playService;
      if (play == null) throw StateError('视频模块尚未初始化');
      await registerAssets(play);
      final result = await VideoApi.play(
        widget.sourceUrl,
        widget.workUrl,
        widget.epId,
        streamIndex: _streamIndex,
      );
      final entryUrl = '${result['entryUrl'] ?? ''}';
      if (entryUrl.isEmpty) throw StateError('未取得回环播放入口');
      final oldSession = _sessionId;
      if (!mounted) {
        VideoApi.closeSession('${result['sessionId'] ?? ''}').catchError((Object _) {});
        return;
      }
      setState(() {
        _sessionId = '${result['sessionId'] ?? ''}';
        _entryUrl = entryUrl;
        _format = '${result['format'] ?? 'hls'}';
        _streamIndex = (result['selectedIndex'] as num?)?.toInt() ?? _streamIndex;
        _loading = false;
      });
      if (oldSession != null && oldSession != _sessionId) {
        VideoApi.closeSession(oldSession).catchError((Object _) {});
      }
      final cmd = _buildLoadCommand(result, keepPosition ? _positionSec : _startAtSec);
      final controller = _controller;
      if (controller == null) {
        _pendingLoad = cmd;
      } else {
        await _sendCommand(cmd);
      }
    } on LegadoError catch (e) {
      if (!mounted) return;
      setState(() {
        _error = videoErrorMessage(e.code, e.message);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '无法起播：$e';
        _loading = false;
      });
    }
  }

  Map<String, Object?> _buildLoadCommand(
    Map<String, dynamic> result,
    double startAt,
  ) {
    final streams = (result['streams'] as List?)
            ?.whereType<Map>()
            .map((e) => Map<String, Object?>.from(e))
            .toList() ??
        const <Map<String, Object?>>[];
    return {
      'type': 'load',
      'entryUrl': result['entryUrl'] ?? '',
      'format': result['format'] ?? 'hls',
      'startAtSec': startAt,
      'rate': 1.0,
      'volume': 1.0,
      'muted': false,
      'selectedIndex': result['selectedIndex'] ?? 0,
      'title': widget.title,
      'streams': streams,
    };
  }

  Future<void> _sendCommand(Map<String, Object?> cmd) async {
    final controller = _controller;
    if (controller == null) {
      _pendingLoad = cmd;
      return;
    }
    try {
      await controller.evaluateJavascript(
        source: encodeVideoBridgeCommand(cmd),
      );
    } catch (_) {}
  }

  void _onBridgeArgs(List<dynamic> args) {
    if (args.isEmpty) return;
    final event = VideoBridgeEvent.decode(args.first);
    if (event == null) return;
    switch (event.type) {
      case VideoBridgeEventType.ready:
        final pending = _pendingLoad;
        _pendingLoad = null;
        if (pending != null) _sendCommand(pending);
        break;
      case VideoBridgeEventType.state:
        if (!event.playing || event.ended) _saveHistoryNow();
        break;
      case VideoBridgeEventType.progress:
        _positionSec = event.positionSec;
        _durationSec = event.durationSec;
        if (_historyThrottle.shouldSave(DateTime.now().millisecondsSinceEpoch)) {
          _saveHistoryNow();
        }
        break;
      case VideoBridgeEventType.ended:
        _saveHistoryNow();
        _playNextEpisode();
        break;
      case VideoBridgeEventType.error:
        _saveHistoryNow();
        if (mounted && event.code.isNotEmpty) {
          showAppToast(
            context,
            videoErrorMessage(event.code, event.message),
            mounted: mounted,
          );
        }
        break;
      case VideoBridgeEventType.back:
        if (mounted) Navigator.of(context).maybePop();
        break;
      case VideoBridgeEventType.episodes:
        _showEpisodeSheet();
        break;
      case VideoBridgeEventType.retry:
        final url = _entryUrl;
        if (url != null) {
          _sendCommand({
            'type': 'load',
            'entryUrl': url,
            'format': _format ?? 'hls',
            'startAtSec': _positionSec,
          });
        }
        break;
      case VideoBridgeEventType.reloadStream:
        _openPlayback(keepPosition: true);
        break;
      case VideoBridgeEventType.selectStream:
        _streamIndex = event.index;
        _openPlayback(keepPosition: true);
        break;
      case VideoBridgeEventType.quality:
      case VideoBridgeEventType.unknown:
        break;
    }
  }

  final _historyThrottle = VideoProgressThrottle();

  Future<void> _saveHistoryNow() async {
    if (_historySaving || widget.sourceUrl.isEmpty || widget.workUrl.isEmpty) {
      return;
    }
    final pos = _positionSec.round();
    final dur = _durationSec.round();
    if (pos == 0 && dur == 0) return;
    _historySaving = true;
    _historyThrottle.markSaved(DateTime.now().millisecondsSinceEpoch);
    try {
      await VideoApi.saveHistory(
        sourceUrl: widget.sourceUrl,
        workUrl: widget.workUrl,
        epId: widget.epId,
        epTitle: _currentEpisode()?['name'] as String? ?? '',
        title: widget.title,
        cover: widget.cover,
        positionSec: pos,
        durationSec: dur,
      );
    } catch (_) {} finally {
      _historySaving = false;
    }
  }

  Map<String, dynamic>? _currentEpisode() {
    for (final ep in widget.episodes) {
      if ('${ep['epId'] ?? ''}' == widget.epId) return ep;
    }
    return null;
  }

  void _playNextEpisode() {
    final next = nextEpisodeId(widget.episodes, widget.epId);
    if (next == null) {
      if (mounted) showAppToast(context, '已播放完毕', mounted: mounted);
      return;
    }
    final name = widget.episodes
        .firstWhere((e) => '${e['epId'] ?? ''}' == next)['name'];
    _switchEpisode(next, '$name');
  }

  Future<void> _switchEpisode(String epId, String epTitle) async {
    await _saveHistoryNow();
    if (!mounted) return;
    await Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => VideoPlayerPage(
          sourceUrl: widget.sourceUrl,
          workUrl: widget.workUrl,
          epId: epId,
          title: widget.title,
          cover: widget.cover,
          episodes: widget.episodes,
          startAtSec: 0,
          streamIndex: _streamIndex,
        ),
      ),
    );
  }

  void _showEpisodeSheet() {
    if (widget.episodes.isEmpty || !mounted) return;
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final ep in widget.episodes) {
      groups.putIfAbsent('${ep['group'] ?? '默认'}', () => []).add(ep);
    }
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1C1C1E),
      builder: (ctx) => SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '选集 · ${widget.title}',
                      style: const TextStyle(fontSize: 16, color: Colors.white),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white),
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                children: [
                  for (final entry in groups.entries) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                      child: Text(
                        entry.key,
                        style: const TextStyle(fontSize: 13, color: Colors.white70),
                      ),
                    ),
                    for (final ep in entry.value)
                      ListTile(
                        dense: true,
                        title: Text(
                          '${ep['name'] ?? ''}',
                          style: TextStyle(
                            color: '${ep['epId'] ?? ''}' == widget.epId
                                ? Colors.lightBlueAccent
                                : Colors.white,
                          ),
                        ),
                        onTap: () {
                          Navigator.of(ctx).pop();
                          final epId = '${ep['epId'] ?? ''}';
                          if (epId.isNotEmpty && epId != widget.epId) {
                            _switchEpisode(epId, '${ep['name'] ?? ''}');
                          }
                        },
                      ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final base = _entryUrl == null ? '' : VideoApi.loopbackBaseOf(_entryUrl!);
    final playerUrl = base.isEmpty ? '' : '$base/player/player.html';
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          if (playerUrl.isNotEmpty)
            InAppWebView(
              initialUrlRequest: URLRequest(url: WebUri(playerUrl)),
              initialSettings: InAppWebViewSettings(
                javaScriptEnabled: true,
                supportZoom: false,
                builtInZoomControls: false,
                displayZoomControls: false,
                mediaPlaybackRequiresUserGesture: false,
                allowsInlineMediaPlayback: true,
                useWideViewPort: true,
                loadWithOverviewMode: true,
                transparentBackground: false,
              ),
              onWebViewCreated: (controller) {
                _controller = controller;
                controller.addJavaScriptHandler(
                  handlerName: 'videoBridge',
                  callback: _onBridgeArgs,
                );
              },
              onLoadError: (controller, url, code, message) {
                if (!mounted) return;
                setState(() => _error = '播放页加载失败：$message');
              },
            ),
          if (_loading)
            const Center(
              child: CircularProgressIndicator(color: Colors.white),
            ),
          if (_error != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white),
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: () => _openPlayback(),
                      child: const Text('重新取流'),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 供其它页面组织播放页参数的辅助（避免各处手拼 Map）。
Map<String, Object?> videoPlaybackArguments({
  required String sourceUrl,
  required String workUrl,
  required String epId,
  String title = '',
  String cover = '',
  List<Map<String, dynamic>> episodes = const [],
  double startAtSec = 0,
  int? streamIndex,
}) => {
  'sourceUrl': sourceUrl,
  'workUrl': workUrl,
  'epId': epId,
  'title': title,
  'cover': cover,
  'episodes': episodes,
  'startAtSec': startAtSec,
  if (streamIndex != null) 'streamIndex': streamIndex,
};


