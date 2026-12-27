---
name: legado-align-upstream
description: 对照 Kotlin 原版 legado 核实行为语义的流程。当用户说"按原版实现"、"原软件是不是支持"、"这个行为对不对"，或要判断某个限制是移植缺失还是有意偏离时使用。禁止在未读原版的情况下把能力缺口解释成"既有语义限制"。
---

# 语义对齐原版

> 本项目的语义基准是 **Kotlin 原版 legado**，但它不在当前分支。任何"是不是该这样"的问题，
> 答案只能来自原版源码，不能来自直觉、也不能来自本文档里以前写过的结论——**以前写下的结论也可能
> 是错的**（本项目已发生过一次：把原版完整支持的能力误记为"既有语义限制"，导致文档也跟着错）。

## 目录

- [1. 何时必须做](#1-何时必须做)
- [2. 拉取原版](#2-拉取原版)
- [3. 定位实现](#3-定位实现)
- [4. 判定三分类](#4-判定三分类)
- [5. 常见误判与教训](#5-常见误判与教训)
- [6. 收尾](#6-收尾)

## 1. 何时必须做

满足任一条，**先读原版，再动手**：

- 用户提到"原版 / 原软件 / Kotlin 版 / 老版本"是否支持某写法。
- 要新增一条"本项目不支持 X"的文档限制或报错分支。
- 修 bug 时想归因为"设计如此"。
- 改 `legado_core` 里带 `对齐原版` / `同原版` 注释的代码。

**反面判据**：如果结论是"我们做不到是因为架构限制"，那基本是没读原版。真·架构限制要能指出原版
用了哪项 Flutter/Dart 拿不到的能力（极罕见），并写进 `docs/flutter-全量迁移规划.md` 的已知缺口。

## 2. 准备原版 worktree

在**仓库根目录**执行（下面的 `..` 一律相对仓库根，不依赖机器上的绝对位置）：

```bash
# 先检测，已存在则直接复用；用完后不要销毁
test -d ../legado-original || git worktree add ../legado-original upstream-original
# 需要看 fork 自研的 Kotlin cli/ 时（upstream-original 没有）：
test -d ../legado-master || git worktree add ../legado-master master
```

- **复用优先**：worktree 常驻仓库外、跨会话保留。每次使用前先 `git worktree list` 或 `test -d` 检测；已存在则直接使用，不要重复 `add`。
- **用完不销毁**：**禁止执行 `git worktree remove`**，避免下次重复检出与丢失查阅状态。
- worktree **放在仓库外**（`../legado-original`），不要嵌套进工作区，否则会被当成源码扫描进来。
- 只读查阅，**绝不把原版代码合回本分支**；若 worktree 存在，可先用 `git -C ../legado-original status --porcelain` 确认无本地改动。

## 3. 定位实现

原版源码在 worktree 目录 `../legado-original/app/src/main/java/io/legado/app/`。
**按内容搜，不要凭目录名猜**：

| 要查的东西 | 起点 |
| --- | --- |
| 书源规则求值 | `grep -rn "class AnalyzeRule" --include=*.kt` |
| 单个规则类型（CSS/JSONPath/XPath/正则） | `model/rule/` 下的 `HtmlRule`/`JsonRule`/`XPathRule`/`RegexRule`/`DefaultRule` |
| 正文/目录/详情抓取链路 | 搜 `webBook` 包与 `BookChapterList` / `BookContent` |
| 书源字段定义与默认值 | `BookSource.kt`、`Book.kt` 等 `data/entities/` |
| 正则常量、图片处理 | 搜 `AppPattern`、`HtmlFormatter` |
| UI 交互细节（点击区域、返回键、朗读） | `ui/` 下按页面名搜 |
| 缓存/进度/数据库 | `data/` 的 repository + `help/` 的 `CacheManager` / `SharedPreferences` |

先搜到 Kotlin 的类或函数，再反推 Dart 侧对应文件（`legado_core/lib/src/` 下目录名基本对齐：
`domain` / `rules` / `service` / `net` / `js` / `format` / `store`）。

读代码时注意区分：**原版也有 bug**，且原版注释里常有"为什么这么写"的线索，比字段名有价值。

## 4. 判定三分类

读完原版必须落到其中一类，并在改动处或提交说明里写清是哪一类：

| 分类 | 含义 | 处理 |
| --- | --- | --- |
| **移植缺失** | 原版支持，我们没实现或实现错 | 按原版补；同时排查所有同源出口，一并修 |
| **有意偏离** | 原版行为不适合本平台，或 Flutter 侧有更合适的等价物 | **必须在代码注释 + 文档里写明偏离理由与原版行为**，否则下一个人会当成 bug 改回去 |
| **原版 bug** | 原版自身有问题（崩溃、明显逻辑错） | 不跟随，记录在文档的"已知差异"；不要静默改掉 |

"移植缺失"是最常见的，也最容易漏：**修一处要查全部同源出口**。例如正文图片头的解析逻辑同时存在
于领域抓取、EPUB 导出、App 正文压平三处，只改一处就会在导出时再次截断。

## 5. 常见误判与教训

- **"属性正则解析不了 `src="URL,{...}"`，这是既有语义限制"** —— 错。原版 `AppPattern.imgPattern`
  用可选分支专门支持"值内裸双引号且以 `}` 结尾"，`HtmlFormatter.formatImagePattern` 另有带参数分支
  按 `\s*,\s*(?=\{)` 切 URL 与选项。我们当时用了 `src="([^"]*)"`，是自己的实现缺陷。
- **"`getString` 就该还原 HTML 实体"** —— 原版正文求值走 `getString(rule, unescape=false)`，
  还原实体反而会让 `&quot;` 提前收尾、截断标签。我们后来补了 `getStringUnescaped`。
- **"JSONPath 不补 `$` 也能跑"** —— 原版会补。不补就静默 0 条，症状表现为"列表退化成按详情解析"，
  根因离表象很远。
- **挑战页判定** —— 原版认 `cf-mitigated: challenge` 响应头，不是看状态码或 `Server` 字段。

教训可以归纳成一句：**症状相似不代表根因相同；先看原版怎么写的，再解释我们看到的现象**。

## 6. 收尾

1. 改动落地后按 `legado-build-verify` 跑全量基线。
2. 若是"移植缺失"，同步更新受影响文档（`docs/书源字段表.md` 的实现支持状态、`docs/书源语法文档.md`、
   `AGENTS.md` 的相关约定）。
3. 若是"有意偏离"或"原版 bug"，写进 `docs/flutter-全量迁移规划.md` 的差异记录，注明原版行为。
4. **保留 worktree**，不执行 `git worktree remove`；下次使用前先检测是否已存在，存在则直接复用。
