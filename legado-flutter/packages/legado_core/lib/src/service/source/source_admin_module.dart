import '../../kernel/module.dart';
import '../../kernel/registry.dart';
import '../../store/store.dart';
import '../login/login_module.dart';
import '../service_args.dart';
import '../video/video_module.dart';
import 'source_admin_service.dart';
import 'source_debug_module.dart';
import 'source_login_port.dart';
import 'source_module.dart';

/// 源管理面统一入口：`SourceAdmin.*`。
///
/// 以 `kind`（`book` / `video`）+ `sourceUrl` 寻址两类源；书源原有
/// `Source.*`（int id）与视频源原有 `Video.*`（url）方法全部保留，本模块只
/// 补「两类源都需要的公共能力」（分组/批量/排序/订阅/变量/统一导入/调试/登录）。
class SourceAdminModule extends CoreModule {
  SourceAdminService? _service;

  static SourceAdminModule? instance;

  @override
  String get name => 'sourceadmin';

  @override
  List<String> get dependsOn =>
      const ['store', 'source', 'video', 'login', 'sourcedebug'];

  SourceAdminService get service {
    final service = _service;
    if (service == null) throw StateError('sourceadmin 模块尚未 register');
    return service;
  }

  @override
  void register(Registry registry, LegadoContext ctx) {
    final store = StoreModule.instance;
    final source = SourceModule.instance;
    final video = VideoModule.instance;
    final login = LoginModule.instance;
    final debug = SourceDebugModule.instance;
    if (store == null ||
        source == null ||
        video == null ||
        login == null ||
        debug == null) {
      throw StateError('sourceadmin 依赖 store/source/video/login/sourcedebug');
    }
    final service = SourceAdminService(
      daos: store.daos,
      book: source.service,
      video: video.sourceService,
      bookDebug: debug.service,
      videoDebug: video.debugService,
      login: SourceLoginPort(
        daos: store.daos,
        book: login.service,
        video: video.loginService,
      ),
    );
    _service = service;
    instance = this;

    // ---- 统一导入 ----
    registry.method(
      'SourceAdmin.ImportText',
      (args) async => service.importText(
        asText(arg(args, 0)),
        asText(arg(args, 1)),
        asBool(arg(args, 2)),
      ),
      params: const ['kind string', 'text string', 'overwrite bool'],
      doc: '统一导入文本：kind=book|video；返回 {imported,updated,skipped,failed,failures[],sources[]}',
    );
    registry.method(
      'SourceAdmin.ImportFiles',
      (args) async => service.importFiles(
        asText(arg(args, 0)),
        asTextList(arg(args, 1)),
        asBool(arg(args, 2)),
        asTextList(arg(args, 3)),
      ),
      params: const [
        'kind string',
        'dataBase64List string[]',
        'overwrite bool',
        'labels string[]',
      ],
      doc: '统一多文件导入（一次事务）',
    );
    registry.method(
      'SourceAdmin.ImportFromUrl',
      (args) async => service.importFromUrl(
        asText(arg(args, 0)),
        asText(arg(args, 1)),
        asBool(arg(args, 2)),
      ),
      params: const ['kind string', 'url string', 'overwrite bool'],
      doc: '统一从 URL 拉取导入（复用共享 NetClient）',
    );

    // ---- 分组 ----
    registry.method(
      'SourceAdmin.ListGroups',
      (args) async => [
        for (final g in service.listGroups(asText(arg(args, 0)))) g.toJson(),
      ],
      params: const ['kind string'],
    );
    registry.method(
      'SourceAdmin.RenameGroup',
      (args) async => service.renameGroup(
        asText(arg(args, 0)),
        asText(arg(args, 1)),
        asText(arg(args, 2)),
      ),
      params: const ['kind string', 'oldName string', 'newName string'],
    );
    registry.method(
      'SourceAdmin.DeleteGroup',
      (args) async => service.deleteGroup(
        asText(arg(args, 0)),
        asText(arg(args, 1)),
      ),
      params: const ['kind string', 'name string'],
    );
    registry.method(
      'SourceAdmin.AddGroupToNoGroup',
      (args) async => service.addGroupToNoGroup(
        asText(arg(args, 0)),
        asText(arg(args, 1)),
      ),
      params: const ['kind string', 'group string'],
    );
    registry.method('SourceAdmin.AddToGroup', (args) async {
      service.addToGroup(
        asText(arg(args, 0)),
        asTextList(arg(args, 1)),
        asText(arg(args, 2)),
      );
      return null;
    }, params: const ['kind string', 'refs string[]', 'group string']);
    registry.method('SourceAdmin.RemoveFromGroup', (args) async {
      service.removeFromGroup(
        asText(arg(args, 0)),
        asTextList(arg(args, 1)),
        asText(arg(args, 2)),
      );
      return null;
    }, params: const ['kind string', 'refs string[]', 'group string']);

    // ---- 批量与排序 ----
    registry.method('SourceAdmin.SetEnabledBatch', (args) async {
      service.setEnabledBatch(
        asText(arg(args, 0)),
        asTextList(arg(args, 1)),
        asBool(arg(args, 2)),
      );
      return null;
    }, params: const ['kind string', 'refs string[]', 'enabled bool']);
    registry.method('SourceAdmin.SetExploreEnabledBatch', (args) async {
      service.setExploreEnabledBatch(
        asText(arg(args, 0)),
        asTextList(arg(args, 1)),
        asBool(arg(args, 2)),
      );
      return null;
    }, params: const ['kind string', 'refs string[]', 'enabled bool']);
    registry.method('SourceAdmin.DeleteBatch', (args) async {
      service.deleteBatch(
        asText(arg(args, 0)),
        asTextList(arg(args, 1)),
      );
      return null;
    }, params: const ['kind string', 'refs string[]']);
    registry.method('SourceAdmin.MoveTop', (args) async {
      service.moveTop(asText(arg(args, 0)), asTextList(arg(args, 1)));
      return null;
    }, params: const ['kind string', 'refs string[]']);
    registry.method('SourceAdmin.MoveBottom', (args) async {
      service.moveBottom(asText(arg(args, 0)), asTextList(arg(args, 1)));
      return null;
    }, params: const ['kind string', 'refs string[]']);
    registry.method('SourceAdmin.Reorder', (args) async {
      service.reorder(asText(arg(args, 0)), asTextList(arg(args, 1)));
      return null;
    }, params: const ['kind string', 'refs string[]']);

    // ---- 变量 ----
    registry.method(
      'SourceAdmin.GetVariable',
      (args) async => service.getVariable(
        asText(arg(args, 0)),
        asText(arg(args, 1)),
      ),
      params: const ['kind string', 'ref string'],
    );
    registry.method('SourceAdmin.SetVariable', (args) async {
      service.setVariable(
        asText(arg(args, 0)),
        asText(arg(args, 1)),
        asText(arg(args, 2)),
      );
      return null;
    }, params: const ['kind string', 'ref string', 'variable string']);

    // ---- 订阅（ruleSubs.type 分 kind）----
    registry.method(
      'SourceAdmin.ListSubscriptions',
      (args) async => service.listSubscriptions(asText(arg(args, 0))),
      params: const ['kind string'],
    );
    registry.method(
      'SourceAdmin.SaveSubscription',
      (args) async => service.saveSubscription(
        asText(arg(args, 0)),
        asInt(arg(args, 1)),
        asText(arg(args, 2)),
        asText(arg(args, 3)),
        asBool(arg(args, 4)),
        asInt(arg(args, 5)),
      ),
      params: const [
        'kind string',
        'id int',
        'name string',
        'url string',
        'enabled bool',
        'order int',
      ],
    );
    registry.method('SourceAdmin.DeleteSubscription', (args) async {
      service.deleteSubscription(
        asText(arg(args, 0)),
        asInt(arg(args, 1)),
      );
      return null;
    }, params: const ['kind string', 'id int']);
    registry.method(
      'SourceAdmin.SyncSubscription',
      (args) async => service.syncSubscription(
        asText(arg(args, 0)),
        asInt(arg(args, 1)),
      ),
      params: const ['kind string', 'id int'],
    );
    registry.method(
      'SourceAdmin.SyncAllSubscriptions',
      (args) async =>
          service.syncAllSubscriptions(asText(arg(args, 0))),
      params: const ['kind string'],
    );

    // ---- 调试 ----
    registry.method(
      'SourceAdmin.DebugRun',
      (args) async => service.debugRun(
        asText(arg(args, 0)),
        asText(arg(args, 1)),
        asText(arg(args, 2)),
      ),
      params: const ['kind string', 'ref string', 'key string'],
      doc: '统一调试入口：返回 entries / captures / result，按 kind 分派书源或视频源',
    );

    // ---- 登录（SourceLoginPort）----
    registry.method(
      'SourceAdmin.LoginProfile',
      (args) async => service
          .loginProfile(asText(arg(args, 0)), asText(arg(args, 1)))
          .toJson(),
      params: const ['kind string', 'ref string'],
    );
    registry.method(
      'SourceAdmin.Login',
      (args) async => (await service.login(
        asText(arg(args, 0)),
        asText(arg(args, 1)),
        asStringMap(arg(args, 2)),
      ))
          .toJson(),
      params: const ['kind string', 'ref string', 'form map<string,string>'],
    );
    registry.method(
      'SourceAdmin.LoginRunAction',
      (args) async => (await service.loginRunAction(
        asText(arg(args, 0)),
        asText(arg(args, 1)),
        asText(arg(args, 2)),
        asStringMap(arg(args, 3)),
      ))
          .toJson(),
      params: const [
        'kind string',
        'ref string',
        'action string',
        'form map<string,string>',
      ],
      doc: 'loginUi 按钮脚本（仅书源支持）',
    );
    registry.method(
      'SourceAdmin.LoginSaveHeader',
      (args) async => (await service.loginSaveHeader(
        asText(arg(args, 0)),
        asText(arg(args, 1)),
        asText(arg(args, 2)),
      ))
          .toJson(),
      params: const ['kind string', 'ref string', 'header string'],
    );
    registry.method(
      'SourceAdmin.LoginImportWebCookies',
      (args) async => (await service.loginImportWebCookies(
        asText(arg(args, 0)),
        asText(arg(args, 1)),
        asText(arg(args, 2)),
        asText(arg(args, 3)),
        jarJson: asText(arg(args, 4)),
      ))
          .toJson(),
      params: const [
        'kind string',
        'ref string',
        'cookie string',
        'userAgent string',
        'jarJson string',
      ],
    );
    registry.method(
      'SourceAdmin.LoginImportWebTokens',
      (args) async => (await service.loginImportWebTokens(
        asText(arg(args, 0)),
        asText(arg(args, 1)),
        asStringMap(arg(args, 2)),
      ))
          .toJson(),
      params: const ['kind string', 'ref string', 'tokens map<string,string>'],
    );
    registry.method('SourceAdmin.LoginClear', (args) async {
      await service.loginClear(
        asText(arg(args, 0)),
        asText(arg(args, 1)),
        asBool(arg(args, 2)),
      );
      return null;
    }, params: const ['kind string', 'ref string', 'withForm bool']);
    registry.method(
      'SourceAdmin.LoginCheck',
      (args) async => (await service.loginCheck(
        asText(arg(args, 0)),
        asText(arg(args, 1)),
        asText(arg(args, 2)),
      ))
          .toJson(),
      params: const ['kind string', 'ref string', 'probeUrl string'],
    );
    registry.method(
      'SourceAdmin.LoginHeaders',
      (args) async => service.loginHeaders(
        asText(arg(args, 0)),
        asText(arg(args, 1)),
      ),
      params: const ['kind string', 'ref string'],
    );
  }
}
