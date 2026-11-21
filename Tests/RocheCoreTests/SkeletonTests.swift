import Testing

@testable import RocheCore

@Test func bundleIdentifierMatchesLogSubsystem() {
    #expect(Roche.logSubsystem == Roche.bundleIdentifier)
}
