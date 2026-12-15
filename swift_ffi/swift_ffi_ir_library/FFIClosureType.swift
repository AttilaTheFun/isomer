/// The shape of a bridged closure (a parameter, or a function's return):
/// canonical element type names (scalars, generic parameter names,
/// `@ExportedStruct`s, `Result<...>` spellings), the return type (`Void`
/// when absent), and whether it throws. A consumer's closure crosses into
/// Swift as a single-method foreign object (a dispatcher); a Swift closure
/// crosses out as a closure handle the consumer calls and releases.
/// Arguments travel erased (arity is static).
public struct FFIClosureType: Codable, Equatable {
    public var parameters: [String]
    public var returnType: String
    public var isThrowing: Bool

    public init(parameters: [String], returnType: String, isThrowing: Bool = false) {
        self.parameters = parameters
        self.returnType = returnType
        self.isThrowing = isThrowing
    }

    private enum CodingKeys: String, CodingKey {
        case parameters, returnType, isThrowing
    }

    /// Backward-compatible decoding: IR written before closure returns
    /// existed lacks `isThrowing`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        parameters = try container.decode([String].self, forKey: .parameters)
        returnType = try container.decode(String.self, forKey: .returnType)
        isThrowing = try container.decodeIfPresent(Bool.self, forKey: .isThrowing) ?? false
    }
}
