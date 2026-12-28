import Testing

/// The fields the tree shows on the Mac (FieldHostChecks.swift).
@Suite(.serialized)
struct FieldHostTests {
    @Test(arguments: FieldHostCheck.all)
    func field(_ check: FieldHostCheck) async throws { try await check.run() }
}
