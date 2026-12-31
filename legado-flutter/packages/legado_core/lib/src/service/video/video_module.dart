import 'dart:io';

import '../../domain/domain.dart'
    show VideoHistoryEntry, VideoHistoryView;
import '../../kernel/module.dart';
import '../../kernel/registry.dart';
import '../../store/store.dart';
import '../service_args.dart';
import 'video_debug_service.dart';
import 'video_fetch_service.dart';
import 'video_login_service.dart';
import 'video_play_service.dart';
import 'video_source_service.dart';

/// 视频域 RPC 注册。
///
/// V1–V3：源管理 + 发现/搜索/详情/取流 + 回环代理会话 + 观看历史；
/// v1 登录域（`Video.Login.*` 8 个）与调试（`Video.Debug.Run`）。
class VideoModule extends CoreModule {
  VideoSourceService? _sources;
  VideoFetchService? _fetch;
  VideoPlayService? _play;
  VideoLoginService? _login;
  VideoDebugService? _debug;

  static VideoModule? instance;

  @override
  String get name => 'video';

  @override
  List<String> get dependsOn => const ['store'];

  VideoSourceService get sourceService {
    final s = _sources;
    if (s == null) throw StateError('video 模块尚未 register');
    return s;
  }

  VideoFetchService get fetchService {
    final s = _fetch;
    if (s == null) throw StateError('video 模块尚未 register');
    return s;
  }

  VideoPlayService get playService {
    final s = _play;
    if (s == null) throw StateError('video 模块尚未 register');
    return s;
  }

  VideoLoginService get loginService {
    final s = _login;
    if (s == null) throw StateError('video 模块尚未 register');
    return s;
  }

  VideoDebugService get debugService {
    final s = _debug;
    if (s == null) throw StateError('video 模块尚未 register');
    return s;
  }

  @override
  void register(Registry registry, LegadoContext ctx) {
    final store = StoreModule.instance;
    if (store == null) throw StateError('video 依赖 store');
    // 仅用于本地假站自测 / 开发验流；生产路径默认严格公网 HTTPS。
    final allowLocal =
        Platform.environment['LEGADO_VIDEO_ALLOW_INSECURE']?.trim() == '1';
    // 与书源抓取共用同一个 NetClient（同一 CookieStore / UA 覆盖表 /
    // cookies.json）：内置浏览器登录回导的 cookie 视频源要能立刻带到。
    // 由 StoreModule 显式持有并注入，不再依赖 sourcefetch 是否已装配。
    final sharedNet = store.sharedNet;
    final sources = VideoSourceService(
      store.daos,
      allowLocal: allowLocal,
      net: sharedNet,
    );
    final fetch = VideoFetchService(
      daos: store.daos,
      allowLocal: allowLocal,
      net: sharedNet,
    )..setHomeDir(ctx.homeDir);
    final login = VideoLoginService(daos: store.daos, fetch: fetch);
    final debug = VideoDebugService(fetch: fetch);
    final play = VideoPlayService(
      fetch: fetch,
      homeDir: ctx.homeDir,
      allowLocal: allowLocal,
    );
    _sources = sources;
    _fetch = fetch;
    _play = play;
    _login = login;
    _debug = debug;
    instance = this;

    registry.method(
      'Video.Source.List',
      (args) async => [
        for (final v in sources.list(asText(arg(args, 0)))) v.toJson(),
      ],
      params: const ['group string'],
      doc: '视频源列表（不含 raw）',
    );
    registry.method(
      'Video.Source.Get',
      (args) async => sources.get(asText(arg(args, 0))),
      params: const ['url string'],
      doc: '整源 JSON 字符串',
    );
    registry.method(
      'Video.Source.Save',
      (args) async => sources.save(asText(arg(args, 0))).toJson(),
      params: const ['raw string'],
      doc: '整源 JSON upsert；校验 videoSourceUrl 公网 HTTPS 与规则块',
    );
    registry.method('Video.Source.Delete', (args) async {
      sources.delete(asText(arg(args, 0)));
      return null;
    }, params: const ['url string']);
    registry.method('Video.Source.SetEnabled', (args) async {
      sources.setEnabled(asText(arg(args, 0)), asBool(arg(args, 1)));
      return null;
    }, params: const ['url string', 'enabled bool']);
    registry.method('Video.Source.SetExploreEnabled', (args) async {
      sources.setExploreEnabled(asText(arg(args, 0)), asBool(arg(args, 1)));
      return null;
    }, params: const ['url string', 'enabled bool']);
    registry.method(
      'Video.Source.Validate',
      (args) async => sources.validate(asText(arg(args, 0))).toJson(),
      params: const ['raw string'],
      doc: '静态校验，不联网',
    );
    registry.method(
      'Video.Source.ImportJson',
      (args) async => sources.importBase64(asText(arg(args, 0))).toJson(),
      params: const ['dataBase64 string'],
      doc: '导入 base64 的视频源 JSON 数组或对象',
    );
    registry.method(
      'Video.Source.ImportFromUrl',
      (args) async => (await sources.importFromUrl(
        asText(arg(args, 0)),
        overwrite: asBool(arg(args, 1)),
      ))
          .toJson(),
      params: const ['url string', 'overwrite bool'],
      doc: '从 URL 拉取视频源文本并导入（与书源 Source.ImportFromURL 同口径）',
    );
    registry.method(
      'Video.Source.ImportFiles',
      (args) async => sources
          .importManyBase64(
            asTextList(arg(args, 0)),
            overwrite: asBool(arg(args, 1)),
            labels: asTextList(arg(args, 2)),
          )
          .toJson(),
      params: const [
        'dataBase64List string[]',
        'overwrite bool',
        'labels string[]',
      ],
      doc: '多文件导入（一次事务；labels 与数据同序）',
    );
    registry.method(
      'Video.Source.GetVariable',
      (args) async => sources.getVariable(asText(arg(args, 0))),
      params: const ['url string'],
    );
    registry.method('Video.Source.SetVariable', (args) async {
      sources.setVariable(asText(arg(args, 0)), asText(arg(args, 1)));
      return null;
    }, params: const ['url string', 'variable string']);
    registry.method(
      'Video.Source.Export',
      (args) async => sources.export(asText(arg(args, 0))),
      params: const ['urls string'],
      doc: '导出 base64 的视频源 JSON 数组；空串=全部',
    );

    registry.method(
      'Video.ListExploreSources',
      (args) async => [
        for (final v in fetch.listExploreSources()) v.toJson(),
      ],
      doc: '启用 + 开启发现 + 有 exploreUrl',
    );
    registry.method(
      'Video.ExploreKinds',
      (args) async => [
        for (final v in await fetch.exploreKinds(asText(arg(args, 0))))
          v.toJson(),
      ],
      params: const ['sourceUrl string'],
      doc: '发现分类；url 空为分组标题',
    );
    registry.method('Video.ClearExploreCache', (args) async {
      fetch.clearExploreCache(asText(arg(args, 0)));
      return null;
    }, params: const ['sourceUrl string']);
    registry.method(
      'Video.Explore',
      (args) async => [
        for (final v in await fetch.explore(
          asText(arg(args, 0)),
          asText(arg(args, 1)),
          asInt(arg(args, 2)),
        ))
          v.toJson(),
      ],
      params: const ['sourceUrl string', 'url string', 'page int'],
    );
    registry.method(
      'Video.Search',
      (args) async => [
        for (final v in await fetch.search(
          asText(arg(args, 0)),
          asText(arg(args, 1)),
          asInt(arg(args, 2)),
        ))
          v.toJson(),
      ],
      params: const ['sourceUrl string', 'keyword string', 'page int'],
    );
    registry.method(
      'Video.SearchAll',
      (args) async => [
        for (final v in await fetch.searchAll(
          asText(arg(args, 0)),
          asInt(arg(args, 1)),
          asText(arg(args, 2)),
        ))
          v.toJson(),
      ],
      params: const ['keyword string', 'page int', 'scope string'],
      doc: 'scope 空=全部，或分组名，或逗号分隔源地址',
    );
    registry.method(
      'Video.Detail',
      (args) async => (await fetch.detail(
        asText(arg(args, 0)),
        asText(arg(args, 1)),
        refresh: asBool(arg(args, 2)),
      )).toJson(),
      params: const ['sourceUrl string', 'workUrl string', 'refresh bool'],
    );
    registry.method(
      'Video.Play',
      (args) async => (await play.play(
        asText(arg(args, 0)),
        asText(arg(args, 1)),
        asText(arg(args, 2)),
        asText(arg(args, 3)),
      )).toJson(),
      params: const [
        'sourceUrl string',
        'workUrl string',
        'epUrl string',
        'optsJson string?',
      ],
      doc: '重新取流并建回环会话，返回 entryUrl 与剥离后的候选流',
    );
    registry.method('Video.Session.Close', (args) async {
      play.closeSession(asText(arg(args, 0)));
      return null;
    }, params: const ['sessionId string']);
    registry.method(
      'Video.Session.Stats',
      (args) async => play.stats(asText(arg(args, 0))).toJson(),
      params: const ['sessionId string'],
    );
    registry.method('Video.Cache.Clear', (args) async {
      play.clearCache();
      return null;
    }, doc: '清空视频分片 LRU 缓存');

    // ---- 登录域（v1 登录契约，见 docs/视频源字段表.md §六）----
    registry.method(
      'Video.Login.Profile',
      (args) async => login.profile(asText(arg(args, 0))).toJson(),
      params: const ['sourceUrl string'],
      doc: '登录面板信息；kind ∈ js/request/page/header',
    );
    registry.method(
      'Video.Login.Login',
      (args) async => (await login.login(
        asText(arg(args, 0)),
        asStringMap(arg(args, 1)),
      ))
          .toJson(),
      params: const ['sourceUrl string', 'form map<string,string>'],
      doc: '按 loginUrl 形态分派：js 脚本 / URL 规则请求 / 网页登录（返回 openUrl）',
    );
    registry.method(
      'Video.Login.LoginHeaders',
      (args) async => login.loginHeaders(asText(arg(args, 0))),
      params: const ['sourceUrl string'],
      doc: '加载内置浏览器登录页应带的请求头（源 header + 粘贴头，已剔除 Cookie/UA）',
    );
    registry.method(
      'Video.Login.ImportWebCookies',
      (args) async => (await login.importWebCookies(
        asText(arg(args, 0)),
        asText(arg(args, 1)),
        asText(arg(args, 2)),
        jarJson: asText(arg(args, 3)),
      ))
          .toJson(),
      params: const [
        'sourceUrl string',
        'cookie string',
        'userAgent string',
        'cookiesJSON string?（结构化 cookie 数组）',
      ],
      doc: '内置浏览器登录完成后回导 cookie 与 UA：整体替换本站 cookie、UA 同落、'
          '清粘贴头里的 Cookie 行',
    );
    registry.method(
      'Video.Login.ImportWebTokens',
      (args) async => (await login.importWebTokens(
        asText(arg(args, 0)),
        asStringMap(arg(args, 1)),
      ))
          .toJson(),
      params: const ['sourceUrl string', 'tokens map/JSON'],
      doc: '导入 localStorage 凭证到 v_<videoSourceUrl>_<key>，供 @js: 用 java.get 读取',
    );
    registry.method(
      'Video.Login.SaveHeader',
      (args) async => (await login.saveHeader(
        asText(arg(args, 0)),
        asText(arg(args, 1)),
      ))
          .toJson(),
      params: const ['sourceUrl string', 'header string'],
      doc: '保存手动粘贴的请求头（提取 Cookie 行导入 CookieStore）；空串=清除',
    );
    registry.method(
      'Video.Login.Clear',
      (args) async {
        await login.clear(asText(arg(args, 0)), asBool(arg(args, 1)));
        return null;
      },
      params: const ['sourceUrl string', 'withForm bool'],
      doc: 'withForm=true 连粘贴的请求头一起删；false 只清 cookie 与回执',
    );
    registry.method(
      'Video.Login.Check',
      (args) async => (await login.check(
        asText(arg(args, 0)),
        asText(arg(args, 1)),
      ))
          .toJson(),
      params: const ['sourceUrl string', 'probeUrl string'],
      doc: 'needLogin 判定；probeUrl 空时用视频源地址',
    );

    // ---- 调试域 ----
    registry.method(
      'Video.Debug.Run',
      (args) async {
        final options = asMap(arg(args, 2));
        return (await debug.run(
          asText(arg(args, 0)),
          asText(arg(args, 1)),
          fullBody: asBool(options['fullBody']),
        ))
            .toJson();
      },
      params: const ['sourceUrl string', 'key string', 'options Map?'],
      doc: '按调试入口真跑链路（列表→详情含选集→首集取流），返回日志 entries、'
          '每步原始请求/响应 steps、每步实际输出 outputs 与最后一步 result；'
          'options.fullBody=true 时不截断响应原文',
    );

    // ---- 观看历史（V3 页面消费）----
    registry.method(
      'Video.History.List',
      (args) async => [
        for (final e in store.daos.videoHistory.list(asInt(arg(args, 0))))
          VideoHistoryView.of(e).toJson(),
      ],
      params: const ['limit int'],
      doc: 'limit=0 默认 100',
    );
    registry.method('Video.History.Save', (args) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      store.daos.videoHistory.upsert(VideoHistoryEntry(
        sourceUrl: asText(arg(args, 0)),
        workId: asText(arg(args, 1)),
        epId: asText(arg(args, 2)),
        epTitle: asText(arg(args, 3)),
        title: asText(arg(args, 4)),
        cover: asText(arg(args, 5)),
        positionSec: asInt(arg(args, 6)),
        durationSec: asInt(arg(args, 7)),
        updatedAt: now,
      ));
      return null;
    }, params: const [
      'sourceUrl string',
      'workUrl string',
      'epId string',
      'epTitle string',
      'title string',
      'cover string',
      'positionSec int',
      'durationSec int',
    ]);
    registry.method('Video.History.Delete', (args) async {
      store.daos.videoHistory.delete(asText(arg(args, 0)), asText(arg(args, 1)));
      return null;
    }, params: const ['sourceUrl string', 'workUrl string']);
    registry.method('Video.History.Clear', (args) async {
      store.daos.videoHistory.clear();
      return null;
    });
  }

  @override
  void onReady(LegadoContext ctx) {
    _fetch?.restoreCookies().catchError((Object _) {});
  }

  @override
  Future<void> close() async {
    final fetch = _fetch;
    final play = _play;
    _fetch = null;
    _play = null;
    final sources = _sources;
    _sources = null;
    _login = null;
    _debug = null;
    if (identical(instance, this)) instance = null;
    if (play != null) await play.close();
    if (fetch != null) {
      await fetch.saveCookies();
      fetch.close();
    }
    sources?.close();
  }
}
