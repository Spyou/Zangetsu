allprojects {
    repositories {
        google()
        mavenCentral()
        maven { url = uri("https://jitpack.io") } // CloudStream library (feature/extra)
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
}
subprojects {
    // Flutter's integration_test plugin declares a dynamic runner version (1.2+).
    // Match the app's pinned test runner to avoid remote Maven metadata lookups.
    if (name == "integration_test") {
        configurations.configureEach {
            resolutionStrategy.force("androidx.test:runner:1.6.2")
        }
    }
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
