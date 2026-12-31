/// legado 纯 Dart 内核的公开面。
///
/// 只导出宿主真正需要的东西：内核单例、错误、模块契约、方法表。
/// 领域模型与规则引擎内部实现不外露 —— 一旦外露，UI 就会绕过服务层直接拼规则，
/// 到时候「同一份逻辑两种行为」几乎必然发生。
library;

export 'src/core.dart';
export 'src/js/js_engine.dart';
export 'src/kernel/envelope.dart';
export 'src/kernel/errors.dart';
export 'src/kernel/module.dart';
export 'src/kernel/registry.dart' show MethodDef, MethodHandler, Registry;
// 反爬验证：宿主（App）要注册「内置浏览器」处理器，必须拿得到这几个类型。
// 只导出注册表与三条数据结构，CookieStore / HTTP 客户端仍然不外露。
export 'src/net/cloudflare.dart'
    show
        BrowserVerificationRequest,
        BrowserVerificationResult,
        BrowserVerificationHandler,
        CaptchaHandler,
        HostVerification,
        browserSafeHeaders;
// 后台 WebView 与统一浏览器传输层：宿主注册后，书源 `{"webView":true}` 规则
// 与已验证域名走同一 Chromium/WebView2 网络栈，解决凭证跨传输层失效。
export 'src/net/backstage.dart'
    show
        BackstageHttpResponse,
        BackstagePageHandler,
        BackstageRequest,
        BackstageResult,
        BackstageTransportHandler,
        BackstageTransportRequest,
        HostBackstage;
// 图片二次处理：书源 `imageDecode` 的契约（字节解密 / 像素变换声明）。
// 带数等参数一律来自书源，内核不按地址猜任何图床的私有算法。
export 'src/service/cache/image_decode.dart'
    show
        ImageBytesDecode,
        ImageDecodeContracts,
        ImageDecodeOutcome,
        ImageDecodePlan,
        ImageTransform;
// 图片地址 + 请求头解析：App 的封面/阅读器与内核缓存共用同一份实现，
// 确保「在线能看、缓存下来 403」不会因两端规则漂移而出现。
export 'src/util/image_url.dart'
    show ParsedImageUrl, imageDefaultUserAgent, normalizeImageUrl, parseImageUrl;
// 正文 `<img>` 扫描：书源可写 `src="URL,{"headers":{…}}"`（原版 imgPattern
// 语义），App 的正文压平与内核抓取必须用同一套取 src 逻辑。
export 'src/util/html_img.dart' show ImgTagHit, rewriteImgTags, scanImgTags;
// 繁简互转：书源/视频源脚本的 `java.t2s` / `java.s2t` 与通用文本转换
// 共用同一份内置字表（quick-transfer 数据；首次使用惰性解压）。
export 'src/text/chinese_converter.dart' show ChineseConverter, t2s, s2t;
// MCP 宿主桥：朗读引擎在 App 侧，内核定义契约、宿主注册实现。
export 'src/mcp/mcp_host.dart' show McpHostRegistry, McpReadAloudBridge;
export 'src/mcp/mcp_server.dart' show McpServerStatus;
// 网络代理：App 必须注入 Android 的系统代理检测（纯 Dart 拿不到系统设置），
// 并在启动时探测一次；设置页还要读状态快照。
export 'src/net/proxy.dart'
    show ProxyConfig, ProxyEndpoint, ProxyMode, ProxyRegistry, parseProxyEndpoint;
export 'src/net/system_proxy.dart' show SystemProxyDetector, SystemProxyResolver;
// 视频源 DTO：宿主解析 Video.* RPC 结果时共用同一份字段定义。
export 'src/domain/video.dart'
    show
        VideoDetailView,
        VideoEpisodeView,
        VideoExploreKindView,
        VideoHistoryView,
        VideoPlayResult,
        VideoSessionStats,
        VideoSourceView,
        VideoStreamView,
        VideoWorkView;
export 'src/service/video/video_module.dart' show VideoModule;
export 'src/service/video/video_play_service.dart' show VideoPlayService;
