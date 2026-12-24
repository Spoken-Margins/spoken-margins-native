plugins { id("sm.library") }

dependencies {
    implementation(project(":core:bridge"))
    implementation(libs.onnxruntime)
    implementation(libs.okhttp)
}
