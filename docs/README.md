# 项目文档索引

本目录保存项目级的规划、契约、制作指南与站点研究笔记。改动接口/协议前先改对应契约文档，再改实现与测试。

## 规划与架构

| 文档 | 内容 |
| --- | --- |
| `docs/flutter-全量迁移规划.md` | Flutter 主线迁移计划、里程碑、功能缺口、换机构建踩坑（§八） |
| `docs/书源与视频源统一架构分析.md` | 书源（文本/漫画）与视频源的异同、共用资产、重复实现清单与合并方案（管理面统一、分表保留、运行面分流） |
| `docs/架构与实现审查建议.md` | 架构、实现逻辑、功能规划与工程治理审查结论及 P0/P1/P2 整改建议 |
| `docs/软件使用文档.md` | 应用功能与使用说明 |

## 书源

| 文档 | 内容 |
| --- | --- |
| `docs/agent-源调试与编辑指南.md` | **Agent 独立作业手册**：仅凭 GitHub Release 的 legado CLI 完成语法校验、原始请求/返回与每步输出解读、源创建与编辑、交付；含源语法与字段参考文档索引（§9） |
| `docs/书源语法文档.md` | 书源语法手册：规则表达式、变量与宿主 API、登录反爬、图片解密 |
| `sources/docs/书源笔记/README.md` | 书源站点研究笔记索引；每个源的结构、接口与维护记录 |
| `legado-flutter/docs/书源字段表.md` | 书源字段完整契约、默认值与实现支持状态（实现真源旁） |

## 视频源

| 文档 | 内容 |
| --- | --- |
| `docs/视频源制作指南.md` | **制作方法与标准**：原则、心智模型、八步流程、各阶段写法标准、错误与症状、交付清单 |
| `docs/视频源字段表.md` | VideoSource JSON 契约：顶层字段、规则块、`streams` 候选流、解密钩子、登录、错误码、调试流程 |
| `docs/视频源实现方案.md` | 实现架构、核心数据结构、回环媒体代理、RPC 契约与测试验收 |
| `docs/视频源支持规划.md` | 需求调研、参考项目对比、目标架构与决策记录 |
| `docs/视频播放原生方案对比.md` | 播放内核选型对比（WebView + hls.js 等原生方案） |
| `sources/docs/视频源笔记/README.md` | 视频源站点研究笔记索引（签名算法、解密流程、已知坑） |

## 作业指导（Agent Skill）

可执行流程、命令矩阵与红线在 `.agents/skills/`，入口见 `.agents/skills/README.md`；
项目级硬约定见仓库根 `AGENTS.md`。

| Skill | 覆盖 |
| --- | --- |
| `legado-source-authoring` | 书源与视频源的制作、调试、验收（含 `references/patterns.md`、`references/video-sources.md`） |
| `legado-rule-engine-dev` | 规则引擎语法与求值语义 |
| `legado-core-module-dev` | 内核 RPC/service/DAO/表结构扩展 |
| `legado-reader-dev` | 阅读器布局、分页、跨章、进度、TTS、漫画 |
| `legado-build-verify` | 构建、测试、analyze、安装与发布验证 |
| `legado-align-upstream` | 对照 Kotlin 原版核实语义 |
