---
name: legado-source-authoring
description: 编写、调试与修复 legado 书源与视频源（sources/*.json）。当要为新站点做书源/视频源、排查"搜索 0 条/详情字段空/目录抓不到/正文是空的/封面不显示/漫画图错位/视频取流失败/选集为空/播放 levelLoadError/清单或密钥解密失败/遇到 Cloudflare 验证"，或要按站点特性改 header、imageDecode、登录脚本、streams 与 decrypt 钩子时使用。
---

# 书源 / 视频源制作与调试

> 铁律：**站点独有的知识只能写进书源，不能写进软件**。判断标准很简单——
> 一段逻辑如果换个书源就不成立（写死的域名、CSS 类名、token 键名、接口路径），它就不该出现在
> `legado_core` 或 app 里。软件只提供"能表达任意站点"的通用机制。
>
> 书源（小说/漫画）字段见 `legado-flutter/docs/书源字段表.md`；视频源字段见 `docs/视频源字段表.md`，
> 制作方法与标准见 `docs/视频源制作指南.md`，站点笔记见 `sources/docs/视频源笔记/`。
> 若只持有 `legado` CLI 可执行文件（GitHub Release 的 `legado-cli-*` 产物）而无源码/Dart SDK，按 `docs/agent-源调试与编辑指南.md` 独立作业。

## 0. 红线（先看这条，再动手）

**编写 / 调试 / 测试书源与视频源期间，禁止修改项目代码**——`legado_core`、`legado-flutter/app`、
`scripts/`、`docs/` 一律不动，只允许改 `sources/`（私有 submodule，含 `sources/*.json` 与
`sources/docs/书源笔记/`、`sources/docs/视频源笔记/`）以及 `tmp/` 下的探针脚本。
改完在 submodule 内提交，再回主仓库更新 `sources` gitlink。

- 书源/视频源报错的第一嫌疑**永远是源自己**：选择器、规则语法、`header`、内嵌 JSON 的宽松解析、
  `bookUrlPattern` 越界命中、视频源的签名/时间戳、登录态、选集 `epId`、候选流字段与 `decrypt` 钩子。
  不要因为"报错看起来像内核问题"就去改内核。
- 若已用 §3 三板斧拿到证据，确认根因是**内核/应用的 bug**或**缺少通用能力**（例如某类
  语法原版支持而 `master` 没实现），此时**停下，产出"代码更改计划"**，内容必须包含：
  1. 根因证据（原始响应 / 日志 / 原版对照结论，不能是"看起来像"）；
  2. 影响面（改哪个包、哪些调用方、是否会改变既有书源行为）；
  3. 拟改文件与目标语义（一句话说清改动前后差异）；
  4. 回归测试点（现有哪个测试会覆盖，需要新增哪个）。
- **计划必须由用户确认后才可实施**。未获确认前不得改一个字的项目代码；若书源侧可临时绕开，
  在书源里绕并注明原因，等计划批准后再回退绕法。
- 反之，用户明确说"修代码"时，这条红线不适用，但仍需按 `legado-align-upstream` 先对齐原版语义。

## 0.1 注释字段只写维护要点

`bookSourceComment`（书源备注）与 `videoSourceComment`（视频源备注）是**维护者的一行索引**，
不是草稿纸、不是调试日志、更不是聊天记录。
写之前先问：换个人接手、半年后再看，这条信息还看得懂且有用吗？

**只写**（合计尽量 ≤ 200 字符，多要点用 `；` 分隔，最多 3~5 条）：

- 站点一句话形态：`Next.js 客户端渲染`、`图片源，横向分带`、`CF Managed Challenge`；
- 接手必须知道的坑：`page 从 0 开始`、`图床校验 Referer`、`目录要 POST /comic/{id}`；
- 一句维护状态：`全链路 2026-11 实测通过`。

**不写**：

- 排查过程与失败尝试（「一开始用 X 不行，后来发现 Y」）；
- 逐条编号的修复记录、修复前后 diff 叙述、多轮实测流水账、抓了多少章 / 命中几部这类一次性数据；
- 字段作用解释与规则语法教程（`书源字段表.md`、`书源语法文档.md` 已有）；
- 与站点无关的环境信息（本机代理 / IP / 目录）、AI 自述、TODO 长清单。

详细研究笔记（签名算法、解密流程、逆向结论、接口探测记录）落在
`sources/docs/书源笔记/<源名>.md` 与 `sources/docs/视频源笔记/<源名>.md`，临时探测记录放 `tmp/`；
**不要塞进 JSON 字段**——那会让源 JSON 自重、导入导出与列表预览都变差。
`Source.Validate` / `Video.Source.Validate` 会自动追加错误段，错误信息不要手写进备注。

## 目录

- [0. 红线（禁止顺手改代码）](#0-红线先看这条再动手)
- [0.1 注释字段只写维护要点](#01-注释字段只写维护要点)
- [1. 心智模型](#1-心智模型)
- [2. 制作流程（七步）](#2-制作流程七步)
- [3. 调试三板斧](#3-调试三板斧)
- [4. 症状速查表](#4-症状速查表)
- [5. 反爬与登录](#5-反爬与登录)
- [6. 图片链路](#6-图片链路)
- [7. 交付检查](#7-交付检查)
- [8. 视频源制作与调试](#8-视频源制作与调试)
- [附：常见站点形态的做法](references/patterns.md)
- [附：视频源常见形态与脚本模式](references/video-sources.md)

## 1. 心智模型（书源）

一个书源 = 三类东西：

1. **身份**：`bookSourceUrl`（域名，匹配入口）、`bookSourceName`、`bookSourceGroup`、`enabled`。
2. **五组规则块**：`ruleSearch`（搜索列表）、`ruleExplore`（发现）、`ruleBookInfo`（详情）、
   `ruleToc`（目录）、`ruleContent`（正文）。每组都有"列表元素规则 + 逐字段规则"两层。
3. **站点适配**：`header`、`loginUrl`/`loginUi`/`loginCheckJs`、`coverDecodeJs`、`imageDecode`、
   `variable`、`exploreUrl`、`searchUrl`、`bookUrlPattern`。

**逐字段规则的作用域是最容易错的地方**：`bookList` 选中的是"条目元素"，后续 `name`、`bookUrl`
**只在条目内部求值**。所以 `bookList = ".list-col"` 时，`name` 写 `h3@text` 而不是 `.list-col h3@text`。

字段完整契约、默认值、内嵌 JSON 结构、实现支持状态见
`legado-flutter/docs/书源字段表.md`；语法手册见 `docs/书源语法文档.md`。**本 skill 不重复这两份**。

## 2. 制作流程（七步）

按顺序做，每步都要能独立验证，不要一次写完整个 JSON 再试。

**① 勘察**：先用 `curl`/浏览器看清响应形态，决定后面所有写法。

- 静态 HTML → CSS/XPath 直接撸。
- 返回 JSON → `@Json:` / `$.` 路径。
- HTML 只有骨架、内容是客户端渲染 → 去 `/_next/static/chunks/*.js` 之类的产物里找真实接口，
  正文规则改 `@js:` + `java.ajax` 调接口。
- 需要带签名/token → 找签名算法，用 `@js:` 现算，或走登录流程拿 cookie。

**② 搜索**：`searchUrl`（GET 查询串**必须按站点 charset 编码**，GBK 站不编码就 0 条）+
`ruleSearch` 的 `bookList`/`name`/`author`/`bookUrl`/`cover`/`intro`/`kind`。
**精确搜索只用书名**——拼上作者，多数站点返回 0 条；作者只用来本地过滤。

**③ 详情**：注意 `bookUrlPattern` 不要命中搜索路径（命中了就会把搜索结果当详情页解析，
症状是"搜到书但字段全空"）；`ruleBookInfo` 的 `name`/`author`/`intro`/`coverUrl`/`tocUrl`/`canReName`。

**④ 目录**：`ruleToc` 的 `chapterList`/`chapterName`/`chapterUrl` + `nextTocUrl`（分页目录）。
刷新语义：书架下拉 = `Source.RefreshToc`，详情页 = `Source.RefreshBook`（先重抓详情再复用 RefreshToc）。

**⑤ 正文**：`ruleContent` 的 `content` + `replaceRegex`。
正文求值走 `getStringUnescaped`（不还原 HTML 实体），否则 `&quot;` 会提前收尾、截断标签。
正文里 `<img src="URL,{"headers":{…}}">` 是**合法写法**，软件用 `scanImgTags` 按花括号配平解析。

**⑥ 图片**：见 §6。

**⑦ 登录/反爬**：见 §5。不是每个源都需要，但站点一旦上 CF，前六步全部失效，必须早判。

## 3. 调试三板斧

以下命令都在 **pub workspace 根 `legado-flutter/`** 执行；`--home` 相对当前目录解析，
`../tmp/legado-dev` 指仓库根的 `tmp/`（已 gitignore）。换机器无需改路径。

**第一斧：静态校验（不联网）** —— 字段自洽、规则语法、必填项缺失。

```bash
dart run legado_cli:legado --home ../tmp/legado-dev call Source.Validate '[[3], {"Keyword":"斗破苍穹"}]'
```
返回 `issues[{level, field, message}]`。注意第二个参数键是 PascalCase（`Search`/`Info`/`TOC`/`Content`/`Keyword`）。

**第二斧：真跑链路（联网）** —— 按 key 形态决定从哪一步开始，返回日志 + **每步原始响应**：

```bash
dart run legado_cli:legado --home ../tmp/legado-dev call SourceDebug.Run '[3, "https://site/book/1"]'
```

| key 形态 | 从哪一步开始 |
| --- | --- |
| 绝对地址 `https://…` | 详情页 |
| `分类::地址` | 发现页 |
| `++地址` | 目录页 |
| `--地址` | 正文页 |
| 其它 | 当搜索关键词处理 |

有三件事只能靠它判断：**是规则错还是站点变了**（看原始响应）、**字段是空还是取错**（看中间值）、
**哪一步先炸**（看日志顺序，别从最后往前猜）。

**第三斧：`java.log`** —— 在规则里插脚本打印中间变量，定位"规则没命中"与"命中但解析失败"。

```json
"content": "<js>java.log('len=' + result.length); result;</js>div.content@html"
```

## 4. 症状速查表

| 现象 | 常见根因 |
| --- | --- |
| 搜索有结果但字段全空 | `bookUrlPattern` 命中了搜索路径，响应当单本详情解析了 |
| 字段规则返回空 | 写了外层容器选择器（见 §1 作用域）；或 `\|\|` 前段返回非空占位图（`src` 含 blank） |
| 列表退化成"按详情页解析" | `searchUrl` 的 GET 查询串未按站点 charset 编码 |
| JSON 规则 0 命中 | 路径未补 `$`；`$.[?(...)]` 实为递归下降，结果比预期多 |
| 搜索 0 条 | 精确搜索拼了作者；或关键词未编码 |
| 正文空但网页正常 | 客户端渲染，HTML 只有骨架 → 查 JS 找真实接口，`@js:` + `java.ajax` |
| 挑战页死循环 | 登录 WebView 被改成了书源里的 UA（应保持浏览器原生 UA） |
| 改了规则不生效 | 发现页 JS 分类有落盘缓存（刷新清）；图片有缓存 |
| 图片少几张 / 正文尾部丢失 | 用了属性正则解析 `<img>`，遇 `src="URL,{…}"` 截断并吞标签 |
| 换域名后全挂 | 只改了入口 URL，正文/接口脚本里还写着旧域名 —— **必须全文搜旧域名** |

排查两条纪律：

- **先分清"没命中"和"命中但取错"**。前者改选择器，后者改取值关键字或脚本，混在一起改会白改三轮。
- **站点改动只改书源**。如果发现要改软件才能修好，先按 `legado-align-upstream` 确认原版怎么做。

## 5. 反爬与登录

Cloudflare / 人机验证**只认响应头 `cf-mitigated: challenge`**——2xx 且 `Server: cloudflare`
也会误判，不要用状态码判断。

网页登录三件套（缺一件 = 浏览器能看、抓取仍被验证）：

1. **UA 用浏览器原生值**写进覆盖表。**绝不在 WebView 里把 UA 改成书源配置的值**：
   UA 与 Client Hints 是一体的，只改前者会让挑战页死循环（软件已用 `browserSafeHeaders` 剔除 `user-agent`）。
2. **cookie 按真实 `domain/path/secure` 结构化导入**，拍平会丢作用域。
3. **导入前先清**：`removeAll(书源 uri)` 并删掉书源 `header` 里的 `Cookie` 行，否则旧会话顶掉新登录态。

其它要点：

- `cf_clearance` 是 HttpOnly，只有引擎原生 cookie store 能读到，**UA 必须一起换**。
  验证后重抓必须 `promptOnChallenge=false`，否则又弹一次验证。
- 挑战是**概率性**的：同样的凭证会随机 403 且返回更快。别拿一次 403 判定规则写错。
- 粘贴请求头与网页登录**互斥**，不要同时用。
- `loginUrl` 里的脚本必须调 `login()`；`loginUi` 的按钮**不能**调 `login()`。
  `loginCheckJs` 是替换响应体，不是返回布尔。
- localStorage 里的 token：用 `java.put/get` 持久化（键 `v_<sourceUrl>_<key>`），
  在 `header` 里用 `@js:` 求值读出来。**键名是书源自己的约定，不要指望软件认识它**。

请求头优先级（低 → 高）：软件默认（UA/Accept/按 origin 的 Referer）→ 书源 `header` 的 `@js:`
→ 书源静态 `header` + 粘贴头 → 请求处声明（URL 尾部 `,{"headers":{…}}`、`java.get/post` 显式头）。
合并是**大小写不敏感**的。

## 6. 图片链路

- **默认不硬编码任何站点 Referer**：缺省 UA + 图片自身 origin 的 Referer。站点要什么头，
  由书源在图片 URL 尾部写 `,{"headers":{"Referer":"https://site/"}}`。
  `normalizeImageUrl` / `imagePath` 会剥掉这段，所以**传 headers 时必须用原始 URL**。
- 正文取图只走 `scanImgTags`（等价原版 `AppPattern.imgPattern`）。要图片带参数就在 `src` 里写，
  不要试图用规则拼 headers 到别处。
- **漫画错位/带状重复**先排除"单图被打乱"：`imageDecode` 的静态声明 `{"op":"bandUnshuffle","bands":N}`，
  `sr:1` 是横向带倒序，带数由**书源脚本算好并下发**（例如 `md5(base64 文件名) 末两位 % 10 + 5`）。
  带数缺失 = 按原图，**内核绝不按地址猜**。
- 需要页面参数的解密（如相册号）在 `content` 里 `java.put('k_<aid>', v)`，
  在 `imageDecode` 里 `java.get` 读回；缓存章节不会再跑 `content`，所以 key 要带相册号。
- `imageDecode` 静态 JSON / 数字数组 = 字节解密；`{"op":…}` = 像素声明；`''` = 跳过。
  探测阶段 `result` 是空数组，像素声明只能靠 `src` / `book`；**跑规则与 `planOf` 一律用纯地址**
  （带 `,{…}` 会让脚本取错文件名）。

## 7. 交付检查

- [ ] 落在 `sources/<站点>_source.json`（一个源一个文件，UTF-8、无 BOM）
- [ ] `Source.Validate` 无 `error` 级 issue
- [ ] `SourceDebug.Run` 的搜索 / 详情 / 目录 / 正文 四段都真跑通，正文非空且图片能出
- [ ] 只用了软件已支持的字段（未支持项见 `书源字段表` 附录 5），没有依赖"软件该认识我的站点"
- [ ] 换域名/改路径后，全文搜过旧域名
- [ ] 站点知识全部在 JSON 里，没有顺手改内核或 app
- [ ] `bookSourceComment` 只保留维护要点（§0.1）：站点形态 + 必须知道的坑，≤ 200 字符
- [ ] 备注里没有排查过程、修复记录、实测流水账、字段教程；长笔记已移到 `docs/` / `tmp/`

## 8. 视频源制作与调试

视频源（`sources/<站点>_video_source.json`）与书源共用规则引擎、请求头合并、CookieStore 与同一条红线，
但产出的是**候选媒体描述**而不是文本/图片。字段契约见 `docs/视频源字段表.md`，完整方法与验收标准见
`docs/视频源制作指南.md`，脚本模式见 `references/video-sources.md`。

### 8.1 四段链路

| 阶段 | 规则块 | 输入 → 产出 | 写错会怎样 |
| --- | --- | --- | --- |
| 列表 | `ruleVideoSearch`（搜索/发现共用，无独立 explore 规则） | `searchUrl` / `exploreUrl` → 作品（`workUrl`） | `name`/`url` 为空条目被丢弃；丢失查询串（如 `?tid=`）后面全断 |
| 详情 | `ruleVideoDetail` + `init` | `workUrl` → 详情字段 + 供选集用的正文 | 过渡页/SPA 未处理 → 字段空、选集 0；`JSON.parse` 未 try/catch → `INTERNAL` |
| 选集 | `ruleVideoEpisodes` | 详情正文 → 条目（`epId`） | `epId` 不稳定 → 收藏/续播丢失；不标类型前缀 → 文档项被当视频取流 |
| 取流 | `ruleVideoPlay.streams` | `workUrl` + `epUrl` → 候选流 `[]` | 签名/时间戳过期、http 地址、flv、字段拼错全部被归一化跳过 |

播放由内核 `MediaSession` 回环代理完成（`http://127.0.0.1:<port>/<token>/master.m3u8`），源不负责清单改写与分片下载。

### 8.2 制作顺序（每步验证，不写完整份再试）

1. **勘察与登录判定**：DevTools/`curl` 抓接口、头、签名来源；**分清"登录可见"与"有业务关系才可见"**
   （例如"正式选课"与"加入学习/旁听"可能是两个接口）。同时记下播放 CDN 是 `http` 还是 `https`。
2. **列表**：先用 `Video.Search` / `Video.Explore` 验证。复杂请求用 `@js:` 一次拼出 URL + `,{...}` 选项；
   GET/POST 编码、CSRF 头、内容类型按接口写全。发现分类匿名态应返回空数组而不是报错。
3. **详情**：目标页是 SPA/过渡页时用 `init` 调接口（返回 JSON 字符串即新正文，返回绝对 URL 则重抓）。
   过渡页从 `baseUrl` 查询串或回跳地址还原参数并重抓一次；所有 `JSON.parse` 包 `try/catch`，
   失败返回空串/空对象。登录态缺封面/讲师时用搜索接口按 id 精确补齐。
4. **选集**：`list` 混排可播与不可播条目；可播用稳定 id 组合成 `epId`（带类型前缀），不可播标
   `[PDF]`/`[文档]`/`[资料]` 且用 `doc:`/`mat:` 前缀。确认条数、顺序、分组、去重。
5. **取流**：每次播放重算签名与时间戳；`@js:` 返回原生数组（`{url, format, label, quality, preferred, headers, decrypt}`）。
   优先 `hls`，整门课没有 hls 时回退 `mp4`，过滤 `flv`；`http` CDN 先验证 HTTPS 再升级；`quality` 解析失败置 `null`。
   `headers` 只放 `Referer`/`User-Agent`/`Origin`/`x-*`（≤8），禁止 `Cookie`/`Authorization`。
6. **加密判定**：明文 m3u8 + `#EXT-X-KEY:AES-128` = 标准分片加密，**不用写钩子**；
   清单/密钥响应本身是 hex/base64/密文时才在候选流上写 `decrypt.manifest` / `decrypt.key`；
   `SAMPLE-AES`/DRM 不绕，报 `MEDIA_UNSUPPORTED_CRYPT`。
7. **登录/请求头**：网页登录用 `loginUrl` 网页地址走内置浏览器回导 cookie；接口登录用 `地址,{...}` 或 `@js:`
   并调 `login(form)`；`loginUi` 按钮不调 `login()`。Cookie 不写进 `header`；cookie 内的用户标识用
   `java.getCookie` 读取解析（这是源自己的站点知识）。首页可领取的 csrf/token 类 cookie 缺失时先 `java.ajax` 首页。
8. **回环验证与交付**：`Video.Play` 通过不等于能播——按标准 URL 解析拉一遍会话主清单→子清单→key→分片
   （见 `docs/视频源制作指南.md` §三.8）。先在 `tmp/` 的孤立数据目录（复制 `legado.db`/`-wal`/`-shm`/`cookies.json`）
   验证，再备份真实数据目录后写入。

### 8.3 调试命令（在 `legado-flutter/` 下，`--home ../tmp/legado-video-dev`）

```bash
# 静态校验（raw 为整源 JSON 字符串）与入库
dart run legado_cli:legado --home ../tmp/legado-video-dev call Video.Source.Validate '<源JSON>'
dart run legado_cli:legado --home ../tmp/legado-video-dev call Video.Source.Save '<源JSON>'
dart run legado_cli:legado --home ../tmp/legado-video-dev call Video.Source.ImportJson '<Base64>'

# 全链路（key 形态：http(s)://… 详情+首集取流；play:<workUrl>|<epUrl>；explore:<分类地址> 或 分类::地址；search:<词> 或普通词）
dart run legado_cli:legado --home ../tmp/legado-video-dev call Video.Debug.Run '["<sourceUrl>","<key>"]'

# 分段
dart run legado_cli:legado --home ../tmp/legado-video-dev call Video.Search '["<sourceUrl>","<关键词>",1]'
dart run legado_cli:legado --home ../tmp/legado-video-dev call Video.Detail '["<sourceUrl>","<workUrl>",true]'
dart run legado_cli:legado --home ../tmp/legado-video-dev call Video.Play '["<sourceUrl>","<workUrl>","<epUrl>",""]'

# 登录检查 / 清发现分类缓存 / 会话统计
dart run legado_cli:legado --home ../tmp/legado-video-dev call Video.Login.Check '["<sourceUrl>","<probeUrl>"]'
dart run legado_cli:legado --home ../tmp/legado-video-dev call Video.ClearExploreCache '["<sourceUrl>"]'
```

- `Video.Debug.Run` 的 `result` 会被最后阶段覆盖：详情阶段是 `detail`，取流阶段是归一化后的候选流列表
  （包含 `decrypt` 字段，可确认钩子是否下发）；`steps` 与 `entries` 看每步原始响应与耗时。
- Windows 下命令行传中文或长 JSON 参数会被控制台代码页破坏，改用 `tmp/` 下临时 Dart 脚本调 `core.call`
  （QuickJS 动态库路径见 `legado-flutter/third_party/quickjs_runtime/README.md`）。
- 写真实库前先备份 `legado.db`（含 `-wal`/`-shm`）与 `cookies.json` 到 `tmp/`，并保留书面备份目录名。

### 8.4 视频源症状速查

| 现象 | 常见根因 |
| --- | --- |
| 发现分类/「我的课程」进去为空 | 接口选错（正式选课 vs 加入学习）；缺 `uid` 类用户标识参数；列表 DTO 字段名不同未归一化 |
| 详情字段全空或报 `INTERNAL` | 命中过渡页/SPA；`init` 没返回 JSON；`JSON.parse` 未 try/catch |
| 选集 0 条 | `ruleVideoEpisodes.list` 作用在错的正文（`init` 失败/返回空）；目录层级假设不符 |
| 选集缺条目/文档项消失 | 过滤过严；`epId` 重复被去重；不可播条目被误丢弃而不是标类型前缀 |
| 候选流 0 条 | 看 `errors`：`MEDIA_SOURCE_INVALID`（http/私网）、`MEDIA_UNSUPPORTED_FORMAT`（flv/未知）、`MEDIA_UNSUPPORTED_CRYPT` |
| 能取流但播放器 `levelLoadError` | 回环清单内部路径缺会话令牌前缀（内核问题，不是源规则）；用标准 URL 解析复核 |
| 清单 200 但播放器解析失败 | 上游返回 hex/密文或 `text/html` 挡板：判断是否响应级加密并写 `manifest` 钩子 |
| `MEDIA_DECRYPT_FAILED` | 钩子未下发/返回空/抛错；对照独立探针检查 hex→base64→IV 切分→AES |
| `MEDIA_KEY_ERROR` | `key` 钩子返回不是 16 字节；检查截取位、密钥字符串与输出取前 32 位 hex |
| 改规则不生效 | 发现分类结果有缓存（`Video.ClearExploreCache`）；详情选集缓存需 `refresh=true`；改的是生成器而不是产物 |
| 登录后仍空/被拦 | 登录与抓取的 cookie/UA 不一致；账号无「加入学习」关系；检查匿名探测与 `loginCheckJs` |

### 8.5 视频源交付检查

- [ ] `sources/<站点>_video_source.json`，UTF-8 无 BOM，规则块为对象；`Video.Source.Validate` 无 error
- [ ] `Video.Debug.Run` 列表/详情/选集/首集取流全通；候选流 ≥1 条，无 `flv`，HLS 优先、无 HLS 时回退 MP4
- [ ] 响应级加密：`decrypt.manifest` / `decrypt.key` 随候选流下发，回环验证清单明文、key 16 字节、分片可解
- [ ] 回环播放链路按标准 URL 解析实际请求过主清单、子清单、key 与一条分片
- [ ] 匿名态不崩溃、登录态有数据；`header` 不含 `Cookie`；非视频目录项点播给出明确原因且不发请求
- [ ] `videoSourceComment` ≤200 字符只写维护要点；细节进 `sources/docs/视频源笔记/<源名>.md`
- [ ] 站点知识全部在源 JSON（及生成器）里，未改 `legado_core` / app / `scripts/`
- [ ] 真实数据目录写库前已备份、验证通过后已更新
