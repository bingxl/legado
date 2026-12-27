# nhentai（nhentai.net）

- 书源文件：`sources/nhentai_comic_source.json`
- 类型：图片漫画（`bookSourceType=2`）
- 维护状态：可用（`/api/v2` 目前无挑战）

## 站点形态

- 官方 v2 匿名 API 图片源。网站本体在 Cloudflare 后，但 `/api/v2` 目前无挑战，
  图片直连 `i*.nhentai.net`，故无需网页登录。

## 接口

- 搜索 `/api/v2/search?query=&sort=&page=`（`query` 不能为空，空词用 `*`），
  支持 `tag:"x"`、`artist:x`、`-x`、`pages:>20` 等站内语法。
- 详情 `/api/v2/galleries/{id}` 一次返回 tags 与 pages 全量图片清单，所以目录只有一章「正文」，
  正文规则直接把 `pages` 拼成 `<img>`。

## 图片

- 图片域名用 `/api/v2/cdn` 给出的 `image_servers`（失败时回退 `i1..i4.nhentai.net`），
  并在 `java.put` 里缓存。
- 路径偶有双扩展名（`cover.webp.webp`），拼 URL 前去掉。
- 封面/图片带 Referer `https://nhentai.net/`。

## 环境

- 部分网络直连 `nhentai.net` 可能超时，需要代理；该信息与站点无关，不写入书源备注。

## 原备注（迁移自 `bookSourceComment`）

```text
nhentai 官方 v2 匿名 API 图片源（bookSourceType=2）。网站本体在 Cloudflare 后，但 /api/v2 目前无挑战，图片直连 i*.nhentai.net，故无需网页登录。
搜索 /api/v2/search?query=&sort=&page=（query 不能为空，空词用 *），支持 tag:"x"、artist:x、-x、pages:>20 等站内语法；详情 /api/v2/galleries/{id} 一次返回 tags 与 pages 全量图片清单，所以目录只有一章「正文」，正文规则直接把 pages 拼成 <img>。
图片域名用 /api/v2/cdn 给出的 image_servers（失败时回退 i1..i4.nhentai.net），并在 java.put 里缓存；路径偶有双扩展名（cover.webp.webp），拼 URL 前去掉。封面/图片带 Referer https://nhentai.net/。本机直连 nhentai.net 可能超时，需代理（插件 vpnHint=true）。
```
