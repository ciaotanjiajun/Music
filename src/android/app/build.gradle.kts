import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// 正式签名：读取 android/key.properties「不入库 | 模板 android/key.properties.example」。
// 缺失时直接失败，绝不回退 debug 签名 | 否则打出来的「正式版」会被 debug 证书签名。
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (!keystorePropertiesFile.exists()) {
    throw GradleException(
        "缺少 android/key.properties：Android 正式签名配置不存在。" +
            "参考 android/key.properties.example 补全「密钥库路径见 _setup\\codesign\\PASSWORD_ANDROID.txt」。"
    )
}
keystoreProperties.load(FileInputStream(keystorePropertiesFile))

android {
    namespace = "com.rinagi.music"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.rinagi.music"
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
        // 本包只产出 arm64-v8a（Flutter 侧用 --target-platform android-arm64 编译）；
        // media_kit 等 AAR 自带的多 ABI so 一并裁掉，避免清单声明了没有引擎的 ABI。
        ndk {
            abiFilters.clear()
            abiFilters.add("arm64-v8a")
        }
    }

    signingConfigs {
        create("release") {
            keyAlias = keystoreProperties["keyAlias"] as String
            keyPassword = keystoreProperties["keyPassword"] as String
            storeFile = file(keystoreProperties["storeFile"] as String)
            storePassword = keystoreProperties["storePassword"] as String
        }
    }

    buildTypes {
        release {
            // 正式签名「release keystore | _setup/codesign/android-release.jks」，不再用 debug 签名兜底。
            signingConfig = signingConfigs.getByName("release")
            // 开启 R8 代码裁剪，配合 proguard-rules.pro 的 keep 规则保留 Flutter 插件注册表与原生插件类。
            // 资源裁剪保持关闭，避免误删运行期资源。
            isMinifyEnabled = true
            isShrinkResources = false
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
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

// 睡眠定时唯一事实源在 Rust 核心库：Android arm64 必须携带 libmusic_core.so，
// 缺失文件或缺少 FFI 导出符号时在构建检查阶段直接失败，不能静默回退 Dart 逻辑。
val musicCoreArm64 = file("src/main/jniLibs/arm64-v8a/libmusic_core.so")
val verifyMusicCore by tasks.registering {
    doLast {
        if (!musicCoreArm64.isFile) {
            throw GradleException(
                "缺少 Android arm64 Rust 核心库：${musicCoreArm64.absolutePath}；" +
                    "请先在 src/rust 构建 aarch64-linux-android release 并复制到 jniLibs/arm64-v8a"
            )
        }
        val ascii = String(musicCoreArm64.readBytes(), Charsets.ISO_8859_1)
        listOf(
            "music_core_command",
            "music_core_snapshot",
            "music_core_free_string",
            "sleep_timer_command",
            "sleep_timer_snapshot",
            "sleep_timer_free_string"
        ).forEach { sym ->
            if (!ascii.contains(sym)) {
                throw GradleException(
                    "Android arm64 Rust 核心库缺少必需导出符号 ${sym}：${musicCoreArm64.absolutePath}"
                )
            }
        }
    }
}
tasks.named("preBuild") {
    dependsOn(verifyMusicCore)
}
