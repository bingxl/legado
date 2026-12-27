# 18comic（18comic.vip）

- 书源文件：`sources/18comic_vip_comic_source.json`
- 类型：图片漫画（`bookSourceType=2`）
- 维护状态：可用；站点有 Cloudflare 人机验证

## 站点形态

- 图片型漫画站，首次使用需通过网页登录完成 Cloudflare 验证。
- 发现页分类取自 `/theme` 页标签，每个标签一次 `search/photos` 查询；另加「最新上架」。
- 相册页通常只有一话（少数连载才有章节列表），目录中的「正文」即阅读入口。

## 图片链路

- 图片按「横向分带倒序」下发。
- `ruleContent.imageDecode` 按相册号 + 页文件名算出带数（2~20），返回
  `{"op":"bandUnshuffle","bands":N}`。
- 像素还原由 App 的 `bandUnshuffle` 完成，书源不做像素操作。

## 已知坑

- Cloudflare 验证是概率性的：走一次网页登录（App 自动弹验证页）拿到 `cf_clearance` 后重抓；
  偶发「获取正文失败」重试即可。
- 重抓必须关提示，否则会反复弹验证。

## 原备注（迁移自 `bookSourceComment`）

```text
18comic.vip 漫画源（图片型）。站点有 Cloudflare 人机验证：首次使用请走一次网页登录（App 会自动弹验证页），拿到 cf_clearance 后再抓取；验证是概率性的，偶发「获取正文失败」重试即可。
发现页分类取自站点 /theme 页的标签（每项一次 search/photos 查询），另加「最新上架」。
图片为「横向分带倒序」下发，由 ruleContent.imageDecode 按相册号 + 页文件名算出带数（2~20），像素还原由 App 的 bandUnshuffle 完成，书源本身不做像素操作。
相册页通常只有一话（少数连载才有章节列表），目录里的「正文」即阅读入口。
```
