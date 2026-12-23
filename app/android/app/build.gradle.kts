import java.io.File

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "net.aurlen.aued"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "net.aurlen.aued"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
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

// The Rust library (crates/aued-ffi), built with cargo-ndk for each ABI
// into build/rustJniLibs/<debug|release>/<abi>/libaued_ffi.so, which the
// matching build type packs into the APK. `flutter run` passes the target
// platform, so only that ABI is built then; otherwise all three are.
val repoDir = rootProject.projectDir.resolve("../..").canonicalFile
val abis = mapOf(
    "android-arm" to "armeabi-v7a",
    "android-arm64" to "arm64-v8a",
    "android-x64" to "x86_64",
)
val wantedAbis = (findProperty("target-platform") as String?)
    ?.split(",")
    ?.mapNotNull { abis[it] }
    ?.takeIf { it.isNotEmpty() }
    ?: abis.values.toList()

for ((buildType, release) in listOf("debug" to false, "profile" to true, "release" to true)) {
    val outDir = layout.buildDirectory.dir("rustJniLibs/$buildType").get().asFile
    val task = tasks.register<Exec>("cargoNdk${buildType.replaceFirstChar { it.uppercase() }}") {
        description = "Builds libaued_ffi.so for $buildType"
        workingDir = repoDir
        environment("ANDROID_NDK_HOME", android.ndkDirectory.absolutePath)
        // Gradle may not see the shell's PATH, where cargo usually is.
        val cargoBin = File(System.getProperty("user.home"), ".cargo/bin")
        environment("PATH", "$cargoBin${File.pathSeparator}${System.getenv("PATH")}")
        val args = mutableListOf("cargo", "ndk")
        wantedAbis.forEach { args += listOf("-t", it) }
        args += listOf("--platform", android.defaultConfig.minSdk.toString())
        args += listOf("-o", outDir.absolutePath, "build", "-p", "aued-ffi")
        if (release) args += "--release"
        commandLine(args)
    }
    android.sourceSets.getByName(buildType).jniLibs.srcDir(outDir)
    tasks.matching { it.name == "merge${buildType.replaceFirstChar { c -> c.uppercase() }}JniLibFolders" }
        .configureEach { dependsOn(task) }
}
