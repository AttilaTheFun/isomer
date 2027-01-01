import Testing

/// The fields the tree shows on the Mac (FieldHostChecks.swift).
@Suite(.serialized)
struct FieldHostTests {
    @Test(arguments: FieldHostCheck.all)
    func field(_ check: FieldHostCheck) async throws { try await check.run() }
}

/// A joined text's sizes on the Mac (JoinedTextChecks.swift).
@Test @MainActor func joinedTextSizes() throws { try checkJoinedTextSizes() }

/// Dividers in a row on the Mac (DividerChecks.swift).
@Test @MainActor func dividersInARow() throws { try checkDividersInARow() }
