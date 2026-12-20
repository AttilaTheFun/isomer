#if ISOMER_SWIFTUI
#error("Feature settings reached the host SDK")
#endif

// A reference shared across the module boundary also catches a second
// instance of the SDK's global state.
public final class ProbeToken: Sendable {
    public static let shared = ProbeToken()
    private init() {}
}
