plugins {
    id("com.android.application") version "9.2.0"
    id("org.jetbrains.kotlin.plugin.compose") version "2.2.10"
}
android {
    namespace = "io.github.stillemptynow.promax"
    compileSdk = 37
    defaultConfig {
        applicationId = "io.github.stillemptynow.promax.preview"
        minSdk = 26
        targetSdk = 37
        versionCode = 5005
        versionName = "0.1.0-beta"
    }
    // An isolated CI-only UI preview: debug signing; no shared app data or Internet.
    buildTypes {
        create("screenshots") {
            initWith(getByName("debug"))
            applicationIdSuffix = ".screenshots"
            matchingFallbacks += listOf("debug")
        }
    }
    buildFeatures { compose = true }
}
dependencies {
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("org.msgpack:msgpack-core:0.9.15")
    implementation("at.yawk.lz4:lz4-java:1.10.1")
    implementation("androidx.lifecycle:lifecycle-viewmodel-ktx:2.9.4")
    testImplementation("org.json:json:20250517")
    implementation(platform("androidx.compose:compose-bom:2025.10.01"))
    implementation("androidx.activity:activity-compose:1.11.0")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-core")
    implementation("androidx.compose.foundation:foundation")
    testImplementation("junit:junit:4.13.2")
}
