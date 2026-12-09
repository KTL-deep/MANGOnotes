allprojects { repositories { google(); mavenCentral() } }
rootProject.layout.buildDirectory.set(file("../build/android"))
subprojects { layout.buildDirectory.set(rootProject.layout.buildDirectory.dir(project.name)) }
tasks.register<Delete>("clean") { delete(rootProject.layout.buildDirectory) }
