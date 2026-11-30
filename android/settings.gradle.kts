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
        // B44：仅本地非 CI 环境优先启用国内镜像，CI（海外 Runner）直连官方仓库防跨国超时/5xx
        if (System.getenv("CI") != "true") {
            // 国内镜像优先，加速插件与依赖拉取，避免校园网环境下卡死
            maven { url = uri("https://maven.aliyun.com/repository/google") }
            maven { url = uri("https://maven.aliyun.com/repository/central") }
            maven { url = uri("https://maven.aliyun.com/repository/gradle-plugin") }
        }
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

// 依赖仓库（Gradle 9 / AGP 9 下 allprojects 已不生效，必须在此声明）
dependencyResolutionManagement {
    repositories {
        if (System.getenv("CI") != "true") {
            // 国内镜像优先，避免 mavenCentral 大文件在校园网被限速（~10KB/s）导致下载卡死
            maven { url = uri("https://maven.aliyun.com/repository/google") }
            maven { url = uri("https://maven.aliyun.com/repository/central") }
        }
        google()
        mavenCentral()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "9.1.0" apply false
    id("org.jetbrains.kotlin.android") version "2.4.0" apply false
}

include(":app")
