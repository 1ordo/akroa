// SPDX-License-Identifier: LicenseRef-Akroa
plugins {
    alias(libs.plugins.kotlin.jvm)
    alias(libs.plugins.kotlin.serialization)
}

kotlin {
    jvmToolchain(17)
}

dependencies {
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.okhttp)
    implementation(libs.zxing.core)

    testImplementation(project(":mock-server"))
    testImplementation(libs.kotlin.test)
    testImplementation(libs.kotlin.test.testng)
    testImplementation(libs.testng)
}

tasks.test {
    // TestNG is Apache-2.0. JUnit is EPL, which the project's licence rule excludes.
    useTestNG()
    testLogging {
        events("failed", "skipped")
        showStandardStreams = false
    }
}
