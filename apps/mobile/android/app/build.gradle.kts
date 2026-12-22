import java.io.FileInputStream
import java.util.Properties

// Release signing material lives outside the repository. A development device
// update may explicitly retain its debug certificate without clearing user data.
// Distributable releases must never silently fall back to that certificate.
val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties().apply {
    if (keystorePropertiesFile.exists()) FileInputStream(keystorePropertiesFile).use { load(it) }
}
val hasReleaseSigning = keystorePropertiesFile.exists() &&
    listOf("storeFile", "storePassword", "keyAlias", "keyPassword").all { keystoreProperties[it] != null }

val deviceDebugSigning = System.getenv("TRIMMY_DEVICE_DEBUG_SIGNING") == "true"

gradle.taskGraph.whenReady {
    if (allTasks.any { it.name.contains("Release", ignoreCase = true) } &&
        !hasReleaseSigning && !deviceDebugSigning) {
        throw GradleException("Release signing is missing. Configure android/key.properties, or explicitly set TRIMMY_DEVICE_DEBUG_SIGNING=true for a local device build.")
    }
}

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.trimmy.trimmy"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.trimmy.trimmy"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // privy_flutter 0.10.2's native dependency requires Android API 28.
        minSdk = 28
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["appLabel"] = "Trimmy"
        manifestPlaceholders["privyRedirectScheme"] = "com.trimmy.trimmy.privy"
    }

    flavorDimensions += "experience"
    productFlavors {
        create("production") {
            dimension = "experience"
        }
        create("review") {
            dimension = "experience"
            applicationIdSuffix = ".review"
            versionNameSuffix = "-review"
            manifestPlaceholders["appLabel"] = "Trimmy UI Review"
            manifestPlaceholders["privyRedirectScheme"] = "com.trimmy.trimmy.review.privy"
        }
    }

    // Flutter compiles only the requested platform, but plugins still bring
    // every one of theirs. Drop those, so a phone the app cannot run on is
    // refused at install instead of crashing at launch.
    if (project.findProperty("target-platform") == "android-arm64") {
        packaging {
            jniLibs.excludes += listOf("lib/armeabi-v7a/**", "lib/x86/**", "lib/x86_64/**")
        }
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseSigning && !deviceDebugSigning) {
                signingConfigs.getByName("release")
            } else {
                // Explicit local-device build; never a store/release artifact.
                signingConfigs.getByName("debug")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    // The published library asks for Android's test helpers, which would put
    // openable test screens in the app people install.
    implementation("com.solanamobile:mobile-wallet-adapter-clientlib-ktx:2.0.7") {
        exclude(group = "androidx.test")
        exclude(group = "androidx.test.ext")
        exclude(group = "androidx.test.espresso")
        exclude(group = "androidx.test.services")
    }
    implementation("androidx.activity:activity-ktx:1.10.1")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.9.0")
    testImplementation("junit:junit:4.13.2")
}
