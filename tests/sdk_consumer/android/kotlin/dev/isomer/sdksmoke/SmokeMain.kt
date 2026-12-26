package dev.isomer.sdksmoke

/**
 * The same checks from a `main`, printed: run by an Android's own runtime
 * (`dalvikvm64 -cp smoke.apk dev.isomer.sdksmoke.SmokeMain`) where there is no
 * activity manager to launch SmokeActivity (sdk_smoke run-old-android). With
 * a library's path, that library is loaded instead, and nothing else is done.
 */
object SmokeMain {
  @JvmStatic
  fun main(arguments: Array<String>) {
    if (arguments.isEmpty()) {
      println(SmokeBridge.smokeReport())
    } else {
      System.load(arguments[0])
      println("SDKSMOKE LOADED")
    }
    System.out.flush()
    // The checks may leave threads behind (URLSession's), as an app's do.
    Runtime.getRuntime().halt(0)
  }
}
