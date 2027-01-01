# Agent 源调试与编辑指南

> **目标**：Agent 只拿到本指南 + `legado` CLI 可执行文件 + 一个源 JSON 文件，即可独立完成书源/视频源的**语法校验、全链路调试、定位修复、从零创建与交付**，无需阅读项目源码，也无需安装 Dart/Flutter。
>
> **CLI 获取**：从 GitHub Release 下载 `legado-cli-<version>-<platform>-<arch>.zip`（Windows / Linux；Android 与 macOS 不提供），或按 §8 从源码构建。解压后保持 `bin/` 与 `lib/` 同级目录结构，不可单独移动可执行文件。
>
> **语法与字段参考**：写规则前先查 §9 的文档索引——书源语法看 `docs/书源语法文档.md`，字段契约看 `legado-flutter/docs/书源字段表.md`，视频源看 `docs/视频源制作指南.md` 与 `docs/视频源字段表.md`。本指南只给流程、命令与坑，不复述语法细节。
>
> **红线**：编写/调试源期间**禁止修改项目代码**（`legado_core`、`app/`、`scripts/`、`docs/` 一律不动）。只允许改源 JSON 与站点笔记。若证据表明根因在内核，停下并产出「代码更改计划」交用户确认。

---

## 0. 三分钟上手

设 `LEGADO` 为解压后的 CLI 可执行文件绝对路径（**路径按当前环境填写，不要照抄示例**），源文件在私有 submodule `sources/` 内：

```powershell
# Windows（解压 legado-cli-*-windows-x64.zip 后）
$LEGADO = 'C:\Tools\legado-cli-windows-x64\bin\legado.exe'
# Linux：$LEGADO='<解压目录>/bin/legado'
$SOURCE = '<仓库根>\sources\<站点>_source.json'   # 例：sources\canovel_book_source.json
$OUT    = '<仓库根>\tmp\debug-out'                # 调试输出统一放仓库根 tmp/（已 gitignore）
```

**第一步：静态校验语法（不联网、不入库）**

```powershell
& $LEGADO source check $SOURCE
```

返回 `ok`、`errorCount`、`issues[{level,field,message}]`。`errorCount > 0` 时先修 JSON 与必填字段，不要进入联网调试。

**第二步：全链路调试（真发请求，记录原始请求/原始返回/每步输出）**

```powershell
& $LEGADO source debug $SOURCE '斗破苍穹' --out $OUT
```

`--out` 是**强烈建议的必选项**：Windows 控制台代码页会破坏中文，且一次调试的原始响应可达数百 KB。落盘后一律用 Read 工具读文件，不要从 stdout 判读中文内容。

**第三步：按错误阶段逐层查看**

```
<out>/
  result.json                   完整结果（含全部原始请求/响应/输出）
  outputs.json                  每步规则求值后的结构化产物
  steps/
    01-search.http              原始请求（方法、URL、合并后请求头、请求体）
    01-search.body              原始响应全文（未截断）
    01-search.output.json       该步实际输出（命中的书籍列表及字段）
    02-info.http / .body / .output.json
    03-toc.http   / .body / .output.json
    04-content.http / .body / .output.json
```

调试日志 `entries`、`outputs` 与 stdout 摘要也会一并返回。

---

## 1. CLI 命令契约

### 1.1 `source check`

```
legado [--home <dir>] source check <file.json> [--kind book|video]
```

| 项 | 说明 |
|---|---|
| 输入 | 单源对象、数组、或 `{"bookSource":[...]}` / `{"videoSources":[...]}` 包装；支持 BOM、宽松 JSON（尾逗号、注释） |
| `--kind` | `book` / `video`；省略时按 `videoSourceUrl` / `bookSourceUrl` 等字段自动识别 |
| 书源检查 | 必填字段（`bookSourceUrl`、`bookSourceName`、`searchUrl`、`ruleSearch`、`ruleBookInfo`、`ruleToc`、`ruleContent`）、规则块 JSON 语法、`header` 等内嵌 JSON 语法 |
| 视频源检查 | `Video.Source.Validate`：公网 HTTPS、`videoSourceUrl`、规则块语义 |
| 退出码 | 0 = 无 error；1 = 有 error 或文件/JSON 错误 |

### 1.2 `source debug`

```
legado [--home <dir>] source debug <file.json> <key> [--kind book|video] [--out <dir>]
```

**`--home` 与登录态**：未显式指定 `--home` 且未设 `LEGADO_HOME` 时，调试自动使用 `~/.legado/agent_debug` 隔离目录，避免把调试源写进用户真实书源库。需要复用已登录的 cookie 时显式传 `--home <真实数据目录>`；调试前先备份 `legado.db`（含 `-wal`/`-shm`）与 `cookies.json`。

**`key` 形态决定从哪一步开始**（这是分段调试的核心，不必每次都从搜索跑起）：

| 书源 key | 起始阶段 | 后续链路 |
|---|---|---|
| 普通词，如 `斗破苍穹` | 搜索 | 搜索 → 第一条详情 → 目录 → 正文 |
| `https://…` | 详情 | 详情 → 目录 → 正文 |
| `分类::https://…` | 发现 | 发现 → 第一条详情 → 目录 → 正文 |
| `++https://…/toc` | 目录 | 目录 → 正文 |
| `--https://…/chapter` | 正文 | 仅正文 |

| 视频源 key | 起始阶段 | 后续链路 |
|---|---|---|
| 普通词 / `search:<词>` | 搜索 | 列表 → 详情含选集 → 首集取流 |
| `explore:<分类地址>` 或 `分类::地址` | 发现 | 发现 → 详情 → 取流 |
| `https://…`（作品地址） | 详情 | 详情含选集 → 首集取流 |
| `play:<workUrl>|<epUrl>` | 取流 | 仅取流 |

**返回结构**（`--out` 时 stdout 为摘要，完整版在 `<out>/result.json`）：

| 字段 | 含义 |
|---|---|
| `ok` | 链路是否无异常走完 |
| `entries[]` | 时间线日志：`{level,stage,message,timeMs,elapsedMs}`；包含 `java.log:` 的脚本中间输出 |
| `steps[]` / `captures[]` | 每次 HTTP 的**原始请求与原始响应**：`request{method,url,headers,body}`、`response{statusCode,headers,body,length,truncated}`、`step`、`label`、`elapsedMs`。书源默认完整不截断；视频源 UI 路径截断 8KB，CLI 调试 `fullBody=true` 亦完整 |
| `outputs{}` | 每步规则求值后的**实际输出**：书源 `search`/`explore`/`info`/`toc`/`content`，视频源 `search`/`explore`/`detail`/`episodes`/`play` |
| `result` | 视频源最后一步结构化结果 |

强制 `fullBody=true`，无需传参；规则里插 `java.log('x=' + result.length)` 会把中间变量打到 `entries`（`java.log: ...`）。

### 1.3 `call` 逃生舱（常用 RPC）

```
legado call <Domain.Verb> '[args...]'
```

| 方法 | 参数 | 用途 |
|---|---|---|
| `Source.ValidateRaw` | `[rawJSON, {"Search":true,...}]` | 不入库校验书源文本 |
| `Video.Source.Validate` | `[rawJSON]` | 不入库校验视频源文本 |
| `Source.Import` / `Video.Source.Save` | `[base64]` / `[rawJSON]` | 入库（debug 命令已自动执行） |
| `Source.FindByUrl` | `[bookSourceUrl]` | 查书源 id |
| `Source.List` | `[""]` | 列已入库书源 |
| `Source.ImportCookie` | 见 `legado methods -d Source` | 导入请求头/cookie |
| `Source.ClearExploreCache` | `[]` | 清发现分类缓存 |
| `Video.ClearExploreCache` | `["<sourceUrl>"]` | 清视频发现缓存 |
| `Video.Login.Check` | `["<sourceUrl>","<probeUrl>"]` | 检查视频登录态 |

用 `legado methods` 列全部方法、`legado methods -d Source` 按域过滤；`legado info --json` 看运行时信息。

### 1.4 `serve`（RPC 服务模式）

```
legado serve [-p <port>]     # 端口 0 表示随机分配
```

把内核以 HTTP RPC 服务形式常驻（与 App/MCP 共用同一套 `Domain.Verb` 契约），适合多条命令复用同一个内核实例（避免每次 `call`/`source debug` 重新装配）。普通调试用 `source check` / `source debug` 即可，不必起服务。

---

## 2. 调试判定方法（核心工作流）

一次失败的调试按以下顺序判定，**不要从最后一行错误倒推**：

1. **先看 `entries` 最后一个 `error` 阶段**：它指明链路在哪一环断掉（搜索 / 详情 / 目录 / 正文 / 取流）。
2. **看该阶段 `NN-<stage>.http`（原始请求）**：方法、URL 是否被正确编码、请求头是否带齐（UA/Referer/Cookie/自定义头）、POST body 是否正确。
3. **看 `NN-<stage>.body`（原始返回）**：HTTP 是否 200、返回是 HTML/JSON/挑战页/空壳、内容是否真的含目标数据。
4. **看 `NN-<stage>.output.json`（每步实际输出）**：规则从原始返回里实际取出了什么。
5. **二分归因**：

| 原始返回 | 该步输出 | 结论与动作 |
|---|---|---|
| 有目标数据 | 空 / 字段错 | **规则错**：改选择器/JSONPath/正则/脚本，用 `java.log` 看中间值 |
| 空 / 挑战页 / 登录页 | 空 | **请求侧问题**：改 `searchUrl`/`header`/登录态/反爬，不是改选择器 |
| 200 但 HTML 只有骨架 | 空 | **客户端渲染**：翻前端 JS 找真实接口，`@js:` + `java.ajax` 调接口 |
| 返回正确但下一步用的 URL 错 | 下一步 404 | **字段取值错**：检查 `bookUrl`/`tocUrl`/`chapterUrl` 是否相对地址、是否漏拼 `baseUrl` |

**必须区分「没命中」与「命中但取错」**：前者改选择器，后者改取值关键字或脚本。混在一起改会反复返工。

---

## 3. 创建与编辑书源（逐步验证）

### 3.0 创建流程（从零到交付的最短路径）

**动手前先读两份文档**：规则语法读 `docs/书源语法文档.md`，每个字段填什么读 `legado-flutter/docs/书源字段表.md`；本节只定顺序与关卡。

1. **站点勘察**：确认站点形态（文本 / 音频 / 漫画 / 文件 → `bookSourceType` 枚举）、响应是 HTML 还是 JSON 接口、有无登录或反爬。先查 `sources/docs/书源笔记/` 是否已有同站点笔记（含签名算法、解密流程、已知坑），避免重复踩坑。
2. **建文件**：在私有 submodule `sources/` 内新建 `<站点>_source.json`（UTF-8 无 BOM，一个源一个文件），填 §3.1 的字段骨架；`header` 先只放浏览器原生 UA。
3. **逐块实现、逐块验证**（每写完一组规则立刻跑对应 key，不要一次写完整个 JSON 再试）：
   - `searchUrl` + `ruleSearch` → `source debug <文件> <搜索词>`
   - `ruleBookInfo` → `source debug <文件> <书籍URL>`
   - `ruleToc` → `source debug <文件> ++<目录页URL>`（分页目录补 `nextTocUrl` 后用最后一页 URL 复验）
   - `ruleContent` → `source debug <文件> --<章节URL>`（正文非空、图片能出）
   - 有发现页再补 `exploreUrl` + `ruleExplore` → `source debug <文件> '<分类名>::<分类地址>'`
4. **归因与修复**：每一步失败按 §2 判定法看原始请求 / 原始返回 / 每步输出；症状对照 §5 速查表。
5. **静态校验**：`source check` 必须 `errorCount = 0`；未实现字段对照字段表附录 5（实现状态审计）确认没用。
6. **交付**：按 §6 清单逐项核对；在 submodule 内提交，再回主仓库更新 `sources` gitlink。

### 3.1 身份与字段骨架

```json
{
  "bookSourceType": 0,
  "bookSourceUrl": "https://example.com",
  "bookSourceName": "示例站点",
  "bookSourceGroup": "小说",
  "enabled": true,
  "header": "{\"User-Agent\":\"...\"}",
  "searchUrl": "https://example.com/search?q={{key}}",
  "ruleSearch": { "bookList": "...", "name": "...", "author": "...", "bookUrl": "..." },
  "ruleBookInfo": { "name": "...", "author": "...", "intro": "...", "tocUrl": "..." },
  "ruleToc": { "chapterList": "...", "chapterName": "...", "chapterUrl": "..." },
  "ruleContent": { "content": "..." }
}
```

`bookSourceType`：`0` 文本、`1` 音频、`2` 漫画、`3` 文件（**枚举，不是位域**）；`book.type` 才是位域。

### 3.2 五组规则块与作用域

| 规则块 | 关键字段 | 输入 → 输出 |
|---|---|---|
| `ruleSearch` | `bookList`、`name`、`author`、`bookUrl`、`coverUrl`、`intro`、`kind`、`wordCount`、`lastChapter` | 搜索页 → 书籍列表 |
| `ruleExplore` | 同上（无 `bookList` 时回退搜索规则） | 发现页 → 书籍列表 |
| `ruleBookInfo` | `name`、`author`、`intro`、`coverUrl`、`tocUrl`、`lastChapter`、`kind`、`canReName` | 详情页 → 单本字段 |
| `ruleToc` | `chapterList`、`chapterName`、`chapterUrl`、`nextTocUrl` | 目录页 → 章节列表（分页目录用 `nextTocUrl`） |
| `ruleContent` | `content`、`title`、`replaceRegex`、`nextContentUrl`、`webImage`、`imageStyle` | 正文页 → HTML 正文与图片 |

**作用域铁律**：`bookList` / `chapterList` 选中的是「条目元素」，后续 `name`、`bookUrl`、`chapterName` 等**只在条目内部求值**。例如 `bookList = ".list-col"` 时，`name` 写 `h3@text`，不要写 `.list-col h3@text`。

### 3.3 规则表达式速查

| 前缀 / 写法 | 语义 |
|---|---|
| 无前缀 | CSS 选择器（默认），`a@text`、`div@html`、`img@src`、`a.href` |
| `@XPath:` / `@Json:` / `@Regex:` | 显式模式；JSON 路径必须 `$` 开头，否则自动补 `$.` |
| `<js>...;</js>` | JS 脚本，可用 `result`（上一步结果）、`java`、`book`、`page`、`key`、`baseUrl` |
| `@js:` | 把脚本求值结果当规则或地址；接 CSS/XPath 时输出按 HTML 解析 |
| `{{...}}` | 在 URL 里内嵌求值，如 `{{key}}`、`{{java.get('v_<url>_token')}}` |
| `@put:{k:v}` / `@get:{k}` | 变量写入/读取（与脚本共享同一变量表） |
| `&&` / `||` / `%%` | 顺序拼接 / 首个非空 / 正则替换 |
| `[n]` / `[n:m]` / `!` | 索引、切片、取反 |
| `##regex##replacement` | 正则替换 |

**本仓库特定语义（极易踩坑）**：

- `@text` 做 jsoup 空白归一化；`[]` 按书写顺序；`<js>` 与 `@js:` 一律 QuickJS（唯一引擎，无降级）。
- JSONPath：`$.[*]` 要写 `$[*]`；`.[?(...)]` 实为 `$..[?()]` 递归下降，结果可能比预期多；不补 `$` 会静默返回 0 条，让列表退化成按详情页解析。
- `java.getString(rule)` 是**求值规则**，不是读变量；读变量用 `java.get(key)`。
- `jsLib` 必须与脚本拼成同一段 `eval` 才生效。
- 内嵌 JSON（`exploreUrl`/`header`/`loginUi`/`@put:{}`/URL 尾部 `,{…}`）一律宽松解析；`kind` 先判 `<js>`/`@js:` 再判 `,{`。
- **GET 查询串按站点 `charset` 编码**；GBK 站不编码直接 0 条。
- 正文求值走 `getStringUnescaped`（不还原 HTML 实体），否则 `&quot;` 会提前收尾截断标签；处理完图片再统一 `htmlUnescape4`。
- 繁简互转 `java.t2s` / `java.s2t` 在 `createJavaObject` 默认生效，书源脚本共用。
- `bookUrlPattern` 不要命中搜索路径，否则「搜到书但字段全空」。

### 3.4 请求头与登录

**合并优先级（低 → 高，大小写不敏感）**：软件默认头（UA/Accept/按 origin 的 Referer）→ 书源 `header` 的 `@js:` 动态求值 → 书源静态 `header` + 粘贴头 → 请求处声明（URL 尾部 `,{...}`、`java.get/post` 显式头）。

- **反爬挑战只认响应头 `cf-mitigated: challenge`**，不要用状态码判断；挑战是概率性的，一次 403 不能判规则错。
- 网页登录三件套：① UA 写浏览器原生值到覆盖表，**绝不在 WebView 改成书源配置的 UA**（UA 与 Client Hints 一体，只改前者会死循环）；② cookie 按真实 `domain/path/secure` 结构化导入；③ 导入前 `removeAll(书源uri)` 并删 `header` 里的 Cookie 行。
- `cf_clearance` 是 HttpOnly，只有引擎原生 cookie store 读得到；验证后重抓必须 `promptOnChallenge=false`。
- `loginUrl` 脚本须调 `login()`；`loginUi` 按钮不能调；`loginCheckJs` 替换响应体。
- 网页登录凭证 / token 存 `v_<sourceUrl>_<key>`，用 `java.put/get` 读写，在 `header` 里 `@js:` 取用。
- `java.startBrowser` 不等结果，`java.startBrowserAwait` 才阻塞。

### 3.5 图片链路

- 正文 `<img>` 只走 `scanImgTags`（花括号配平 + 同种引号收尾）；在图片地址尾部追加 `,{"headers":{"Referer":"..."}}` 是合法写法（外层用双引号时需转义内层引号，或改用单引号包 `src`），传 headers 必须用原始 URL。
- 不确定站点要什么头时，在 `src` 尾部写 `,{"headers":{"Referer":"https://site/"}}`，不要硬编码全局 Referer。
- `imageDecode`：静态 JSON / 数字数组 = 字节解密；`{"op":…}` = 像素声明（`bandUnshuffle` 的 `bands` 由书源脚本算好下发，内核绝不按地址猜）；`''` = 跳过。跑规则与 `planOf` 一律用纯地址。
- 缓存章节不会再跑 `content`，需要页面参数的解密用带相册号的键 `java.put('k_<aid>', v)`，在 `imageDecode` 里 `java.get` 读回。

---

## 4. 创建与调试视频源

**创建流程以 `docs/视频源制作指南.md` §三的八步流程为准**：勘察与登录判定 → 列表（搜索与发现）→ 详情与 `init` → 目录与选集 → 取流 `streams` → 响应级加密与解密钩子 → 登录与请求头 → 回环验证与交付。每步的写法标准与验收条件以该指南为准；字段填法查 `docs/视频源字段表.md`。文件同样落在私有 submodule `sources/<站点>_video_source.json`，交付走 §6 清单。

CLI 验证命令与书源一致（§1.2），带 `--kind video`；各阶段 key 形态见 §1.2 的视频源 key 表。

字段契约见 `docs/视频源字段表.md`，完整规范见 `docs/视频源制作指南.md`。视频源与书源共用规则引擎、请求头合并、CookieStore 与 QuickJS，但产出的是**候选媒体描述**。

| 阶段 | 规则块 | 输入 → 产出 | 常见错因 |
|---|---|---|---|
| 列表 | `ruleVideoSearch`（搜索/发现共用） | `searchUrl`/`exploreUrl` → 作品 `workUrl` | 查询串丢失、`name`/`url` 空被丢弃 |
| 详情 | `ruleVideoDetail` + `init` | `workUrl` → 详情字段 + 供选集用的正文 | SPA/过渡页未处理、`JSON.parse` 未 try/catch |
| 选集 | `ruleVideoEpisodes` | 详情正文 → `epId` 条目 | `epId` 不稳定、类型前缀缺失 |
| 取流 | `ruleVideoPlay.streams` | `workUrl` + `epUrl` → 候选流数组 | 签名过期、http/flv 被归一化跳过、`decrypt` 未下发 |

- 播放由 `MediaSession` 回环代理完成，源不负责清单改写与分片下载。
- 明文 m3u8 + `#EXT-X-KEY:AES-128` 是标准分片加密，**不用写钩子**；只有清单/密钥响应本身是 hex/base64/密文时才写 `decrypt.manifest`/`decrypt.key`。
- `headers` 只放 `Referer`/`User-Agent`/`Origin`/`x-*`（≤8），禁止 `Cookie`/`Authorization`。
- 视频源 `videoSourceUrl` 必须是公网 HTTPS；`header` 不写 Cookie，cookie 内用户标识用 `java.getCookie` 读。

---

## 5. 症状速查表

| 现象 | 先看哪里 | 常见根因 |
|---|---|---|
| 搜索 0 条 | `01-search.http` / `.body` | 精确搜索拼了作者；关键词未按 `charset` 编码；站点反爬 |
| 搜索有结果但字段全空 | `01-search.output.json` / `result.json` | `bookUrlPattern` 命中搜索路径，被当详情页解析 |
| 列表退化成详情页解析 | `01-search.http` | GET 查询串未按 `charset` 编码 |
| 详情字段空 | `02-info.body` / `.output.json` | 写了外层容器选择器；`\|\|` 前段返回非空占位图 |
| JSON 规则 0 命中 | `NN-*.body` / `.output.json` | 路径未补 `$`；`$.[?(...)]` 递归下降命中过多 |
| 目录 0 章 | `03-toc.body` / `.output.json` | `chapterList` 选错元素；分页目录未写 `nextTocUrl` |
| 正文空但网页正常 | `04-content.body` | 客户端渲染，HTML 只有骨架 → 找真实接口改 `@js:` + `java.ajax` |
| 正文尾部丢失 / 图片少几张 | `04-content.body` / `.output.json` | 用属性正则解析 `<img>`，遇 `src="URL,{...}"` 被截断 |
| 换域名后全挂 | 全文搜旧域名 | 只改了入口 URL，正文/接口脚本里仍是旧域名 |
| 挑战页死循环 | `NN-*.http` 与登录 UA | WebView 被改成书源 UA |
| 改了规则不生效 | `Source.ClearExploreCache` / 图片缓存 | 发现页 JS 分类有落盘缓存；图片有缓存 |
| 候选流 0 条 | `result.json` 的 `outputs.play.errors` | `MEDIA_SOURCE_INVALID`（http/私网）、`MEDIA_UNSUPPORTED_FORMAT`（flv）、`MEDIA_UNSUPPORTED_CRYPT` |
| 选集 0 条 | `outputs.detail` / `outputs.episodes` | `init` 失败或返回空；`ruleVideoEpisodes.list` 作用在错的正文 |

排查纪律：先分清「没命中」与「命中但取错」；站点改动只改书源。

---

## 6. 交付检查清单

- [ ] 源文件在 `sources/<站点>_source.json` 或 `sources/<站点>_video_source.json`，UTF-8 无 BOM
- [ ] `source check` 的 `errorCount = 0`
- [ ] `source debug` 搜索 / 详情 / 目录 / 正文四段全通（视频源：列表/详情/选集/取流全通），正文非空且图片能出
- [ ] 只用了软件已支持的字段（未支持项见 `legado-flutter/docs/书源字段表.md` 附录 5）
- [ ] 换域名/改路径后全文搜过旧域名
- [ ] `bookSourceComment` / `videoSourceComment` ≤ 200 字符，只写站点形态 + 必须知道的坑 + 维护状态；不写排查过程、修复记录、实测流水账、字段教程
- [ ] 详细研究笔记放 `sources/docs/书源笔记/` 或 `sources/docs/视频源笔记/`，不塞进 JSON
- [ ] 源内提交在私有 submodule 内完成，再回主仓库更新 `sources` gitlink

---

## 7. 何时判定为内核问题

若 `steps` 的**原始请求与原始响应均正确**，但 `outputs` 仍错误，或出现内核异常堆栈，先对照 Kotlin 原版语义确认是否为移植缺失。确认后**停下**，产出「代码更改计划」，包含：

1. 根因证据（原始请求/响应、`outputs`、`entries`，不能是「看起来像」）；
2. 影响面（改哪个包、哪些调用方、是否影响既有源）；
3. 拟改文件与目标语义；
4. 回归测试点。

**计划经用户确认后才可改项目代码**；此前不得动内核或 app。

---

## 8. CLI 产物、平台说明与本地重建

**发布产物（GitHub Release）**：
- `legado-flutter-<version>-<abi>.apk` / `legado-flutter-<version>-universal.apk`：Android 软件包（不提供 CLI）。
- `legado-flutter-<version>-windows-x64.zip`、`legado-flutter-<version>-linux-x64.tar.gz`：桌面软件包。
- `legado-cli-<version>-windows-x64.zip`、`legado-cli-<version>-linux-x64.tar.gz`：CLI 产物（与 legado 软件共用同一内核，agent 调试用这份）。

CLI 解压后目录为 `bin/legado`（Windows 为 `legado.exe`）与 `lib/`（Windows 为 `quickjs_bridge.dll`，Linux 为 `libquickjs_bridge.so`；Linux 另含 `libsqlite3.so`），两者必须保持相对位置。Windows 依赖系统 `winsqlite3.dll`（Win10/11 自带）；Linux 发布包已自带 SQLite 与 QuickJS，无需安装 `libsqlite3-dev`。接外网调试时如系统配置了 HTTP 代理，CLI 走 `ProxyRegistry` 的 `system` 模式自动读取。

**从源码本地重建**（需含完整源码的 `legado-flutter/` workspace 与 Dart/Flutter SDK）：

```powershell
cd legado-flutter
dart pub get
dart build cli -t packages/legado_cli/bin/legado.dart -o <输出目录>
```

产物位于 `<输出目录>/bundle/bin/legado(.exe)` 与 `<输出目录>/bundle/lib/`。Linux 发布包由发布工作流在构建前把根 `pubspec.yaml` 的 sqlite3 hooks 临时加上 `linux: source`，因此自带 SQLite 与 QuickJS、可脱离 `libsqlite3-dev` 运行；本地重建若同样要求自带 SQLite，按同样方式临时加一行 `linux: source` 再构建，日常开发/测试保持默认系统库（Linux 需装 `libsqlite3-dev`）。

---

## 9. 源语法与字段参考文档索引

写规则、填字段前**必须**查对以下文档；本指南不复述它们的内容，只给流程、命令与坑。

| 要查什么 | 文档 | 说明 |
|---|---|---|
| **书源规则语法**（表达式、CSS/XPath/JSONPath/正则、组合符、变量、JS 宿主 API、URL 占位符、登录与反爬、`imageDecode`） | `docs/书源语法文档.md` | 书源语法手册，**写/改任何规则前先查这里**；§3.7「列表字段的作用域」与 §4「变量与函数」最常用 |
| **书源字段契约**（30 个顶层字段、规则块字段、默认值、`bookSourceType` 枚举、`book.type` 位域、内嵌 JSON 结构、实现状态） | `legado-flutter/docs/书源字段表.md` | 每个字段填什么以它为准；**附录 5 = Dart 侧实现状态审计（哪些字段还没实现，禁止依赖）**，附录 6 = `imageDecode` 写法 |
| **视频源字段契约**（顶层字段、规则块、`streams` 候选流、解密钩子、登录、错误码） | `docs/视频源字段表.md` | 视频源字段填法与错误码唯一契约 |
| **视频源制作流程与验收标准**（八步流程、各阶段写法标准、边界与安全标准） | `docs/视频源制作指南.md` | 创建视频源按它的 §三顺序执行 |
| 书源与视频源的架构关系（共用资产、隐式耦合、统一结论） | `docs/书源与视频源统一架构分析.md` | 需要判断「这个能力书源有、视频源为什么没有」时读 |
| 可执行作业指导（操作顺序、关卡、症状速查、反爬套路、正则/选择器模式库） | `.agents/skills/legado-source-authoring/`（含 `references/patterns.md`、`references/video-sources.md`） | 有源码环境时优先加载；与本指南互补，本指南面向「只有 CLI」的场景 |
| 规则引擎求值语义（模式判定顺序、14 条语义陷阱） | `.agents/skills/legado-rule-engine-dev/SKILL.md` | 疑似「引擎行为和预期不一致」时对照，判定是语义还是 bug |
| 具体站点研究笔记（签名算法、解密流程、已知坑、维护记录） | `sources/docs/书源笔记/`、`sources/docs/视频源笔记/`（私有 submodule） | 动手前先查重；新研究笔记也写在这里，不塞进源 JSON |

**分工口径**：怎么写一条规则 → 语法文档；这个字段填什么、支不支持 → 字段表；按什么顺序做、做到什么程度算过 → 制作指南（视频源）与本指南（书源）；某个站点有什么坑 → 站点笔记。
