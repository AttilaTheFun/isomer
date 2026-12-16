// A Swift closure behind a Kotlin function: the +1 handle an exported
// function returned (or Swift passed to a Kotlin interface implementation).
// The generated function owns one of these; calls cross through `call`, and
// the handle is released when the function (and so this) is collected, or
// early through `close()`.
package swiftffi

class SwiftClosureHandle(
  private var handle: Long,
  private val callRaw: (Long, ByteArray) -> ByteArray,
  private val releaseRaw: (Long) -> Unit,
) : AutoCloseable {
  /** Calls the Swift closure with its arguments' blobs and decodes the result;
   * a Swift throw surfaces as [SwiftError]. */
  fun call(args: ByteArray): Any? {
    val bits = handle
    check(bits != 0L) { "Swift closure used after close()" }
    val decoded = BridgeBlob.decode(callRaw(bits, args))
    if (decoded is SwiftErrorMessage) throw SwiftError(decoded.message)
    return decoded
  }

  /** Releases the Swift closure. Idempotent. */
  override fun close() {
    if (handle != 0L) {
      releaseRaw(handle)
      handle = 0L
    }
  }

  @Suppress("removal", "deprecation")
  protected fun finalize() {
    close()
  }
}
