# 常见站点形态的做法

> 判定形态的唯一依据是**实际响应**（`curl` 或 `SourceDebug.Run` 抓下来的原始响应），不是站点外观。
> 每类下面给了 `sources/` 里的参考实现——**读它，不要复制它的域名和类名**。

## 形态速判

| 响应特征 | 形态 | 走哪条路 |
| --- | --- | --- |
| HTML 里就有完整列表和正文 | 静态 HTML | CSS/XPath 直接取 |
| HTML 只有骨架、正文是空的 | 客户端渲染（SPA） | 找真实接口，`@js:` + `java.ajax` |
| `Content-Type: application/json` | JSON 接口 | `@Json:` / `$` 路径 |
| 请求参数里有 `sign`/`token`/加密串 | 签名或加密 | `@js:` 现算，或走登录拿凭证 |
| 响应 403 + `cf-mitigated: challenge` | Cloudflare | 网页登录 + 原生 UA（见 SKILL §5） |

---

## 一、静态 HTML 站

最常见的形态。要点：

- 列表元素规则只写"条目级别"选择器，字段规则只在条目内部求值。
- 懒加载图先排除占位：`img:not([src*=blank])@src`，或 `img@data-original||img@data-src`。
- 分页目录用 `nextTocUrl`，不要试图在 `chapterList` 里一次拿全。

参考：`sources/epgxs_book_source.json`、`sources/shubaoyu_book_source.json`。

## 二、JSON 接口站

- 先确认是"整个响应是 JSON"还是"HTML 里嵌了一段 JSON"。前者用 `@Json:`，后者先取 `@html` 再切。
- 路径**以 `$` 开头**，否则静默 0 条。
- 接口返回的列表字段名通常与 UI 不同（`data.list` vs `books`），照接口写，不要照页面猜。
- 图片地址常是相对路径或需要拼接前缀，用 `@js:` 或规则串接拼全。

参考：`sources/nhentai_comic_source.json`（`/api/v2/search`）、`sources/pica_comic_source.json`。

## 三、客户端渲染（SPA）

HTML 里拿不到正文，这是"正文空"的第一大原因。

1. 打开 DevTools Network，看页面加载后发起的 XHR/fetch，找到返回正文的接口。
2. 接口若需要页面参数（书号、章节 id、签名），从 URL 或 HTML 里的 `data-*` 提取，`java.put` 暂存。
3. 正文规则改成 `@js:`：`java.ajax(接口URL)` 拿 JSON，取出正文 HTML 再返回。
4. 注意接口可能要求相同的 `Referer`/`Origin`，用 `header` 或 URL 尾部 `,{"headers":{…}}` 补。

排查技巧：`grep` 站点 JS 产物（`/_next/static/chunks/*.js`、`/static/js/*.js`）里的接口路径与签名字段名。

## 四、加密 / 签名参数

先判断是"请求参数加密"还是"响应内容加密"，两者写法完全不同。

| 类型 | 特征 | 做法 |
| --- | --- | --- |
| 请求参数加密 | 地址里有 `params=xxx`、`sign=xxx` | 找出算法，`@js:` 现算后拼进 URL |
| 响应内容加密 | HTML 里有密文变量（如 `var params = "..."`） | 正文规则 `@js:` 解出明文再返回 |

CBC 类解密在脚本里可直接用宿主提供的对称加密工具（`java` 宿主暴露的方法见
`docs/书源语法文档.md` §4.2），或用纯 JS 手写异或/位移。

参考：`sources/manwame_comic_source.json`（AES/CBC/PKCS5 解 `var params`，再拼 HTML）。

## 五、登录站

两种登录，选一种，**不要混用**：

| 方式 | 适用 | 写法 |
| --- | --- | --- |
| 脚本登录 | 接口式登录、能拿到 token | `loginUrl` + `@js:`，脚本内必须调 `login()` |
| 表单登录 | 需要人机验证 / 图形码 | `loginUi`（`RowUi[]`），按钮**不能**调 `login()` |

拿到的凭证怎么用：

- cookie → 引擎自动带上，无需在 `header` 里写。
- token（localStorage / 接口返回）→ `java.put('自己的键', token)` 持久化，
  在 `header` 的 `@js:` 里 `java.get('自己的键')` 读出并拼成 `Authorization`。

**键名是书源的私有约定**，软件不认识任何具体键名——如果你的 `header` 依赖软件"应该知道"某个键，
那就是设计错了，应改成自己 put/get。

参考：`sources/alicesw5_book_source.json`（localStorage Bearer token）、
`sources/pica_comic_source.json`（`loginUi` 表单）。

## 六、漫画站（图片要头 / 图片被打乱）

三类问题，按顺序排查：

**① 图片 403。** 站点校验 `Referer`。在图片 URL 尾部写 `,{"headers":{"Referer":"https://站点/"}}`，
正文 `<img>` 里直接这么写（软件支持这种值内带引号的写法），或让 `content` 规则的
`@js:` 给每个 `src` 追加。**不要**指望软件按域名硬编码 Referer。

**② 图片被切成横带重排。** `ruleContent.imageDecode` 声明像素算子：

```json
"imageDecode": "@js:(function(){var n=...;return JSON.stringify({op:'bandUnshuffle',bands:n})})()"
```

`bands` 必须由书源算好下发（常见算法：`md5(base64 文件名) 末两位 % 10 + 5`）。
`bands` 缺失 = 按原图，**内核不会按地址猜**。

**③ 图片字节加密。** `imageDecode` 返回数字数组（逐字节异或等），走字节解密而不是像素算子。

参考：`sources/rouman5_comic_source.json`（`sr:1` 横带倒序 + 带数自算）、
`sources/18comic_vip_comic_source.json`（`imageDecode` + 需登录）。

---

## GET / POST 的编码陷阱

- **GET 查询串**：中文必须按站点 `charset` 编码。GBK 站用 `{{java.encodeURI(key)}}` 之外
  还要确认编码族，否则搜索 0 条。
- **POST 表单**：`"method":"POST"` + `Content-Type: application/x-www-form-urlencoded`，
  body 里同样要编码；JSON body 则设 `application/json` 并把对象序列化成字符串。
- `searchUrl` 尾部 `,{…}` 是**首个**出现 `,{` 的位置切分的，URL 自身的逗号会被误当分隔符——
  必要时用 `@js:` 生成整个地址。

参考：`sources/yumanhua_comic_source.json`、`sources/超星书源_修复版.json`（POST body）。
