allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)

    // Some plugins still declare an older compileSdk than the newest Flutter
    // plugins require (file_picker 8.x builds against 34, while
    // flutter_plugin_android_lifecycle asks for 36 or later). Raising every
    // module to the same API level keeps Gradle happy. minSdk and targetSdk
    // are untouched, so the app runs on the same phones. This is registered
    // before anything forces evaluation, and runs after each module has set
    // its own value.
    afterEvaluate {
        val android = extensions.findByName("android")
        if (android is com.android.build.gradle.BaseExtension) {
            android.compileSdkVersion(36)
        }
    }
}

subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
