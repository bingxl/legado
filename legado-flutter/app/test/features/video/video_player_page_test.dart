import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado/features/video/player/video_player_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('路由参数解析保留选集、续播秒数与候选流下标', () {
    final page = VideoPlayerPage.fromRouteArguments({
      'sourceUrl': 'https://example.com/src.json',
      'workUrl': 'https://example.com/work/1',
      'epId': 'ep-2',
      'title': '测试作品',
      'cover': 'https://example.com/cover.jpg',
      'episodes': [
        {'epId': 'ep-1', 'name': '第1集', 'group': '主线'},
        {'epId': 'ep-2', 'name': '第2集', 'group': '主线'},
      ],
      'startAtSec': 42.5,
      'streamIndex': 2,
    });
    expect(page.sourceUrl, 'https://example.com/src.json');
    expect(page.workUrl, 'https://example.com/work/1');
    expect(page.epId, 'ep-2');
    expect(page.title, '测试作品');
    expect(page.episodes.length, 2);
    expect(page.startAtSec, 42.5);
    expect(page.streamIndex, 2);

    final empty = VideoPlayerPage.fromRouteArguments(null);
    expect(empty.sourceUrl, '');
    expect(empty.startAtSec, 0);
    expect(empty.episodes, isEmpty);
  });

  test('播放页资产已内置且 hls.js 为 Apache-2.0 固定版本', () async {
    for (final name in [
      'assets/video_player/player.html',
      'assets/video_player/player.css',
      'assets/video_player/player.js',
      'assets/video_player/hls.min.js',
      'assets/video_player/HLS.LICENSE',
    ]) {
      final data = await rootBundle.load(name);
      expect(data.lengthInBytes, greaterThan(0), reason: name);
    }
    final html = await rootBundle.loadString('assets/video_player/player.html');
    expect(html, contains('hls.min.js'));
    expect(html, contains('player.js'));
    final license = await rootBundle.loadString('assets/video_player/HLS.LICENSE');
    expect(license, contains('Apache License, Version 2.0'));
    final js = await rootBundle.loadString('assets/video_player/player.js');
    expect(js, contains("BRIDGE = 'videoBridge'"));
    expect(js, contains('autoStartLoad: false'));
    expect(js, contains('X-Legado-Media-Error'));
  });
}
