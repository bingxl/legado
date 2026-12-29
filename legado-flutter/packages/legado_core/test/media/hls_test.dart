import 'package:legado_core/src/media/hls.dart';
import 'package:legado_core/src/media/media_error.dart';
import 'package:test/test.dart';

void main() {
  const base = 'https://cdn.example.com/live/master.m3u8';

  group('HLS 主清单解析与改写', () {
    const master = '''
#EXTM3U
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="中文字幕",URI="sub.m3u8"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="低码音轨",URI="audio/low.m3u8",DEFAULT=NO,AUTOSELECT=YES
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="原声",URI="audio/high.m3u8",DEFAULT=YES
#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=20000,URI="iframe.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360,AUDIO="aud"
v/360/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2400000,RESOLUTION=1280x720,AUDIO="aud"
v/720/index.m3u8
''';

    test('解析变体与音轨，按 DEFAULT=YES 选默认音轨', () {
      final parsed = parseHlsMasterManifest(master, Uri.parse(base));
      expect(parsed.variants.length, 2);
      expect(parsed.variants.first.uri, 'https://cdn.example.com/live/v/360/index.m3u8');
      expect(parsed.variants.first.bandwidth, 800000);
      expect(parsed.audioTracks.length, 2);
      expect(selectDefaultAudioTrack(parsed.audioTracks)?.name, '原声');
      expect(isLiveManifest(master), isTrue);
    });

    test('改写保留 ABR、仅输出默认音轨，忽略字幕与 I-FRAME', () {
      final parsed = parseHlsMasterManifest(master, Uri.parse(base));
      final out = rewriteHlsMasterManifest(
        parsed,
        variantPath: (v) => '/v/${v.index}/media.m3u8',
        audioPath: (t) => '/a/${t.index}/media.m3u8',
      );
      expect(out, contains('#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360,AUDIO="aud"'));
      expect(out, contains('/v/0/media.m3u8'));
      expect(out, contains('/a/1/media.m3u8'));
      expect(out, isNot(contains('SUBTITLES')));
      expect(out, isNot(contains('I-FRAME')));
      expect(out, isNot(contains('audio/low.m3u8')));
    });

    test('无 DEFAULT 时回落 AUTOSELECT，再回落第一条', () {
      final parsed = parseHlsMasterManifest('''
#EXTM3U
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",URI="a1.m3u8"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",URI="a2.m3u8",AUTOSELECT=YES
''', Uri.parse(base));
      expect(selectDefaultAudioTrack(parsed.audioTracks)?.uri,
          'https://cdn.example.com/live/a2.m3u8');
    });
  });

  group('HLS 媒体清单改写', () {
    test('相对分片 / KEY / MAP 全部映射到本地路由', () {
      const media = '''
#EXTM3U
#EXT-X-TARGETDURATION:6
#EXT-X-MAP:URI="init.mp4"
#EXT-X-KEY:METHOD=AES-128,URI="../key/bin",IV=0x000102030405060708090a0b0c0d0e0f
#EXTINF:6.0,
seg/00001.ts
#EXTINF:6.0,
https://other.example.com/seg/00002.ts
#EXT-X-ENDLIST
''';
      final out = rewriteHlsMediaManifest(
        media,
        baseUri: Uri.parse('https://cdn.example.com/live/v/720/index.m3u8'),
        mapUrl: (abs, kind) => '/$kind/${abs.hashCode.abs()}',
      );
      expect(out, contains('#EXT-X-MAP:URI="/init/'));
      expect(out, contains('METHOD=AES-128,URI="/key/'));
      expect(out, contains('/seg/'));
      expect(out, contains('#EXT-X-ENDLIST'));
      expect(out, contains('#EXTINF:6.0'));
      expect(out, isNot(contains('seg/00001.ts')));
    });

    test('METHOD=NONE 保留 URI 原样', () {
      const media = '#EXTM3U\n#EXT-X-KEY:METHOD=NONE\n#EXTINF:4,\na.ts\n';
      final out = rewriteHlsMediaManifest(
        media,
        baseUri: Uri.parse(base),
        mapUrl: (abs, kind) => '/$kind/1',
      );
      expect(out, contains('#EXT-X-KEY:METHOD=NONE'));
      expect(out, contains('/seg/1'));
    });

    test('拒绝 SAMPLE-AES / 非 identity KEYFORMAT 与 BYTERANGE', () {
      for (final line in [
        '#EXT-X-KEY:METHOD=SAMPLE-AES,URI="k.bin"',
        '#EXT-X-KEY:METHOD=AES-128,URI="k.bin",KEYFORMAT="com.apple.streamingkeydelivery"',
      ]) {
        expect(
          () => rewriteHlsMediaManifest(
            '#EXTM3U\n$line\n#EXTINF:4,\na.ts\n',
            baseUri: Uri.parse(base),
            mapUrl: (abs, kind) => '/$kind/1',
          ),
          throwsA(isA<MediaErrorException>().having(
            (e) => e.error.code,
            'code',
            MediaErrorCode.unsupportedCrypt,
          )),
        );
      }
      expect(
        () => rewriteHlsMediaManifest(
          '#EXTM3U\n#EXT-X-BYTERANGE:100@0\n#EXTINF:4,\na.ts\n',
          baseUri: Uri.parse(base),
          mapUrl: (abs, kind) => '/$kind/1',
        ),
        throwsA(isA<MediaErrorException>().having(
          (e) => e.error.code,
          'code',
          MediaErrorCode.unsupportedByterange,
        )),
      );
    });

    test('HTML 与非法清单识别', () {
      expect(looksLikeHtml('<html><body>403 forbidden</body></html>'), isTrue);
      expect(looksLikeHtml('', 'text/html; charset=utf-8'), isTrue);
      expect(looksLikeHtml('#EXTM3U\n#EXT-X-ENDLIST'), isFalse);
      expect(looksLikeMediaManifest('#EXTM3U\n#EXTINF:4,\na.ts\n'), isTrue);
      expect(isLiveManifest('#EXTM3U\n#EXTINF:4,\na.ts\n'), isTrue);
      expect(isLiveManifest('#EXTM3U\n#EXTINF:4,\na.ts\n#EXT-X-ENDLIST\n'), isFalse);
    });
  });
}
