import Testing
import Foundation
@testable import BastionCore

@Suite("PreferencesStore")
struct PreferencesStoreTests {

    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("bastion-prefs-test-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("preferences.json")
    }

    @Test func loadReturnsDefaultsWhenMissing() {
        let store = PreferencesStore(file: tempFile())
        let prefs = store.load()
        #expect(prefs == BastionPreferences())
        #expect(prefs.notifyOnMasterDrop == true)
        #expect(prefs.defaultTerminal == nil)
    }

    @Test func updatePreservesUnmodifiedFields() throws {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = PreferencesStore(file: file)

        try store.save(BastionPreferences(
            defaultTerminal: .iterm2,
            notifyOnMasterDrop: false,
            notifyOnCertExpiry: true,
            notifyOnPersistExpiry: true,
            allowRemoteInfoFetch: true
        ))

        // Simulates `bastion terminal set ghostty` — must not clobber other fields.
        try store.update { $0.defaultTerminal = .ghostty }

        let loaded = store.load()
        #expect(loaded.defaultTerminal == .ghostty)
        #expect(loaded.notifyOnMasterDrop == false)
        #expect(loaded.notifyOnCertExpiry == true)
        #expect(loaded.notifyOnPersistExpiry == true)
        #expect(loaded.allowRemoteInfoFetch == true)
    }

    @Test func decodesPartialLegacyJSON() throws {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let legacy = #"{"schemaVersion":1,"defaultTerminal":"warp"}"#
        try Data(legacy.utf8).write(to: file)

        let loaded = PreferencesStore(file: file).load()
        #expect(loaded.defaultTerminal == .warp)
        #expect(loaded.notifyOnMasterDrop == true)
        #expect(loaded.notifyOnCertExpiry == false)
    }
}

@Suite("BastionCore helpers")
struct BastionCoreHelperTests {

    @Test func formatEndpointOmitsDefaultPort() {
        #expect(BastionCore.formatEndpoint(user: nil, hostname: "example.com", port: 22) == "example.com")
        #expect(BastionCore.formatEndpoint(user: "dan", hostname: "example.com", port: 22) == "dan@example.com")
        #expect(BastionCore.formatEndpoint(user: "dan", hostname: "example.com", port: 2222) == "dan@example.com:2222")
        #expect(BastionCore.formatEndpoint(user: nil, hostname: "example.com", port: 2200) == "example.com:2200")
    }

    @Test func importCandidateSortingModes() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_100_000)
        let alpha = ImportCandidate(
            id: ParsedConnection.DedupKey(ParsedConnection(hostname: "a.example", source: .sshConfig)),
            suggestedAlias: "alpha", hostname: "a.example", user: nil, port: 22,
            lastSeen: t1, invocationCount: 10
        )
        let beta = ImportCandidate(
            id: ParsedConnection.DedupKey(ParsedConnection(hostname: "b.example", source: .sshConfig)),
            suggestedAlias: "beta", hostname: "b.example", user: nil, port: 22,
            lastSeen: t2, invocationCount: 2
        )
        let input = [beta, alpha]
        #expect(input.sorted(by: .recent).map(\.suggestedAlias) == ["beta", "alpha"])
        #expect(input.sorted(by: .mostUsed).map(\.suggestedAlias) == ["alpha", "beta"])
        #expect(input.sorted(by: .alphabetical).map(\.suggestedAlias) == ["alpha", "beta"])
    }
}
