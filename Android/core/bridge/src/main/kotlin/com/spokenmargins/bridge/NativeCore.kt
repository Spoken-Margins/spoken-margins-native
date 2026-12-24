package com.spokenmargins.bridge

/** The C entry point in Android/bridge/Sources/CJNIShim/shim.c. Use [SwiftCore]. */
internal object NativeCore {
    init {
        // JVM tests load the host build by path; the app loads the one packed for its phone.
        val hostBuild = System.getProperty("smcore.path")
        if (hostBuild != null) System.load(hostBuild) else System.loadLibrary("smcore")
    }

    @JvmStatic
    external fun call(method: String, input: ByteArray): ByteArray
}
