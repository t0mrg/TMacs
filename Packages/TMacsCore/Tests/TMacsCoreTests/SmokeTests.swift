import Testing
@testable import TMacsCore

@Test func versionIsSet() {
    #expect(!TMacsCore.version.isEmpty)
}
