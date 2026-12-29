---
name: legado-build-verify
description: legado Flutter 版（纯 Dart 内核 legado_core + Flutter app）的构建、测试与装机流程。当需要打 APK、跑回归测试、执行 flutter analyze、构建 Windows 桌面版、用 adb 安装到手机，或遇到 Gradle/JDK25/MSVC/versionCode 相关构建失败时使用。
---

# 构建与验证

> 其他所有 legado skill 的最后一关都是本文件。改完代码不等于做完，**跑过这里的基线才算做完**。

## 目录

- [1. 命令矩阵](#1-命令矩阵)
- [2. 回归基线（硬门槛）](#2-回归基线硬门槛)
- [3. 打 APK 与装机](#3-打-apk-与装机)
- [4. Windows 桌面构建](#4-windows-桌面构建)
- [5. 失败速查表](#5-失败速查表)
- [6. 不要做的事](#6-不要做的事)

## 1. 命令矩阵

工作目录 `legado-flutter/`（这是 pub workspace 根，一个 lockfile 管三个包）。

| 目的 | 命令 | 备注 |
| --- | --- | --- |
| 取依赖 | `dart pub get` | 只在 workspace 根跑；**不要**在子包跑 `dart pub add` |
| 内核全量测试 | `dart test packages/legado_core` | 不需要 Flutter，约千余例 |
| 单个测试文件 | `dart test packages/legado_core/test/rules/html_rule_test.dart` | 改哪测哪，先快后全 |
| CLI 冒烟 | `dart run legado_cli:legado --home ../tmp/legado-dev info` | 能打印内核信息即装配成功 |
| 列内核方法 | `dart run legado_cli:legado methods -d Source` | 域名为首字母大写（`SourceDebug`，不是 `sourcedebug`） |
| 调内核方法 | `dart run legado_cli:legado --home ../tmp/legado-dev call Source.List '[]'` | 参数是 JSON 数组、位置参数；`--home` 相对**当前目录**解析 |
| app 测试 | `cd app && flutter test` | |
| 单组 app 测试 | `cd app && flutter test test/reader/` | |
| 静态检查 | `cd app && flutter analyze` | 要求 **0 error** |
| 内核静态检查 | `cd legado-flutter && dart analyze packages/legado_core` | 要求 0 error |
| 方法名交叉校验 | `pwsh -File scripts/check-methods.ps1` | UI/CLI 引用的方法名是否都注册过 |
| 打 debug APK | `task debug` 或 `flutter build apk --debug --target-platform=android-arm64` | `task` 任务名是 `apk:debug:armv8`，`debug` 是别名 |
| 打 release APK | `task apk:armv8` | 只出 arm64-v8a，约 31 MB |
| 装机 | `task apk:install` | 构建 + `adb install -r`，**注意 §3 版本号** |
| Windows release | `flutter build windows --release` 或 `pwsh -File scripts/build.ps1` | 见 §4 |

`task` 来自 `Taskfile.yml`（仓库根），也可完全不依赖它、直接用 flutter 命令。

## 2. 回归基线（硬门槛）

三个条件同时满足才允许说"改完了"：

1. `dart test packages/legado_core` **全绿**（允许 test 文件里显式 `skip` 的少数网络例）。
2. `cd app && flutter test` **全绿**。
3. 两侧 `analyze` **零 error**（warning/info 不强求，但不要新增）。

只跑自己改动的目录属于"过程中"，提交前必须补跑全量——内核方法签名一改，跨域的测试会成片红。

内核约束单测：`dart test packages/legado_core/test/no_flutter_import_test.dart`。新增依赖后必跑，它保证 `legado_core` 里没有 `package:flutter` / `dart:ui`。

## 3. 打 APK 与装机

- **versionCode 来自 `app/pubspec.yaml` 的 `version: x.y.z+n`**（`build.gradle.kts` 里是 `flutter.versionCode`）。装到已有旧版的设备上，新包 `n` 必须大于旧包，否则 `INSTALL_FAILED_VERSION_DOWNGRADE`。
- 正确做法：先读设备当前版本，再带 `--build-number`：
  ```bash
  adb shell dumpsys package flutter.legado.bingxl.cn | grep versionCode
  cd legado-flutter/app && flutter build apk --debug --target-platform=android-arm64 --build-number=<当前+1>
  ```
- **debug APK 只打 arm64-v8a**：`debug` buildType 里已配 `ndk.abiFilters += "arm64-v8a"`，任何入口都只含 arm64 的 `.so`。加 `--target-platform=android-arm64` 可跳过另两套架构编译，省一半时间。release 不受此限制。
- 无线调试用团队约定的设备地址：`adb connect <设备IP:端口>` 后照常 `install`。
  设备地址属于环境信息，不要写死在文档或脚本里（运行时查 `adb devices` 或从团队约定读取）。
- 默认只构建、不安装：除非用户明确要求装到设备。
- **只要动过 `android/app/src/main/kotlin/**`，就必须真跑一次 `flutter build apk`**：`flutter analyze` 与 `flutter test` 都不编译 Kotlin，平台通道里的类型错误（如 `Proxy.address()` 返回 `SocketAddress` 基类、没有 `hostString`）会一路通过分析器、直到 release 构建才炸。装机前的那次构建是唯一的门。

## 4. Windows 桌面构建

前置条件（缺一个就 Sale 级失败）：

- `nuget` 必须在 `PATH`——`flutter_inappwebview` 的 CMake 要拉 WebView2 / WIL / CppWinRT。
- 运行时需要 WebView2 Runtime（Win11 自带）。
- VS 2026 / MSVC 14.51 把 `<experimental/coroutine>` 弃用升级成硬错误（C2338 / STL1011），cppwinrt 会 include 它。已在 `app/windows/CMakeLists.txt` 全局注入 `_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS`。**插件升级后要复查这个定义是否还需要**。
- CMake ≥ 4 + Ninja 能自行找到 MSVC 与 Windows SDK，不需要手工导出 `INCLUDE`/`LIB`。
- 清理构建目录用 `cmake --preset X --fresh`，不要写递归删除。

## 5. 失败速查表

| 现象 | 根因 | 处理 |
| --- | --- | --- |
| `INSTALL_FAILED_VERSION_DOWNGRADE` | 新包 versionCode ≤ 设备上的 | `--build-number=<当前+1>` |
| `Inconsistent JVM-target compatibility` | 字节码目标被抬到 25 | 在 `android/app/build.gradle.kts` 钉 `jvmTarget = JVM_17`（D8 不认 class 69） |
| `Gradle version (9.2.1) is lower than Flutter's minimum supported version of 9.3.1` | Flutter 升到 3.50 后 Flutter Gradle Plugin 在应用阶段校验依赖下限，wrapper 仍是旧版 | 升 wrapper 到 9.5.0 + `settings.gradle.kts` 的 AGP 到 9.3.1（Flutter 模板组合）；**不要**用 `--android-skip-build-dependency-validation` 绕过，AGP 8.13.2 会在下一关（要求 ≥ 9.1.1）继续炸 |
| `Failed to find Build Tools revision 36.0.0` | AGP 9.3.1 / 插件子项目（`android_file_picker` 等）解析的 build-tools 版本没装 | `sdkmanager --install "build-tools;36.0.0"`；同时确认 `platforms/android-36` 存在 |
| `WARNING: ... applies the Kotlin Gradle Plugin` / 内置 Kotlin 下 `kotlin-android` 报错 | app 或某插件仍 apply KGP，与 `android.builtInKotlin=true` 不兼容 | app 删 `kotlin-android` 与 settings 里的 KGP 声明；插件未迁移就 vendor 到 `legado-flutter/third_party/`（示例 `third_party/flutter_tts`）只改其 `android/build.gradle`，`app/pubspec.yaml` 用 `dependency_overrides` 指向本地 |
| `assembleDebug` 十几分钟无输出，Maven Central 只有 ~50 KB/s | 工程 `build.gradle.kts` 的 `google()/mavenCentral()` 因 `PREFER_PROJECT` 优先于 `~/.gradle/init.gradle` 的国内镜像 | init 脚本设 `dependencyResolutionManagement.repositoriesMode = PREFER_SETTINGS` 强制走 settings 层镜像；别把镜像 URL 写进仓库 |
| `JsEngineUnavailable: ... Failed to load dynamic library '.../libquickjs_bridge.so'`，core `test/js/*` 成片红 | Dart 升级后 `dart test` 解析不到 native-assets 的 CodeAsset，`QuickjsFfi` 回落到 `DynamicLibrary.open(libraryPath)`，而 Windows 的 hook 产物是 `.dart_tool/lib/quickjs_bridge.dll` | 已在 `third_party/quickjs_runtime/lib/src/quickjs_ffi.dart` 的 `_resolveLibraryPath()` 加 Windows 向上查找 `.dart_tool/lib/quickjs_bridge.dll`；临时验证可设 `JSR_QUICKJS_LIB=<dll 绝对路径>` |
| Gradle 反复重建 daemon / 两套 JDK 25 打架 | toolchain criteria 未钉 vendor | `gradle/gradle-daemon-jvm.properties` 保持 `toolchainVersion=25` + `toolchainVendor=ORACLE`；**不要**在 `gradle.properties` 写 `org.gradle.java.home` |
| Android Studio 里构建失败但命令行正常 | IDE 的 Gradle JDK 覆盖了 criteria | `Settings > Build > Build Tools > Gradle > Gradle JDK` 选同一个 JDK 25 |
| `Proxy failed to establish tunnel (502)` | pub.dev 连不上 | `PUB_HOSTED_URL=https://pub.flutter-io.cn` |
| Windows 编译 `C2338 STL1011 experimental/coroutine` | MSVC 14.51 + cppwinrt | 确认 `_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS` 仍注入 |
| `nuget` not found | PATH 缺 nuget | 装/加 PATH 后重跑 |
| 按钮点了没反应但编译通过 | 方法名字符串拼错，编译期查不出 | `pwsh -File scripts/check-methods.ps1` |
| APK 体积突然 80+ MB | 打成了 universal（三套 ABI） | 用 `--split-per-abi --target-platform` 或 `task apk:armv8` |

## 6. 不要做的事

- 不要在子包里 `dart pub add`：workspace 只有一个 lockfile，版本必然漂移。
- 不要在 `legado_core` 里 import `flutter` / `dart:ui`。
- 不要把中间产物散落在仓库根：脚本、日志、临时 APK、探针一律放 `tmp/`（已 gitignore）。
- 不要用 `rm -rf` 清构建目录。
- 测试用的临时 golden / 探针测试文件，用完必须删掉，否则会进下一次全量跑。
