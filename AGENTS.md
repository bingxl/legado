# AGENTS.md

> **本仓库只保留两条分支**：
> - `master` —— Flutter 主线：`legado-flutter/`（纯 Dart 内核 + Flutter 应用），全量重写阅读器功能，
>   不携带任何 Kotlin 原版代码、文档或构建体系。
> - `upstream-original` —— 上游 gedoor/legado 原版快照（含 `app/`、`modules/`、Gradle 体系及原版文档），
>   仅作功能与语义基准保留。
>
> **原软件（Kotlin 原版 legado，119k 行）不在 `master`**。需要对照原版语义时，先检测 worktree 是否存在，
> 不存在再拉取；用完后不要销毁，也不要把原版代码合回 `master`：
> ```bash
> test -d ../legado-original || git worktree add ../legado-original upstream-original   # 原版 Android/规则引擎/Gradle
> ```
> worktree 常驻仓库外（如 `../legado-original`）跨会话复用，禁止执行 `git worktree remove`；也不要嵌套进本工作区，避免被当成源码扫描进来。
>
> **仓库结构**：
> - `legado-flutter/packages/legado_core` —— 纯 Dart 内核（领域模型、书源规则引擎、持久化、服务层），
>   **禁止 import flutter**；由 `test/no_flutter_import_test.dart` 强制检查。
> - `legado-flutter/packages/legado_cli` —— CLI 宿主，可用 `dart run legado_cli:legado` 直接跑内核。
> - `legado-flutter/app` —— Flutter 应用（Android / Windows / Linux）。
> - `sources/` —— 私有 git submodule（`bingxl/legado-private-sources`），存放**全部具体书源/视频源 JSON 与站点笔记**
>   （含 `sources/docs/书源笔记/`、`sources/docs/视频源笔记/`）；以后制作、编辑的源只在此 submodule 内进行，
>   改完在 submodule 内提交，再回主仓库更新 gitlink。
> - `docs/flutter-全量迁移规划.md` —— 迁移计划、里程碑与功能缺口（含换机构建 §八）。
>
> 历史栈已从仓库移除：`legado-go/`、`core/`、`hosts/`、`desktop/`（Go/Wails）、
> Kotlin 原版 `app/`、`modules/`、`cli/` 与 Gradle 体系、书源研究文档与逆向工具。
> 遇到提到 desktop / hosts / `go build` / `wails3` / `task` / `gradlew` / 原版 `app/` 的历史资料，
> 一律视为**已移出本仓库**，仅作参考；原版 Kotlin 源码可按上文 worktree 方式到 `upstream-original` 查阅。

## Project Overview

Legado 是一个小说/电子书阅读器。`master` 以 Flutter 全量重写原 Kotlin 版全部功能：
业务与非 UI 逻辑沉淀在纯 Dart 内核 `legado_core`，Flutter 应用只负责 UI 与平台通道。
测试基线与语义对齐仍以 Kotlin 原版为准，但**原版源码不在 `master`**——需要核对时按顶部
worktree 方式拉取 `upstream-original`。

## Build Commands

### 构建环境（Java 25 / Flutter 3.50）

Flutter 的 Android 构建走 Gradle，因此仍需 JDK 25；版本组合已实测通过：

| 组件 | 版本 | 说明 |
|---|---|---|
| JDK | 25 | Gradle daemon 与 Android 构建任务都用它 |
| Gradle | 9.5.0 | Flutter 3.50 的插件要求 ≥ 9.3.1；AGP 9.3.1 的官方最低 Gradle 是 9.5.0 |
| AGP / Kotlin | 9.3.1 / 内置 2.4.10 | `android/settings.gradle.kts`；**已迁到 Built-in Kotlin**（`android.builtInKotlin=true`，不再应用 KGP）。Flutter 插件要求 AGP ≥ 9.1.1、KGP ≥ 2.4.10 |
| Dart / Flutter | SDK ^3.10.0 | `legado-flutter/pubspec.yaml` 钉住；当前工具链 Flutter 3.50.4 / Dart 3.14.4 |

- **升级 Flutter 后要重查这组下限**：Flutter Gradle 插件在应用插件时就校验
  Gradle / Java / AGP / KGP / minSdk 的最低版本（`DependencyVersionChecker`），版本不匹配直接抛
  `DependencyValidationException`，比编译错误更早出现。
- **Built-in Kotlin（AGP 9）**：`android/gradle.properties` 写 `android.builtInKotlin=true`，
  app 的 `build.gradle.kts` 与 `settings.gradle.kts` 都不再声明/应用 `kotlin-android`（KGP）；
  `android.newDsl=false` 仍保留。任何插件只要仍 `apply plugin: 'kotlin-android'`，内置 Kotlin 下
  就会编译失败——构建日志已不再打 KGP 警告（Flutter 3.50 还在打旧警告时可用它列名单）。
  当前唯一需要 fork 的是 `flutter_tts 4.2.5`：源码在 `legado-flutter/third_party/flutter_tts/`，
  `app/pubspec.yaml` 用 `dependency_overrides` 指过去，仅搬运其 `android/build.gradle` 到内置 Kotlin；
  上游迁移后可删 override。
- **AGP 9 需要 Android SDK Build Tools 36.0.0**（`android_file_picker` 等插件子项目会解析它）。
  换机器若报 `Failed to find Build Tools revision 36.0.0`，用
  `sdkmanager --install "build-tools;36.0.0"` 补齐；compileSdk 36 对应 `platforms/android-36`。

- **daemon JVM 由仓库固定，且只认一个 JDK**：Flutter 宿主
  `legado-flutter/app/android/gradle/gradle-daemon-jvm.properties` 写
  `toolchainVersion=25` + `toolchainVendor=ORACLE`。`gradle.properties` 里**不写**
  `org.gradle.java.home`（两处声明并存时后者优先，会造出 "toolchain 要 25 / java.home 给 21"
  的矛盾）。`JAVA_HOME` 指向别的版本也不会偷偷换 JDK。
  - 钉 vendor 的原因：本机同时存在 Android Studio 自带的 JBR 25（JetBrains）与 Oracle JDK 25。
    只写版本号时 Gradle 会复用已有 JBR daemon（版本相符、vendor 不限），于是两套 25 的 daemon
    并存、来回重建；钉 ORACLE 后只认 Oracle 那一个。
  - 换机器：装任一 Oracle JDK 25；若用其它发行版，把 `toolchainVendor` 改成对应枚举名
    （ADOPTIUM / AMAZON / AZUL / MICROSOFT / JETBRAINS / TENCENT …）。
  - Android Studio 里构建时，IDE 的 Gradle JDK 设置会覆盖上述 criteria，
    需在 `Settings > Build > Build Tools > Gradle > Gradle JDK` 手动选同一个 JDK 25。
- Android 模块的字节码目标保持在 17（D8 不认 class 69）；如构建报
  `Inconsistent JVM-target compatibility`，在 `legado-flutter/app/android/app/build.gradle.kts`
  显式钉 `jvmTarget = JVM_17`。Kotlin 原版的对应约束见 `upstream-original` 分支，`master` 不再构建它。

### Flutter（主线）

`legado-flutter/` 是一个 pub workspace（根 `pubspec.yaml` 为 `legado_workspace`），
一个 lockfile 管 `packages/legado_core`、`packages/legado_cli`、`app` 三个包，避免版本漂移。

```bash
cd legado-flutter
dart pub get                         # workspace 统一取依赖
dart test packages/legado_core       # 纯 Dart 内核全量测试（不需要 Flutter）
dart run legado_cli:legado info      # CLI 冒烟（内核装配成功才有输出）；--help 看全部命令
dart run legado_cli:legado methods   # 列已注册方法（-d Source 按域过滤，域名首字母大写）

cd app
flutter test                         # Flutter 应用测试
flutter analyze                      # 静态检查（要求 0 error）
flutter build apk --debug            # Android debug APK
flutter build apk --release
flutter build windows --release      # Windows 桌面
flutter build linux --release        # Linux 桌面（需在 Linux 上执行）

cd ../packages/legado_cli
dart build cli -t bin/legado.dart -o <输出目录>   # 独立 CLI：<输出目录>/bundle/{bin,lib}
```

仓库根的 `scripts/build.ps1`（跨平台构建）、`scripts/check-methods.ps1`（内核方法名交叉校验）、
`Taskfile.yml`（构建入口）均是 Flutter 栈工具，可直接使用。

- 内核约束：`legado_core` 只能依赖纯 Dart 包，**不得出现 `flutter` / `dart:ui`**；
  新增依赖后跑 `dart test packages/legado_core/test/no_flutter_import_test.dart`。
- sqlite3 分平台取源（见根 `pubspec.yaml` 的 `hooks`）：Android 用 `third_party/sqlite`
  的 amalgamation 本地编译（系统 `libsqlite3.so` 不对应用开放）；其它平台用系统库
  （Windows 用 `winsqlite3.dll`，Linux 需 `libsqlite3-dev`），不下载。Linux 发布打包时由发布工作流临时追加 `linux: source`，
  让产物自带 `libsqlite3.so`（不要永久写进根 pubspec：`dart test` 复用的
  `native_assets.yaml` 里绝对路径指向 `dart run` 的临时目录，bundled 会让 CI 测试解析失败）。
  换机构建坑见 `docs/flutter-全量迁移规划.md` §八。
- **Linux 桌面不打包内嵌 WebView**：上游 `flutter_inappwebview_linux` 依赖的 WPE WebKit
  在 Ubuntu 24.04 官方源已移除。根 `pubspec.yaml` 用 `dependency_overrides` 指向
  `third_party/flutter_inappwebview_linux_stub`（空实现，仅满足插件注册）；
  `WebViewBridge.supported` 不含 Linux，`HeadlessBrowserHost` 在不支持平台不注册宿主处理器，
  验证/登录走「复制地址 + 粘贴请求头」兜底。`Android / Windows / iOS` 仍使用官方实现。
- **debug APK 只打包 arm64-v8a**：`app/android/app/build.gradle.kts` 的 `debug` buildType 配了
  `ndk.abiFilters += "arm64-v8a"`，任何入口（命令行 / IDE Run）的 debug 构建都只含 arm64 的 .so，
  不会再打进 x86_64 / armeabi-v7a 的 `libflutter.so`（合计约 66 MB）。构建命令可加
  `--target-platform=android-arm64` 跳过另两个架构的编译以加速。release 不做此限制。
- 测试基线：**core 全量 `dart test` 全绿、app `flutter test` 全绿、`flutter analyze` 零 error**，
  改动后跑全量再提交。
- **内置 WebView 统一用 `flutter_inappwebview` 6.2.0-beta.3**（钉精确版本）：
  Android 走系统 WebView，Windows 走 WebView2（`CompositionController` 纹理渲染，内嵌进组件树）。
  它是目前唯一「内嵌 + 支持 Windows」的现成方案；`webview_flutter` 不支持 Windows。
  - Windows 构建前置：`nuget` 必须在 PATH（插件 CMake 用 NuGet 拉 WebView2 / WIL / CppWinRT），
    运行时需要 WebView2 Runtime（Win10 1809+ / Win11 自带）。
  - **VS 2026 (MSVC 14.51) 构建坑**：`<experimental/coroutine>` 的弃用被升级为硬错误
    （C2338 / STL1011），而 cppwinrt 会 include 它。已在 `app/windows/CMakeLists.txt` 全局注入
    `_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS` 抑制；插件升级后需复查该定义是否还需要。
  - **读 cookie 必须把 `webViewController` 传给 `CookieManager.getCookies`**：WebView2 的 cookie
    按顶级站点分区存储，不绑定实例只能看到未分区 cookie，登录态会读空（6.2.0-beta.2 修复）。
  - Windows 的 `loadUrl` 映射到 WebView2 `Navigate`，**自定义请求头可能被忽略**（需要
    `NavigateWithWebResourceRequest`）。登录页/验证页在桌面端不要依赖 Referer 等头。

## Architecture

### Modules
- `legado-flutter/packages/legado_core/` — 纯 Dart 内核：`domain`（模型）、`rules`（书源规则引擎）、
  `net`、`js`（QuickJS）、`store`（SQLite/DAO）、`service`（业务服务）、`format`、`kernel`。
- `legado-flutter/packages/legado_cli/` — Dart CLI 宿主，无 UI，直接调内核。
- `legado-flutter/app/` — Flutter 应用：`lib/features/{book,explore,reader,rss,search,settings,shelf,shell,source,tools}`、
  `lib/core`（路由等共享设施）；平台目录 `android/` / `windows/` / `linux/`。

Kotlin 原版的模块结构（`app/`、`modules/book`、`modules/rhino`、`modules/web`、`cli/`）不在 `master`，
需要查阅时用顶部 worktree 方式拉取 `upstream-original`。

## Skills（项目级作业指导）

`.agents/skills/` 下有 6 个项目级 skill，任意 Agent 都可加载。它们给的是**顺序、关卡、
可执行命令，以及"改错会怎么坏"**；静态事实仍以本文与各 `docs/` 为准，不重复。

| Skill | 何时加载 |
| --- | --- |
| `legado-build-verify` | 打 APK、跑测试、analyze、装手机、Windows 构建、任何构建失败 |
| `legado-align-upstream` | "原版是不是支持"、判断某限制是移植缺失还是有意偏离 |
| `legado-core-module-dev` | 新增/修改内核 RPC 方法、service、DAO、表结构 |
| `legado-rule-engine-dev` | 新增书源语法、修规则求值语义、规则不命中 |
| `legado-reader-dev` | 阅读页布局/分页/滚动/跨章/进度/TTS/漫画 |
| `legado-source-authoring` | 编写或调试书源与视频源（搜索 0 条、正文空、图片异常、视频选集为空、取流失败、清单/密钥解密、播放异常、CF 验证） |

完整索引与"任务 → skill 组合"见 `.agents/skills/README.md`。三条硬规则：

- **任何"原版是否支持"的问题，先加载 `legado-align-upstream`**。禁止在未读原版的情况下把
  能力缺口解释成"既有语义限制"——本项目已因此返工过一次。
- **改完代码按 `legado-build-verify` 跑基线**：core 全绿 + app 全绿 + 两侧 analyze 零 error，
  缺一不算完成。
- **编写 / 调试 / 测试书源与视频源期间禁止改项目代码**（`legado_core`、`legado-flutter/app`、
  `scripts/`、`docs/`）。书源/视频源问题的第一嫌疑永远是源本身（选择器、规则、header、内嵌 JSON、
  签名与时间戳、登录态、`decrypt` 钩子）。
  若确认根因是内核/应用的 bug 或缺少通用能力，**先产出"代码更改计划"**（根因证据 +
  影响面 + 拟改文件与语义 + 回归测试点），**交用户确认后再动手**；未获确认前只能改
  `sources/*.json`。计划落地前若源必须绕开，把绕法写进源并标注 TODO 注释性说明。

## Conventions

- **文档与脚本里的路径一律通用**：不得写死本机绝对路径、用户名、设备 IP、SDK/FVM 安装目录
  （如 `/c/Users/<u>/...`、`C:\Users\<u>\...`、`192.168.x.x`、固定版本的 JDK 目录）。
  统一写法：仓库内路径用相对路径（`legado-flutter/`、`../legado-original`），用户目录用 `~` /
  `$env:USERPROFILE`，工具用 PATH 或 `FVM_HOME` / `LEGADO_HOME` 等环境变量，
  运行参数用 `<占位符>` 并说明按当前环境填写。worktree 路径相对仓库根，与机器无关。
  例外：应用 ID / 包名 `flutter.legado.bingxl.cn` 是标识不是路径，保持原样。
- **临时文件统一放 `tmp/`**：任何调试、测试、验证、探针等动作产生的中间文件/临时文件
  （脚本、日志、截图、临时 APK、导出数据、临时数据库、一次性 dart/py 脚本等）一律写到仓库
  根目录 `tmp/` 下（已在 `.gitignore` 忽略），禁止散落在仓库根目录或源码目录。
- **主线用 Flutter + 纯 Dart 内核**：新功能只落在 `legado_core` / `legado-flutter/app`；
  Kotlin 原版已移出 `master`，仅在需要核对语义时按顶部 worktree 方式查阅，不再新增功能。
- **代码只做通用适配，站点/书源独有特性写进书源，不写进软件**（铁律）：App 与内核实现的是
  "适配任意书源"的通用能力，不得为实现某一个站点而在代码里硬编码其域名、CSS 类名、字段名、
  token 键名、接口路径等专属知识。典型反例：在 App 里写死 `localStorage` 的键
  `['access_token','refresh_token']` —— 那只是 alicesw 的约定，换个站点键名就失效。
  正确做法：提供可由书源表达的通用机制（如 `header` 的 `@js:` 用 `java.get('书源自己的键')`），
  把"读哪个键 / 调哪个接口 / 匹配哪个类"交给书源规则决定；书源 JSON 放在 `sources/`，
  站点改动只改书源、不改代码。判断标准：一段逻辑若换个书源就不成立，它就不该出现在代码里。
- **书源 `bookSourceComment` 与视频源 `videoSourceComment` 只写维护要点**：站点形态 + 接手必须知道的坑，
  ≤ 200 字符；**不写**排查过程、修复记录、实测流水账、字段教程、机器环境信息。详细研究笔记落
  `sources/docs/书源笔记/<源名>.md` 或 `sources/docs/视频源笔记/<源名>.md`（临时探针在 `tmp/`），不要塞进 JSON。
  规则与示例见 `legado-source-authoring` skill §0.1。
- **视频源**：字段契约见 `docs/视频源字段表.md`，制作方法、流程与验收标准见 `docs/视频源制作指南.md`，
  站点研究笔记见 `sources/docs/视频源笔记/`；作业指导见 `legado-source-authoring` skill §8 与
  `references/video-sources.md`。视频源与书源共用规则引擎、CookieStore 与同一条铁律
  （站点知识只进源，不得写进内核/应用）。
- **请求头只有一个合并点，三层 + 一条旁路**（HTTP 与图片同一套，改一处必查另一处）：
  优先级由低到高是 ①软件默认（UA/Accept/Accept-Language，缺省按 URL origin 补 Referer）
  → ②书源 `header` 的 `@js:`/`<js>` 动态求值 → ③书源 `header` 静态 JSON + 用户粘贴的请求头
  （粘贴头在书源层内部最高）→ ④请求处声明（URL 尾部 `,{"headers":…}` / `java.get/post` 显式参数）。
  合并实现只有 `LegadoHttpClient._buildHeaders`（`{..._defaultHeaders}` → `given` 逐项小写覆盖）
  与 `parseImageUrl(baseHeaders:)` 两处，**必须大小写不敏感**。
- **网络代理只有一个生效点**：内核 `ProxyRegistry` 装到 `HttpOverrides.global`
  （`legado_core/lib/src/net/proxy.dart`），**不要**在 `NetClient` / `LegadoHttpClient` 上加代理
  参数——内核有 7 处各自 `new NetClient()`，走构造参数既改不全，也做不到"改设置即时生效"
  （历史上有个 `useSystemProxy` 参数，因为没人传而从未生效，已删）。
  ①`findProxy` 是每次建连回调的**同步**函数，只能读缓存，所以系统代理只在启动与切到
  "跟随系统"时各探一次（`ProxyRegistry.refreshSystem`）；②探测分平台：Windows 读
  `Internet Settings` 注册表（`ProxyEnable` 与 `ProxyServer` 都要看）、其它桌面读环境变量、
  Android 走宿主注入的通道（`ProxySelector`，纯 Dart 够不到）；③边界：**WebView 走系统网络栈，
  不吃这套配置**；`dart:io` 的 `findProxy` 只支持 HTTP CONNECT，**SOCKS 与代理认证一律不支持**。
- **WebView 回导的内容不是一层，按三类分别落位**（网页登录/过验证之后）：
  `cookie` → `CookieStore`，不参与覆盖链，在 `_buildHeaders` 末尾 `mergeCookieHeaders(显式, store)`
  合并且**同名显式优先**（导入时会 `removeAll` 整站 + 删粘贴头的 `Cookie` 行，避免旧会话顶掉新登录态）；
  `UA` → `ChallengeState._uaOverrides`（按 host，子域回退父域），是**唯一压过"请求处声明头"的例外**，
  理由见 `browserSafeHeaders` 注释（UA 与 Client Hints 一体，`cf_clearance` 绑 UA）；
  `localStorage` token → `caches` 表 `v_<sourceUrl>_<key>`，只能由书源 `@js:` 读到，等于第②层。
  **图片链路不吃回导的 UA/cookie**（仅吃第①②③④层），需要时由书源在图片 URL 尾部显式声明头。
- **正文 `<img>` 取 src 只走 `util/html_img.dart` 的 `scanImgTags`**（等价原版
  `AppPattern.imgPattern`）。原版支持 `<img src="URL,{"headers":{…}}">` 这种值里带裸双引号
  的写法；属性正则（`src="([^"]*)"`）会在第一个内层引号处截断成 `…,{`，还会把后续标签
  一起吞掉（症状：图片少几张、正文尾部内容丢失）。已改的出口：领域抓取
  （`source_fetch_service` 正文链路）、EPUB 导出（`epub_writer` 必须先归一化 src 再
  `parseFragment`）、App 正文压平（`html_text`）。**新增任何解析正文 HTML 的出口都要复用
  它**。正文规则求值必须 `getStringUnescaped`（原版 `getString(rule, unescape=false)`），
  处理完图片再统一 `htmlUnescape4`，顺序错了同样会截断。
- `legado_core` 禁止 import flutter（CI/测试强制）；内核与 UI 之间的调用走统一 RPC 入口。
- Commit messages follow Commitizen conventional format。
- 书源字段语义见 `legado-flutter/docs/书源字段表.md`（含图片解密附录）；视频源字段语义与错误码见
  `docs/视频源字段表.md`，制作标准见 `docs/视频源制作指南.md`；文档总目录见 `docs/README.md`。

## 版本发布约束

发布新版本**必须按以下顺序执行，禁止跳步**（尤其是禁止只打 tag、不更新 `pubspec.yaml`）：

1. **先检查 `legado-flutter/app/pubspec.yaml` 的 `version`**：格式 `X.Y.Z+build`，这是 Android
   versionName/versionCode 与桌面版版本宏的唯一来源；同时对照现有 tag 与上次 Release
   （`git tag --sort=-creatordate`、`gh release list -R bingxl/legado`）确认上一发布点。
2. **核对本次发布内容**：`git log --oneline <上一发布 tag>..HEAD`（必要时看 `git diff --stat`），
   明确本次包含的新功能、缺陷修复、构建/CI/文档变更。
3. **按语义化版本生成新版本号**（用户显式指定的版本号优先）：
   - 破坏性 / 不兼容变更：1.0.0 之前按 0.X 提升 MINOR（`0.A.B` → `0.(A+1).0`）；
   - 向下兼容的新功能：提升 MINOR；
   - 仅缺陷修复、文档、CI、构建等：提升 PATCH。
4. **更新 `legado-flutter/app/pubspec.yaml` 的 `version` 为 `X.Y.Z+build`**，`build` 必须与发布工作流的
   versionCode 规则一致：tag `vX.Y.Z` 时 `build = X*10000 + Y*100 + Z`；tag 形如 `vX.Y.Z+N` 时
   `build = N`。改完**必须提交到 `master`**（工作流构建前会用 tag 再次改写 pubspec version，
   仓库内 pubspec 与 tag 不一致会造成源码与发布产物版本漂移）。
5. **打 tag 并推送**：tag 名 `vX.Y.Z`（与 pubspec 的 `X.Y.Z` 一致），且指向包含该版本号提交的
   `master` 历史；先 `git push origin master`，再 `git push origin refs/tags/vX.Y.Z`。
   **禁止在非 `master` 历史打发布 tag**（`verify` 会跳过发布）。
6. **确认发布完成**：`gh run list -R bingxl/legado --workflow "Flutter Release"` 等运行成功，
   核对 Release 资产齐全：4 个 APK + Windows/Linux 应用包（`legado-flutter-<version>-*-x64.zip|tar.gz`）
   + Windows/Linux CLI 包（`legado-cli-<version>-*-x64.zip|tar.gz`）。发布前如改动过代码，先按
   `legado-build-verify` 跑基线（core 全绿 + app 全绿 + 两侧 analyze 零 error）。

## Important Notes

- Flutter workspace 只有一个 lockfile（`legado-flutter/pubspec.lock`），内核/CLI/应用共用，不要单独为某个包生成 lock。
- 平台相关的 sqlite3 来源配置写在根 `pubspec.yaml` 的 `hooks.user_defines.sqlite3`，改前先读 `docs/flutter-全量迁移规划.md` §八。
- `.github/workflows/flutter-release.yml` 是 `master` 唯一的发布工作流（在 `master` 的 tag 触发，
  构建 Android APK 与 Windows / Linux 应用便携包及 CLI 产物）；其余原版 CI（Kotlin/Gradle/Cronet/Web）已随原软件移出。
  发布版本号操作见上文「版本发布约束」。
