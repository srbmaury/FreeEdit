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
}
// -PfreeeditNdk=<version> builds with the NDK and SDK that are already installed.
providers.gradleProperty("freeeditNdk").orNull?.let { ndk ->
    subprojects {
        plugins.withId("com.android.library") {
            extensions
                .getByType<com.android.build.api.variant.LibraryAndroidComponentsExtension>()
                .finalizeDsl {
                    it.ndkVersion = ndk
                    // Newer platforms are backwards compatible for compiling.
                    it.compileSdk = maxOf(it.compileSdk ?: 0, 36)
                }
        }
    }
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
