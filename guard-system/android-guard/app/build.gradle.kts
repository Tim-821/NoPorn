import java.io.File

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

val keyStoreFile = File("/Users/a0000/tools/guard-key/guard.jks")
val keyPassFile = File("/Users/a0000/tools/guard-key/guard-password.txt")
val guardPass = if (keyPassFile.exists()) keyPassFile.readText().trim() else ""

android {
    namespace = "com.bulldog.guard"
    compileSdk = 34

    defaultConfig {
        applicationId = "com.bulldog.guard"
        minSdk = 26
        targetSdk = 34
        versionCode = 11
        versionName = "3.2"
    }

    androidResources {
        noCompress += "tflite"
    }

    signingConfigs {
        create("release") {
            storeFile = keyStoreFile
            storePassword = guardPass
            keyAlias = "guard"
            keyPassword = guardPass
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            signingConfig = signingConfigs.getByName("release")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
}

dependencies {
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("org.tensorflow:tensorflow-lite:2.14.0")
}
