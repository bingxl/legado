pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    // Flutter 3.50 的 Flutter Gradle Plugin 要求 AGP >= 9.1.1、Gradle >= 9.3.1；
    // 这里直接对齐 Flutter 模板组合：AGP 9.3.1 + wrapper Gradle 9.5.0（官方对该 AGP 的最低 Gradle）。
    // 已迁移到 AGP 9 Built-in Kotlin（gradle.properties 的 android.builtInKotlin=true）：
    // 不再声明、也不应用 org.jetbrains.kotlin.android（KGP）；插件侧唯一未迁移的
    // flutter_tts 由 third_party/flutter_tts 的 vendored fork 替代。
    id("com.android.application") version "9.3.1" apply false
}

include(":app")
