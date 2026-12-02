import groovy.json.JsonSlurper
import javax.inject.Inject
import org.gradle.process.ExecOperations
import org.gradle.work.DisableCachingByDefault
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

// The version is bumped in one place for every platform: apps/desktop/package.json. The code is
// the Tauri CLI's rule for its Android builds (major * 1000000 + minor * 1000 + patch: 0.26.1 is
// 26001), so this app's builds follow the published ones and can update them.
val appVersion: String = (JsonSlurper().parse(rootProject.file("../desktop/package.json")) as Map<*, *>)["version"] as String
val appVersionCode: Int = appVersion.split(".").map { it.takeWhile(Char::isDigit).toInt() }.let { (major, minor, patch) -> major * 1_000_000 + minor * 1_000 + patch }

android {
    namespace = "dev.local.hifi"
    // 37.1: the Compose libraries of BOM 2026.12 ask for the minor release of API 37.
    compileSdk {
        version = release(37) { minorApiLevel = 1 }
    }

    defaultConfig {
        applicationId = "dev.local.hifi"
        minSdk = 28
        targetSdk = 37
        versionCode = appVersionCode
        versionName = appVersion
        resValue("string", "app_name", "BitSpring")
        // 64-bit ARM only, as the Rust core is built (BuildRust below): no other ABI's copies of
        // the libraries' own native parts either.
        ndk { abiFilters += "arm64-v8a" }
    }

    buildTypes {
        getByName("debug") {
            // Installs beside the published app instead of over it.
            applicationIdSuffix = ".native"
            resValue("string", "app_name", "BitSpring N")
        }
        getByName("release") {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
        // The release code (minified, not debuggable) under the debug build's id and key: what
        // frame timings are measured on, since a debug build of Compose runs several times slower.
        create("benchmark") {
            initWith(getByName("release"))
            signingConfig = signingConfigs.getByName("debug")
            applicationIdSuffix = ".native"
            resValue("string", "app_name", "BitSpring N")
            matchingFallbacks += "release"
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    sourceSets {
        // The Kotlin half of the core's door (Native, CoreException) lives beside its Rust half.
        getByName("main").kotlin.srcDir(rootProject.file("../../crates/android/kotlin"))
    }

    buildFeatures {
        compose = true
        resValues = true
        buildConfig = true
    }
}

kotlin {
    compilerOptions {
        jvmTarget = JvmTarget.JVM_17
    }
}

// The translations live in one place for every platform (apps/desktop/src/lib/locales, flat JSON);
// the app reads them from its assets as they are.
abstract class CopyLocales : DefaultTask() {
    @get:InputDirectory
    @get:PathSensitive(PathSensitivity.RELATIVE)
    abstract val source: DirectoryProperty

    @get:OutputDirectory
    abstract val outputDir: DirectoryProperty

    @TaskAction
    fun copy() {
        val out = outputDir.get().asFile.resolve("locales")
        out.deleteRecursively()
        out.mkdirs()
        source.get().asFile.listFiles { f -> f.extension == "json" }!!.forEach { it.copyTo(out.resolve(it.name)) }
    }
}

val copyLocales = tasks.register<CopyLocales>("copyLocales") {
    source.set(rootProject.layout.projectDirectory.dir("../desktop/src/lib/locales"))
}

/**
 * libbitspring.so, the Rust core, built by crates/android/build.sh into a jniLibs folder of
 * this build's own. 64-bit ARM only (the owner's decision: every phone the app is for has it).
 *
 * Cargo runs every time: it knows exactly what the library is made of (the workspace's crates,
 * Cargo.lock, and the files the sources include from elsewhere, such as the remote page's fonts
 * and the translations), and with nothing changed it is done in a second or two. A Gradle list
 * of inputs would be one more copy of that knowledge to get wrong, and a wrong one ships a stale
 * library. Cargo leaves an unchanged library's bytes as they were, so packaging after it stays
 * up to date.
 */
@DisableCachingByDefault(because = "Cargo keeps its own build cache")
abstract class BuildRust : DefaultTask() {
    /** crates/android/build.sh */
    @get:Internal
    abstract val script: RegularFileProperty

    /** "release" or "debug": the Rust profile. */
    @get:Input
    abstract val profile: Property<String>

    @get:OutputDirectory
    abstract val outputDir: DirectoryProperty

    @get:Inject
    abstract val exec: ExecOperations

    init {
        outputs.upToDateWhen { false }
    }

    @TaskAction
    fun build() {
        exec.exec {
            commandLine(script.get().asFile.absolutePath, profile.get(), outputDir.get().asFile.absolutePath, "arm64-v8a")
            // Rustup's tools (cargo, cargo-ndk) live in ~/.cargo/bin, which an IDE's Gradle
            // daemon may not have on its PATH.
            val cargoBin = File(System.getProperty("user.home"), ".cargo/bin")
            environment("PATH", listOf(cargoBin.path, System.getenv("PATH").orEmpty()).joinToString(File.pathSeparator))
        }
    }
}

// The Rust core in the release profile for every build type: in the dev profile the decoders
// run unoptimised and playback stutters. `-Prust.profile=debug` for a quick build of the core.
val rustProfile = providers.gradleProperty("rust.profile").orElse("release")
val buildRust = tasks.register<BuildRust>("buildRust") {
    script.set(rootProject.layout.projectDirectory.file("../../crates/android/build.sh"))
    profile.set(rustProfile)
}

androidComponents {
    onVariants { variant ->
        variant.sources.assets?.addGeneratedSourceDirectory(copyLocales, CopyLocales::outputDir)
        variant.sources.jniLibs?.addGeneratedSourceDirectory(buildRust, BuildRust::outputDir)
    }
}

dependencies {
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui)
    implementation(libs.compose.ui.graphics)
    implementation(libs.compose.foundation)
    implementation(libs.compose.material3)
    implementation(libs.compose.ui.tooling.preview)
    debugImplementation(libs.compose.ui.tooling)
    implementation(libs.activity.compose)
    implementation(libs.lifecycle.runtime.compose)
    implementation(libs.lifecycle.viewmodel.compose)
    implementation(libs.core.ktx)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.coil.compose)
    implementation(libs.haze)
    testImplementation(libs.junit)
}
