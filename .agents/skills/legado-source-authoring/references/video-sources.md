# 视频源常见形态与脚本模式

> 字段契约见 `docs/视频源字段表.md`，制作流程与验收标准见 `docs/视频源制作指南.md`。
> 下面的模板只演示**结构**，域名、接口路径、签名公式、字段名必须按目标站点实际响应填写。
> 参考实现：`sources/icourse163_video_source.json`（笔记 `sources/docs/视频源笔记/icourse163.md`）。

## 形态速判

| 响应/页面特征 | 形态 | 走哪条路 |
| --- | --- | --- |
| 列表接口是普通 JSON，返回 `list/items` | JSON 列表接口 | `searchUrl` 用模板或 `@js:`；`ruleVideoSearch` 用 `$` 路径 |
| 接口要求 `csrfKey` 查询参数 + POST 表单 + 自定义 token 头 | 表单 RPC 接口 | `@js:` 拼 `url + ', ' + JSON.stringify({method:'POST', body, headers})` |
| 取播放地址前要先拿短期 token/signature，且签名含时间戳 | 签名取流链路 | `streams` 内按顺序 `java.post/java.get`，每次现算 |
| 详情页是 SPA，或登录后被 302 到换 Cookie 过渡页 | 客户端渲染 / 过渡页 | `ruleVideoDetail.init` 调接口；还原 `?tid=` 等参数重抓一次 |
| 目录混有视频、PDF 文档、资料压缩包 | 混合目录 | 选集按类型加前缀；`streams` 拦截非视频项并返回明确原因 |
| m3u8 是 hex/密文，或 `hls/key` 响应是密文 | 响应级加密 | 候选流 `decrypt.manifest` / `decrypt.key` 钩子 |
| 清单是明文，含 `#EXT-X-KEY:METHOD=AES-128` | 标准分片加密 | 无需写源；代理改写 URI，hls.js 解密 |
| `SAMPLE-AES` / Widevine / FairPlay | DRM | 不支持，不绕 |

---

## 一、列表：表单 RPC 用 `@js:` 拼 URL 选项

适合「查询串带 csrfKey、POST 表单、要带站点 token 头」的接口。让 `@js:` 直接返回
`地址 + ', ' + JSON.stringify(选项)`，避免 `,{` 被 URL 自身逗号误切：

```json
"searchUrl": "@js:var ck='https://site.example';var si=java.getCookie(ck,'SITE_CSRF');if(!si){java.ajax(ck+'/');si=java.getCookie(ck,'SITE_CSRF');}var opt={method:'POST',body:'keyword='+encodeURIComponent(key)+'&pageIndex='+(Number(page)||1),headers:{'Content-Type':'application/x-www-form-urlencoded; charset=UTF-8','X-CSRF-Token':si,'Referer':ck+'/'}};return ck+'/api/search?csrfKey='+si+', '+JSON.stringify(opt);"
```

- 需要首页领取的 cookie（csrf/token）在脚本里先检查、缺失再 `java.ajax(首页)`，不要假设已存在。
- 列表返回的 DTO 字段名可能与搜索 DTO 不同；`ruleVideoSearch.list` 的 `@js:` 里逐项归一化：

```json
"list": "@js:try{var d=JSON.parse(result);var out=[];var l=(d.result&&d.result.list)||[];for(var i=0;i<l.length;i++){var it=l[i]||{};out.push({name:it.title||it.courseName||'',url:it.url||('https://site.example/item/'+it.id+'?term='+it.termId),cover:it.coverUrl||'',intro:it.summary||'',remark:it.teacherName||''});}return out;}catch(e){return [];}"
```

- 详情需要的查询参数（学期/期次/专栏 id）必须在 `url` 里保留；不要只拼路径。
- 「我的课程」这类登录后列表：用户标识可能藏在某个 cookie 的分隔字段里（如 `a|b|uid|ts`），
  在 `exploreUrl` 或 `searchUrl` 的 `@js:` 中用 `java.getCookie(ck,'NAME').split('|')[2]` 取出带进参数；
  匿名时取值空 → 返回空列表而不是抛错。

---

## 二、详情：`init` 处理过渡页与目录接口

```json
"ruleVideoDetail": {
  "init": "@js:var base=String(baseUrl||'');var m=/[?&]term=([^&]+)/.exec(base);var term=m?m[1]:'';if(!term){var r=/returnUrl=([^&\"']+)/.exec(String(result||''));if(r){try{var d=decodeURIComponent(r[1]).replace(/-/g,'+').replace(/_/g,'/');while(d.length%4)d+='=';var s=String(java.bytesToStr(java.base64DecodeToByteArray(d),'utf-8'));var m2=/[?&]term=([^&]+)/.exec(s);term=m2?m2[1]:'';}catch(e){}}}if(!term)return '{}';try{var r=java.post('https://site.example/api/catalog', 'term='+term, {'Content-Type':'application/x-www-form-urlencoded; charset=UTF-8','Referer':base});if(!r)return '{}';var j=JSON.parse(r.body());/* 归一化目录结构，只保留选集需要字段 */return JSON.stringify({title:j.title||'',chapters:j.chapters||[]});}catch(e){return '{}';}"
}
```

标准动作：

- 参数回落顺序：`baseUrl` 查询串 → 过渡页回跳地址（`returnUrl` 可能无 padding/URL-safe，先补 `=`）→ 放弃返回 `{}`。
- `init` 返回非 URL 时直接作为新正文；只有返回绝对 URL 内核才会重抓。
- 所有 `JSON.parse` 必须 `try/catch` 并返回兜底值；抛异常会以 `INTERNAL` 冒到详情页。
- 元数据（封面/讲师/简介）缺失时另用搜索接口按唯一 id 精确匹配补齐，别用模糊标题匹配。
- 如果目标页是干净的 JSON 接口且 `ruleVideoDetail` 字段可直接 `$` 取值，则不必写 `init`。

---

## 三、选集：混合目录与稳定 `epId`

```json
"ruleVideoEpisodes": {
  "list": "@js:var out=[];try{var j=JSON.parse(result);var chs=j.chapters||[];for(var i=0;i<chs.length;i++){var ch=chs[i]||{};var us=ch.units||[];for(var k=0;k<us.length;k++){var u=us[k]||{};if(u.hidden)continue;var type=Number(u.type);var name=String(u.name||'');if(type===1){out.push({name:name,url:'video:'+u.id+':'+u.contentId+':'+ch.id,group:ch.title||'默认'});}else if(type===3){out.push({name:(/pdf/i.test(name)?'[PDF] ':'[文档] ')+name,url:'doc:'+u.id,group:ch.title||'默认'});}else if(type===4){out.push({name:'[资料] '+name,url:'mat:'+u.id,group:ch.title||'默认'});}}} }catch(e){}return out;"
}
```

- `epId` = `类型前缀 + 稳定 id` 用 `:` 连接；不要用会变的显示文本，也不要用条目下标（除非规则缺省）。
- 隐藏/未发布/非内容单元（测验、讨论）在 `list` 里就过滤；文档、资料保留且带前缀，供目录展示。
- 资料类扩展名可用 `jsonContent.fileName` 之类字段补在名称后（如 `（zip）`），便于用户辨认。

对应的取流首行守卫（**在发任何请求之前**）：

```json
// streams 开头：非视频条目不请求上游，直接把原因带进错误信息
// 方式 A：抛带原因的 Error；方式 B（参考实现）：返回 format 为原因文本的伪候选，被归一化拒绝并记入 errors
if (String(epUrl).indexOf('video:') !== 0) { throw new Error('文档/资料章节仅作目录展示，不支持在线播放'); }
```

不要直接 `return []`——那样只会得到笼统的「没有可用候选流」，用户与排查者都看不出原因。

---

## 四、取流：签名链路与候选流映射

```json
"ruleVideoPlay": {
  "streams": "@js:var out=[];var ck='https://site.example';var ep=String(epUrl||'');if(ep.indexOf('video:')!==0)throw new Error('仅目录展示，不支持在线播放');var id=ep.split(':')[1];var ts=Date.now();var sign=java.md5Encode(id+'|'+ts+'|SECRET_SUFFIX');var tr=java.post(ck+'/api/token?csrf='+java.getCookie(ck,'CSRF'), 'id='+id+'&ts='+ts+'&sign='+sign, {'Content-Type':'application/x-www-form-urlencoded; charset=UTF-8','Referer':ck+'/'});if(!tr)return out;var tok;try{tok=JSON.parse(tr.body()).result;}catch(e){return out;}if(!tok||!tok.videoId)return out;var vr=java.get(ck+'/api/play?vid='+tok.videoId+'&s='+encodeURIComponent(tok.signature), {'Referer':ck+'/'});if(!vr)return out;var vs=[];try{vs=JSON.parse(vr.body()).videos||[];}catch(e){}for(var i=0;i<vs.length;i++){var v=vs[i]||{};var u=String(v.url||'');if(!u)continue;var fmt=String(v.format||'').toLowerCase();if(fmt==='m3u8')fmt='hls';if(fmt!=='hls'&&fmt!=='mp4')continue;if(u.indexOf('http://')===0)u='https://'+u.substring(7);else if(u.indexOf('//')===0)u='https:'+u;var q=parseInt(v.quality,10);var cand={url:u,format:fmt,label:v.label||String(v.quality||''),quality:isNaN(q)?null:q,headers:{'Referer':ck+'/'}};if(fmt==='hls'&&v.needDecrypt){cand.decrypt={manifest:'@js:/* 清单解密规则 */return ...;',key:'@js:/* 密钥解密规则 */return ...;'};}if(fmt==='hls')out.push(cand);}return out;"
}
```

- `sign`/`ts` 每次播放重新生成；`java.post` 返回对象先判空再 `.body()`，再 `JSON.parse` 进 `try/catch`。
- 候选字段只保留契约里允许的键；`quality` 务必是数字或 `null`（`NaN` 会让排序异常）。
- **HLS 优先、整门课无 HLS 时回退 MP4**：先把 MP4 收集到另一个数组，HLS 为空时才返回；
  不要在同一数组里混排导致多清晰度被单条直链挤掉。
- `http://` CDN 必须实测 HTTPS 可用后再统一升级（内核只接受公网 HTTPS）。
- 需要响应头才能过 CDN 时只写 `Referer` / `Origin` / `x-*` 等白名单项，不放 Cookie。

---

## 五、响应解密钩子模式

适用：清单响应/密钥响应本身是 `hex(base64(iv||ct))` 等格式（**不是**标准 `#EXT-X-KEY` 分片加密）。

```js
// decrypt.manifest：result 为响应原文；返回明文 m3u8 文本
@js:var s=String(result==null?'':result).trim();if(!s)return '';
try{
  var hx=java.hexDecodeToByteArray(s);                              // hex -> ASCII 文本字节
  if(!hx||hx.length<32)return '';
  var raw=java.base64DecodeToByteArray(java.bytesToStr(hx,'utf-8'));// base64 -> iv||ct
  if(!raw||raw.length<32)return '';
  var iv=Packages.java.util.Arrays.copyOfRange(raw,0,16);
  var ct=Packages.java.util.Arrays.copyOfRange(raw,16,raw.length);
  var ks=/* 16 字节 ASCII 密钥，可按 videoId 尾段 + 时间桶 + 年份在 streams 阶段拼成字面量 */;
  var t=java.createSymmetricCrypto('AES/CBC/PKCS5Padding', java.strToBytes(ks), iv).decryptStr(ct);
  return String(t||'');
}catch(e){return '';}
```

- `decrypt.key` 同理，但返回值必须是 16 字节：可直接返回字节数组，或返回 32 位十六进制字符串，
  或返回明文密钥字符串（UTF-8 恰好 16 字节）。参考实现取解密明文的前 32 位 hex。
- 钩子参数（videoId、时间窗公式）在 `streams` 阶段写入规则串字面量；钩子内部不要再发请求。
- 先在 Node/Python 独立探针里跑通同一算法（hex→base64→切 IV→AES→首个 `}` 截断），再搬进 `@js:`。
- 钩子必须真在候选流上（`Video.Debug.Run` 的 `result[].decrypt` 可见）；返回空会得到
  `MEDIA_DECRYPT_FAILED`（manifest）或 `MEDIA_KEY_ERROR`（key）。
- 声明 `manifest` 钩子后，代理不再按上游 `Content-Type` 判 HTML（站点常把密文响应标 `text/html`）；
  解密后的明文 key 会进磁盘缓存，分片仍由 hls.js 用该 key 解。

---

## 六、常见坑

- **`content-type: text/html` 的清单**：可能只是密文，先看响应体是不是 `#EXTM3U` 明文；不是则考虑解密钩子。
- **`http://` CDN**：内核会以 `MEDIA_SOURCE_INVALID` 跳过；升级 HTTPS 前用探针确认 CDN 接受 HTTPS。
- **`flv`**：播放器不支持，书源侧过滤，不要交给内核报错。
- **登录 ≠ 有数据**：列表为空先看接口类型（选课 vs 加入学习）与必需的 `uid` 参数。
- **详情缓存**：`Video.Detail` 默认命中 `video_episodes` 缓存，调规则验证时记得传 `refresh=true`；
  发现分类有落盘缓存，改 `exploreUrl`/列表规则后 `Video.ClearExploreCache`。
- **生成器与产物**：若书源 JSON 由 `tmp/` 下脚本生成，改生成器后必须重新执行生成并写入数据目录，否则改的只是脚本。
