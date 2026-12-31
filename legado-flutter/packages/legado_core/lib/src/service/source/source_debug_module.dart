import '../../kernel/module.dart';
import '../../kernel/registry.dart';
import '../service_args.dart';
import 'source_debug_service.dart';
import 'source_fetch_module.dart';

/// 书源调试模块：1 个 `SourceDebug.Run` 方法。
///
/// 单独成模块而不是塞进 [SourceFetchModule]：调试要复用抓取链路的
/// **同一个** service 实例（`SourceFetchModule.instance.service`），
/// 另起一份会让「调试看到的行为」与「真实抓取」不是同一套。
class SourceDebugModule extends CoreModule {
  static SourceDebugModule? instance;
  SourceDebugService? _service;

  /// 调试服务实例（`SourceAdmin.DebugRun` 书源分支复用它）。
  SourceDebugService get service {
    final service = _service;
    if (service == null) throw StateError('sourcedebug 模块尚未 register');
    return service;
  }

  @override
  String get name => 'sourcedebug';

  @override
  List<String> get dependsOn => const ['sourcefetch'];

  @override
  void register(Registry registry, LegadoContext ctx) {
    final fetchModule = SourceFetchModule.instance;
    if (fetchModule == null) throw StateError('书源调试依赖 sourcefetch');
    final service = SourceDebugService(fetch: fetchModule.service);
    _service = service;
    instance = this;

    registry.method(
      'SourceDebug.Run',
      (args) async {
        final options = asMap(arg(args, 2));
        return (await service.run(
          asInt(arg(args, 0)),
          asText(arg(args, 1)),
          fullBody: asBool(options['fullBody']),
        ))
            .toJson();
      },
      params: const ['sourceID int', 'key string', 'options Map?'],
      doc: '按调试入口真跑一条链路（详情/发现/目录/正文/搜索），'
          '返回日志 entries、每步原始请求/响应 steps 与每步实际输出 outputs；'
          'options.fullBody=true 时不截断响应原文；key 语义对齐原版 Debug.startDebug',
    );
  }
}
