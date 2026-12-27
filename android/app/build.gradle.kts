// SPDX-License-Identifier: LicenseRef-Akroa
import java.util.Properties

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

val appName = providers.gradleProperty("akroa.appName").get()
val appId = providers.gradleProperty("akroa.applicationId").get()

// The release key is never in the repo. A properties file outside it says where the key is:
// the file named by AKROA_SIGNING, or ~/.config/akroa-android/signing.properties.
// Without that file the release build still works and comes out unsigned.
val signingFile = File(
    providers.environmentVariable("AKROA_SIGNING").orNull
        ?: "${System.getProperty("user.home")}/.config/akroa-android/signing.properties",
)
val signing = Properties().apply { if (signingFile.isFile) signingFile.inputStream().use { load(it) } }

android {
    namespace = "app.akroa"
    compileSdk = 36
    buildToolsVersion = "36.0.0"

    defaultConfig {
        applicationId = appId
        minSdk = 29
        targetSdk = 36
        versionCode = providers.gradleProperty("akroa.versionCode").get().toInt()
        versionName = providers.gradleProperty("akroa.versionName").get()
        resValue("string", "app_name", appName)
        // Optional. A build made for one server can offer its address in Settings, so only the
        // token is left to enter. Empty in this repository: pass -Pakroa.defaultServerUrl=...
        val defaultServer = providers.gradleProperty("akroa.defaultServerUrl").orNull.orEmpty()
        buildConfigField("String", "DEFAULT_SERVER_URL", "\"${defaultServer.replace("\\", "").replace("\"", "")}\"")
    }

    signingConfigs {
        if (signing.getProperty("storeFile") != null) {
            create("release") {
                storeFile = File(signing.getProperty("storeFile"))
                storePassword = signing.getProperty("storePassword")
                keyAlias = signing.getProperty("keyAlias")
                keyPassword = signing.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            signingConfig = signingConfigs.findByName("release")
        }
    }

    // F-Droid wants builds it can reproduce, so no build-time metadata from Google's tooling.
    dependenciesInfo {
        includeInApk = false
        includeInBundle = false
    }

    buildFeatures {
        compose = true
        buildConfig = true
        resValues = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

dependencies {
    implementation(project(":core"))
    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.okhttp)
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.process)
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.compose.foundation)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.work.runtime)
    implementation(libs.androidx.fragment)
    implementation(libs.androidx.biometric)
    implementation(libs.androidx.camera.core)
    implementation(libs.androidx.camera.camera2)
    implementation(libs.androidx.camera.lifecycle)
    implementation(libs.androidx.camera.view)
}
