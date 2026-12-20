// A host can own a restricted device without exposing it to applications
// through MTLCreateSystemDefaultDevice or replacing another view's backend.
package import IsomerMetal

package func _isomerPrivateDevice(backend: any MetalBackend) -> any MTLDevice {
    IsomerDevice(backend: backend)
}
