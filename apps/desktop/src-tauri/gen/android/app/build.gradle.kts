import java.util.Properties
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("rust")
}

val tauriProperties = Properties().apply {
    val propFile = file("tauri.properties")
    if (propFile.exists()) {
        propFile.inputStream().use { load(it) }
    }
}

// The Google Play build (`npm run build:play` sets BITSPRING_PLAY=1): its own package, no
// self-update (Play forbids it) and no photo permission (Play allows READ_MEDIA_IMAGES only for
// gallery-like apps, so folder.jpg covers in the shared Music folder go unread there). The
// website APK stays dev.local.hifi so it keeps updating over installed copies. The Kotlin
// namespace stays dev.local.hifi in both: the JNI names in src/android_media.rs depend on it.
val playStore = System.getenv("BITSPRING_PLAY") == "1"
// The 4PDA build (`npm run build:4pda` sets BITSPRING_4PDA=1): the Play package, so the two are
// one app (signed with the same CN=BitSpring key), but everything else as on the website: covers
// from folder.jpg and streaming stay in. Only self-update goes: 4PDA posts each version itself.
val forum = System.getenv("BITSPRING_4PDA") == "1"

android {
    compileSdk = 37
    namespace = "dev.local.hifi"
    defaultConfig {
        manifestPlaceholders["usesCleartextTraffic"] = "false"
        applicationId = if (playStore || forum) "app.bitspring.player" else "dev.local.hifi"
        buildConfigField("boolean", "PLAY_STORE", playStore.toString())
        minSdk = 28
        targetSdk = 37
        versionCode = tauriProperties.getProperty("tauri.android.versionCode", "1").toInt()
        versionName = tauriProperties.getProperty("tauri.android.versionName", "1.0")
    }
    buildTypes {
        getByName("debug") {
            manifestPlaceholders["usesCleartextTraffic"] = "true"
            isDebuggable = true
            isJniDebuggable = true
            isMinifyEnabled = false
            packaging {
                jniLibs.keepDebugSymbols.add("*/arm64-v8a/*.so")
                jniLibs.keepDebugSymbols.add("*/armeabi-v7a/*.so")
                jniLibs.keepDebugSymbols.add("*/x86/*.so")
                jniLibs.keepDebugSymbols.add("*/x86_64/*.so")
            }
        }
        getByName("release") {
            optimization {
               enable = true
            }
            proguardFiles(
                *fileTree(".") {
                  include("**/*.pro")
                  exclude("build/**")
                }.files.toTypedArray()
            )
        }
    }
    if (playStore) {
        sourceSets.getByName("release").manifest.srcFile("src/play/AndroidManifest.xml")
    } else if (forum) {
        sourceSets.getByName("release").manifest.srcFile("src/forum/AndroidManifest.xml")
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_1_8
        targetCompatibility = JavaVersion.VERSION_1_8
    }
    buildFeatures {
        buildConfig = true
    }
}

kotlin {
    compilerOptions {
        jvmTarget = JvmTarget.JVM_1_8
    }
}

rust {
    rootDirRel = "../../../"
}

dependencies {
    implementation("androidx.webkit:webkit:1.14.0")
    implementation("androidx.appcompat:appcompat:1.7.1")
    implementation("androidx.activity:activity-ktx:1.10.1")
    implementation("com.google.android.material:material:1.12.0")
    implementation("androidx.lifecycle:lifecycle-process:2.10.0")
    testImplementation("junit:junit:4.13.2")
    androidTestImplementation("androidx.test.ext:junit:1.1.4")
    androidTestImplementation("androidx.test.espresso:espresso-core:3.5.0")
}

apply(from = file("tauri.build.gradle.kts"))
