import java.util.Properties

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
}

android {
    namespace = "app.lelvo.android"
    compileSdk = 37

    defaultConfig {
        applicationId = "app.lelvo.android"
        minSdk = 29
        targetSdk = 36
        // The release workflow passes the build number and the beta suffix; local builds stay 1 / 1.2.0.
        versionCode = (findProperty("lelvo.versionCode") as String?)?.toInt() ?: 1
        versionName = (findProperty("lelvo.versionName") as String?) ?: "1.5.8"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"

        // Telegram app keys come from local.properties (ignored by git), never from the repository.
        val local = Properties().apply {
            rootProject.file("local.properties").takeIf { it.exists() }?.inputStream()?.use { load(it) }
        }
        buildConfigField("int", "TELEGRAM_API_ID", local.getProperty("telegram.apiId", "0"))
        buildConfigField("String", "TELEGRAM_API_HASH", "\"${local.getProperty("telegram.apiHash", "")}\"")
    }

    // The release key never lives in the repository: the release workflow decodes it from GitHub secrets into a
    // temporary file and passes its path and passwords in these variables. Without them a release build is unsigned.
    val keystore = System.getenv("LELVO_KEYSTORE")?.let(::file)?.takeIf { it.exists() }
    signingConfigs {
        if (keystore != null) create("release") {
            storeFile = keystore
            storePassword = System.getenv("LELVO_KEYSTORE_PASSWORD")
            keyAlias = System.getenv("LELVO_KEY_ALIAS")
            keyPassword = System.getenv("LELVO_KEY_PASSWORD")
        }
    }

    buildTypes {
        debug {
            // Debug builds sign in to Telegram's test servers unless local.properties says otherwise, so testing
            // never touches a real library.
            val local = Properties().apply {
                rootProject.file("local.properties").takeIf { it.exists() }?.inputStream()?.use { load(it) }
            }
            buildConfigField("boolean", "TELEGRAM_TEST_DC", local.getProperty("telegram.testDc", "true"))
            // Pass -Pabi=armeabi-v7a (or arm64-v8a) for a fast single-ABI wireless install; otherwise bundle every
            // ABI that has a built libtdjni.so (arm64-v8a, x86_64, and armeabi-v7a when built).
            val requestedAbi = providers.gradleProperty("abi").orNull
            val jniDir = rootProject.file("telegram/src/main/jniLibs")
            val debugAbis = if (!requestedAbi.isNullOrBlank()) {
                listOf(requestedAbi)
            } else {
                listOf("arm64-v8a", "armeabi-v7a", "x86_64").filter { File(jniDir, "$it/libtdjni.so").exists() }
                    .ifEmpty { listOf("arm64-v8a", "x86_64") }
            }
            ndk { abiFilters += debugAbis }
        }
        release {
            buildConfigField("boolean", "TELEGRAM_TEST_DC", "false")
            if (keystore != null) signingConfig = signingConfigs.getByName("release")
            // Only where TDLib is built (Scripts/build-tdlib.sh): Play Store AAB splits per ABI so 64-bit phones
            // never download 32-bit native code, while 32-bit phones (e.g. Galaxy A02s) still run cleanly.
            val jniDir = rootProject.file("telegram/src/main/jniLibs")
            val releaseAbis = listOf("arm64-v8a", "armeabi-v7a").filter { File(jniDir, "$it/libtdjni.so").exists() }
                .ifEmpty { listOf("arm64-v8a") }
            ndk { abiFilters += releaseAbis }
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    // The review demo's sample files, shared with the iPhone app: one copy in the repository.
    sourceSets.getByName("main").assets.directories.add("../../iOS/DemoLibrary")
    // Shared storage conformance vectors for the Debug-only live Drive check.
    sourceSets.getByName("androidTest").assets.directories.add("../../docs/test-vectors")
    buildFeatures {
        compose = true
        buildConfig = true
    }
    testOptions {
        unitTests.isReturnDefaultValues = true
    }
}

tasks.withType<Test> {
    useJUnitPlatform()
}

dependencies {
    implementation(project(":core"))
    implementation(project(":telegram"))
    implementation(project(":data"))

    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime)
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui)
    implementation(libs.compose.material3)
    implementation(libs.compose.ui.tooling.preview)
    implementation(libs.coil.compose)
    implementation(libs.coil.video)
    implementation(libs.media3.exoplayer)
    implementation(libs.media3.ui)
    implementation(libs.telephoto.coil3)
    implementation(libs.maplibre)
    implementation(libs.work.runtime)
    implementation(libs.play.services.code.scanner)
    debugImplementation(libs.compose.ui.tooling)
    debugImplementation(libs.compose.ui.test.manifest)

    testImplementation(platform(libs.junit.bom))
    testImplementation(libs.junit.jupiter)
    testRuntimeOnly(libs.junit.launcher)

    androidTestImplementation(platform(libs.compose.bom))
    androidTestImplementation(libs.compose.ui.test.junit4)
    androidTestImplementation(libs.androidx.test.junit)
    androidTestImplementation(libs.androidx.test.runner)
}
