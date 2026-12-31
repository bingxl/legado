# 项目 Skill 索引

本目录是 legado 的**项目级 skill**（`.agents/skills/`），供任意 Agent 加载使用。
每个 skill 是一个可执行作业指导，不是文档——它给的是**顺序、关卡、命令、以及"改错会怎么坏"**。
静态事实（字段表、制作指南、站点笔记）在 `docs/` 与 `legado-flutter/docs/`，skill 只指路不复述。

## 六个 skill

| Skill | 何时加载 | 覆盖 |
| --- | --- | --- |
| [`legado-build-verify`](legado-build-verify/SKILL.md) | 打 APK、跑测试、analyze、装手机、Windows 构建、任何构建失败 | 命令矩阵、回归基线、versionCode、失败速查 |
| [`legado-align-upstream`](legado-align-upstream/SKILL.md) | "原版是不是支持"、判断限制是移植缺失还是有意偏离 | worktree 取原版、定位映射、三分类判定 |
| [`legado-core-module-dev`](legado-core-module-dev/SKILL.md) | 新增/修改内核 RPC 方法、service、DAO、表结构 | 6 处改动清单、参数/DTO/错误约定、CLI 验证 |
| [`legado-rule-engine-dev`](legado-rule-engine-dev/SKILL.md) | 新增规则语法、修求值语义、规则不命中 | 求值管线、模式判定、14 条语义陷阱 |
| [`legado-reader-dev`](legado-reader-dev/SKILL.md) | 改阅读页、分页、滚动、跨章、进度、TTS、漫画 | pageOffset 模型、跨章时序、手势、7 个回归测试 |
| [`legado-source-authoring`](legado-source-authoring/SKILL.md) | 写/修书源、搜索 0 条、正文空、图片 403 / 错位、CF 验证；写/修视频源、取流失败、选集空、清单/密钥解密、播放异常 | 书源七步流程、调试三板斧、症状速查、反爬、图片链路；视频源四段链路、选流/解密钩子标准、回环验证 |

## 典型任务 → skill 组合

| 任务 | 加载顺序 |
| --- | --- |
| 修一个书源 | `legado-source-authoring` §0–7 → （语义疑问时）`legado-align-upstream` → `legado-build-verify` |
| 写/修一个视频源、排查取流或播放失败 | `legado-source-authoring` §8 + `references/video-sources.md` → `docs/视频源制作指南.md` → `legado-build-verify` |
| 给内核加一个能力 | `legado-align-upstream`（确认原版）→ `legado-core-module-dev` → `legado-build-verify` |
| 支持一种新的书源语法 | `legado-align-upstream` → `legado-rule-engine-dev` → （会改到正文时）`legado-source-authoring`§6 → `legado-build-verify` |
| 改阅读器交互 | `legado-reader-dev` → `legado-build-verify` |
| 只是要出个包 | `legado-build-verify` |

## 全局红线

**编写 / 调试 / 测试书源与视频源时禁止修改项目代码**（`legado_core`、`legado-flutter/app`、`scripts/`、`docs/`），
只允许改 `sources/*.json` 与 `tmp/` 里的探针。确认根因是内核/应用 bug 或缺通用能力时，
**先提交"代码更改计划"（根因证据 / 影响面 / 拟改文件与语义 / 回归测试点）并等用户确认**，
未确认前不得动手。细则见 `legado-source-authoring` §0 与 `AGENTS.md` Skills 一节。

## 与其他文档的分工

skill **不重复**已有文档，只指路：

| 想知道 | 去哪 |
| --- | --- |
| 项目结构、构建环境、全局约定 | 仓库根 `AGENTS.md` |
| 文档总目录 | `docs/README.md` |
| 书源字段完整契约、默认值、实现支持状态 | `legado-flutter/docs/书源字段表.md` |
| 书源语法手册 | `docs/书源语法文档.md` |
| 视频源字段契约、错误码、解密钩子 | `docs/视频源字段表.md` |
| 视频源制作方法、流程与验收标准 | `docs/视频源制作指南.md` |
| 视频源站点研究笔记 | `sources/docs/视频源笔记/README.md` |
| 书源/视频源站点研究笔记 | `sources/docs/书源笔记/README.md` |
| 内核方法名与参数 | `legado-flutter/docs/方法契约表.md`（唯一契约） |
| 服务层写法约定 | `legado-flutter/docs/服务层约定.md` |
| 多 Agent 目录所有权 | `legado-flutter/docs/并行开发契约.md` |
| 历史踩坑结论 | 项目 `MEMORY.md` |

判断是否有内容该进 skill：**"下次还会不会按同样顺序再做一遍，且中间有关卡会失败"**。
是 → skill；只是静态事实 → 文档。

## 维护约定

- 目录名与 frontmatter `name` 保持一致。
- 新增 skill：同步更新本索引与 `AGENTS.md` 的 Skills 一节。
- skill 里出现的命令必须实测可用；路径必须相对仓库根写清。
- 沉淀自一次真实错误的条目，要写**症状 → 根因 → 正确做法**三件套，只写结论下次照样踩。
- **改完跑一次结构校验**（检查 frontmatter、目录名一致、markdown 断链、反引号里的路径是否还在）：

  ```bash
  python .agents/skills/check_skills.py -v
  ```
