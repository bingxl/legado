import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/bridge/legado_client.dart';
import '../../core/notifications/download_watcher.dart';
import '../../core/widgets/app_toast.dart';
import '../../core/widgets/cached_reader_image.dart';
import '../tools/tools_api.dart';
import 'progress.dart';
import 'read_aloud_manager.dart';
import 'reader_controller.dart';
import 'reader_prefs.dart';
import 'reader_style.dart';
import 'widgets/cache_range_dialog.dart';
import 'widgets/chapter_sheet.dart';
import 'widgets/error_retry_view.dart';
import 'widgets/image_viewer_page.dart';
import 'widgets/manga_view.dart';
import 'widgets/reader_menu.dart';
import 'widgets/reader_pager.dart';
import 'widgets/reader_scroll_view.dart';
import 'widgets/reading_progress_badge.dart';
import 'widgets/tts_sheet.dart';

/// 阅读页入口。
///
/// 路由参数约定：
/// `{'bookId': int, 'bookName': String?, 'chapterIndex': int?, 'chapterPos': int?}`。
/// [initialChapter] / [initialChapterPos] 默认 -1，表示按 core 记录的进度续读。
///
/// `chapterIndex` 与 `initialChapter` 都收：前者是路由参数名，后者是构造参数名，
/// 外部（书签/阅读记录/书架）传哪一个都能跳对章节。
class ReaderPage extends StatefulWidget {
  const ReaderPage({
    super.key,
    required this.bookId,
    this.initialChapter = -1,
    this.initialChapterPos = -1,
    this.bookName,
  });

  final int bookId;
  final int initialChapter;

  /// 章内位置（文字章是字符偏移，漫画章是第几张图）。
  ///
  /// -1 表示「没指定」，此时：显式指定了章节就从章首开始（不沿用旧进度偏移，
  /// 否则会莫名跳到同章后半段）；没指定章节则续读 core 里记录的 `chapterPos`。
  final int initialChapterPos;

  final String? bookName;

  /// 方便壳层用 `onGenerateRoute` 直接接进来（路由表本身是冻结文件，不在本模块改）。
  static Widget fromRouteArguments(Object? args) {
    final map = args is Map ? args : const <String, Object?>{};
    // 两个键都认（见类注释）；都没传时 -1 表示「续读 core 记录的进度」。
    final chapter =
        (map['chapterIndex'] as num?) ?? (map['initialChapter'] as num?);
    return ReaderPage(
      bookId: (map['bookId'] as num?)?.toInt() ?? 0,
      initialChapter: chapter?.toInt() ?? -1,
      initialChapterPos: (map['chapterPos'] as num?)?.toInt() ?? -1,
      bookName: map['bookName'] as String?,
    );
  }

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage> with WidgetsBindingObserver {
  final GlobalKey<ReaderPagerState> _pagerKey = GlobalKey<ReaderPagerState>();
  final GlobalKey<ReaderScrollViewState> _scrollKey =
      GlobalKey<ReaderScrollViewState>();
  final GlobalKey<MangaViewState> _mangaKey = GlobalKey<MangaViewState>();
  final FocusNode _focus = FocusNode(debugLabel: 'reader');

  late final ReaderController _controller;
  bool _menu = false;

  /// 退出询问的防重入标记：系统返回键与菜单返回按钮可能在同一帧都触发，
  /// 没有它就会叠出两个对话框。
  bool _exiting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 后台朗读中重新进入同一本书：接管还在跑的那个控制器，
    // 章节、页码、已算好的分页与朗读队列都不丢（原版是靠常驻的
    // ReadBook + 服务持有状态，Flutter 版用控制器交接实现同一效果）。
    final manager = ReadAloudManager.instance;
    final adopted = manager.takeDetached(widget.bookId);
    _controller =
        adopted ??
        ReaderController(
          bookId: widget.bookId,
          initialChapter: widget.initialChapter,
          initialChapterPos: widget.initialChapterPos,
          // 首次进入时按 core 里存的偏好排版；之后菜单里的调整会写回 core。
          style: ReaderPrefs.style,
          initialBookName: widget.bookName,
        );
    _controller.addListener(_onControllerChanged);
    if (adopted == null) {
      _controller.load();
    } else if (widget.initialChapter >= 0 &&
        widget.initialChapter != adopted.chapterIndex) {
      // 路由明确指定了别的章节（书签/阅读记录跳转）：沿用同一个控制器，
      // 只是切章；不新建实例，否则同一本书会同时有两条进度在写。
      _controller.openChapter(widget.initialChapter);
    }
    // 阅读期间内核会预取后续章节：把进度推到通知栏（原版 CacheBookService 的提示）。
    DownloadWatcher.instance.attach();
  }

  @override
  void dispose() {
    DownloadWatcher.instance.detach();
    WidgetsBinding.instance.removeObserver(this);
    _controller.removeListener(_onControllerChanged);
    // 会话仍在时把控制器交给朗读管理器，由它在后台继续翻页；
    // 只有交接失败（没有会话）时页面才真正销毁控制器。
    final handedOff = ReadAloudManager.instance.detach(_controller);
    if (!handedOff) _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 切后台/锁屏前落盘，避免被系统杀掉时丢进度。
    if (state != AppLifecycleState.resumed) {
      _controller.saveProgress(force: true);
    }
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  void _setMenu(bool visible) {
    if (_menu == visible) return;
    setState(() => _menu = visible);
    // 菜单里的按钮会抢焦点，关掉后把焦点还给根节点，键盘翻页才能继续用。
    if (!visible) _focus.requestFocus();
  }

  void _toggleMenu() => _setMenu(!_menu);

  void _turn(int dir) {
    if (_menu) _setMenu(false);
    if (_controller.isManga) {
      // 漫画章是纵向长图列表，没有「页」，左右键按一屏滚。
      _mangaKey.currentState?.scrollByPage(dir);
      return;
    }
    if (_controller.style.pageTurn == PageTurnMode.scroll) {
      _scrollKey.currentState?.scrollByPage(dir);
      return;
    }
    final pager = _pagerKey.currentState;
    if (pager != null) {
      pager.turn(dir);
    } else {
      _controller.turnPage(dir);
    }
  }

  /// 上下键：滚动正文（分页模式没有可滚动内容，退化成翻页）。
  ///
  /// 分页模式里一页正好一屏，本来就没有「滚动」这回事；这时把上下键也接到
  /// 翻页上，用户按下去至少有反应，不会以为键盘失灵。
  void _scroll(int dir) {
    if (_menu) _setMenu(false);
    final step = _controller.style.keyScrollStep(_controller.viewport.height);
    if (_controller.isManga) {
      _mangaKey.currentState?.scrollByStep(step * dir);
      return;
    }
    if (_controller.style.pageTurn == PageTurnMode.scroll) {
      _scrollKey.currentState?.scrollByStep(step * dir);
      return;
    }
    _turn(dir);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    // 按住不放要连续翻页/滚动，所以 KeyRepeatEvent 也要处理。
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.escape) {
      // 菜单开着先关菜单（与系统返回键一致）；否则交给上层，
      // 由 AppBackHandler 当成一次「返回」（退出确认）。
      if (_menu) {
        _setMenu(false);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _scroll(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _scroll(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.pageUp) {
      _turn(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.pageDown) {
      _turn(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.space) {
      _turn(1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _close() {
    unawaited(_requestExit());
  }

  /// 菜单里改完字号/背景/翻页方式后：先应用到当前页面，再写回 core。
  ///
  /// 落盘是异步的且不许失败影响阅读，所以不 await；同一批改动在设置存储里
  /// 会按 key 合并，不会因为连续点几下字号就发一堆请求。
  void _applyStyle(ReaderStyle next) {
    _controller.applyStyle(next);
    ReaderPrefs.persist(next);
  }

  /// 带「试读转正」询问的退出。
  ///
  /// 规则来自设置项 `general.promptAddToShelf`（默认关闭）：
  /// 开关关着、或这本书已在书架，就直接退；否则问一次。
  /// 顺序不能反——先看开关再看 inShelf，否则每次退出都要多一次查询。
  Future<void> _requestExit() async {
    if (_exiting) return;
    _exiting = true;
    // 先取出 navigator：下面要走 await（查书架、弹对话框），
    // 之后再用 context 就会被 lint 判为跨异步间隙使用。
    final navigator = Navigator.of(context);
    // ScaffoldMessenger 挂在 MaterialApp 上，退出后由上一页的 Scaffold 接手显示，
    // 所以这里可以在 pop 之前排队。
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      _controller.saveProgress(force: true);
      if (ReaderPrefs.promptAddToShelf &&
          !await ReaderPrefs.inShelf(widget.bookId)) {
        if (!mounted) return;
        final added = await _askAddToShelf();
        if (added) await ReaderPrefs.addToShelf(widget.bookId);
        if (!mounted) return;
      }
      final manager = ReadAloudManager.instance;
      if (manager.hasSession && manager.player.playing) {
        messenger
          ?..clearSnackBars()
          ..showSnackBar(
            const SnackBar(
              content: Text('朗读将在后台继续，可从通知栏或书架底部控制'),
              duration: Duration(seconds: 3),
            ),
          );
      }
      navigator.pop();
    } finally {
      _exiting = false;
    }
  }

  /// 询问是否加入书架。返回 true 表示用户选了「加入书架」。
  Future<bool> _askAddToShelf() async {
    final background = _controller.style.background;
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: background.dark ? kReaderDarkPanel : null,
        title: Text(
          '加入书架？',
          style: background.dark
              ? const TextStyle(color: kReaderDarkForeground)
              : null,
        ),
        content: Text(
          '《${_controller.bookTitle}》还没加入书架，加入后可以在书架继续阅读。',
          style: background.dark
              ? const TextStyle(color: kReaderDarkMuted)
              : null,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('继续试读'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('加入书架'),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  /// 翻到全书边界再继续翻时的提示（对齐原版「没有下一页」的 snackbar）。
  ///
  /// 没有它的话，最后一章末页点「下一页」看起来就是点击失灵；
  /// 频繁点击时只保留一条，避免 SnackBar 排队。
  void _showBoundaryHint(int dir) {
    final messenger = ScaffoldMessenger.of(context);
    if (messenger.mounted && mounted) {
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          content: Text(dir > 0 ? '已经是最后一章' : '已经是第一章'),
          duration: const Duration(milliseconds: 1200),
        ),
      );
    }
  }

  /// 菜单进度条：只在**本章**内跳页，不跨章。
  ///
  /// 原版 `ReadMenu` 的默认 `progressBarBehavior = "page"`，seekBar 的
  /// `max` 是 `pageSize - 1`、松手调用 `ReadBook.skipToPage`；
  /// 全书跳章是另一个可选模式，默认不开。这里按默认行为对齐。
  void _seek(double percent) {
    final controller = _controller;
    if (controller.isManga) {
      // 漫画章按本章图片张数跳（原版 MangaMenu.skipToPage），
      // 不按全书页数，也不跨章。
      final index = indexForReadPercent(percent, controller.imageCount);
      _mangaKey.currentState?.scrollToImage(index);
      _focus.requestFocus();
      return;
    }
    final count = controller.pageCount;
    if (count == 0) return;
    // 末页对应 100%：按 count-1 取整，拖到最右侧一定落在最后一页。
    final index = indexForReadPercent(percent, count);
    if (controller.style.pageTurn == PageTurnMode.scroll) {
      _scrollKey.currentState?.jumpToPage(index);
    } else {
      _pagerKey.currentState?.jumpToPage(index);
    }
    _focus.requestFocus();
  }

  Future<void> _openToc() async {
    await showChapterSheet(context, _controller);
    _focus.requestFocus();
  }

  Future<void> _openTts() async {
    await showTtsSheet(context, _controller);
    _focus.requestFocus();
  }

  /// 菜单里的「刷新正文」：跳过离线缓存重新抓一次当前章。
  ///
  /// 只影响当前章，不动已缓存的其它章；失败会回退到刚看的那一版。
  Future<void> _refreshChapter() async {
    _setMenu(false);
    final ok = await _controller.refreshChapter();
    if (!mounted) return;
    _focus.requestFocus();
    final message = ok
        ? '已重新抓取本章正文'
        : (_controller.error == null ? '刷新失败，仍显示原来的正文' : '刷新失败，请检查书源或网络');
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  /// 菜单里的「离线缓存」：默认缓存当前章到末章，范围可在弹层里改。
  ///
  /// 不用 `Cache.Start(scope: 'remaining')`：那个 scope 读的是 core 里落盘的
  /// `durChapterIndex`，用户正在读的章还没落盘，起点会差一章。这里把阅读器
  /// 内存里的当前章换成显式下标列表，语义与原版 `showDownloadDialog` 一致。
  void _toast(String message) =>
      showAppToast(context, message, mounted: mounted);

  Future<void> _cacheChapters() async {
    _setMenu(false);
    final total = _controller.chapters.length;
    if (total == 0 || _controller.bookId <= 0) {
      _toast('本书暂时没有可缓存的章节');
      return;
    }
    final current = (_controller.chapterIndex + 1).clamp(1, total);
    final range = await showCacheRangeDialog(
      context: context,
      currentChapter: current,
      totalChapters: total,
    );
    if (!mounted) return;
    _focus.requestFocus();
    if (range == null) return;

    try {
      await ToolsApi.cacheStart(
        _controller.bookId,
        'chapters',
        indexes: range.indexes,
      );
    } on LegadoError catch (e) {
      _toast('缓存失败：${e.message}');
      return;
    } catch (e) {
      _toast('缓存失败：$e');
      return;
    }
    _toast('已开始缓存第 ${range.start} 至 ${range.end} 章（共 ${range.count} 章）');
  }

  /// 菜单「书签」：在当前章当前位置加一条。
  ///
  /// core 的 Bookmark.Add 早已实现，但 app 侧此前没有任何调用点，书签页的
  /// 空态还提示「在阅读器点书签按钮」——按钮根本不存在。这里补上。
  Future<void> _addBookmark() async {
    _setMenu(false);
    try {
      await ToolsApi.bookmarkAdd(
        bookId: _controller.bookId,
        chapterIndex: _controller.chapterIndex,
        chapterTitle: _controller.chapterTitle,
        chapterPos: _controller.isManga
            ? _controller.imageIndex
            : (_controller.currentPage?.startOffset ?? 0),
      );
      _toast('已添加书签');
    } on LegadoError catch (e) {
      _toast('添加书签失败：${e.message}');
    } catch (e) {
      _toast('添加书签失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final style = _controller.style;
    final background = style.background;

    return PopScope(
      // 一律拦下来自己做：菜单打开时先关菜单；否则走「试读转正」询问。
      // canPop 置 false 后必须自己 pop，否则返回键会失效（见 _requestExit）。
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_menu) {
          _setMenu(false);
          return;
        }
        unawaited(_requestExit());
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        // 夜间背景需要浅色状态栏图标，否则系统栏在纯黑背景上看不见。
        value: background.dark
            ? SystemUiOverlayStyle.light
            : SystemUiOverlayStyle.dark,
        child: Scaffold(
          backgroundColor: background.color,
          body: SafeArea(
            child: Focus(
              focusNode: _focus,
              autofocus: true,
              onKeyEvent: _onKey,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final size = Size(
                    constraints.maxWidth,
                    constraints.maxHeight,
                  );
                  if (size.isFinite && !size.isEmpty) {
                    // 允许在 build 阶段调用：ensureLayout 内部不 notify，
                    // 避免「首帧空页 → postFrame 重排」的闪烁。
                    _controller.ensureLayout(size);
                  }
                  return Stack(
                    children: [
                      Positioned.fill(child: _body(background)),
                      if (_controller.chapterLoading)
                        const Align(
                          alignment: Alignment.topCenter,
                          child: LinearProgressIndicator(minHeight: 2),
                        ),
                      // 进度角标必须夹在正文与菜单之间：菜单展开时它让位，
                      // 菜单收起时它才浮在正文之上。
                      Positioned.fill(child: _progressBadge(background)),
                      Positioned.fill(
                        child: ReaderMenuOverlay(
                          controller: _controller,
                          visible: _menu,
                          onClose: _close,
                          onOpenToc: _openToc,
                          onPrevChapter: _controller.prevChapter,
                          onNextChapter: _controller.nextChapter,
                          onStyleChanged: _applyStyle,
                          onSpeak: _openTts,
                          onRefresh: _refreshChapter,
                          onCache: _cacheChapters,
                          onBookmark: _addBookmark,
                          onSeek: _seek,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 双击正文插图/网络漫画图片 → 打开全屏看图。
  /// [urls] 是本章图源列表，[url] 是被双击的那张，用来定位初始页。
  void _openImageViewer(List<String> urls, String url) {
    final sources = resolveViewerSources(urls, url);
    if (sources == null) return;
    unawaited(
      ImageViewerPage.open(
        context,
        count: sources.urls.length,
        initialIndex: sources.index,
        title: _controller.chapterTitle,
        imageBuilder: (ctx, i) {
          final url = sources.urls[i];
          return CachedReaderImage(
            url: url,
            localPath: _controller.imagePathOf(url),
            transform: _controller.planOf(url),
            sourceHeaders: _controller.imageHeadersOf(url),
            fit: BoxFit.contain,
            filterQuality: FilterQuality.high,
            errorBuilder: (context, error, stack, retry) =>
                ViewerImageErrorPlaceholder(onRetry: retry),
          );
        },
      ),
    );
  }

  /// 双击网络漫画图片 → 全屏看图。
  ///
  /// 连续流里视口可能跨着两章，这里按图片自己的章节快照取图源，不再读
  /// controller 的「当前章」列表（否则接缝附近双击会打开错章）。
  void _openMangaImageViewer(MangaChapterData chapter, int imageIndex) {
    if (imageIndex < 0 || imageIndex >= chapter.images.length) return;
    final url = chapter.images[imageIndex];
    final sources = resolveViewerSources(chapter.images, url);
    if (sources == null) return;
    unawaited(
      ImageViewerPage.open(
        context,
        count: sources.urls.length,
        initialIndex: imageIndex,
        title: chapter.title.isNotEmpty
            ? chapter.title
            : _controller.chapterTitle,
        imageBuilder: (ctx, i) {
          final target = sources.urls[i];
          return CachedReaderImage(
            url: target,
            localPath: chapter.pathOf(target),
            transform: chapter.planOf(target),
            sourceHeaders: chapter.imageHeaders,
            fit: BoxFit.contain,
            filterQuality: FilterQuality.high,
            errorBuilder: (context, error, stack, retry) =>
                ViewerImageErrorPlaceholder(onRetry: retry),
          );
        },
      ),
    );
  }

  /// 右下角进度角标：`当前页/本章页数` + `全书百分比`，单独一层浮在正文之上。
  ///
  /// 三个不显示的场景都有理由：菜单展开时底部已有进度条（会把角标压在面板下）、
  /// 正文加载中与错误态没有页码可报。用 `AnimatedOpacity` 而不是 `if` 切换，
  /// 是为了菜单开合、换章加载时角标淡入淡出，不会一帧里突然出现/消失。
  ///
  /// 读数的刷新走 [ReaderController.positionTick] 而不是本页的 `setState`：
  /// 滚动/滑图时 controller 刻意不广播（否则整个阅读页重建会掉帧），只静默改页码，
  /// 所以这里必须单独订阅那条轻量信号，否则「页码与整书百分比要等点开菜单才变」。
  Widget _progressBadge(ReaderBackground background) {
    final controller = _controller;
    final isManga = controller.isManga;
    final count = isManga ? controller.imageCount : controller.pageCount;
    final visible =
        !_menu && !controller.loading && controller.error == null && count > 0;
    return AnimatedOpacity(
      opacity: visible ? 1 : 0,
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOut,
      child: ValueListenableBuilder<int>(
        valueListenable: controller.positionTick,
        builder: (context, _, _) {
          return ReadingProgressBadge(
            itemIndex: isManga ? controller.imageIndex : controller.pageIndex,
            itemCount: isManga ? controller.imageCount : controller.pageCount,
            bookPercent: controller.bookReadPercent,
            foreground: background.textColor,
            // 漫画页是整屏图片，浅色 chip 会糊在图上；文字页用主题低调色。
            chipColor: isManga ? const Color(0x73000000) : null,
            showItemCount: controller.style.showPageNumber,
            margin: EdgeInsets.only(
              right: controller.style.pagePadding.right,
              bottom: controller.style.pagePadding.bottom,
            ),
          );
        },
      ),
    );
  }

  Widget _body(ReaderBackground background) {
    if (_controller.loading) {
      return Center(
        child: CircularProgressIndicator(color: background.textColor),
      );
    }
    if (_controller.error != null && _controller.pages.isEmpty) {
      return _errorView(background);
    }
    if (_controller.isManga) {
      return MangaView(
        key: _mangaKey,
        controller: _controller,
        menuVisible: _menu,
        onTapCenter: _toggleMenu,
        onBoundary: _showBoundaryHint,
        textColor: background.textColor,
        onImageDoubleTap: _openMangaImageViewer,
      );
    }
    if (_controller.pages.isEmpty) {
      return _hint(
        background,
        _controller.hasContent ? '本章暂无正文' : '本章内容为空，可能被屏蔽或需要购买',
      );
    }
    // 页码交给右下角进度角标：页脚这一处同时关掉，否则同一个数字会出现两次
    // （`showPageNumber` 仍是「要不要显示页码」的总开关，角标跟着它走）。
    final style = _controller.style.copyWith(showPageNumber: false);
    final footerInset = ReadingProgressBadge.footerInset(
      showItemCount: _controller.style.showPageNumber,
    );
    if (_controller.style.pageTurn == PageTurnMode.scroll) {
      return ReaderScrollView(
        key: _scrollKey,
        controller: _controller,
        style: style,
        menuVisible: _menu,
        footerTrailingInset: footerInset,
        onTapCenter: _toggleMenu,
        onBoundary: _showBoundaryHint,
        onImageDoubleTap: (url) =>
            _openImageViewer(_controller.inlineImages, url),
        localImagePath: _controller.imagePathOf,
        imageTransform: _controller.planOf,
        imageSourceHeaders: _controller.imageHeadersOf,
      );
    }
    return ReaderPager(
      key: _pagerKey,
      controller: _controller,
      style: style,
      menuVisible: _menu,
      footerTrailingInset: footerInset,
      onTapCenter: _toggleMenu,
      onBoundary: _showBoundaryHint,
      onImageDoubleTap: (url) =>
          _openImageViewer(_controller.inlineImages, url),
      localImagePath: _controller.imagePathOf,
      imageTransform: _controller.planOf,
      imageSourceHeaders: _controller.imageHeadersOf,
    );
  }

  Widget _errorView(ReaderBackground background) {
    return ErrorRetryView(
      message: _controller.error ?? '加载失败',
      icon: Icons.cloud_off_outlined,
      iconSize: 36,
      color: background.textColor,
      // 重试要能甩掉缓存：缓存里若是坏内容（防爬占位页、抓到半截），
      // 普通重读永远还是它，看起来就是「怎么点都没用」。
      onRetry: () {
        if (_controller.chapters.isEmpty) {
          _controller.load();
        } else {
          unawaited(_controller.refreshChapter());
        }
      },
    );
  }

  Widget _hint(ReaderBackground background, String text) {
    return Center(
      child: Text(
        text,
        style: TextStyle(color: background.textColor.withValues(alpha: 0.7)),
      ),
    );
  }
}
