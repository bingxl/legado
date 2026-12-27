import '../kernel/registry.dart';
import 'mcp_host.dart';

/// 一个 MCP 工具定义。
///
/// 与内核 [MethodDef] 的区别：MCP 工具用命名参数（JSON Schema），
/// 内核 RPC 用位置参数；[McpTool] 负责把命名参数按契约顺序摊平，
/// 因此「工具 → 内核方法」的映射始终只有一张表，不散落在协议层。
class McpTool {
  const McpTool({
    required this.name,
    required this.description,
    required this.inputSchema,
    required this.handler,
  });

  final String name;
  final String description;
  final Map<String, Object?> inputSchema;
  final Future<Object?> Function(Map<String, Object?> arguments) handler;

  Map<String, Object?> describe() => <String, Object?>{
        'name': name,
        'description': description,
        'inputSchema': inputSchema,
      };
}

/// 构建 MCP 工具集。
///
/// 覆盖书源编辑/调试/读取/删除、书籍漫画与缓存读写、朗读控制、设置调整，
/// 以及书架/书签/记录/替换规则/RSS/WebDAV/导出；最后的 `core_call` 是逃生舱，
/// 可直接调用内核注册的任意方法（含尚未单列工具的方法）。
List<McpTool> buildMcpTools({
  required Registry registry,
  McpHostRegistry? host,
}) {
  final hostRegistry = host ?? McpHostRegistry.instance;
  final tools = <McpTool>[];

  McpTool kernelTool(
    String name,
    String description,
    String method,
    List<String> positional, {
    List<String> required = const [],
    Map<String, Object?> properties = const {},
  }) {
    return McpTool(
      name: name,
      description: description,
      inputSchema: _schema(properties, required),
      handler: (args) => registry.invoke(
        method,
        [for (final key in positional) args[key]],
      ),
    );
  }

  // ---------------------------------------------------------------- 书源
  tools
    ..add(kernelTool(
      'source_list',
      '列出书源摘要（不含 raw 全文）；按分组名过滤，留空为全部。',
      'Source.List',
      ['group'],
      properties: {
        'group': {'type': 'string', 'description': '分组名，留空为全部'},
      },
    ))
    ..add(kernelTool(
      'source_get',
      '读取单个书源完整信息（含 raw 规则全文、登录态、变量）。',
      'Source.Get',
      ['id'],
      required: ['id'],
      properties: _idProp('书源 ID'),
    ))
    ..add(kernelTool(
      'source_save',
      '新增或编辑书源。id=0 新增；raw 为书源 JSON 全文；8 个字段按顺序落库。',
      'Source.Save',
      ['id', 'name', 'group', 'url', 'comment', 'raw', 'enabled', 'order'],
      required: ['name', 'url', 'raw'],
      properties: {
        'id': {'type': 'integer', 'description': '书源 ID，0 表示新增'},
        'name': {'type': 'string', 'description': '书源名称'},
        'group': {'type': 'string', 'description': '分组'},
        'url': {'type': 'string', 'description': '书源地址（bookSourceUrl）'},
        'comment': {'type': 'string', 'description': '备注'},
        'raw': {'type': 'string', 'description': '完整书源 JSON 文本'},
        'enabled': {'type': 'boolean', 'description': '是否启用'},
        'order': {'type': 'integer', 'description': '排序号'},
      },
    ))
    ..add(kernelTool(
      'source_delete',
      '删除单个书源。',
      'Source.Delete',
      ['id'],
      required: ['id'],
      properties: _idProp('书源 ID'),
    ))
    ..add(kernelTool(
      'source_delete_batch',
      '批量删除书源。',
      'Source.DeleteBatch',
      ['ids'],
      required: ['ids'],
      properties: _idsProp('书源 ID 列表'),
    ))
    ..add(kernelTool(
      'source_set_enabled',
      '启用或停用单个书源。',
      'Source.SetEnabled',
      ['id', 'enabled'],
      required: ['id', 'enabled'],
      properties: {
        ..._idProp('书源 ID'),
        'enabled': {'type': 'boolean', 'description': '是否启用'},
      },
    ))
    ..add(kernelTool(
      'source_groups',
      '列出书源分组。',
      'Source.ListGroups',
      const [],
    ))
    ..add(kernelTool(
      'source_validate',
      '结构校验书源规则，不联网。',
      'Source.Validate',
      ['ids', 'items'],
      properties: {
        'ids': {'type': 'array', 'items': {'type': 'integer'}},
        'items': {'type': 'object', 'description': '待校验规则项'},
      },
    ))
    ..add(kernelTool(
      'source_debug_run',
      '按调试入口真跑一条书源链路（详情/发现/目录/正文/搜索），返回各步日志与原始响应。',
      'SourceDebug.Run',
      ['source_id', 'key'],
      required: ['source_id', 'key'],
      properties: {
        'source_id': {'type': 'integer', 'description': '书源 ID'},
        'key': {'type': 'string', 'description': '调试入口 key（见 SourceDebug.Run 契约）'},
      },
    ))
    ..add(kernelTool(
      'source_search',
      '用指定书源搜索书籍。',
      'Source.Search',
      ['source_id', 'keyword', 'page'],
      required: ['source_id', 'keyword'],
      properties: {
        'source_id': {'type': 'integer'},
        'keyword': {'type': 'string'},
        'page': {'type': 'integer', 'description': '页码，从 0 或 1 起按书源规则'},
      },
    ))
    ..add(kernelTool(
      'source_explore_kinds',
      '解析书源的发现分类；url 为空的分类是分组标题，不可点。',
      'Source.ExploreKinds',
      ['source_id'],
      required: ['source_id'],
      properties: _idProp('书源 ID', 'source_id'),
    ))
    ..add(kernelTool(
      'source_explore',
      '请求书源发现页列表。',
      'Source.Explore',
      ['source_id', 'url', 'page'],
      required: ['source_id'],
      properties: {
        'source_id': {'type': 'integer'},
        'url': {'type': 'string'},
        'page': {'type': 'integer'},
      },
    ))
    ..add(kernelTool(
      'source_login_profile',
      '查询书源登录面板信息（登录方式、表单、登录态）。',
      'SourceLogin.Profile',
      ['source_id'],
      required: ['source_id'],
      properties: _idProp('书源 ID', 'source_id'),
    ))
    ..add(kernelTool(
      'source_import',
      '导入书源（base64 编码的 Legado JSON 数组）。',
      'Source.Import',
      ['data_base64', 'overwrite'],
      required: ['data_base64'],
      properties: {
        'data_base64': {'type': 'string', 'description': 'base64 编码的 JSON 文本'},
        'overwrite': {'type': 'boolean'},
      },
    ))
    ..add(kernelTool(
      'source_export',
      '导出书源为 base64 编码的 Legado JSON 数组；ids 空为全部。',
      'Source.Export',
      ['ids'],
      properties: _idsProp('书源 ID 列表'),
    ));

  // ---------------------------------------------------------------- 书架 / 阅读
  tools
    ..add(kernelTool(
      'shelf_list_books',
      '列出在架书籍摘要。group_id=0 为全部，sort=-1 保持默认。',
      'Shelf.ListBooks',
      ['group_id', 'sort'],
      properties: {
        'group_id': {'type': 'integer'},
        'sort': {'type': 'integer'},
      },
    ))
    ..add(kernelTool(
      'shelf_get_book',
      '读取书籍详情（含作者、简介、封面、书源信息）。',
      'Shelf.GetBook',
      ['id'],
      required: ['id'],
      properties: _idProp('书籍 ID'),
    ))
    ..add(kernelTool(
      'shelf_save_book',
      '编辑书名/作者/封面/简介/分组；group_id<0 表示不改分组。',
      'Shelf.SaveBook',
      ['book_id', 'name', 'author', 'cover_url', 'intro', 'group_id'],
      required: ['book_id'],
      properties: {
        'book_id': {'type': 'integer'},
        'name': {'type': 'string'},
        'author': {'type': 'string'},
        'cover_url': {'type': 'string'},
        'intro': {'type': 'string'},
        'group_id': {'type': 'integer'},
      },
    ))
    ..add(kernelTool(
      'shelf_delete_book',
      '从书架删除书籍，并清理章节/进度/缓存/磁盘图片。',
      'Shelf.DeleteBook',
      ['id'],
      required: ['id'],
      properties: _idProp('书籍 ID'),
    ))
    ..add(kernelTool(
      'shelf_list_groups',
      '列出用户自建书架分组。',
      'Shelf.ListGroups',
      const [],
    ))
    ..add(kernelTool(
      'reader_get_chapters',
      '读取书籍目录；isVolume=true 的条目是卷标题，不可点。',
      'Reader.GetChapters',
      ['book_id'],
      required: ['book_id'],
      properties: _idProp('书籍 ID', 'book_id'),
    ))
    ..add(kernelTool(
      'reader_get_content',
      '读取章节正文（含图片地址与上下章序号）；网络书优先离线缓存，refresh=true 强制联网。',
      'Reader.GetContent',
      ['book_id', 'index', 'refresh'],
      required: ['book_id', 'index'],
      properties: {
        'book_id': {'type': 'integer'},
        'index': {'type': 'integer', 'description': '章节序号（0 起）'},
        'refresh': {'type': 'boolean'},
      },
    ))
    ..add(kernelTool(
      'reader_get_progress',
      '读取阅读进度；无记录时 chapterIndex=-1。',
      'Reader.GetProgress',
      ['book_id'],
      required: ['book_id'],
      properties: _idProp('书籍 ID', 'book_id'),
    ))
    ..add(kernelTool(
      'reader_save_progress',
      '保存阅读进度；scrollPercent 口径 0~100。',
      'Reader.SaveProgress',
      ['book_id', 'chapter_index', 'chapter_title', 'chapter_pos', 'scroll_percent'],
      required: ['book_id', 'chapter_index'],
      properties: {
        'book_id': {'type': 'integer'},
        'chapter_index': {'type': 'integer'},
        'chapter_title': {'type': 'string'},
        'chapter_pos': {'type': 'integer'},
        'scroll_percent': {'type': 'number'},
      },
    ))
    ..add(kernelTool(
      'reader_get_local_page',
      '读取本地漫画指定页（解压到缓存目录并返回 path/mime/pageCount）。',
      'Reader.GetLocalPage',
      ['book_id', 'index'],
      required: ['book_id', 'index'],
      properties: {
        'book_id': {'type': 'integer'},
        'index': {'type': 'integer'},
      },
    ));

  // ---------------------------------------------------------------- 缓存 / 下载
  tools
    ..add(kernelTool(
      'cache_books',
      '列出有离线缓存的书籍，按最近缓存时间倒序。',
      'Cache.Books',
      const [],
    ))
    ..add(kernelTool(
      'cache_chapters',
      '列出某本书已缓存的章节。',
      'Cache.Chapters',
      ['book_id'],
      required: ['book_id'],
      properties: _idProp('书籍 ID', 'book_id'),
    ))
    ..add(kernelTool(
      'cache_stats',
      '缓存总览：书籍数、章节数、占用字节数、运行中任务数。',
      'Cache.Stats',
      const [],
    ))
    ..add(kernelTool(
      'cache_progress',
      '通知栏下载总览：active/onDownload/waiting/failed/success/done/total/text。',
      'Cache.Progress',
      const [],
    ))
    ..add(kernelTool(
      'cache_status',
      '查询某本书的缓存任务状态。',
      'Cache.Status',
      ['book_id'],
      required: ['book_id'],
      properties: _idProp('书籍 ID', 'book_id'),
    ))
    ..add(kernelTool(
      'cache_start',
      '启动离线缓存；scope ∈ all/remaining/missing/chapters，立即回执、后台执行。'
          'refresh 省略时按「下载时先读缓存」设置。',
      'Cache.Start',
      ['book_id', 'scope', 'indexes', 'refresh'],
      required: ['book_id', 'scope'],
      properties: {
        'book_id': {'type': 'integer'},
        'scope': {'type': 'string', 'enum': ['all', 'remaining', 'missing', 'chapters']},
        'indexes': {'type': 'array', 'items': {'type': 'integer'}},
        'refresh': {'type': 'boolean'},
      },
    ))
    ..add(kernelTool(
      'cache_cancel',
      '取消某本书的缓存任务（幂等）。',
      'Cache.Cancel',
      ['book_id'],
      required: ['book_id'],
      properties: _idProp('书籍 ID', 'book_id'),
    ))
    ..add(kernelTool(
      'cache_cancel_all',
      '停止全部缓存任务与阅读预取。',
      'Cache.CancelAll',
      const [],
    ))
    ..add(kernelTool(
      'cache_delete',
      '删除某本书指定章节的缓存；indexes 为空时不做任何操作。',
      'Cache.Delete',
      ['book_id', 'indexes'],
      required: ['book_id', 'indexes'],
      properties: {
        'book_id': {'type': 'integer'},
        'indexes': {'type': 'array', 'items': {'type': 'integer'}},
      },
    ))
    ..add(kernelTool(
      'cache_clear',
      '清空全部缓存与任务。',
      'Cache.Clear',
      const [],
    ));

  // ---------------------------------------------------------------- 朗读控制
  tools
    ..add(McpTool(
      name: 'read_aloud_status',
      description: '查询朗读状态：是否有会话、是否播放、书名/章节/当前句、语速与自动翻页。',
      inputSchema: _schema(const {}, const []),
      handler: (_) => hostRegistry.requireReadAloud().status(),
    ))
    ..add(_readAloudTool(hostRegistry,'read_aloud_start', '开始或继续朗读；无会话时宿主从最近阅读的书籍续读。',
        (bridge) => bridge.start()))
    ..add(_readAloudTool(hostRegistry,'read_aloud_pause', '暂停朗读（保留会话，可继续）。',
        (bridge) => bridge.pause()))
    ..add(_readAloudTool(hostRegistry,'read_aloud_stop', '停止朗读并结束会话。',
        (bridge) => bridge.stop()))
    ..add(_readAloudTool(hostRegistry,'read_aloud_next_sentence', '朗读下一句；本页读完按自动翻页续读。',
        (bridge) => bridge.nextSentence()))
    ..add(_readAloudTool(hostRegistry,'read_aloud_prev_sentence', '朗读上一句。',
        (bridge) => bridge.prevSentence()))
    ..add(_readAloudTool(hostRegistry,'read_aloud_next_chapter', '切到下一章并继续朗读。',
        (bridge) => bridge.nextChapter()))
    ..add(_readAloudTool(hostRegistry,'read_aloud_prev_chapter', '切到上一章并继续朗读。',
        (bridge) => bridge.prevChapter()))
    ..add(McpTool(
      name: 'read_aloud_set_speed',
      description: '调整朗读语速（1.0 为正常语速，下一句生效）。',
      inputSchema: _schema({
        'speed': {'type': 'number', 'description': '语速，范围 0.4~2.0'},
      }, const ['speed']),
      handler: (args) => hostRegistry
          .requireReadAloud()
          .setSpeed(_number(args['speed'], 'speed')),
    ))
    ..add(McpTool(
      name: 'read_aloud_set_pitch',
      description: '调整朗读音调（1.0 为引擎原声）。',
      inputSchema: _schema({
        'pitch': {'type': 'number', 'description': '音调，范围 0.5~2.0'},
      }, const ['pitch']),
      handler: (args) => hostRegistry
          .requireReadAloud()
          .setPitch(_number(args['pitch'], 'pitch')),
    ))
    ..add(McpTool(
      name: 'read_aloud_set_auto_page',
      description: '开关「读完整页自动翻页」。',
      inputSchema: _schema({
        'enabled': {'type': 'boolean'},
      }, const ['enabled']),
      handler: (args) => hostRegistry
          .requireReadAloud()
          .setAutoPage(_bool(args['enabled'], 'enabled')),
    ));

  // ---------------------------------------------------------------- 设置
  tools
    ..add(kernelTool(
      'settings_schema',
      '读取全部设置项的结构（key、类型、默认值、可选项）。',
      'Settings.Schema',
      const [],
    ))
    ..add(kernelTool(
      'settings_get',
      '读取全部设置项的当前值（一律字符串）。',
      'Settings.Values',
      const [],
    ))
    ..add(kernelTool(
      'settings_update',
      '增量修改设置；未知 key 忽略、数值越界钳制、非法值报 INVALID_ARGUMENT。'
          '启用 mcp.enabled 会立即启动本地服务，关闭即停止。',
      'Settings.Update',
      ['patch'],
      required: ['patch'],
      properties: {
        'patch': {'type': 'object', 'description': 'key → 字符串值'},
      },
    ))
    ..add(kernelTool(
      'settings_reset',
      '重置指定设置项为默认值；keys 为空表示全部重置。',
      'Settings.Reset',
      ['keys'],
      properties: _idsProp('设置项 key 列表', 'keys', 'string'),
    ));

  // ---------------------------------------------------------------- 书签 / 记录 / 规则 / RSS / 系统
  tools
    ..add(kernelTool(
      'bookmark_add',
      '添加书签；chapter_index<0 表示取当前阅读位置。',
      'Bookmark.Add',
      ['book_id', 'chapter_index', 'chapter_title', 'chapter_pos', 'content', 'note'],
      required: ['book_id'],
      properties: {
        'book_id': {'type': 'integer'},
        'chapter_index': {'type': 'integer'},
        'chapter_title': {'type': 'string'},
        'chapter_pos': {'type': 'integer'},
        'content': {'type': 'string'},
        'note': {'type': 'string'},
      },
    ))
    ..add(kernelTool(
      'bookmark_list',
      '列出书签；book_id=0 为全部，按创建时间倒序。',
      'Bookmark.List',
      ['book_id', 'limit'],
      properties: {
        'book_id': {'type': 'integer'},
        'limit': {'type': 'integer'},
      },
    ))
    ..add(kernelTool(
      'bookmark_remove',
      '删除书签。',
      'Bookmark.Remove',
      ['id'],
      required: ['id'],
      properties: _idProp('书签 ID'),
    ))
    ..add(kernelTool(
      'record_list',
      '列出阅读记录，按阅读时间倒序。',
      'Record.List',
      ['offset', 'limit'],
      properties: {
        'offset': {'type': 'integer'},
        'limit': {'type': 'integer'},
      },
    ))
    ..add(kernelTool(
      'record_stats',
      '阅读记录统计：天数、书籍数、记录数。',
      'Record.Stats',
      const [],
    ))
    ..add(kernelTool(
      'record_clear',
      '清空阅读记录；before_days=0 全部清空。',
      'Record.Clear',
      ['before_days'],
      properties: _idProp('保留天数之前的记录清零', 'before_days'),
    ))
    ..add(kernelTool(
      'replace_rule_list',
      '列出全文替换规则。',
      'ReplaceRule.List',
      const [],
    ))
    ..add(kernelTool(
      'replace_rule_save',
      '新增或编辑替换规则；raw 为规则 JSON 数组文本。',
      'ReplaceRule.Save',
      ['id', 'name', 'group', 'raw', 'enabled', 'order'],
      required: ['name', 'raw'],
      properties: {
        'id': {'type': 'integer'},
        'name': {'type': 'string'},
        'group': {'type': 'string'},
        'raw': {'type': 'string'},
        'enabled': {'type': 'boolean'},
        'order': {'type': 'integer'},
      },
    ))
    ..add(kernelTool(
      'replace_rule_delete',
      '删除替换规则。',
      'ReplaceRule.Delete',
      ['id'],
      required: ['id'],
      properties: _idProp('规则 ID'),
    ))
    ..add(kernelTool(
      'rss_source_list',
      '列出 RSS 订阅源。',
      'Rss.Source.List',
      const [],
    ))
    ..add(kernelTool(
      'rss_source_save',
      '新增或编辑 RSS 订阅源，参数为单个对象（SourceInput）。',
      'Rss.Source.Save',
      ['source'],
      required: ['source'],
      properties: {
        'source': {'type': 'object', 'description': 'RSS 源对象'},
      },
    ))
    ..add(kernelTool(
      'rss_source_delete',
      '删除 RSS 订阅源。',
      'Rss.Source.Delete',
      ['id'],
      required: ['id'],
      properties: _idProp('订阅源 ID'),
    ))
    ..add(kernelTool(
      'export_book',
      '导出单本书（默认 epub），返回 path/format/chapters/bytes。',
      'Export.Book',
      ['book_id', 'format', 'output_dir'],
      required: ['book_id'],
      properties: {
        'book_id': {'type': 'integer'},
        'format': {'type': 'string'},
        'output_dir': {'type': 'string'},
      },
    ))
    ..add(kernelTool(
      'webdav_backup_status',
      '查询 WebDAV 备份同步进度。',
      'WebDAV.BackupStatus',
      const [],
    ))
    ..add(kernelTool(
      'webdav_upload_backup',
      '触发 WebDAV 数据库备份（sqlite3 backup API，立即回执）。',
      'WebDAV.UploadBackup',
      const [],
    ))
    ..add(kernelTool(
      'system_info',
      '读取内核版本与运行环境。',
      'System.Info',
      const [],
    ))
    ..add(kernelTool(
      'system_database',
      '读取数据库 schema 版本、文件路径与各表行数。',
      'System.Database',
      const [],
    ))
    ..add(McpTool(
      name: 'core_call',
      description: '通用逃生舱：按注册名调用任意内核方法，args 为位置参数数组。'
          '可用方法名见 System.Methods 或 CLI `legado methods`。',
      inputSchema: _schema({
        'method': {'type': 'string', 'description': '如 Source.List、Shelf.ListBooks'},
        'args': {
          'type': 'array',
          'description': '位置参数数组，顺序与方法契约一致',
          'items': {},
        },
      }, const ['method']),
      handler: (args) {
        final method = _text(args['method'], 'method');
        final positional = args['args'] is List
            ? List<Object?>.from(args['args'] as List)
            : <Object?>[];
        return registry.invoke(method, positional);
      },
    ));

  return List.unmodifiable(tools);
}

McpTool _readAloudTool(
  McpHostRegistry host,
  String name,
  String description,
  Future<void> Function(McpReadAloudBridge bridge) action,
) =>
    McpTool(
      name: name,
      description: description,
      inputSchema: _schema(const {}, const []),
      handler: (_) async {
        await action(host.requireReadAloud());
        return <String, Object?>{'ok': true};
      },
    );

Map<String, Object?> _schema(
  Map<String, Object?> properties,
  List<String> required,
) =>
    <String, Object?>{
      'type': 'object',
      'properties': properties,
      if (required.isNotEmpty) 'required': required,
      'additionalProperties': false,
    };

Map<String, Object?> _idProp(String description, [String key = 'id']) => {
      key: {'type': 'integer', 'description': description},
    };

Map<String, Object?> _idsProp(
  String description, [
  String key = 'ids',
  String itemType = 'integer',
]) => {
      key: {
        'type': 'array',
        'description': description,
        'items': {'type': itemType},
      },
    };

double _number(Object? value, String name) {
  if (value is num) return value.toDouble();
  if (value is String) {
    final parsed = double.tryParse(value.trim());
    if (parsed != null) return parsed;
  }
  throw ArgumentError('$name 需要数字');
}

bool _bool(Object? value, String name) {
  if (value is bool) return value;
  if (value is String) {
    switch (value.trim().toLowerCase()) {
      case 'true':
      case '1':
        return true;
      case 'false':
      case '0':
        return false;
    }
  }
  throw ArgumentError('$name 需要布尔值');
}

String _text(Object? value, String name) {
  if (value is String) return value;
  throw ArgumentError('$name 需要字符串');
}
