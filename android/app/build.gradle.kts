plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.jieke.xiaomakebiao"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // flutter_local_notifications 要求开启核心库脱糖（desugaring），否则 release 构建的 AAR 元数据检查会失败
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.jieke.xiaomakebiao"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // S4-7 / B28：同时校验 4 个正式签名环境变量与钥匙文件存在性，供 signingConfigs 与 buildTypes.release 共用
    val ksPath = System.getenv("KEYSTORE_PATH")
    val ksPassword = System.getenv("KEYSTORE_PASSWORD")
    val ksAlias = System.getenv("KEY_ALIAS")
    val ksKeyPassword = System.getenv("KEY_PASSWORD")
    val hasReleaseKeystore =
    !ksPath.isNullOrEmpty() &&
        file(ksPath).exists() &&
        file(ksPath).length() > 0 &&
        !ksPassword.isNullOrEmpty() &&
        !ksAlias.isNullOrEmpty() &&
        !ksKeyPassword.isNullOrEmpty()

    // B28：CI 环境执行 Release 构建且缺少正式签名配置时直接阻断，禁止静默回退 debug 签名
    val isCi = System.getenv("CI") == "true"
    val isReleaseTask = gradle.startParameter.taskNames.any { it.contains("Release", ignoreCase = true) }
    if (isCi && isReleaseTask && !hasReleaseKeystore) { throw GradleException("CI 发布构建缺少正式签名配置（KEYSTORE_PATH / KEYSTORE_PASSWORD / KEY_ALIAS / KEY_PASSWORD），已阻断构建") }

    signingConfigs {
        create("release") {
            // 正式签名：云端构建时由 GitHub Secrets 注入钥匙路径与密码（环境变量）；本地无钥匙时不配置，release 回退用 debug 签名
            if (hasReleaseKeystore) {
                storeFile = file(ksPath!!)
                storePassword = ksPassword
                keyAlias = ksAlias
                keyPassword = ksKeyPassword
            }
        }
    }

    buildTypes {
        release {
            // 个人自用包：关闭 R8 代码压缩与资源收缩，避免 MLKit 等插件的反射类被裁剪导致构建失败或真机闪退（代价是包体积略大）
            isMinifyEnabled = false
            isShrinkResources = false
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = if (hasReleaseKeystore)
                signingConfigs.getByName("release")
            else
                signingConfigs.getByName("debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    // MLKit 中文 OCR 模型（阶段三图片课表识别，必须显式引入避免中文乱码）
    implementation("com.google.mlkit:text-recognition-chinese:16.0.1")
    // 核心库脱糖运行时（配合上面的 isCoreLibraryDesugaringEnabled）
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    // 今日课程常驻通知的纯逻辑单测（WB_SPEC_229 第 4.4 节）：android/app/src/test/
    // 下的 JVM 单测需要 JUnit4。仅测试期依赖，不进 APK，也不改变运行时行为。
    testImplementation("junit:junit:4.13.2")
}
