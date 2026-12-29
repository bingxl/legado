# 中国大学 MOOC（icourse163.org）

源文件：`sources/icourse163_video_source.json`
字段契约：`docs/视频源字段表.md`　制作标准：`docs/视频源制作指南.md`

## 站点形态

- 全部数据走 `/web/j/<Bean>.<method>.rpc`，POST 表单，查询参数 `csrfKey=<NTESSTUDYSI>`。
- `NTESSTUDYSI` 等 cookie 访问首页即可匿名领取；**观看与取流要求登录，且课程须已加入学习**。
- 目录与视频地址不在页面 HTML 中，统一由 RPC 返回；详情页在登录态可能被
  `passport/logingate/changeCookie.htm` 过渡页拦截（此时地址无 `tid`）。
- 课程页地址带学期参数：`https://www.icourse163.org/course/<schoolShortName>-<courseId>?tid=<termId>`。
  列表项没有 `schoolShortName` 时可从课程名称经搜索接口按 `courseId/termId` 反查。

## 发现与搜索

- 发现分类 = 「我的课程」+ 前端类目（分类 id 来自类目接口）。
- 「我的课程」用的是**加入学习/旁听**分页接口（`learnerCourseRpcBean.getOtherLearnedCoursePagination.rpc`），
  必须带 `uid`；`uid` 在 cookie `STUDY_INFO` 的值里，格式 `邮箱|8|uid|时间戳`，取第 3 段。
  正式/校内选课列表是另一个接口（`getBothLearnedCoursePagination.rpc`），只有正式选课时才有数据，
  两者合并输出并去重。
- 列表项是学习记录结构（`courseName/courseCoverUrl/schoolName/courseId/termId/schoolShortName`），
  不是搜索 DTO（`name/imgUrl/shortName`），脚本里先归一化再交给 `ruleVideoSearch`。
- 搜索接口 `mocSearchBean.searchCourse.rpc`，请求体 `mocCourseQueryVo` 为 JSON 字符串。
  只搜书名/课程名；封面与教师来自 `termPanel.bigPhotoUrl`、`lectorPanels[].realName`。

## 详情与目录

- `init` 解析详情地址的 `tid`（以及过渡页回跳地址兜底），调 `courseBean.getMocTermDto.rpc`
  拿章节/课节/单元树；页面元数据缺失时用搜索接口按 `courseId/termId` 精确匹配补齐。
- 单元 `contentType` 含义：
  - `1` 视频：进选集，`epId` 形如 `video:<unitId>:<contentId>:<lessonId>:<termId>`；
  - `3` 文档（PDF/图文/电子教案/活页手册）：进目录，标 `[PDF]` 或 `[文档]`，`doc:` 前缀；
  - `4` 资料附件：进目录，标 `[资料]` 并附扩展名（`jsonContent.fileName`），`mat:` 前缀；
  - `5` 测验、`6` 讨论：不列入选集。
- `doc:` / `mat:` 条目仅作目录展示，点播时 `streams` 不发请求并返回明确原因。

## 取流

1. **取 token**：`resourceRpcBean.getResourceTokenV2.rpc`，
   表单 `bizId=<unitId>&bizType=1&contentType=1&sign=<md5>&timestamp=<ms>`，
   请求头必须带 `Content-Type: application/x-www-form-urlencoded; charset=UTF-8` 与 `edu-script-token=<NTESSTUDYSI>`。
   `sign = md5(unitId + '1' + timestamp + '88' + '1' + 'mooc')`（与站点页面 `tokenEncrypt` 一致）。
   返回 `result.videoSignDto{videoId, signature, duration}`。
2. **取播放信息**：`https://vod.study.163.com/eds/api/v1/vod/video?videoId=…&signature=…&clientType=1`
   返回 `result.videos[]`，每条含 `quality`（1 标清 / 2 高清 / 3 超清）、`videoUrl`、`format`、
   `secondaryEncrypt`、`v`（版本号）、`k`（解密后是带 token 的清单鉴权串）。
3. **解 `k`**：`decryptAES(k, v)` = base64 解码 `k` → 前 16 字节 IV、余下为密文 →
   AES-128-CBC/PKCS7，密钥为版本对应的 16 字节 ASCII 串 → 明文 JSON（截到首个 `}`），取 `k` 或
   `videoDecryptionKey`。该值拼到 `videoUrl` 的 `token` 参数并补 `t=<ms>`；以 `//` 开头时补 `https:`。
4. **清晰度/回退**：为每个 HLS 清晰度产出一条候选流，`label` 用标清/高清/超清、`quality` 用 1/2/3。
   vod 返回的 `http://` CDN 地址经实测 HTTPS 可用，统一升级为 `https://`（内核只放行公网 HTTPS）。
   无任何 HLS 的老课程退回 `mp4` 直链；`flv` 跳过。

### 清单与密钥的二次加密（`decrypt` 钩子）

`secondaryEncrypt=true` 的课程，其 m3u8 响应与 `hls/key` 响应都不是明文：

- 响应体是 ASCII hex 文本（`hex.decode` 后得到 base64 文本，再 base64 解码得到 `iv(16) || ct`）；
- AES-128-CBC/PKCS7 解密，密钥字符串随时间与 videoId 变化：
  - 清单：`videoId.slice(-6) + '66' + Date.now().substr(0,4) + 年份(4位)`；
  - 密钥：`videoId.slice(-7) + '66' + Date.now().substr(0,4) + 年份(后3位)`；
- 清单解密后是标准 `#EXTM3U`（`#EXT-X-KEY` 指向 `hls/key`，分片为 `_e7-N.ts`）；
- 密钥解密后的明文是 32 位 hex 文本，前 32 字符即 16 字节 AES-128 key（分片由 hls.js 用该 key 解密）。
- 实现方式：`streams` 生成候选流时按上述公式拼出 `decrypt.manifest` / `decrypt.key` 规则串
  （`@js:`，规则串内把 videoId 写为字面量），由媒体代理在拉到响应后执行。
  上游把密文标成 `text/html`，依赖内核"声明 manifest 钩子时不按 content-type 判 HTML"的约定。

## 登录与请求头

- 网页登录走内置浏览器；手动粘贴 Cookie/请求头亦可（`source_login` 表）。
- 登录后首次访问课程页可能被 `passport/logingate/changeCookie.htm` 拦截（地址无 `tid`），
  `init` 从 `baseUrl` 与回跳地址（`returnUrl` base64，可能无 padding）还原真实地址重抓一次。
- 请求头不含 `Cookie`；`NTESSTUDYSI` 由 `java.getCookie` 读取后进查询串与 `edu-script-token`。

## 已知边界

- 视频单元只有 `hls` / `mp4` 可播，`flv` 跳过；`doc`/`mat` 不可在线播放（内核无 PDF/资料阅读能力）。
- 取流签名与时间戳绑定，候选流只能每次播放现算，不能缓存直链。
- 加密课程的钩子密钥带时间窗（分钟级），清单/密钥请求若跨越时间边界会解密失败，重试即可。
