import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado/features/reader/read_aloud_manager.dart';
import 'package:legado/features/reader/reader_controller.dart';
import 'package:legado/features/reader/reader_style.dart';

/// 朗读会话的跨页面语义。
///
/// 回归点一：面板是 modal bottom sheet，打开/关闭会反复创建和销毁 State。
/// 播放器挂在面板 State 上时，一关面板（包括点通知栏回到阅读页）就会 stop。
///
/// 回归点二：退出阅读页不等于结束朗读。原版是 `TTSReadAloudService` 常驻，
/// 服务不随 Activity 销毁；这里靠「控制器交接」实现同样效果——退出时把
/// [ReaderController] 交给管理器，后台继续自动翻页；重进同一本书再取回。
class FakeReaderController extends ReaderController {
  FakeReaderController({required this.id})
    : super(
        bookId: id,
        initialChapter: 0,
        style: const ReaderStyle(),
        initialBookName: '书$id',
      );

  final int id;
  int chapter = 0;
  int page = 0;
  int turns = 0;
  bool disposed = false;

  @override
  String get bookTitle => '书$id';

  @override
  String get chapterTitle => '第 $chapter 章';

  @override
  int get chapterIndex => chapter;

  @override
  int get pageIndex => page;

  @override
  Future<List<Map<String, dynamic>>> segmentCurrentPage() async {
    return <Map<String, dynamic>>[
      <String, dynamic>{
        'text': '书$id-第$chapter章-第$page页',
        'paragraph': 1,
        'start': 0,
      },
    ];
  }

  @override
  Future<void> turnPage(int delta) async {
    turns++;
    page += delta;
  }

  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('flutter_tts');

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'getEngines') return <String>['com.example.tts'];
          if (call.method == 'getDefaultEngine') return 'com.example.tts';
          if (call.method == 'isLanguageAvailable') return true;
          return 1;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('同一阅读页重开朗读面板不打断正在播放的句子', () async {
    final manager = ReadAloudManager.instance;
    final controller = FakeReaderController(id: 1);
    addTearDown(() => manager.stop());

    manager.attach(controller);
    await manager.loadCurrentPage(autoPlay: true);
    expect(manager.hasSession, isTrue);
    final text = manager.player.currentText;

    // 面板 dispose / 重建时只调 attach，不 dispose 播放器。
    manager.attach(controller);
    expect(manager.hasSession, isTrue);
    expect(manager.player.currentText, text);
  });

  test('切到另一本书的阅读页会停掉旧会话', () async {
    final manager = ReadAloudManager.instance;
    final first = FakeReaderController(id: 1);
    final second = FakeReaderController(id: 2);
    addTearDown(() => manager.stop());

    manager.attach(first);
    await manager.loadCurrentPage(autoPlay: true);
    expect(manager.hasSession, isTrue);

    manager.attach(second);
    await Future<void>.delayed(Duration.zero);
    expect(manager.hasSession, isFalse);
    expect(manager.player.currentText, '书1-第0章-第0页');
  });

  test('退出阅读页不结束会话，管理器接管控制器', () async {
    final manager = ReadAloudManager.instance;
    final controller = FakeReaderController(id: 3);
    addTearDown(() => manager.stop());

    manager.attach(controller);
    await manager.loadCurrentPage(autoPlay: true);
    expect(manager.hasSession, isTrue);

    // 阅读页 dispose 时调用；true 表示页面不能 dispose 控制器。
    expect(manager.detach(controller), isTrue);
    expect(manager.hasSession, isTrue);
    expect(manager.inBackground, isTrue);
    expect(controller.disposed, isFalse);

    // 后台仍能继续取下一页的片段（相当于自动翻页后的续读）。
    controller.page = 1;
    await manager.loadCurrentPage(autoPlay: true);
    expect(manager.player.segments.single['text'], '书3-第0章-第1页');
  });

  test('重新进入同一本书取回原控制器，交接后归页面所有', () async {
    final manager = ReadAloudManager.instance;
    final controller = FakeReaderController(id: 4);
    addTearDown(() => manager.stop());

    manager.attach(controller);
    await manager.loadCurrentPage(autoPlay: true);
    manager.detach(controller);

    // 别的书不接管。
    expect(manager.takeDetached(5), isNull);
    expect(manager.inBackground, isTrue);

    final adopted = manager.takeDetached(4);
    expect(adopted, same(controller));
    expect(manager.inBackground, isFalse);
    // 同一实例再次交接仍是「会话在跑」，页面依然不能 dispose。
    expect(manager.detach(controller), isTrue);
  });

  test('停止会话后释放被接管的控制器', () async {
    final manager = ReadAloudManager.instance;
    final controller = FakeReaderController(id: 6);

    manager.attach(controller);
    await manager.loadCurrentPage(autoPlay: true);
    manager.detach(controller);
    expect(controller.disposed, isFalse);

    await manager.stop();
    await Future<void>.delayed(Duration.zero);
    expect(manager.hasSession, isFalse);
    expect(controller.disposed, isTrue);
    expect(manager.sessionController, isNull);
  });

  test('没有会话时退出阅读页不接管，页面照常 dispose', () async {
    final manager = ReadAloudManager.instance;
    final controller = FakeReaderController(id: 7);
    addTearDown(() => manager.stop());

    manager.attach(controller);
    expect(manager.detach(controller), isFalse);
    expect(manager.sessionController, isNull);
  });
}
