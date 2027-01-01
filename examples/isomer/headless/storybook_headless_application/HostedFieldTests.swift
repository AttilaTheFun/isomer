import Testing

/// The fields Isomer's tree shows on the iPhone (FieldHostChecks.swift), in
/// this app: any app with a window will do. Inside the Storybook's suite, so
/// that its serialized tests never drive the app under this window.
extension StorybookHeadlessTests {
    @Suite struct Fields {
        @Test(arguments: FieldHostCheck.all)
        func field(_ check: FieldHostCheck) async throws { try await check.run() }
    }

    /// A joined text's sizes on the iPhone (JoinedTextChecks.swift).
    @Test @MainActor func joinedTextSizes() throws { try checkJoinedTextSizes() }

    /// Dividers in a row on the iPhone (DividerChecks.swift).
    @Test @MainActor func dividersInARow() throws { try checkDividersInARow() }
}
