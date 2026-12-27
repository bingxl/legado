# 书源笔记

各书源的站点结构、接口、已知坑与维护记录。书源 JSON 里的 `bookSourceComment` 只保留一句话
维护要点（≤ 200 字符），**详细内容在本目录**——排查过程、修复记录、实测流水账不再写进 JSON。

新增或大改书源时：同步更新对应笔记；没有笔记就先建一个 `<源名>.md`。

| 书源 | 文件 | 类型 | 一句话 |
| --- | --- | --- | --- |
| 18comic | `18comic_vip_comic_source.json` | 图片漫画 | CF 人机验证；图片横向分带倒序 |
| 爱丽丝书屋5 | `alicesw5_book_source.json` | 文本 | Next.js；正文/目录走 `/api/v1`；第 4 章起 Bearer 登录 |
| 第一版主网 | `epgxs_book_source.json` | 文本 | 服务端直出；`searchkey` 参数；429 限速 |
| 漫画库 | `manhuaku_comic_source.json` | 图片漫画 | 全量目录 POST `/comic/{id}`；图片由内联脚本拼出 |
| 漫蛙漫画 | `manwame_comic_source.json` | 图片漫画 | 内联 params AES 解密；图床校验 Referer |
| nhentai | `nhentai_comic_source.json` | 图片漫画 | 官方 v2 匿名 API；`/api/v2` 无挑战 |
| 哔咔漫画 | `pica_comic_source.json` | 图片漫画 | 全内容需登录；HMAC-SHA256 签名；密钥反斜杠陷阱 |
| 肉漫5 | `rouman5_comic_source.json` | 图片漫画 | 0 基分页；`sr:1` 单图分带倒序 |
| 书宝鱼 | `shubaoyu_book_source.json` | 文本 | Cloudflare Managed Challenge；详情含全量目录 |
| 漫画客 | `yumanhua_comic_source.json` | 图片漫画 | POST 接口；packer 脚本 base64+XOR；证书过期用 http |
| 超星电子书 | `超星书源_修复版.json` | 文本 | 懒加载图 `specialdata-src`；搜索固定频道 52 |

未单独建笔记的：`kantianxia.json`（纯发现源，备注已足够）、`t66y_book_source.json`（无备注）。
