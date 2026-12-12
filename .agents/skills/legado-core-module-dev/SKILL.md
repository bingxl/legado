---
name: legado-core-module-dev
description: 在 legado_core（纯 Dart 内核）里新增或修改能力：新的 RPC 方法、新的 service/DAO、domain 字段、持久化表结构。当需要在 packages/legado_core 下写业务逻辑、注册 kernel 方法、加数据库字段或迁移，或排查"方法注册了但调不通"时使用。
---

# 内核模块开发

> 内核是**纯 Dart**，不含 UI。判断一段逻辑该不该落在这里的标准只有一条：
> 它能不能在 `dart run legado_cli:legado call ...` 下跑通。跑不通就说明它还是"没搬出去的 UI 逻辑"。

## 目录

- [1. 分层与位置](#1-分层与位置)
- [2. 新增一个 RPC 方法：6 处改动](#2-新增一个-rpc-方法6-处改动)
- [3. 四条硬约定](#3-四条硬约定)
- [4. 用 CLI 验证](#4-用-cli-验证)
- [5. 测试落位](#5-测试落位)
- [6. 多 Agent 并发时的目录所有权](#6-多-agent-并发时的目录所有权)
- [7. 收尾检查表](#7-收尾检查表)

## 1. 分层与位置

```
packages/legado_core/lib/src/
├── kernel/    registry（方法注册表）、module（CoreModule 基类）、errors、envelope
├── domain/    纯数据模型（Book、BookSource、ChapterCache…），无 IO
├── store/     SQLite：database、schema、migration、dao/
├── rules/     书源规则引擎：analyze_rule + html/json_path/xpath/regex/url 各 rule
├── net/       http_client、cookie_store、charset、cloudflare、rate_limiter、downloader
├── js/        QuickJS/自研解释器、java_host（脚本里的 java 对象）、builtins
├── format/    txt/epub/umd/pdf 解析、comic_parser、text_codec
├── util/      html_img（正文 img 扫描）、image_url、url
├── service/   业务域，每域一个目录：xxx_service.dart + xxx_module.dart
└── modules/   全局装配（modules.dart）、system_module
```

业务域目录固定两个文件起步：`<域>_service.dart`（逻辑，构造函数注入依赖）+
`<域>_module.dart`（`implements CoreModule`，负责 `migrate` 建表与 `register` 挂方法）。
不要用全局单例或静态状态——`dart test` 并行跑会串。

## 2. 新增一个 RPC 方法：6 处改动

漏一处就是"注册了但调不通"或"文档与实现不符"。逐项勾：

1. **看到这里先看约定**：`legado-flutter/docs/服务层约定.md`（命名、DTO、错误、事务、注入）。
2. **service**：写实现，依赖走构造函数。
3. **module**：`registry.method('Domain.Verb', handler, params: [...], doc: '...')`。
   `params` 是**契约**不是注释，`legado methods` 直接导出它；每项形如 `'bookId int'`、`'scope String?'`。
4. **门面导出**：新类型需要 `lib/legado_core.dart` 里有对应 `export`，否则 app 侧 import 不到。
5. **契约文档**：`legado-flutter/docs/方法契约表.md` 加一行（方法名/参数/返回/状态/调用点）。
   **先在表里加行，再写实现**——表是唯一契约。
6. **测试**：`packages/legado_core/test/service/<域>/`。

方法名 `<Domain>.<Verb>`，Domain 首字母大写单数，Verb 动词原形。**大小写敏感，一个字母都不能改**。

## 3. 四条硬约定

- **参数一律位置参数**，`handler(args)` 靠 `args[0]`、`args[1]` 取。信封里没有名字，只有数组。
  少传 = 零值（`0`/`""`/`false`/空数组），**所以空串与 0 常常有特殊语义**；多传忽略不报错。
- **`[]byte` 参数必须 base64**：`Source.Import`、`ReplaceRule.Import` 的 data 在 JSON 里是 base64
  字符串，Dart 侧要 `base64Decode`，返回值反向编码。
- **DTO 手写 `Map<String, Object?> toJson()`**，不用 json_serializable；字段 camelCase；
  期权字段显式写 `null` 而不是省略 key；时间单位要逐个核对（原版 Kotlin 用毫秒，
  旧 Go 内核用秒，混用会显示 1970 年）。
- **错误统一 `LegadoException(ErrorCode.x, msg)`**，不自造错误码字符串（UI 与 CLI 都按 code 分支）。
  批量写必须包事务；**不要在事务里 await 网络**。

两个反直觉的既有契约（改前先确认现状）：
`Source.Save` 是 **8 个扁平位置参数**（`id,name,group,url,comment,raw,enabled,order`），
而 `Rss.Source.Save` 是**单个对象**；`Source.List` **不带 `raw`**，要原始 JSON 得逐条 `Source.Get`。
`ChapterIndex = -1` 是"无进度"哨兵，不是 0。

## 4. 用 CLI 验证

不需要 Flutter、不需要开模拟器：

```bash
cd legado-flutter
dart run legado_cli:legado methods -d Shelf            # 确认方法已注册、看参数顺序
dart run legado_cli:legado --home .legado-dev call Shelf.ListBooks '[0]'
dart run legado_cli:legado --home .legado-dev info
```

`--home` 指一个独立的调试数据目录（放 `tmp/` 或已被 gitignore 的位置），
第一次跑会建库并跑迁移，等于一次免费的 schema 冒烟。

方法注册了但 `call` 报"未知方法"：检查 `modules.dart` 里有没有把该 module 装配进去
（模块的 `name` / `dependsOn` 是否写对）。

## 5. 测试落位

| 改了什么 | 测试放哪 |
| --- | --- |
| 规则求值 | `test/rules/<规则>_test.dart` |
| service 业务 | `test/service/<域>/` |
| DAO / 迁移 | `test/store/`（用 `sqlite3.openInMemory()` + 真实迁移，不要 mock DAO） |
| 网络 | `test/net/`（本机 `HttpServer` 回环，不打外网） |
| JS 宿主 | `test/js/` |
| 跨层约束 | `test/no_flutter_import_test.dart` |

要求：正常路径 + 至少一条边界（空数据/不存在/参数越界）。网络相关不要依赖外网站点，
否则基线会随站点抽风变红。

## 6. 多 Agent 并发时的目录所有权

多个 Agent 同时改内核时，**只有目录不重叠才不会互相覆盖**。动手前先声明自己要改的目录：

| 领域 | 独占目录 | 只读 |
| --- | --- | --- |
| 数据层 | `lib/src/domain/`、`lib/src/store/`、`test/store/` | 其余 |
| 规则引擎 | `lib/src/rules/`、`lib/src/util/`、`test/rules/` | `domain/` 只读字段 |
| JS 解释器 | `lib/src/js/`、`test/js/` | 其余 |
| 网络 | `lib/src/net/`、`test/net/` | `util/` |

**所有人都不许改**：四个 `pubspec.yaml`（依赖由主控统一加）、`lib/legado_core.dart`、
`lib/src/core.dart`、`lib/src/kernel/*`、`lib/src/modules/*`、`kernel/errors.dart` 的错误码、
`analysis_options.yaml`、`app/`（除非任务就是改 UI）。

需要新增公开导出或方法时，在返回值/交付说明里写清"要往门面加哪一行"，由主控统一接。
详细制度见 `legado-flutter/docs/并行开发契约.md`；当前若只有单 Agent 作业，可跳过本节，
但**"不要顺手改 kernel/errors.dart 的错误码"始终成立**。

## 7. 收尾检查表

- [ ] `dart test packages/legado_core` 全绿
- [ ] `dart analyze packages/legado_core` 零 error
- [ ] `dart run legado_cli:legado methods` 里能看到新方法，且 `params` 与实际一致
- [ ] `docs/方法契约表.md` 已加/改对应行
- [ ] 涉及书源语义的，同步 `docs/书源字段表.md` / `docs/书源语法文档.md`
- [ ] 踩到新坑、且会重复踩的，追加到项目 `MEMORY.md`（超 3000 字要先去重压缩）
- [ ] app 侧若有调用点改动，`pwsh -File scripts/check-methods.ps1` 通过
- [ ] 临时脚本、探针测试、临时数据库都在 `tmp/`，且已清理
