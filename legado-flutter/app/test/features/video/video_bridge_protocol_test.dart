import 'package:flutter_test/flutter_test.dart';
import 'package:legado/features/video/video_api.dart';
import 'package:legado/features/video/video_bridge_protocol.dart';
import 'package:legado/features/video/player/video_player_state.dart';

void main() {
  group('JS 桥 v1 编解码', () {
    test('load 命令编码为可执行的 JS 调用并带版本号', () {
      final js = encodeVideoBridgeCommand({
        'type': 'load',
        'entryUrl': 'http://127.0.0.1:12345/token/master.m3u8',
        'startAtSec': 12.5,
      });
      expect(js, startsWith('window.VideoBridge.command({'));
      expect(js, endsWith('})'));
      expect(js, contains('"v":1'));
      expect(js, contains('"type":"load"'));
      expect(js, contains('"startAtSec":12.5'));
    });

    test('progress / state / error 事件正确解析', () {
      final progress = VideoBridgeEvent.decode({
        'v': 1,
        'type': 'progress',
        'positionSec': 12.3,
        'durationSec': 1420,
        'bufferedAheadSec': 30,
      });
      expect(progress?.type, VideoBridgeEventType.progress);
      expect(progress?.positionSec, 12.3);
      expect(progress?.durationSec, 1420);
      expect(progress?.bufferedAheadSec, 30);

      final state = VideoBridgeEvent.decode({
        'v': 1,
        'type': 'state',
        'playing': true,
        'buffering': false,
      });
      expect(state?.playing, isTrue);
      expect(state?.buffering, isFalse);

      final error = VideoBridgeEvent.decode({
        'v': 1,
        'type': 'error',
        'code': 'STREAM_EXPIRED',
        'stage': 'segment',
        'message': '上游 403',
        'retryable': false,
      });
      expect(error?.type, VideoBridgeEventType.error);
      expect(error?.code, 'STREAM_EXPIRED');
      expect(error?.retryable, isFalse);
    });

    test('也接受 JSON 字符串负载，未知版本/类型/坏输入安全回落', () {
      final quality = VideoBridgeEvent.decode(
        '{"v":1,"type":"quality","label":"1080P","level":2}',
      );
      expect(quality?.label, '1080P');
      expect(quality?.level, 2);

      expect(VideoBridgeEvent.decode({'v': 2, 'type': 'ready'}), isNull);
      expect(VideoBridgeEvent.decode({'v': 1, 'type': 'nope'})?.type,
          VideoBridgeEventType.unknown);
      expect(VideoBridgeEvent.decode(null), isNull);
      expect(VideoBridgeEvent.decode('not-json'), isNull);
      expect(VideoBridgeEvent.decode(<String, Object?>{}), isNull);
    });

    test('细码映射到中文原因与建议', () {
      expect(videoErrorMessage('STREAM_EXPIRED'), contains('重新取流'));
      expect(videoErrorMessage('MEDIA_UNSUPPORTED_CRYPT'), contains('不支持'));
      expect(videoErrorMessage('MEDIA_CODEC'), contains('换清晰度'));
      expect(videoErrorMessage('', '网络中断'), contains('网络中断'));
    });
  });

  group('播放页状态机辅助', () {
    test('历史落库按 5 秒节流，首次立即写', () {
      final throttle = VideoProgressThrottle();
      expect(throttle.shouldSave(1000), isTrue);
      expect(throttle.shouldSave(4000), isFalse);
      expect(throttle.shouldSave(6000), isTrue);
      throttle.reset();
      expect(throttle.shouldSave(6001), isTrue);
    });

    test('下一集按列表顺序取，不假设 index+1，末集返回 null', () {
      final episodes = [
        {'epId': 'e1', 'name': '第1集'},
        {'epId': 'e2', 'name': '第2集'},
        {'epId': 'e3', 'name': '特别篇'},
      ];
      expect(nextEpisodeId(episodes, 'e1'), 'e2');
      expect(nextEpisodeId(episodes, 'e2'), 'e3');
      expect(nextEpisodeId(episodes, 'e3'), isNull);
      expect(nextEpisodeId(episodes, 'missing'), isNull);
    });

    test('从回环入口推导静态资产基址，非法入口返回空串', () {
      expect(
        VideoApi.loopbackBaseOf('http://127.0.0.1:54321/abc/master.m3u8'),
        'http://127.0.0.1:54321',
      );
      expect(VideoApi.loopbackBaseOf('https://example.com/a.m3u8'),
          'https://example.com');
      expect(VideoApi.loopbackBaseOf('not a url'), '');
    });
  });
}
