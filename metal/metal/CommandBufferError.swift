// A command buffer's failure. As with MTLLibraryError, code and userInfo
// are available without Objective-C bridging.
public let MTLCommandBufferErrorDomain = "MTLCommandBufferErrorDomain"

public struct MTLCommandBufferError: Error, Hashable, @unchecked Sendable {
    public enum Code: UInt, Sendable {
        case none = 0
        case `internal` = 1
        case deviceRemoved = 11

        public static func ~= (match: Code, error: any Error) -> Bool {
            (error as? MTLCommandBufferError)?.code == match
        }
    }

    public let code: Code
    public let userInfo: [String: Any]

    public init(_ code: Code, userInfo: [String: Any] = [:]) {
        self.code = code
        self.userInfo = userInfo
    }

    public static var errorDomain: String { MTLCommandBufferErrorDomain }
    public var errorCode: Int { Int(code.rawValue) }
    public var errorUserInfo: [String: Any] { userInfo }

    public static var none: Code { .none }
    public static var `internal`: Code { .internal }
    public static var deviceRemoved: Code { .deviceRemoved }

    private var message: String? { userInfo["NSLocalizedDescription"] as? String }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.code == rhs.code && lhs.message == rhs.message
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(code)
        hasher.combine(message)
    }
}
