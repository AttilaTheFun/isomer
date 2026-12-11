// CAMetalLayer on Android's IsomerMetalSurfaceViews: what an app's Swift
// imports to bind a layer to a view's surface (`CAMetalLayer(surface:)`, as
// IsomerMetalWeb's on a canvas). The views' host is IsomerMetalAndroidHost,
// which the app binds beside its Swift (docs/metal_surfaces.md, "On Android").

import QuartzCore

extension CAMetalLayer {
    /// A layer on the IsomerMetalSurfaceView whose `surfaceID` is `surface`.
    public convenience init(surface: Int32) {
        self.init()
        _surface = surface
        _refreshMetrics()
    }

    /// The view's surface it draws to.
    public var surface: Int32 { _surface }
}
