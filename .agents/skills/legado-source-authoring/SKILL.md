---
name: legado-source-authoring
description: 编写、调试与修复 legado 书源（sources/*.json）。当要为新站点做书源、排查"搜索 0 条/详情字段空/目录抓不到/正文是空的/封面不显示/漫画图错位/遇到 Cloudflare 验证"，或要按站点特性改 header、imageDecode、登录脚本时使用。
---

# 书源制作与调试

> 铁律：**站点独有的知识只能写进书源，不能写进软件**。判断标准很简单——
> 一段逻辑如果换个书源就不成立（写死的域名、CSS 类名、token 键名、接口路径），它就不该出现在
> `legado_core` 或 app 里。软件只提供"能表达任意站点"的通用机制。

## 0. 红线（先看这条，再动手）

**编写 / 调试 / 测试书源期间，禁止修改项目代码**——`legado_core`、`legado-flutter/app`、
`scripts/`、`docs/` 一律不动，只允许改 `sources/*.json`（以及 `tmp/` 下的探针脚本）。

- 书源报错的第一嫌疑**永远是书源自己**：选择器、规则语法、`header`、内嵌 JSON 的宽松解析、
  `bookUrlPattern` 越界命中。不要因为"报错看起来像内核问题"就去改内核。
- 若已用 §3 三板斧拿到证据，确认根因是**内核/应用的 bug**或**缺少通用能力**（例如某类
  语法原版支持而本分支没实现），此时**停下，产出"代码更改计划"**，内容必须包含：
  1. 根因证据（原始响应 / 日志 / 原版对照结论，不能是"看起来像"）；
  2. 影响面（改哪个包、哪些调用方、是否会改变既有书源行为）；
  3. 拟改文件与目标语义（一句话说清改动前后差异）；
  4. 回归测试点（现有哪个测试会覆盖，需要新增哪个）。
- **计划必须由用户确认后才可实施**。未获确认前不得改一个字的项目代码；若书源侧可临时绕开，
  在书源里绕并注明原因，等计划批准后再回退绕法。
- 反之，用户明确说"修代码"时，这条红线不适用，但仍需按 `legado-align-upstream` 先对齐原版语义。

## 0.1 注释字段只写维护要点

`bookSourceComment`（书源备注）是**维护者的一行索引**，不是草稿纸、不是调试日志、更不是聊天记录。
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

详细研究笔记（签名算法、解密流程、逆向结论、接口探测记录）落在 `docs/书源笔记/<源名>.md`，
临时探测记录放 `tmp/`；**不要塞进 JSON 字段**——那会让书源自重、导入导出与列表预览都变差。
`Source.Validate` 会自动追加 `// Error: ...` 段，错误信息不要手写进备注。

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
- [附：常见站点形态的做法](references/patterns.md)

## 1. 心智模型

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
