package dev.isomer.sdksmoke

/**
 * The same checks from a `main`, printed: run by an Android's own runtime
 * (`dalvikvm64 -cp smoke.apk dev.isomer.sdksmoke.SmokeMain`) where there is no
 * activity manager to launch SmokeActivity (sdk_smoke run-old-android).
 */
object SmokeMain {
  @JvmStatic
  fun main(arguments: Array<String>) {
    println(SmokeBridge.smokeReport())
    System.out.flush()
    // The checks may leave threads behind (URLSession's), as an app's do.
    Runtime.getRuntime().halt(0)
  }
}
