import 'package:flutter_test/flutter_test.dart';
import 'package:legado/features/reader/manga_stream.dart';
import 'package:legado/features/reader/reader_controller.dart';

MangaChapterData _chapter(int index, int count) => MangaChapterData(
  chapterIndex: index,
  title: '第 $index 章',
  images: [for (var i = 0; i < count; i++) 'https://img.test/$index/$i.jpg'],
);

MangaSegment _ready(MangaChapterData data) => MangaSegment(
  chapterIndex: data.chapterIndex,
  state: MangaSegmentState.ready,
  data: data,
);

MangaSegment _loading(int index) =>
    MangaSegment(chapterIndex: index, state: MangaSegmentState.loading);

void main() {
  const width = 400.0;
  const viewport = 800.0;

  test('相邻章节接在同一张画布上，接缝间距与章内完全一致', () {
    final c1 = _chapter(1, 2);
    final c2 = _chapter(2, 2);
    final layout = MangaLayout.build(
      segments: [_ready(c1), _ready(c2)],
      aspects: {
        mangaImageKey(1, 0): 1.0,
        mangaImageKey(1, 1): 0.5,
        mangaImageKey(2, 0): 1.0,
        mangaImageKey(2, 1): 1.0,
      },
      width: width,
      viewportHeight: viewport,
    );
    final a = layout.itemByKey(mangaImageKey(1, 0))!;
    final b = layout.itemByKey(mangaImageKey(1, 1))!;
    final c = layout.itemByKey(mangaImageKey(2, 0))!;
    final d = layout.itemByKey(mangaImageKey(2, 1))!;

    // 章内间距 = 章间间距 = kMangaImageGap，没有额外标题块或空白页。
    expect(b.start, closeTo(a.end, 0.001));
    expect(c.start, closeTo(b.end, 0.001));
    expect(d.start, closeTo(c.end, 0.001));
    expect(c.start - (b.start + b.imageHeight), closeTo(kMangaImageGap, 0.001));
  });

  test('视口顶部越过接缝才从上一章最后一张切到下一章第一张', () {
    final layout = MangaLayout.build(
      segments: [_ready(_chapter(1, 2)), _ready(_chapter(2, 2))],
      aspects: {
        mangaImageKey(1, 0): 1.0,
        mangaImageKey(1, 1): 1.0,
        mangaImageKey(2, 0): 1.0,
        mangaImageKey(2, 1): 1.0,
      },
      width: width,
      viewportHeight: viewport,
    );
    final seam = layout.itemByKey(mangaImageKey(2, 0))!.start;
    final before = layout.itemAt(seam - 0.5)!;
    final after = layout.itemAt(seam + 0.5)!;
    expect(before.chapterIndex, 1);
    expect(before.imageIndex, 1);
    expect(after.chapterIndex, 2);
    expect(after.imageIndex, 0);
  });

  test('上方图片尺寸到达变高/变矮时，视口顶部当前图位置不变', () {
    final c1 = _chapter(1, 2);
    final c2 = _chapter(2, 2);
    final segments = [_ready(c1), _ready(c2)];
    final before = MangaLayout.build(
      segments: segments,
      aspects: {},
      width: width,
      viewportHeight: viewport,
    );
    final targetKey = mangaImageKey(2, 0);
    final targetBefore = before.itemByKey(targetKey)!;
    final offset = targetBefore.start + 37;
    final anchor = before.anchorAt(offset)!;

    // 上一章两张图拿到了真实尺寸（一长一短），并且整章还接入了更上一章。
    final after = MangaLayout.build(
      segments: [_loading(0), _ready(c1), _ready(c2)],
      aspects: {
        mangaImageKey(1, 0): 0.2,
        mangaImageKey(1, 1): 0.8,
        mangaImageKey(2, 0): 0.7,
      },
      width: width,
      viewportHeight: viewport,
    );
    final restored = after.restoreAnchor(anchor, viewportHeight: viewport)!;
    final targetAfter = after.itemByKey(targetKey)!;
    // 恢复后同一张图的块内偏移仍是 37，屏幕上的视觉位置不变。
    expect(restored - targetAfter.start, closeTo(37, 0.001));
  });

  test('上方加载块换成真实章节后，下方正在读的图仍停在原屏幕位置', () {
    const shortViewport = 200.0;
    final c1 = _chapter(1, 2);
    final before = MangaLayout.build(
      segments: [_loading(0), _ready(c1)],
      aspects: {mangaImageKey(1, 0): 1.0},
      width: width,
      viewportHeight: shortViewport,
    );
    final key = mangaImageKey(1, 1);
    final offset = before.itemByKey(key)!.start + 20;
    final anchor = before.anchorAt(offset)!;
    final after = MangaLayout.build(
      segments: [_ready(_chapter(0, 3)), _ready(c1)],
      aspects: {
        mangaImageKey(0, 0): 0.5,
        mangaImageKey(0, 1): 0.5,
        mangaImageKey(0, 2): 0.5,
        mangaImageKey(1, 0): 1.0,
        mangaImageKey(1, 1): 1.0,
      },
      width: width,
      viewportHeight: shortViewport,
    );
    final restored = after.restoreAnchor(
      anchor,
      viewportHeight: shortViewport,
    )!;
    expect(restored - after.itemByKey(key)!.start, closeTo(20, 0.001));
  });

  test('回收已经读完的旧章后，当前章不会因为上方变短而跳动', () {
    // 视口比一章短，保证锚点块内偏移不会撞到最大滚动范围。
    const shortViewport = 400.0;
    final before = MangaLayout.build(
      segments: [
        _ready(_chapter(0, 3)),
        _ready(_chapter(1, 3)),
        _ready(_chapter(2, 3)),
      ],
      aspects: {
        for (var c = 0; c <= 2; c++)
          for (var i = 0; i < 3; i++) mangaImageKey(c, i): 1.0,
      },
      width: width,
      viewportHeight: shortViewport,
    );
    final key = mangaImageKey(2, 1);
    final offset = before.itemByKey(key)!.start + 12;
    final anchor = before.anchorAt(offset)!;
    final after = MangaLayout.build(
      segments: [_ready(_chapter(1, 3)), _ready(_chapter(2, 3))],
      aspects: {
        for (var c = 1; c <= 2; c++)
          for (var i = 0; i < 3; i++) mangaImageKey(c, i): 1.0,
      },
      width: width,
      viewportHeight: shortViewport,
    );
    final restored = after.restoreAnchor(
      anchor,
      viewportHeight: shortViewport,
    )!;
    expect(restored, lessThan(offset));
    expect(restored - after.itemByKey(key)!.start, closeTo(12, 0.001));
  });

  test('显式跳到别的章节后锚点消失，恢复返回 null 由目标章定位接管', () {
    final before = MangaLayout.build(
      segments: [_ready(_chapter(1, 2))],
      aspects: {mangaImageKey(1, 0): 1.0},
      width: width,
      viewportHeight: viewport,
    );
    final anchor = before.anchorAt(
      before.itemByKey(mangaImageKey(1, 1))!.start,
    )!;
    final after = MangaLayout.build(
      segments: [_ready(_chapter(8, 2))],
      aspects: {mangaImageKey(8, 0): 1.0},
      width: width,
      viewportHeight: viewport,
    );
    expect(after.restoreAnchor(anchor, viewportHeight: viewport), isNull);
  });

  test('未知尺寸的占位高度只由宽度决定，重排时是稳定值', () {
    final segments = [_ready(_chapter(1, 3))];
    final a = MangaLayout.build(
      segments: segments,
      aspects: {},
      width: width,
      viewportHeight: viewport,
    );
    final b = MangaLayout.build(
      segments: segments,
      aspects: {},
      width: width,
      viewportHeight: viewport,
    );
    for (var i = 0; i < 3; i++) {
      final key = mangaImageKey(1, i);
      expect(a.itemByKey(key)!.height, b.itemByKey(key)!.height);
      expect(a.itemByKey(key)!.height, greaterThan(0));
    }
  });
}
