import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:legado_core/legado_core.dart' show McpHostRegistry;

import 'core/bridge/legado_client.dart';
import 'core/host/verification_host.dart';
import 'core/input/app_back.dart';
import 'core/mcp/read_aloud_bridge.dart';
import 'core/net/system_proxy_platform.dart';
import 'core/webview/headless_browser_host.dart';
import 'core/notifications/download_notification.dart';
import 'core/router/navigator.dart';
import 'core/router/routes.dart';
import 'core/theme/app_theme.dart';
import 'features/book/book_detail_page.dart';
import 'features/explore/explore_page.dart';
import 'features/explore/explore_show_page.dart';
import 'features/me/me_page.dart';
import 'features/reader/comic_reader_page.dart';
import 'features/reader/pdf_reader_page.dart';
import 'features/reader/read_aloud_manager.dart';
import 'features/reader/reader_page.dart';
import 'features/reader/tts_foreground_service.dart';
import 'features/rss/rss_article_page.dart';
import 'features/rss/rss_favorite_page.dart';
import 'features/rss/rss_home_page.dart';
import 'features/rss/rss_source_edit_page.dart';
import 'features/search/search_page.dart';
import 'features/shelf/shelf_manage_page.dart';
import 'features/shelf/webdav_page.dart';
import 'features/settings/reader_settings_page.dart';
import 'features/settings/settings_page.dart';
import 'features/settings/settings_store.dart';
import 'features/settings/theme_settings_page.dart';
import 'features/shell/home_shell.dart';
import 'features/source/source_debug_page.dart';
import 'features/source/source_edit_page.dart';
import 'features/source/source_list_page.dart';
import 'features/source/source_login_page.dart';
import 'features/tools/bookmark_page.dart';
import 'features/tools/cache_page.dart';
import 'features/tools/record_page.dart';
import 'features/video/detail/video_detail_page.dart';
import 'features/video/explore/video_explore_page.dart';
import 'features/video/history/video_history_page.dart';
import 'features/video/player/video_player_page.dart';
import 'features/video/search/video_search_page.dart';
import 'features/video/source/video_source_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 系统代理必须先于内核初始化注入：内核 init 会装 HttpOverrides 并立刻
  // 探测一次代理，晚一步就会「启动瞬间走直连」。桌面端这里是空操作。
  SystemProxyPlatform.install();

  // Android 上朗读需要前台服务保活；提前建好播放器并订阅通知栏事件，
  // 避免用户点通知栏按钮时 EventChannel 还没人监听。
  if (defaultTargetPlatform == TargetPlatform.android) {
    TtsForegroundService.usePlatform();
    ReadAloudManager.instance;
    // 下载进度通知：只有 Android 有通知栏实现，其它平台是空实现。
    DownloadNotification.usePlatform();
  }

  // 漫画一章动辄几十张图，默认 100MB 图片缓存只放得下十几张：往回滑两屏
  // 就得重新解码，表现就是「滑回去内容闪一下」。放宽到 200MB，淘汰仍由
  // LRU 按总量控制，不会无上限增长（单张超大的图依旧会被单独淘汰）。
  PaintingBinding.instance.imageCache.maximumSizeBytes = 200 << 20;

  String? bootError;
  try {
    await bootstrapApp();
  } on LegadoError catch (e) {
    bootError = '${e.code}: ${e.message}';
  } catch (e) {
    bootError = '$e';
  }

  // 包在 MaterialApp 外面（而不是用 builder）：这样焦点树里它位于 WidgetsApp
  // 的默认 Shortcuts 之上，按键先走 Flutter 的默认处理（对话框的 ESC 关闭等），
  // 没人认领才落到「返回」上。
  runApp(AppBackHandler(child: LegadoApp(bootError: bootError)));
}

/// 冷启动与失败页「重试初始化」共用的唯一初始化序列。
///
/// 幂等：内核 connect 与三个宿主注册都是覆盖式写入，重复执行不会抛
/// 「重复注册」。失败页重试时必须走完整序列，否则人机验证、后台 WebView、
/// MCP 朗读桥接与默认设置会永久缺失。
Future<void> bootstrapApp() async {
  await LegadoClient.connect();
  // MCP 朗读工具需要驱动 App 的 TtsPlayer 与阅读页控制器：按内核契约注册宿主实现。
  McpHostRegistry.instance.registerReadAloud(AppReadAloudBridge());
  // 反爬人机验证要靠 App 的内置浏览器：注册一次，之后所有网络请求
  // （书源 / RSS / 登录）撞上 Cloudflare 都会自动拉起验证页。
  VerificationHost.install(appNavigatorKey);
  // 后台 WebView：webView:true 规则与已验证域名的后续请求走同一浏览器网络栈。
  HeadlessBrowserHost.install();
  // 配置在启动时就拉一次：阅读器打开时要同步拿到字号/背景，
  // 等到点进阅读页再去请求，第一页必然先按默认值排版再跳一次，会闪。
  // 失败不影响启动——各页面用默认值，设置页自己会重试。
  try {
    await SettingsStore.instance.load();
  } catch (_) {}
}

class LegadoApp extends StatelessWidget {
  const LegadoApp({super.key, this.bootError});

  /// 内核初始化失败时的提示。为空表示初始化成功。
  final String? bootError;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Legado',
      // 内核回调开页面时没有 BuildContext，只能靠这个全局键。
      navigatorKey: appNavigatorKey,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: ThemeMode.system,
      home: bootError == null
          ? const HomeShell()
          : _BootErrorPage(message: bootError!),
      routes: {
        // 全部已实现页面在此接线；未实现的入口不对外暴露。
        RouteNames.me: (_) => const MePage(),
        RouteNames.explore: (_) => const ExplorePage(),
        RouteNames.exploreDetail: (ctx) => ExploreShowPage.fromRouteArguments(
          ModalRoute.of(ctx)?.settings.arguments,
        ),
        RouteNames.search: (ctx) {
          final args = ModalRoute.of(ctx)?.settings.arguments;
          final map = args is Map ? args : const {};
          return SearchPage(initialSourceId: (map['sourceId'] as num?)?.toInt());
        },
        RouteNames.shelfManage: (ctx) => ShelfManagePage.fromRouteArguments(
          ModalRoute.of(ctx)?.settings.arguments,
        ),
        RouteNames.bookDetail: (ctx) => BookDetailPage.fromRouteArguments(
          ModalRoute.of(ctx)?.settings.arguments,
        ),
        RouteNames.reader: (ctx) {
          // 本地 PDF 走平台渲染页；本地漫画走逐页取图；其余是文字阅读器。
          // kind 由书架点击时带过来，缺席时按文字书处理。
          final args = ModalRoute.of(ctx)?.settings.arguments;
          final map = args is Map ? args : const <String, Object?>{};
          final kind = '${map['kind'] ?? ''}'.toLowerCase();
          if (kind == 'pdf') {
            return PdfReaderPage.fromRouteArguments(args);
          }
          if (map['localComic'] == true) {
            return ComicReaderPage.fromRouteArguments(args);
          }
          return ReaderPage.fromRouteArguments(args);
        },
        RouteNames.sourceList: (_) => const SourceListPage(),
        RouteNames.sourceEdit: (ctx) {
          final args = ModalRoute.of(ctx)?.settings.arguments;
          final map = args is Map ? args : const {};
          return SourceEditPage(sourceId: (map['sourceId'] as num?)?.toInt());
        },
        RouteNames.sourceDebug: (_) => const SourceDebugPage(),
        RouteNames.sourceLogin: (ctx) {
          final args = ModalRoute.of(ctx)?.settings.arguments;
          final map = args is Map ? args : const {};
          return SourceLoginPage(sourceId: (map['sourceId'] as num?)?.toInt() ?? 0);
        },
        RouteNames.rss: (_) => const RssHomePage(),
        RouteNames.rssFavorite: (_) => const RssFavoritePage(),
        RouteNames.rssSourceEdit: (ctx) {
          final args = ModalRoute.of(ctx)?.settings.arguments;
          final map = args is Map ? args : const {};
          return RssSourceEditPage(
            sourceId: (map['sourceId'] as num?)?.toInt(),
          );
        },
        RouteNames.rssRead: (ctx) {
          final args = ModalRoute.of(ctx)?.settings.arguments;
          final map = args is Map ? args : const {};
          return RssArticlePage(
            articleId: (map['articleId'] as num?)?.toInt() ?? 0,
            title: map['title'] as String?,
            content: map['content'] as String?,
            link: map['link'] as String?,
            origin: map['origin'] as String?,
            favorite: map['favorite'] == true,
            sourceName: map['sourceName'] as String?,
          );
        },
        RouteNames.settings: (_) => const SettingsPage(),
        RouteNames.readerSettings: (_) => const ReaderSettingsPage(),
        RouteNames.themeSettings: (_) => const ThemeSettingsPage(),
        RouteNames.cache: (_) => const CachePage(),
        RouteNames.bookmark: (_) => const BookmarkPage(),
        RouteNames.readRecord: (_) => const RecordPage(),
        RouteNames.webdav: (_) => const WebDavPage(),
        RouteNames.videoExplore: (_) => const VideoExplorePage(),
        RouteNames.videoSearch: (ctx) {
          final args = ModalRoute.of(ctx)?.settings.arguments;
          final map = args is Map ? args : const <String, Object?>{};
          return VideoSearchPage(initialKeyword: '${map['keyword'] ?? ''}');
        },
        RouteNames.videoDetail: (ctx) => VideoDetailPage.fromRouteArguments(
          ModalRoute.of(ctx)?.settings.arguments,
        ),
        RouteNames.videoPlayer: (ctx) => VideoPlayerPage.fromRouteArguments(
          ModalRoute.of(ctx)?.settings.arguments,
        ),
        RouteNames.videoHistory: (_) => const VideoHistoryPage(),
        RouteNames.videoSourceList: (_) => const VideoSourcePage(),
      },
    );
  }
}

class _BootErrorPage extends StatefulWidget {
  const _BootErrorPage({required this.message});

  final String message;

  @override
  State<_BootErrorPage> createState() => _BootErrorPageState();
}

class _BootErrorPageState extends State<_BootErrorPage> {
  bool _retrying = false;
  String? _retryError;

  Future<void> _retry() async {
    if (_retrying) return;
    setState(() {
      _retrying = true;
      _retryError = null;
    });
    String? error;
    try {
      await bootstrapApp();
    } on LegadoError catch (e) {
      error = '${e.code}: ${e.message}';
    } catch (e) {
      error = '$e';
    }
    if (!mounted) return;
    if (error == null) {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const HomeShell()),
      );
      return;
    }
    setState(() {
      _retrying = false;
      _retryError = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.link_off, size: 40, color: scheme.error),
                const SizedBox(height: 16),
                Text('内核初始化失败', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8),
                Text(widget.message, style: TextStyle(color: scheme.onSurfaceVariant)),
                if (_retryError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    '重试仍失败：$_retryError',
                    style: TextStyle(color: scheme.error),
                  ),
                ],
                const SizedBox(height: 20),
                // 内核与 UI 在同一进程里，不存在「先启动服务再开界面」这回事。
                // 走到这里只会是数据目录/数据库层面的故障，提示也要对准它。
                const Text('内核与应用运行在同一进程，无需单独启动任何服务。'),
                const SizedBox(height: 8),
                const Text('常见原因：数据目录不可写、磁盘已满、数据库损坏。'),
                const SizedBox(height: 8),
                SelectableText(
                  '换数据目录：--dart-define=LEGADO_HOME=<路径>',
                  style: TextStyle(
                    fontFamily: 'monospace',
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: _retrying ? null : _retry,
                  child: _retrying
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('重试初始化'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
