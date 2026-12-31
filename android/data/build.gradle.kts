plugins {
    alias(libs.plugins.android.library)
    alias(libs.plugins.ksp)
}

android {
    namespace = "app.lelvo.data"
    compileSdk = 37
    defaultConfig { minSdk = 29 }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    testOptions {
        unitTests.all {
            it.useJUnitPlatform()
            it.systemProperty("lelvo.vectors", rootProject.file("../docs/test-vectors").absolutePath)
        }
    }
}

ksp {
    // Schema history checked in, so a later change to the index gets a reviewed migration.
    arg("room.schemaLocation", "$projectDir/schemas")
}

dependencies {
    api(project(":telegram"))
    implementation(libs.argon2kt)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.mlkit.labeling)
    // The fast version of videos (approved list: "Media3 Transformer for the fast version").
    implementation(libs.media3.transformer)
    implementation(libs.media3.effect)
    implementation(libs.room.runtime)
    ksp(libs.room.compiler)
    // Issue #148: Google Drive Authorization API (drive.file).
    implementation(libs.play.services.auth)
    // E2EE cloud recovery key backup across Android phones (Google Block Store).
    implementation(libs.play.services.blockstore)
    // Lelvo Plus (phase2_plus Step 0): Google Play Billing Library 8.x.
    api(libs.play.billing)

    testImplementation(platform(libs.junit.bom))
    testImplementation(libs.junit.jupiter)
    testRuntimeOnly(libs.junit.launcher)
    testImplementation(kotlin("test-junit5"))
    testImplementation(libs.kotlinx.coroutines.core)
}
