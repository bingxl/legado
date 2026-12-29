import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:legado_core/src/domain/video.dart';
import 'package:legado_core/src/media/media_error.dart';
import 'package:legado_core/src/media/media_session.dart';
import 'package:legado_core/src/media/upstream.dart';
import 'package:legado_core/src/service/video/video_fetch_service.dart';
import 'package:legado_core/src/service/video/video_play_service.dart';
import 'package:legado_core/src/service/video/video_source_service.dart';
import 'package:legado_core/src/store/database.dart';
import 'package:legado_core/src/store/store.dart';
import 'package:test/test.dart';

import '../store/store_test_support.dart';

void main() {
  late HttpServer upstreamServer;
  late String base;
  late Directory home;
  late LegadoDatabase db;
  late StoreDaos daos;
  late VideoFetchService fetch;
  late VideoPlayService play;
  final hits = <String, int>{};
  final seenHeaders = <String, String>{};

  const keyBytes = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16];

  // dart:io 的 HttpResponse.write 默认按 Latin-1 编码，非 ASCII 文本必须走字节写入。
  void writeText(HttpResponse response, String text) =>
      response.add(utf8.encode(text));

  String hexOf(String text) => utf8
      .encode(text)
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();

  const encManifest = '#EXTM3U\n'
      '#EXT-X-TARGETDURATION:6\n'
      '#EXT-X-KEY:METHOD=AES-128,URI="/enc/key.bin"\n'
      '#EXTINF:6.0,\n'
      '/enc/seg1.ts\n'
      '#EXT-X-ENDLIST\n';
  const encKeyHex = '101112131415161718191a1b1c1d1e1f';
  const encManifestHook =
      r'''@js:if(url.indexOf('/enc/')<0)return '';try{return java.bytesToStr(java.hexDecodeToByteArray(String(result).trim()),'utf-8');}catch(e){return '';}''';
  const encKeyHook =
      r'''@js:if(url.indexOf('/enc/')<0)return '';return java.bytesToStr(java.hexDecodeToByteArray(String(result).trim()),'utf-8');''';

  Future<MediaSession> _simpleSession(
    String url,
    String format, {
    bool prepare = true,
  }) async {
    final index = play.sessionCount;
    final session = MediaSession(
      sessionId: 'session-$index',
      token: 'token$index${'0' * 40}',
      sourceUrl: base,
      workUrl: '$base/work/1',
      epId: '$base/ep/1',
      streams: [VideoStream(url: url, format: format)],
      selectedIndex: 0,
      upstream: MediaUpstream(allowLocal: true),
      cache: play.cache,
      sourceHeaders: const {},
      allowLocal: true,
    );
    if (prepare) await session.prepare();
    play.registerSession(session);
    return session;
  }

  setUp(() async {
    hits.clear();
    seenHeaders.clear();
    home = await Directory.systemTemp.createTemp('legado-media-server');
    upstreamServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${upstreamServer.port}';
    upstreamServer.listen((request) async {
      final path = request.uri.path;
      hits[path] = (hits[path] ?? 0) + 1;
      seenHeaders[path] = request.headers.value('x-test') ?? '';
      final response = request.response;
      response.headers.set('access-control-allow-origin', '*');

      if (path == '/master.m3u8') {
        response.headers.contentType = ContentType.parse('application/vnd.apple.mpegurl');
        writeText(response,'''#EXTM3U
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",URI="sub.m3u8"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="原声",URI="audio.m3u8",DEFAULT=YES
#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360,AUDIO="aud"
v/360.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2400000,RESOLUTION=1280x720,AUDIO="aud"
v/720.m3u8
''');
      } else if (path == '/v/720.m3u8' || path == '/v/360.m3u8') {
        response.headers.contentType = ContentType.parse('application/vnd.apple.mpegurl');
        writeText(response, '''#EXTM3U
#EXT-X-TARGETDURATION:6
#EXT-X-MAP:URI="../init.mp4"
#EXT-X-KEY:METHOD=AES-128,URI="/key.bin"
#EXTINF:6.0,
../seg1.ts
#EXTINF:6.0,
../seg2.ts
#EXT-X-ENDLIST
''');
      } else if (path == '/audio.m3u8') {
        response.headers.contentType = ContentType.parse('application/vnd.apple.mpegurl');
        writeText(response,'#EXTM3U\n#EXTINF:6.0,\naudio.ts\n#EXT-X-ENDLIST\n');
      } else if (path == '/key.bin') {
        response.add(keyBytes);
      } else if (path == '/init.mp4') {
        response.add([0x66, 0x74, 0x79, 0x70]);
      } else if (path == '/seg1.ts') {
        response.add([0x47, 0x40, 0x11, 0x10, 0x01, 0x02]);
      } else if (path == '/seg2.ts') {
        final range = request.headers.value('range');
        final data = List<int>.generate(32, (i) => i + 1);
        if (range != null) {
          final m = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(range);
          if (m != null) {
            final start = int.parse(m.group(1)!);
            final end = int.parse(m.group(2)!).clamp(0, data.length - 1);
            final slice = data.sublist(start, end + 1);
            response.statusCode = 206;
            response.headers.set('content-range', 'bytes $start-$end/${data.length}');
            response.add(slice);
            await response.close();
            return;
          }
        }
        response.add(data);
      } else if (path == '/movie.mp4') {
        final data = List<int>.generate(64, (i) => i + 10);
        final range = request.headers.value('range');
        if (range != null) {
          final m = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(range);
          if (m != null) {
            final start = int.parse(m.group(1)!);
            final end = int.parse(m.group(2)!).clamp(0, data.length - 1);
            response.statusCode = 206;
            response.headers.set('content-range', 'bytes $start-$end/${data.length}');
            response.add(data.sublist(start, end + 1));
            await response.close();
            return;
          }
        }
        response.add(data);
      } else if (path == '/expired.m3u8') {
        response.statusCode = 403;
      } else if (path == '/html.m3u8') {
        response.headers.contentType = ContentType.html;
        writeText(response,'<html>login required</html>');
      } else if (path == '/sample-aes.m3u8') {
        writeText(response,'#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI="k.bin"\n#EXTINF:4,\na.ts\n');
      } else if (path == '/mirror.m3u8') {
        response.statusCode = 500;
      } else if (path == '/mirror-ok.m3u8') {
        writeText(response,'#EXTM3U\n#EXTINF:4,\nseg1.ts\n#EXT-X-ENDLIST\n');
      } else if (path == '/enc/manifest.m3u8') {
        // 模拟站点把密文体以 text/html 返回（icourse163 的真实行为）。
        response.headers.contentType = ContentType.html;
        writeText(response, hexOf(encManifest));
      } else if (path == '/enc/key.bin') {
        writeText(response, hexOf(encKeyHex));
      } else if (path == '/enc/bad.m3u8') {
        writeText(response, hexOf(encManifest));
      } else if (path == '/enc/seg1.ts') {
        response.add([0x47, 0x40, 0x11, 0x10, 0x07, 0x08]);
      } else {
        response.statusCode = 404;
      }
      await response.close();
    });

    db = openTestDb();
    daos = StoreDaos(db.db);
    VideoSourceService(daos, allowLocal: true).save(jsonEncode({
      'videoSourceUrl': base,
      'videoSourceName': '媒体假站',
      'ruleVideoPlay': {
        'streams': '@js:return JSON.stringify([{url:"$base/v/720.m3u8",format:"hls",label:"720P",quality:720},{url:"$base/v/360.m3u8",format:"hls",label:"360P",quality:360}])',
      },
    }));
    fetch = VideoFetchService(daos: daos, allowLocal: true);
    play = VideoPlayService(
      fetch: fetch,
      homeDir: home.path,
      allowLocal: true,
    );
    await play.start();
  });

  tearDown(() async {
    await play.close();
    fetch.close();
    db.close();
    await upstreamServer.close(force: true);
    if (home.existsSync()) home.deleteSync(recursive: true);
  });

  HttpClient client() => HttpClient()..connectionTimeout = const Duration(seconds: 5);

  Future<HttpClientResponse> get(Uri uri, {String? range, String? host}) async {
    final c = client();
    final req = await c.getUrl(uri);
    if (range != null) req.headers.set('range', range);
    if (host != null) req.headers.set('host', host);
    final resp = await req.close();
    return resp;
  }

  Future<List<int>> readBytes(HttpClientResponse resp) async =>
      (await resp.toList()).expand((b) => b).toList();

  Future<String> readText(HttpClientResponse resp) async =>
      utf8.decode(await readBytes(resp));

  test('令牌校验、Host 校验与 CORS / no-store', () async {
    final c = client();
    final req = await c.getUrl(Uri.parse('http://127.0.0.1:${play.server.port}/badtoken/master.m3u8'));
    final resp = await req.close();
    expect(resp.statusCode, 404);
    expect(resp.headers.value('x-legado-media-error'), MediaErrorCode.urlForbidden);
    expect(resp.headers.value('access-control-allow-origin'), '*');
    expect(resp.headers.value('cache-control'), 'no-store');
    c.close(force: true);

    final c2 = client();
    final options = await c2.openUrl('OPTIONS', Uri.parse('http://127.0.0.1:${play.server.port}/x'));
    final optionsResp = await options.close();
    expect(optionsResp.statusCode, 204);
    c2.close(force: true);

    // 伪造 Host 必须被拒（防 DNS rebinding），HttpClient 会覆盖 host 头，故用裸 Socket。
    final played = await play.play(base, '$base/work/1', '$base/ep/1', '');
    final token = played.entryUrl.split('/')[3];
    final socket = await Socket.connect(InternetAddress.loopbackIPv4, play.server.port);
    final raw = StringBuffer();
    final done = Completer<void>();
    socket.listen(
      (data) => raw.write(String.fromCharCodes(data)),
      onDone: done.complete,
    );
    socket.write('GET /$token/master.m3u8 HTTP/1.1\r\n'
        'Host: evil.example\r\nConnection: close\r\n\r\n');
    await socket.flush();
    await done.future;
    expect(raw.toString(), startsWith('HTTP/1.1 403'));
    expect(raw.toString(), contains('x-legado-media-error: ${MediaErrorCode.urlForbidden}'));
  });

  test('HLS 端到端：主清单改写、默认音轨、分片与 key 代理', () async {
    final stream = VideoStream(
      url: '$base/master.m3u8',
      format: 'hls',
      headers: {'X-Test': 'stream-header'},
      keys: {'http://127.0.0.1:${upstreamServer.port}/key.bin': base64Encode(keyBytes)},
    );
    final result = await play.play(base, '$base/work/1', '$base/ep/1', '');
    expect(result.entryUrl, startsWith('http://127.0.0.1:'));
    expect(result.entryUrl, endsWith('/master.m3u8'));
    // 用单流会话重建，验证 keys 与 headers 透传。
    final token = result.entryUrl.split('/')[3];
    play.closeSession(result.sessionId);

    final session = MediaSession(
      sessionId: 'test-session',
      token: token,
      sourceUrl: base,
      workUrl: '$base/work/1',
      epId: '$base/ep/1',
      streams: [stream],
      selectedIndex: 0,
      upstream: MediaUpstream(allowLocal: true),
      cache: play.cache,
      sourceHeaders: const {},
      allowLocal: true,
    );
    await session.prepare();
    play.registerSession(session);

    final master = await get(Uri.parse(result.entryUrl));
    final masterText = await readText(master);
    expect(masterText, contains('#EXT-X-STREAM-INF:BANDWIDTH=2400000'));
    expect(masterText, contains('AUDIO="aud"'));
    expect(masterText, isNot(contains('SUBTITLES')));
    expect(masterText, contains('/a/0/0/media.m3u8'));
    expect(masterText, contains('/v/0/1/media.m3u8'));

    final variantUri = Uri.parse(result.entryUrl.replaceFirst('/master.m3u8',
        RegExp(r'/v/0/1/media\.m3u8').firstMatch(masterText)!.group(0)!));
    final media = await get(variantUri);
    final mediaText = await readText(media);
    expect(mediaText, contains('#EXT-X-MAP:URI="/$token/init/'));
    expect(mediaText, contains('#EXT-X-KEY:METHOD=AES-128,URI="/$token/key/'));

    final segPath = RegExp(r'/seg/\d+').firstMatch(mediaText)!.group(0)!;
    final keyPath = RegExp(r'/key/\d+').firstMatch(mediaText)!.group(0)!;
    final initPath = RegExp(r'/init/\d+').firstMatch(mediaText)!.group(0)!;
    final prefix = result.entryUrl.substring(0, result.entryUrl.indexOf('/master.m3u8'));

    final seg = await get(Uri.parse('$prefix$segPath'));
    expect(seg.statusCode, 200);
    expect((await readBytes(seg)).first, 0x47);
    final init = await get(Uri.parse('$prefix$initPath'));
    expect((await readBytes(init)).first, 0x66);
    final key = await get(Uri.parse('$prefix$keyPath'));
    expect(await readBytes(key), keyBytes);
    // 源 keys 命中内存密钥，不应打上游 /key.bin。
    expect(hits.containsKey('/key.bin'), isFalse);
    expect(seenHeaders['/v/720.m3u8'], 'stream-header');

    // 音轨清单可访问。
    final audio = await get(Uri.parse('$prefix/a/0/0/media.m3u8'));
    expect(await readText(audio), contains('/seg/'));

    play.closeSession(session.sessionId);
    final afterClose = await get(Uri.parse(result.entryUrl));
    expect(afterClose.statusCode, 404);
  });

  test('书源响应解密钩子：清单与密钥解密后代理，密钥缓存明文', () async {
    final streamsJs = '@js:return JSON.stringify([{'
        'url:"$base/enc/manifest.m3u8",format:"hls",'
        'decrypt:{manifest:${jsonEncode(encManifestHook)},key:${jsonEncode(encKeyHook)}}'
        '}]);';
    VideoSourceService(daos, allowLocal: true).save(jsonEncode({
      'videoSourceUrl': '$base/enc',
      'videoSourceName': '加密假站',
      'ruleVideoPlay': {'streams': streamsJs},
    }));
    final result = await play.play('$base/enc', '$base/work/1', '$base/ep/1', '');
    final prefix = result.entryUrl.substring(0, result.entryUrl.lastIndexOf('/'));

    // 入口是解密并改写后的媒体清单：key / seg 全部指向回环路由。
    final entry = await get(Uri.parse(result.entryUrl));
    expect(entry.statusCode, 200);
    final media = await readText(entry);
    expect(media, contains('#EXT-X-ENDLIST'));
    final keyPath = RegExp(r'/key/\d+').firstMatch(media)!.group(0)!;
    final segPath = RegExp(r'/seg/\d+').firstMatch(media)!.group(0)!;

    // 密钥响应经 key 钩子解密成 16 字节明文返回，并缓存（上游只打一次）。
    final key = await get(Uri.parse('$prefix$keyPath'));
    expect(key.statusCode, 200);
    expect(key.headers.value('content-length'), '16');
    expect(await readBytes(key), List<int>.generate(16, (i) => 0x10 + i));
    final keyAgain = await get(Uri.parse('$prefix$keyPath'));
    expect(await readBytes(keyAgain), List<int>.generate(16, (i) => 0x10 + i));
    expect(hits['/enc/key.bin'], 1);

    final seg = await get(Uri.parse('$prefix$segPath'));
    expect(seg.statusCode, 200);
    expect((await readBytes(seg)).first, 0x47);
    expect(hits['/enc/seg1.ts'], 1);
  });

  test('书源响应解密钩子：未提供求值器或钩子返回空时报 MEDIA_DECRYPT_FAILED', () async {
    final noEval = MediaSession(
      sessionId: 'no-eval',
      token: 'tokennoeval${'0' * 40}',
      sourceUrl: base,
      workUrl: '$base/work/1',
      epId: '$base/ep/1',
      streams: [
        VideoStream(
          url: '$base/enc/manifest.m3u8',
          format: 'hls',
          manifestDecrypt: encManifestHook,
        ),
      ],
      selectedIndex: 0,
      upstream: MediaUpstream(allowLocal: true),
      cache: play.cache,
      sourceHeaders: const {},
      allowLocal: true,
    );
    await expectLater(
      noEval.prepare(),
      throwsA(isA<MediaErrorException>()
          .having((e) => e.error.code, 'code', MediaErrorCode.decryptFailed)),
    );

    final bad = MediaSession(
      sessionId: 'bad-hook',
      token: 'tokenbad${'0' * 40}',
      sourceUrl: base,
      workUrl: '$base/work/1',
      epId: '$base/ep/1',
      streams: [
        VideoStream(
          url: '$base/enc/bad.m3u8',
          format: 'hls',
          manifestDecrypt: "@js:return '';",
        ),
      ],
      selectedIndex: 0,
      upstream: MediaUpstream(allowLocal: true),
      cache: play.cache,
      sourceHeaders: const {},
      allowLocal: true,
      hookEvaluator: (rule, input, url) async => '',
    );
    await expectLater(
      bad.prepare(),
      throwsA(isA<MediaErrorException>()
          .having((e) => e.error.code, 'code', MediaErrorCode.decryptFailed)),
    );
  });

  test('MP4 直链 Range 206 透传', () async {
    final session = await _simpleSession('$base/movie.mp4', 'mp4');
    final c = client();
    final req = await c.getUrl(Uri.parse(play.entryUrlOf(session)));
    req.headers.set('range', 'bytes=10-19');
    final resp = await req.close();
    expect(resp.statusCode, 206);
    expect(resp.headers.value('content-range'), 'bytes 10-19/64');
    expect(await readBytes(resp), List<int>.generate(10, (i) => i + 20));
    c.close(force: true);
  });

  test('多候选流合成主清单与 streamIndex 选流', () async {
    final result = await play.play(
      base,
      '$base/work/1',
      '$base/ep/1',
      jsonEncode({'streamIndex': 1}),
    );
    expect(result.selectedIndex, 1);
    final master = await get(Uri.parse(result.entryUrl));
    final text = await readText(master);
    expect(text, contains('/v/0/media.m3u8'));
    expect(text, contains('/v/1/media.m3u8'));
  });

  test('清单内 URI 按标准 URL 解析自带令牌前缀（hls.js 兼容）', () async {
    final result = await play.play(
      base,
      '$base/work/1',
      '$base/ep/1',
      jsonEncode({'streamIndex': 1}),
    );
    final entry = Uri.parse(result.entryUrl);
    final token = entry.pathSegments.first;
    // 模拟 hls.js：以入口地址为基准按 RFC 3986 解析，不手工拼令牌前缀。
    final masterText = await readText(await get(entry));
    final masterLines =
        masterText.split('\n').map((l) => l.trim()).toList();
    final variants = <Uri>[];
    for (var i = 0; i < masterLines.length; i++) {
      if (masterLines[i].startsWith('#EXT-X-STREAM-INF')) {
        variants.add(entry.resolve(masterLines[i + 1]));
      }
    }
    expect(variants, isNotEmpty);
    for (final variant in variants) {
      expect(variant.path, startsWith('/$token/'));
      final media = await get(variant);
      expect(media.statusCode, 200);
      final mediaText = await readText(media);
      for (final line in mediaText.split('\n').map((l) => l.trim())) {
        if (line.isEmpty) continue;
        if (line.startsWith('#')) {
          if (!line.contains('URI="')) continue;
          final uri = RegExp(r'URI="([^"]+)"').firstMatch(line)!.group(1)!;
          final resolved = variant.resolve(uri);
          expect(resolved.path, startsWith('/$token/'));
          expect((await get(resolved)).statusCode, 200);
        } else {
          final resolved = variant.resolve(line);
          expect(resolved.path, startsWith('/$token/'));
          expect((await get(resolved)).statusCode, 200);
        }
      }
    }
  });

  test('细码：上游 403 过期、HTML 伪清单、SAMPLE-AES', () async {
    final expired = await _simpleSession('$base/expired.m3u8', 'hls', prepare: false);
    // 准备阶段即暴露上游 403，避免 WebView 黑屏。
    await expectLater(
      expired.prepare(),
      throwsA(isA<MediaErrorException>().having(
        (e) => e.error.code,
        'code',
        MediaErrorCode.streamExpired,
      )),
    );
    final r1 = await get(Uri.parse(play.entryUrlOf(expired)));
    // 终止型状态原样透传，细码统一归 STREAM_EXPIRED。
    expect(r1.statusCode, 403);
    expect(r1.headers.value('x-legado-media-error'), MediaErrorCode.streamExpired);

    final html = await _simpleSession('$base/html.m3u8', 'hls', prepare: false);
    final r2 = await get(Uri.parse(play.entryUrlOf(html)));
    expect(r2.statusCode, 415);
    expect(r2.headers.value('x-legado-media-error'), MediaErrorCode.playlistHtml);

    final sampleAes = await _simpleSession('$base/sample-aes.m3u8', 'hls', prepare: false);
    final r3 = await get(Uri.parse(play.entryUrlOf(sampleAes)));
    expect(r3.statusCode, 415);
    expect(r3.headers.value('x-legado-media-error'), MediaErrorCode.unsupportedCrypt);
  });

  test('在途请求合并与 SSRF 拒绝', () async {
    final upstream = MediaUpstream(allowLocal: true);
    final futures = [
      upstream.fetch(Uri.parse('$base/seg1.ts'), stage: MediaStage.segment),
      upstream.fetch(Uri.parse('$base/seg1.ts'), stage: MediaStage.segment),
    ];
    final results = await Future.wait(futures);
    expect(results.length, 2);
    expect(hits['/seg1.ts'], 1);

    await expectLater(
      MediaUpstream(allowLocal: false).fetch(Uri.parse('http://192.168.1.1/a.ts')),
      throwsA(isA<MediaErrorException>().having(
        (e) => e.error.code,
        'code',
        MediaErrorCode.urlForbidden,
      )),
    );
    upstream.close();
  });

  test('宿主静态资产按同源路径提供，并同样受 Host 校验', () async {
    play.registerStaticAsset(
      '/player/player.html',
      utf8.encode('<html>player</html>'),
      'text/html; charset=utf-8',
    );
    final resp = await get(Uri.parse('http://127.0.0.1:${play.server.port}/player/player.html'));
    expect(resp.statusCode, 200);
    expect(resp.headers.value('content-type'), 'text/html; charset=utf-8');
    expect(await readText(resp), '<html>player</html>');

    final socket = await Socket.connect(InternetAddress.loopbackIPv4, play.server.port);
    final raw = StringBuffer();
    final done = Completer<void>();
    socket.listen(
      (data) => raw.write(String.fromCharCodes(data)),
      onDone: done.complete,
    );
    socket.write('GET /player/player.html HTTP/1.1\r\n'
        'Host: evil.example\r\nConnection: close\r\n\r\n');
    await socket.flush();
    await done.future;
    expect(raw.toString(), startsWith('HTTP/1.1 403'));
  });
}
