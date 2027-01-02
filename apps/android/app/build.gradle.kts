import com.android.build.api.variant.BuildConfigField
import java.util.Properties
import javax.inject.Inject
import org.gradle.api.services.BuildService
import org.gradle.api.services.BuildServiceParameters
import org.gradle.process.ExecOperations
import org.gradle.work.DisableCachingByDefault
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

// The Android app has a version of its own, in apps/android/version.properties: an Android
// release changes that file and nothing under apps/desktop (whose version is the Tauri builds').
// The code is the Tauri CLI's rule for its Android builds (major * 1000000 + minor * 1000 +
// patch: 0.26.1 is 26001), so this app's builds follow the published ones and can update them.
val versionFile = rootProject.file("version.properties")
val versionProperties = Properties().apply { versionFile.inputStream().use(::load) }
val appVersion: String = versionProperties.getProperty("version")?.trim().let { version ->
    // A wrong number here would ship as a build that can't update an installed copy.
    require(version != null && Regex("""\d+\.\d+\.\d+""").matches(version)) {
        "${versionFile.path}: expected a line like version=0.27.6, found ${version ?: "none"}"
    }
    version
}
val appVersionCode: Int = appVersion.split(".").map { it.takeWhile(Char::isDigit).toInt() }.let { (major, minor, patch) -> major * 1_000_000 + minor * 1_000 + patch }
// The file spells the code out too. It must say what the rule above says.
versionProperties.getProperty("versionCode")?.trim().let { written ->
    require(written == appVersionCode.toString()) {
        "${versionFile.path}: version=$appVersion needs versionCode=$appVersionCode, found ${written ?: "none"}"
    }
}

android {
    namespace = "dev.local.hifi"
    // 37.1: the Compose libraries of BOM 2026.12 ask for the minor release of API 37.
    compileSdk {
        version = release(37) { minorApiLevel = 1 }
    }

    defaultConfig {
        minSdk = 28
        targetSdk = 37
        versionCode = appVersionCode
        versionName = appVersion
        resValue("string", "app_name", "BitSpring")
        // 64-bit ARM only, as the Rust core is built (BuildRust below): no other ABI's copies of
        // the libraries' own native parts either.
        ndk { abiFilters += "arm64-v8a" }
    }

    // The three ways the app is published, as the Tauri app's builds were (its Google Play and
    // 4PDA builds live on the branch feat/google-play-build): the same code, a different package
    // and a different Rust feature set (rustFeatures below). The screens follow the core's
    // answers (`streaming_status`, `update_check`), never the flavor. The Kotlin namespace stays
    // dev.local.hifi in all three: the JNI names Rust exports depend on it.
    flavorDimensions += "store"
    productFlavors {
        // The website APK (GitHub Releases): Qobuz and TIDAL, and it updates itself. The package
        // the Tauri app was published under, so it updates the copies installed from the site.
        create("site") {
            dimension = "store"
            applicationId = "dev.local.hifi"
        }
        // Google Play (an AAB): no streaming, no self-update (Play forbids it) and no photo
        // permission (src/play/AndroidManifest.xml).
        create("play") {
            dimension = "store"
            applicationId = "app.bitspring.player"
        }
        // The 4PDA forum's APK: the Play package, so the two are one app under one key, but
        // with streaming and folder.jpg covers as on the website. No self-update: 4PDA posts
        // each version itself.
        create("forum") {
            dimension = "store"
            applicationId = "app.bitspring.player"
        }
    }

    buildTypes {
        getByName("debug") {
            // Installs beside the published app instead of over it (in every flavor: play's and
            // forum's debug builds share app.bitspring.player.native and replace each other).
            applicationIdSuffix = ".native"
            resValue("string", "app_name", "BitSpring N")
        }
        // Unsigned: signing happens after the build, outside Gradle (README.md).
        getByName("release") {
            // Reproducible (F-Droid checks its own build of the play flavor against the one we
            // sign): no git commit in META-INF, which a worktree build can't read and a plain
            // checkout can, so the two would differ in that one file.
            vcsInfo.include = false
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

    // No dependency list encrypted for Google in an APK (F-Droid refuses that blob); the Play
    // bundle keeps it.
    dependenciesInfo {
        includeInApk = false
    }

    // The NDK the core is built with (crates/android/build.sh, and the F-Droid recipe's `ndk:`),
    // named so that the libraries' own native parts are stripped by the same llvm-strip on every
    // machine, whichever NDKs are installed. libbitspring.so comes out of Cargo stripped already
    // (`strip = true`), and goes in as it is.
    ndkVersion = "27.2.12479018"
    packaging {
        jniLibs {
            keepDebugSymbols += "**/libbitspring.so"
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    sourceSets {
        // The Kotlin half of the core's door (Native, CoreException) lives beside its Rust half.
        getByName("main").kotlin.srcDir(rootProject.file("../../crates/android/kotlin"))
        // StoreReview: Google Play's rating window in the play flavor (src/play), a stand-in without
        // Google's library in the other two.
        for (flavor in listOf("site", "forum")) getByName(flavor).kotlin.srcDir("src/noreview/java")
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

// The licence texts every build carries, as the desktop installers do: LICENSE, and NOTICE with
// the third-party notices (WavPack's BSD licence asks binaries to carry it: the core has a port
// of its DSD decoder). Into assets/licenses/, beside the fonts' licences.
abstract class CopyNotices : DefaultTask() {
    @get:InputFiles
    @get:PathSensitive(PathSensitivity.RELATIVE)
    abstract val files: ConfigurableFileCollection

    @get:OutputDirectory
    abstract val outputDir: DirectoryProperty

    @TaskAction
    fun copy() {
        val out = outputDir.get().asFile.resolve("licenses")
        out.deleteRecursively()
        out.mkdirs()
        files.forEach { it.copyTo(out.resolve(it.name)) }
    }
}

val copyNotices = tasks.register<CopyNotices>("copyNotices") {
    files.from(rootProject.layout.projectDirectory.file("../../LICENSE"), rootProject.layout.projectDirectory.file("../../NOTICE"))
}

/**
 * libbitspring.so, the Rust core, built by crates/android/build.sh into a jniLibs folder of
 * this variant's own, with its flavor's features (one variant never packs another's library).
 * 64-bit ARM only (the owner's decision: every phone the app is for has it).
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

    /** bitspring-android's features (`streaming`, `updater`), exactly these: the defaults are off. */
    @get:Input
    abstract val features: ListProperty<String>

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
            val featureArgs = listOf("--no-default-features") + features.get().let { if (it.isEmpty()) emptyList() else listOf("--features", it.joinToString(",")) }
            commandLine(listOf(script.get().asFile.absolutePath, profile.get(), outputDir.get().asFile.absolutePath) + featureArgs + "arm64-v8a")
            // Rustup's tools (cargo, cargo-ndk) live in ~/.cargo/bin, which an IDE's Gradle
            // daemon may not have on its PATH.
            val cargoBin = File(System.getProperty("user.home"), ".cargo/bin")
            environment("PATH", listOf(cargoBin.path, System.getenv("PATH").orEmpty()).joinToString(File.pathSeparator))
        }
    }
}

/**
 * One Cargo build at a time. The variants' builds share Cargo's target folder, where each one
 * leaves its library under the same name before build.sh copies it out: two at once (Gradle
 * runs a project's tasks side by side with the configuration cache) could copy each other's.
 */
abstract class CargoBuilds : BuildService<BuildServiceParameters.None>

val cargoBuilds = gradle.sharedServices.registerIfAbsent("cargoBuilds", CargoBuilds::class) {
    maxParallelUsages = 1
}

// The Rust core in the release profile for every build type: in the dev profile the decoders
// run unoptimised and playback stutters. `-Prust.profile=debug` for a quick build of the core.
val rustProfile = providers.gradleProperty("rust.profile").orElse("release")

// Each flavor's features, as the Tauri app's builds chose them: the website's are the defaults
// (`npm run tauri android build`), Play's none (`build:play`: --no-default-features), 4PDA's
// streaming only (`build:4pda`: --no-default-features --features streaming).
val rustFeatures = mapOf(
    "site" to listOf("streaming", "updater"),
    "play" to emptyList(),
    "forum" to listOf("streaming"),
)

androidComponents {
    onVariants { variant ->
        variant.sources.assets?.addGeneratedSourceDirectory(copyLocales, CopyLocales::outputDir)
        variant.sources.assets?.addGeneratedSourceDirectory(copyNotices, CopyNotices::outputDir)
        val flavor = variant.flavorName.orEmpty()
        val buildRust = tasks.register<BuildRust>("buildRust${variant.name.replaceFirstChar(Char::uppercase)}") {
            script.set(rootProject.layout.projectDirectory.file("../../crates/android/build.sh"))
            profile.set(rustProfile)
            features.set(rustFeatures[flavor] ?: error("no Rust features for the flavor \"$flavor\""))
            usesService(cargoBuilds)
        }
        variant.sources.jniLibs?.addGeneratedSourceDirectory(buildRust, BuildRust::outputDir)
        // Self-update for the website's release build only. The core is built in the release
        // profile for every build type, so its `update_check` says `enabled` in the website's
        // debug and benchmark builds too; those must never fetch or install the real APK.
        variant.buildConfigFields?.put(
            "UPDATES",
            BuildConfigField("boolean", (flavor == "site" && variant.buildType == "release").toString(), "whether the app may check for and install updates"),
        )
    }
}

// The developer loop's tasks from before the flavors, on the website flavor: assembleDebug and
// assembleBenchmark (AGP's own would build all three flavors), testDebugUnitTest (which AGP
// no longer makes). The release builds are named in full (README.md).
// (After AGP's own wiring, which it does once this script has run.)
afterEvaluate {
    for ((task, site) in mapOf("assembleDebug" to "assembleSiteDebug", "assembleBenchmark" to "assembleSiteBenchmark")) {
        tasks.named(task) {
            setDependsOn(listOf(site))
            description = "Assembles the website flavor's ${name.removePrefix("assemble").lowercase()} build ($site)."
        }
    }
}
tasks.register("testDebugUnitTest") {
    group = "verification"
    description = "Runs the unit tests on the website flavor's debug build (testSiteDebugUnitTest)."
    dependsOn("testSiteDebugUnitTest")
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
    "siteImplementation"(libs.coil.network.okhttp)
    "forumImplementation"(libs.coil.network.okhttp)
    "playImplementation"(libs.play.review)
    implementation(libs.haze)
    testImplementation(libs.junit)
}
