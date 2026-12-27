// SPDX-License-Identifier: LicenseRef-Akroa
plugins {
    alias(libs.plugins.kotlin.jvm)
    alias(libs.plugins.kotlin.serialization)
    application
}

kotlin {
    jvmToolchain(17)
}

dependencies {
    implementation(libs.kotlinx.serialization.json)
}

application {
    mainClass.set("app.akroa.mock.MainKt")
}
