# MCP 服务说明与能力规划

> MCP（Model Context Protocol）服务在**纯 Dart 内核 `legado_core`** 中实现，Flutter 应用只提供宿主能力（朗读控制）与设置界面。
> 因此 CLI 与 App 共用同一套协议分发、工具定义与启停逻辑；内核约束（`no_flutter_import`）保持不变。

## 1. 设计边界

| 约束 | 实现 |
| --- | --- |
| 默认关闭 | Schema 默认值 `mcp.enabled=false`；不主动监听任何端口 |
| 仅本机 | 固定绑定 `127.0.0.1`，不提供局域网/公网监听 |
| 鉴权 | `mcp.token` 留空时首次启用自动生成随机 48 位 hex 并落库；客户端须带 `Authorization: Bearer <令牌>`（或 `X-Legado-Token`） |
| 代理隔离 | `ProxyRegistry.findProxyFor` 对回环地址一律 `DIRECT`，避免系统代理劫持本地 MCP |
| 协议 | MCP 2025-06-18 Streamable HTTP 子集：`POST /mcp`（JSON 或 SSE 响应、`Mcp-Session-Id`）、`DELETE /mcp`（结束会话）、`initialize` / `ping` / `tools/list` / `tools/call` / `notifications/*` / `resources/list` / `prompts/list` |
| 会话 | `initialize` 分配 `Mcp-Session-Id`；空闲超过 30 分钟过期，活跃请求自动续期；最多保留 256 个会话，超限淘汰最久未活动者；`DELETE /mcp` 主动结束。未带会话头的无状态请求会分配新会话，同样受 TTL 与上限约束 |
| 错误语义 | 协议错误走 JSON-RPC error：未知方法 `-32601`、未知工具 `-32602`、`tools/call` 缺少 `inputSchema.required` 必填参数或 `arguments` 非对象 `-32602`、非法 JSON `-32700`；工具执行异常返回 `isError: true` 的文本结果，不中断会话 |

### 客户端配置示例

在设置 → 通用 → MCP 服务中打开「启用 MCP 服务」，复制页面显示的地址与令牌，写入 MCP 客户端：

```json
{
  "mcpServers": {
    "legado": {
      "url": "http://127.0.0.1:17890/mcp",
      "headers": {
        "Authorization": "Bearer <设置页显示的令牌>"
      }
    }
  }
}
```

- **Windows 桌面**：本机 MCP 客户端可直接连接该地址。
- **Android**：受系统按 UID 隔离回环网络限制，手机上的其它 App 无法直连本应用的 `127.0.0.1`；可通过 `adb reverse tcp:17890 tcp:17890` 从电脑侧连接，或用同源宿主的客户端。
- **CLI**：`dart run legado_cli:legado --home <dir> call Mcp.Start '[0,"my-token"]'`，进程退出即停止。CLI 没有朗读桥，朗读工具返回 `UNSUPPORTED`。

## 2. 设置项与启停联动

| 键 | 类型 | 默认 | 语义 |
| --- | --- | --- | --- |
| `mcp.enabled` | switch | `false` | 打开即启动本地服务，关闭即停止 |
| `mcp.port` | number | `17890` | `0` 为随机端口；修改后立即重启（端口被占用时状态行显示 `error`，不影响 App 启动） |
| `mcp.token` | text | `''` | 留空自动生成并写回；设置页「刷新」按钮可清空以轮换令牌 |

`SettingsService` 的变更监听在内核内部完成，因此通过 MCP 的 `settings_update` 修改 `mcp.enabled` 同样能即时启停服务，不需要 App 参与。服务启停串行化，快速切换不会漏掉最终状态。

## 3. 工具清单（68 个）

全部工具见 `Mcp.Tools` 或 CLI `dart run legado_cli:legado --home <dir> call Mcp.Tools '[]'`。

| 分组 | 工具 | 覆盖的内核域 |
| --- | --- | --- |
| 书源（15） | `source_list` / `source_get` / `source_save` / `source_delete` / `source_delete_batch` / `source_set_enabled` / `source_groups` / `source_validate` / `source_debug_run` / `source_search` / `source_explore_kinds` / `source_explore` / `source_login_profile` / `source_import` / `source_export` | `Source` / `SourceDebug` / `SourceLogin` |
| 书架与阅读（10） | `shelf_list_books` / `shelf_get_book` / `shelf_save_book` / `shelf_delete_book` / `shelf_list_groups` / `reader_get_chapters` / `reader_get_content` / `reader_get_progress` / `reader_save_progress` / `reader_get_local_page` | `Shelf` / `Reader` |
| 缓存与漫画（10） | `cache_books` / `cache_chapters` / `cache_stats` / `cache_progress` / `cache_status` / `cache_start` / `cache_cancel` / `cache_cancel_all` / `cache_delete` / `cache_clear` | `Cache` |
| 朗读控制（11） | `read_aloud_status` / `read_aloud_start` / `read_aloud_pause` / `read_aloud_stop` / `read_aloud_next_sentence` / `read_aloud_prev_sentence` / `read_aloud_next_chapter` / `read_aloud_prev_chapter` / `read_aloud_set_speed` / `read_aloud_set_pitch` / `read_aloud_set_auto_page` | `McpReadAloudBridge`（App 宿主） |
| 设置（4） | `settings_schema` / `settings_get` / `settings_update` / `settings_reset` | `Settings` |
| 书签与记录（6） | `bookmark_add` / `bookmark_list` / `bookmark_remove` / `record_list` / `record_stats` / `record_clear` | `Bookmark` / `Record` |
| 替换 / RSS / 导出 / WebDAV / 系统（11） | `replace_rule_list` / `replace_rule_save` / `replace_rule_delete` / `rss_source_list` / `rss_source_save` / `rss_source_delete` / `export_book` / `webdav_backup_status` / `webdav_upload_backup` / `system_info` / `system_database` | 各对应域 |
| 逃生舱（1） | `core_call(method, args)` | 全部 `System.Methods` 注册方法 |

### 朗读桥的语义

朗读引擎 `flutter_tts` 与 `ReaderController` 在 App 侧。`AppReadAloudBridge` 注册到 `McpHostRegistry.instance`，与阅读页的朗读面板共用同一个 `ReadAloudManager`：

- `read_aloud_start`：已有会话则继续；无会话时从最近阅读记录（或书架首本）在后台构造控制器并起读，复用 `ReadAloudManager.detach` 的接管语义；用户随后打开同一本书的阅读页会无损取回会话。
- `read_aloud_next_chapter` / `prev_chapter`：切章后重新分段并从新章首句续读。
- `set_speed` / `set_pitch` / `set_auto_page` 同步写回对应设置项，与面板共享状态。

## 4. 规划评估：还可加入的能力

以下能力**未纳入首版**，原因与适用场景记录在此，便于后续按需求增量开放（新增工具只需在 `mcp_tools.dart` 的表里加一行）：

| 候选能力 | 价值 | 暂缓原因 / 建议 |
| --- | --- | --- |
| `resources/list` 暴露书籍目录、章节正文、书源 JSON 为 MCP 资源 | AI 可直接以资源方式读取，而非工具返回文本 | 正文与章节可能很长，资源 URI 设计与大文本截断策略需先定；当前可由 `reader_get_content` / `source_get` 覆盖 |
| `prompts` 预设（书源诊断、章节摘要、阅读复盘） | 降低 AI 使用门槛 | 属于提示词产品形态，应先收集真实调用样例再固化 |
| 搜索/发现/换源的复合工具（`search_books`、`change_source`） | 一步完成「搜索→选源→加书架」 | 现有 `source_search` + `core_call('Source.AddToShelf', ...)` 已可组合；复合工具的选型策略需用户确认 |
| 后台任务事件推送（缓存进度、朗读状态变更的 SSE 通知） | 长任务可实时反馈 | 当前 `cache_progress` 轮询足够；Streamable HTTP 的 GET SSE 长连接与断线重连尚未实现 |
| 书源调试截图 / WebView 登录交互 | 远程排查 CF 与网页登录 | 涉及设备内浏览器与验证码，风险与权限面较高，建议保留在 App 界面内 |
| 书源文件批量导入导出（多文件 `Source.ImportFiles`） | 批量迁移 | 已有 `source_import` / `source_export` 单批接口，可通过 `core_call` 覆盖 |
| 语音引擎列表与引擎切换 | 多 TTS 引擎场景 | `TtsPlayer` 已暴露 `engines` / `setEngine`，可在下一轮补 `read_aloud_list_engines` / `read_aloud_set_engine` |
| 音频/听书、AI、词典域 | 原版规划域与 MCP 的延伸 | 主线尚未实现对应内核域，待能力落地后再映射工具 |

## 5. 验证

```bash
cd legado-flutter
dart test packages/legado_core/test/mcp/mcp_test.dart
dart test packages/legado_core
dart analyze packages/legado_core
dart run legado_cli:legado --home ../tmp/legado-dev call Mcp.Status '[]'
cd app && flutter test && flutter analyze
```
