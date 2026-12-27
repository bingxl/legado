---
name: legado-reader-dev
description: 修改 legado Flutter 阅读器（app/lib/features/reader/）：分页、滚动、跨章衔接、点击翻页、进度显示、章节切换、漫画/PDF 阅读、TTS 朗读。当要改阅读页布局或手势，或排查"翻页跳到别章""进度条对不上""菜单显示第1页但画面在第20页""跨章卡住"时使用。
---

# 阅读器开发

> 阅读器是全项目**坑密度最高**的模块：30+ 文件、三套渲染模式（文字/网络漫画/本地漫画+PDF）、
> 两套导航模式（分页/滚动）、一套共用的进度与菜单。这里的 bug 几乎都不是"写错一行"，
> 而是**两套真值不同步**。所以先理解模型，再改代码。

## 目录

- [1. 文件地图](#1-文件地图)
- [2. 滚动模型：pageOffset（核心）](#2-滚动模型pageoffset核心)
- [3. 跨章衔接](#3-跨章衔接)
- [4. 点击翻页与手势](#4-点击翻页与手势)
- [5. 进度显示](#5-进度显示)
- [6. 图片与漫画](#6-图片与漫画)
- [7. 朗读（TTS）](#7-朗读tts)
- [8. 改完必跑的回归测试](#8-改完必跑的回归测试)

## 1. 文件地图

| 文件 | 职责 |
| --- | --- |
| `reader_controller.dart` | 章节加载、分页记忆化、进度落盘、跨章调度。**改这里等于改全局** |
| `pagination.dart` | 纯函数：把一段排版结果切成页（`PageSlice`）、`pageIndexForOffset` / `offsetOf` |
| `reader_page.dart` | 文字阅读页装配、菜单、手势分区、按键 |
| `progress.dart` | `ReaderProgress(index, count)`，三套阅读器共用 |
| `reader_pager.dart` / `reader_scroll_view.dart` | 分页模式 / 滚动模式的视图层 |
| `reader_page_content.dart` | 单页内容渲染（正文、图片、脚注） |
| `reader_style.dart` / `reader_prefs.dart` | 版式参数与持久化 |
| `tap_zone.dart` | 3×3 点击分区 + `ReaderTapTracker`（单击判定） |
| `comic_reader_page.dart` / `pdf_reader_page.dart` | 网络漫画 / 本地漫画与 PDF |
| `read_aloud_manager.dart` / `tts_player.dart` | 朗读编排与播放 |
| `widgets/reading_progress_badge.dart` | 右下角进度角标（四套阅读器共用） |

## 2. 滚动模型：pageOffset（核心）

**不要用 `ListView`/`SingleChildScrollView` 实现滚动模式。** 原版的模型是：

- 真值是 `pageIndex` + `offset ∈ [-本页高, 0]`（负数向上）。
- `PageSlice.height` 是**排版内容高度**，不等于版心高——章末页会更矮。把它当版心高会导致跨章错位。
- 视图用 `Stack` 把各页**按各自页高首尾相接**，外层 `ClipRect` 裁切。

`scroll()` 只有四条规则，任何一条写错都会破坏两套真值的同步：

| 情形 | 处理 |
| --- | --- |
| 全书首页且 `off > 0` | 归 0 |
| 全书末页、`!hasNext`、`off < 0` 且 `off + H < visibleH` | 夹到 `min(0, visibleH - H)`，防止章末留白不足 |
| `off > 0` | 后退一页，并减掉新页高 |
| `off < -H` | 前进一页，并加上旧页高 |

惯性滚动用 `ClampingScrollSimulation` + `Ticker` 驱动，不要套 `Scrollable`。

**最典型的故障**："菜单显示第 1 页，画面停在第 20 多页"——绝对像素偏移与 `pageIndex` 两套真值脱钩了。
出现就查：是否有地方直接改了 offset 却没同步 pageIndex，或跨章时换了 pages 却没做页高补偿。

## 3. 跨章衔接

跨章不是特殊路径，**是跨页的同一套补偿**：换邻章 pages + `off ± 页高`。

- `chapterPages(章号)` 给任意章整章分页；结果按版面记忆化在 `_pagesMemo`。
  `ensureLayout` / `applyStyle` / `refresh` **必须清这个 memo**，否则改字号后仍用旧页。
- 视图窗口取 `_prevPages` / `_nextPages`，跨章时同步换窗口。
- **时序照原版：视图先换，controller 跟随**。`_crossNext` / `_crossPrev` 换完窗口后调
  `_requestFollow()`。旧写法"等 controller 提交才允许跨章"会让"越界后立刻回拖"卡死。

三个必须守住的点：

1. `_requestedChapter` 用来区分"自己跨章产生的回声"与"外部跳页请求"。**判错 = 菜单跳页失效**。
2. `_openChapter` 里 `_chapterLoading` 必须在 `saveProgress` **之前**置位，并用 `_loadToken`
   顶掉旧请求；否则进度会写到错误的章上。
3. 前向邻章分页未到 → 铺 `_loadingPage` 占位；**往回跨章不铺**，停在章首等预取。

`_openChapter` 是**原子提交**：章号、标题、分页、页码在数据到齐时一起落并只广播一次。
不要退回"先改 `_chapterIndex` 再 await 正文"——中途 build 会拿到半新半旧的状态。

换章落点：`nextChapter` → `_repaginate(targetOffset: 0)` → `pageIndexForOffset(pages, 0)`，
两种模式都回第 1 页。

**页层 `Positioned` 的 key 用 `章号:页码`**：跨章那一帧原来的"下一页"变成"当前页"，键不变，
于是只改位置、不重建文字子树。`_pageCache` 只在版面真变时清。

## 4. 点击翻页与手势

- 点击分区 3×3；章末换章有 `_turning` 锁。
- **点击翻页保留一行**：`calcNextPageOffset` 滚到"屏幕最后一条可见行的行顶"；
  `calcPrevPageOffset` 把"首条可见行的底线"滚到版心底。不是整屏翻页。
- **符号陷阱**：`_scrollBy` 正数 = 回翻；所以 `scrollByPage(dir)` 里必须
  `dir > 0 ? -step : +prevStep`。
- 拖动位移在超过 slop 的那一下会被吃掉，因此手势层用 `DragStartBehavior.start`。
- **单击判定不要交给手势竞技场**：惯性滚动中的轻触，tap 仍会赢。统一走 `tap_zone.dart` 的
  `ReaderTapTracker`（用 `Listener` 旁观）+ `readerTapSlop = 8`；"刚滚过"用 `_markGliding`（150ms）。
  不要自己数手指。
- 方向键：上下 = `scrollByStep`（三行正文，夹在 `[1/6, 1/2]` 屏），左右 = 翻页；
  分页模式上下退化成翻页；PDF/本地漫画用 `arrowPageStep`。
- 分页器翻页动画要带 `_animChapter` 快照（`_from`/`_to` 是开动画那一章的）。
  动画途中换章会再 `turnPage(1)`；build 发现章号变了就丢弃快照并清 `_turning`。

## 5. 进度显示

- 进度条三套共用 `ReaderProgress(index, count)`，**首项 0、末项 1**，松手才跳。
  落盘用 `bookPercent`（末页差一格是故意的）；默认 `progressBarBehavior = "page"`。
- **页码只在右下角角标 `ReadingProgressBadge` 显示**：`当前项/本章项数` + 全书百分比。
  四套阅读器（文字/网络漫画/本地漫画/PDF）共用它；页脚页码要传 `showPageNumber: false` 关掉，
  并把 `footerTrailingInset`（有项数 104px、只显百分比 52px）留给页脚右端，否则长章节名被压字。
- 菜单展开时角标隐藏（底部已有进度条）；用 `IgnorePointer` 保证翻页分区照常响应。
- 角标的百分比用 `bookReadPercent`（末页恰 100%、漫画按图序号），**不要**用落盘的 `bookPercent`。
- **角标读数走 `controller.positionTick`，不要依赖本页 `setState`**：滚动/滑图时
  `noteScrollPage` / `noteImageIndex`（`notify:false`）刻意只静默改页码、不 `notifyListeners()`
  （否则整个阅读页重建，滚动掉帧）。所以角标必须用 `ValueListenableBuilder` 订阅
  `positionTick`，否则「页码与整书百分比要等点开菜单才刷新」（已回归过一次）。
  跨章会走 `_openChapter` 提交并 `notifyListeners`，那条路径不需要 tick。
- 漫画的恢复定时器（350ms `Timer`）用"发起恢复时的章号"做 guard，并在 `_syncChapter` 里 cancel。
  用 `_chapter` 做 guard 会被改成新章，结果换章后仍 `scrollToImage(旧 imageIndex)`。

## 6. 图片与漫画

- 正文 `<img>` 取 src 只走内核 `util/html_img.dart` 的 `scanImgTags`（等价原版 `AppPattern.imgPattern`）。
  正文里 `src="URL,{"headers":{…}}"` 是合法写法，属性正则会截断并吞标签。App 侧 `html_text.dart`
  已改用内核实现，**新增解析正文 HTML 的地方也要复用**。
- 图片请求头必须走 `core/image_url.dart` 的 `imageHeaders()`：**带 headers 的 `Image.network`
  要复用同一个 Map 实例**，因为 `NetworkImage.hashCode` 对 headers 取身份哈希，每次新建 Map
  会导致缓存永不命中。列表封面按"显示宽 × DPR"设 `cacheWidth`。
- `imagePathOf` / `planOf` 要能在最近几章的 `_cache` 里借用：跨章衔接那一小段 `_imagePaths`
  还是上一章的，不借用就会出现"磁盘有图却走网络"。
- 分带还原（`imageDecode` 的 `{"op":"bandUnshuffle","bands":N}`）：内核只按 `op` 执行，
  带数由书源算好下发；`bands` 缺失 = 按原图，**绝不按地址猜**。
  `ImageProvider` 实例即缓存键（`==`/hashCode 含 url+bands+localPath+targetWidth），
  还原结果落盘 `.unscrambled.v2.png` 并延后 900ms。
- **失败占位与重试只有一个入口**：`core/widgets/cached_reader_image.dart`（正文插图 / 网络漫画页 /
  全屏看图三处共用），占位组件 `ReaderImageErrorTile`，`errorBuilder` 是四参
  `(context, error, stack, retry)`，`retry == null` 表示地址本身非法、不给重试入口。
  新增图片位置一律复用，不要再自己 `Image.network` 或自己画失败态。
- **重试要真生效必须同时做两件事**，少一件都是"点了没反应"：
  1. `ImageProvider.evict()`（默认连 live 一起清）—— 只清 `_cache` 不够，失败 completer 还挂在 live 上，
     新的 `Image` resolve 会立刻拿回同一个错误；
  2. 换 `Image` 的 key（`CachedReaderImage` 用 `_attempt`）—— 地址没变时 provider 相等，
     `Image.didUpdateWidget` 判 `image` 未变就不会重新 resolve。
  evict 的键必须与渲染时**同一种包装**：传了 `cacheWidth` 时 `Image` 实际用的是
  `ResizeImage.resizeIfNeeded(...)`，拿原始 provider 去 evict 是清不掉的。
- 本地缓存文件解码失败（下载中断留下的残片）**不要删文件**：内核 `chapter_cache` 还记着它，
  删了离线阅读彻底没图。只在进程内标记为坏、该图改为走网络重拉（`CachedReaderImage._brokenLocal`）。

## 7. 朗读（TTS）

- Android 11+ 清单必须声明 `<queries><intent><action android:name="android.intent.action.TTS_SERVICE"/></intent></queries>`，
  缺了就是"面板在播但没声"。
- `flutter_tts.speak()` 返回值不可信，靠 `setStartHandler` + 看门狗（8~60s）判断是否真开播。
- `setSpeechRate(0.5)` 才是常速；对外倍速传 `speed * 0.5` 并夹到 `0.2~1.0`。
- 语言标签回退链：`zh-CN → zh → zh-Hans-CN`。
- `init()` 要复用同一个 Future；音频不跟随生命周期（`TtsPlaybackService` 前台保活），
  不要加 `paused → stop()`。
- 会话解耦靠控制器交接：`ReadAloudManager.detach()` / `takeDetached(bookId)`；
  最后一句的"下一句"转成 `onFinished` 翻页。

## 8. 改完必跑的回归测试

`cd app && flutter test test/reader/`，其中这 7 个是**模型级**回归，动布局/分页/跨章必须全绿：

| 测试 | 守住什么 |
| --- | --- |
| `scroll_chapter_align_test.dart` | 换章落点对齐（章首第 1 页） |
| `scroll_seam_test.dart` | 滚动模式跨章接缝无跳变 |
| `chapter_switch_position_test.dart` | 换章后页码与偏移一致 |
| `pagination_test.dart` | 分页纯函数（页高、`pageIndexForOffset`） |
| `progress_test.dart` | `ReaderProgress` 首 0 末 1 与落盘口径 |
| `reading_progress_badge_test.dart` | 角标文字与右端 inset |
| `progress_badge_live_test.dart` | 滚动翻页后角标**立刻**变（不许等菜单 `setState`） |
| `reader_tap_gesture_test.dart` / `tap_zone_test.dart` | 3×3 分区与单击判定 |

改完再跑 `legado-build-verify` 的全量基线（`flutter test` + `flutter analyze`）。
