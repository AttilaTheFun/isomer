// A host can own a restricted device without exposing it to applications
// through MTLCreateSystemDefaultDevice or replacing another view's backend.
package import IsomerMetal

package func _isomerPrivateDevice(backend: any MetalBackend) -> any MTLDevice {
    IsomerDevice(backend: backend)
}

/// The backend that made this device. The current backend can already
/// have changed when an app asks to observe an older device.
package func _isomerBackend(of device: any MTLDevice) -> (any MetalBackend)? {
    (device as? IsomerDevice)?.backend
}

/// Stop retaining the old default device once its host disconnects.
/// A callback may already have requested the replacement's device.
package func _isomerReleaseDefault(for backend: any MetalBackend) {
    if IsomerDevice.shared?.backend === backend { IsomerDevice.shared = nil }
}
