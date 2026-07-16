import com.android.build.api.dsl.SigningConfig
import java.util.Properties

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

val releaseSigningProperties = Properties()
val releaseSigningPropertiesFile = rootProject.file("key.properties")
val requiredReleaseSigningProperties = listOf(
    "storeFile",
    "storePassword",
    "keyAlias",
    "keyPassword",
)

if (releaseSigningPropertiesFile.isFile) {
    releaseSigningPropertiesFile.inputStream().use(releaseSigningProperties::load)
}

fun missingReleaseSigningProperties(): List<String> =
    requiredReleaseSigningProperties.filter { propertyName ->
        releaseSigningProperties.getProperty(propertyName).isNullOrBlank()
    }

fun configureReleaseSigning(signingConfig: SigningConfig) {
    signingConfig.storeFile = rootProject.file(
        releaseSigningProperties.getProperty("storeFile"),
    )
    signingConfig.storePassword = releaseSigningProperties.getProperty("storePassword")
    signingConfig.keyAlias = releaseSigningProperties.getProperty("keyAlias")
    signingConfig.keyPassword = releaseSigningProperties.getProperty("keyPassword")
}

fun validateReleaseSigningConfiguration() {
    val missingProperties = missingReleaseSigningProperties()
    check(missingProperties.isEmpty()) {
        "Release signing requires android/key.properties with non-empty " +
            missingProperties.joinToString(", ") + "."
    }

    val storeFile = rootProject.file(releaseSigningProperties.getProperty("storeFile"))
    check(storeFile.isFile) {
        "Release signing storeFile does not point to an existing keystore."
    }
}

android {
    namespace = "com.badggit.telemux"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.badggit.telemux"
        minSdk = 30
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            if (missingReleaseSigningProperties().isEmpty()) {
                configureReleaseSigning(this)
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
        }
    }
}

tasks.matching { task -> task.name == "preReleaseBuild" }.configureEach {
    doFirst {
        validateReleaseSigningConfiguration()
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
    implementation("androidx.biometric:biometric:1.1.0")
    testImplementation("junit:junit:4.13.2")
}
