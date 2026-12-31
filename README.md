# Legado（Flutter 版）

一款开放式阅读器的 Flutter 全量重写实现：以**纯 Dart 内核 + Flutter UI** 读取原版 Legado 的书源，
支持 Android 与 Windows / Linux / macOS 桌面平台，功能与原版对齐。

本软件本身不内置书籍内容，而是通过**书源**（JSON 规则）从网站抓取小说、漫画、有声书，
也支持导入本地 TXT / EPUB / PDF / 漫画压缩包。

> 本软件仅供个人学习、研究与技术交流使用。请遵守相关网站条款与当地法律，尊重版权。
>
> 本分支由 AI 辅助开发，详见文末「AI 开发声明」。

---

## 一、项目结构

这是一个 pub workspace，一个 lockfile 管理三个包：

```
legado-flutter/
├── packages/
│   ├── legado_core/    # 纯 Dart 内核：领域模型、书源规则引擎、网络、持久化、服务层
│   │                   #   ⚠️ 禁止 import flutter / dart:ui（测试强制）
│   └── legado_cli/     # CLI 宿主：dart run legado_cli:legado，无 UI 直接跑内核
└── app/                # Flutter 应用（Android / Windows / Linux / macOS），只负责 UI 与平台通道
```

- `app/`（Kotlin 原版）与其它的原版代码**不在本分支**；本分支只包含 Flutter 主线。
- 全部具体书源 / 视频源与站点笔记在根目录 `sources/`，为私有 git submodule（`bingxl/legado-private-sources`）；
  以后制作、编辑的源一律落在该 submodule 中。克隆后需执行 `git submodule update --init --recursive`。
- 文档：
  - `docs/README.md` —— 文档总索引
  - `docs/软件使用文档.md` —— 终端用户使用说明
  - `docs/书源语法文档.md` —— 书源编写完整语法
  - `docs/视频源制作指南.md` —— 视频源制作方法、流程与验收标准
  - `docs/视频源字段表.md` —— 视频源字段契约、解密钩子与错误码
  - `docs/flutter-全量迁移规划.md` —— 迁移计划与实现状态
  - `legado-flutter/docs/书源字段表.md` —— 书源字段完整契约
  - `legado-flutter/docs/方法契约表.md` —— 内核 RPC 方法契约
  - `sources/docs/书源笔记/`、`sources/docs/视频源笔记/` —— 各源站点结构、接口与已知坑（备注字段的详细版）

---

## 二、与上游原版 Legado 的关系

本项目是 [gedoor/legado](https://github.com/gedoor/legado) 的一个 fork，分支为 `flutter`。

| 参考对象 | 位置 | 说明 |
| --- | --- | --- |
| **上游原版项目** | https://github.com/gedoor/legado | Kotlin Android 应用，书源规则与语义的**权威基准** |
| 上游快照 | 本仓库 `upstream-original` 分支 | gedoor/legado @ `a694b9c` 的原始代码快照 |
| fork 主分支 | `master` / `origin/master` | 保留上游形态（含自研的 Kotlin `cli/`） |
| 当前主线 | `flutter` 分支 | 本仓库的默认开发分支，只含 Flutter 实现 |

**语义对齐原则**：书源规则引擎的行为以原版 Kotlin 为准（解析、URL、JS 扩展等逐条对齐）。
由于原版代码不在本分支，需要对照语义时用 git worktree 拉取查阅，不要把原版代码合回本分支：

```bash
# 先检测，已存在直接复用；用完不要销毁，常驻以便跨会话查阅
test -d ../legado-original || git worktree add ../legado-original upstream-original   # 原版 Android / 规则引擎 / Gradle
test -d ../legado-master || git worktree add ../legado-master master                 # 仅当需要看 Kotlin cli/ 时
```

书源 JSON 与原版 100% 兼容：原版导出的 `bookSource.json` 可原样导入使用。

---

## 三、功能特性

- **书源驱动**：搜索、发现、详情、目录、正文全由书源规则定义，兼容原版书源。
- **多内容类型**：文本小说、图片漫画、有声书、下载站；本地 TXT/EPUB/PDF/漫画包导入。
- **阅读器**：分页 / 滚动双模式、章末衔接、预取缓存、目录与书签、图片分带还原。
- **朗读**：系统 TTS，前台保活，后台持续播放。
- **登录与反爬**：内置 WebView 支持网页登录、Cloudflare 人机验证、Cookie 结构化导入。
- **数据管理**：书架分组、WebDAV 备份、替换净化规则、RSS 订阅、缓存过期策略。
- **跨平台**：Android（arm64-v8a / armeabi-v7a / x86_64）与 Windows / Linux / macOS 桌面版。

---

## 四、开发指南

### 4.1 环境要求

| 组件 | 版本 | 说明 |
| --- | --- | --- |
| JDK | 25 | Gradle daemon 与 Android 构建任务 |
| Dart / Flutter | SDK ^3.10.0；当前工具链 Flutter 3.50.4 / Dart 3.14.4 | 版本以 `AGENTS.md` 与 `legado-flutter/docs/ai-dev-环境配置.md` 为准 |
| Android SDK | NDK 29.0.14206865、CMake 3.22.1 | 仅 Android 构建需要 |
| Windows 构建 | WebView2 Runtime、`nuget` 在 PATH | 仅 Windows 桌面构建需要 |
| Linux 构建 | clang、cmake、ninja、pkg-config、libgtk-3-dev、liblzma-dev | 仅 Linux 桌面构建需要 |
| macOS 构建 | Xcode（插件走 Swift Package Manager，无需 CocoaPods） | 仅 macOS 桌面构建需要 |

Windows 上的 Gradle daemon JVM 由 `app/android/gradle/gradle-daemon-jvm.properties` 固定为 25，
换机器只需装任一 JDK 25。Windows 桌面构建依赖 NuGet 拉 WebView2/WIL/CppWinRT，
VS 2026 (MSVC 14.51) 需在 CMake 里抑制 `<experimental/coroutine>` 弃用错误
（已配置在 `app/windows/CMakeLists.txt`）。

### 4.2 取依赖

在 workspace 根目录一次取齐三个包的依赖：

```bash
cd legado-flutter
dart pub get
```

sqlite3 分平台取源：Android 用 `third_party/sqlite` 的 amalgamation 本地编译
（系统 `libsqlite3.so` 不对应用开放）；其它平台默认用系统库（Windows 用
`winsqlite3.dll`，Linux 需 `libsqlite3-dev`，macOS 用系统 `libsqlite3.dylib`），不下载。
Linux 发布包在发布工作流构建前临时切到 `linux: source`，产物自带 `libsqlite3.so`，
用户无需安装开发包。换机构建的常见坑见 `docs/flutter-全量迁移规划.md` §八。

### 4.3 运行与测试

```bash
cd legado-flutter

# 内核（纯 Dart，不需要 Flutter）
dart test -j 1 packages/legado_core           # 内核全量测试
dart test -j 1 packages/legado_core/test/no_flutter_import_test.dart  # 内核纯净性检查
dart run legado_cli:legado info                # CLI 冒烟（列内核信息）
dart run legado_cli:legado methods             # 列出内核 RPC 方法
dart run legado_cli:legado --help              # 查看全部命令

# 应用
cd app
flutter test                                   # 应用测试
flutter analyze                                # 静态检查（要求 0 error）
```

**提交前基线**：core 全量 `dart test` 全绿 + app `flutter test` 全绿 + `flutter analyze` 零 error。

### 4.4 构建

```bash
cd legado-flutter/app

flutter build apk --debug --target-platform=android-arm64   # Android debug（只打 arm64，加速）
flutter build apk --release --split-per-abi                 # Android 分架构 release APK
flutter build apk --release                                 # Android universal APK
flutter build windows --release                             # Windows x64 便携包
flutter build linux --release                               # Linux x64 便携包
flutter build macos --release                               # macOS 应用（legado.app）
```

CLI 独立产物（与 App 共用同一内核）：

```bash
cd legado-flutter/packages/legado_cli
dart build cli -t bin/legado.dart -o <输出目录>            # 产物在 <输出目录>/bundle/{bin,lib}
```

- debug 构建在 `app/android/app/build.gradle.kts` 里限制了只打 arm64-v8a，
  避免把三套 ABI 的 `.so` 都塞进去（可省约 66 MB）。
- 产物位置：`app/build/app/outputs/flutter-apk/`、`app/build/windows/x64/runner/Release/`、
  `app/build/linux/x64/release/bundle/`、`app/build/macos/Build/Products/Release/legado.app`。
- Linux / macOS 桌面版不打包内嵌 WebView（Linux 上游 `flutter_inappwebview_linux` 依赖的
  WPE WebKit 在 Ubuntu 24.04 官方源已移除；macOS 上游实现在新版 Xcode SDK 下编译失败且尚未
  接入验证；根 `pubspec.yaml` 用 `third_party/flutter_inappwebview_linux_stub` /
  `third_party/flutter_inappwebview_macos_stub` 占位）。需要网页验证 / 网页登录的书源在
  这两个平台走「复制地址 + 粘贴请求头」兜底。
- 也可在仓库根用 `Taskfile.yml`（`task` 命令）或 `scripts/build.ps1` 一键构建：
  `task apk:armv8`（默认）、`task apk:install`（构建并安装到已连设备）。

### 4.5 发布

`.github/workflows/flutter-release.yml` 在 `flutter` 分支打 tag 时自动构建并发布到 GitHub Release：

- **Android**：universal + 分架构 APK（不提供 CLI）。
- **Windows / Linux / macOS**：应用软件包（`legado-flutter-<version>-<platform>-<arch>.zip|tar.gz`）
  与 CLI 产物（`legado-cli-<version>-<platform>-<arch>.zip|tar.gz`）。CLI 包内为 `bin/legado`
  与 `lib/`（QuickJS 桥接库；Linux 另含随包 SQLite），必须保持同级目录结构。

版本号取自 tag（`vX.Y.Z` 或 `vX.Y.Z+build`），会写回 `app/pubspec.yaml` 的 version。

### 4.6 开发约定

- 新功能只落在 `legado_core` / `legado-flutter/app`；内核与 UI 之间走统一 RPC 入口。
- `legado_core` 禁止依赖 Flutter；内核可脱离 UI 在 CLI 中独立运行（"CLI 能跑 = App 能跑"）。
- 书源规则语义以原版 Kotlin 为准（见 §二）。
- 临时文件统一放仓库根 `tmp/`（已 gitignore），不要散落在源码目录。
- 提交信息遵循 Commitizen conventional 格式。

---

## 五、快速上手（用户）

1. 「我的 → 书源管理」导入书源（文件或订阅 URL）。
2. 底部「搜索」输入书名，选书源搜索。
3. 进入详情 →「加入书架」→「开始阅读」。

详细使用见 `docs/软件使用文档.md`。

---

## 六、许可与致谢

- 本项目为 [gedoor/legado](https://github.com/gedoor/legado) 的 Flutter 重写分支，
  规则语义、书源格式与产品设计均源自原版，特此致谢。
- 许可证见 `LICENSE`（沿用上游项目许可证）。
- 书源由社区贡献，版权归各自作者所有。

---

## 七、AI 开发声明

本仓库 `flutter` 分支（纯 Dart 内核 + Flutter UI 的重写实现）由 AI 辅助开发完成，特此如实说明：

- **代码与文档**：绝大部分实现代码、书源语法文档、软件使用文档及本 README 由 AI 编写，经人工审阅后合入。
- **语义基准**：书源规则引擎的行为以原版 Legado（Kotlin，见 `upstream-original` 分支）为准逐条对齐，AI 产出不得偏离原版语义。
- **质量验证**：每次改动均通过内核全量测试（`dart test`）、应用测试（`flutter test`）与静态分析（`flutter analyze` 零 error）基线校验，不因 AI 生成而降低标准。
- **人工把关**：功能取舍、架构决策、代码审阅与最终发布均由项目维护者确认；AI 仅作为开发辅助，不对运行结果承担最终责任。

本声明用于说明本分支的开发方式，供使用者与贡献者了解代码来源。
