import Foundation

/// Persisted user preferences shared between the menu app and the `bastion` CLI.
/// Stored at `Paths.preferencesFile` (`preferences.json`).
public struct BastionPreferences: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var defaultTerminal: TerminalID?
    /// Notify on master-state transitions (alive → dead and dead → alive).
    /// Default true: the user opts into notification permission during onboarding
    /// and the FIDO/SSO lifecycle is the primary signal Bastion surfaces.
    public var notifyOnMasterDrop: Bool
    public var notifyOnCertExpiry: Bool
    public var notifyOnPersistExpiry: Bool
    public var allowRemoteInfoFetch: Bool

    public static let currentSchemaVersion = 1

    public init(
        schemaVersion: Int = currentSchemaVersion,
        defaultTerminal: TerminalID? = nil,
        notifyOnMasterDrop: Bool = true,
        notifyOnCertExpiry: Bool = false,
        notifyOnPersistExpiry: Bool = false,
        allowRemoteInfoFetch: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.defaultTerminal = defaultTerminal
        self.notifyOnMasterDrop = notifyOnMasterDrop
        self.notifyOnCertExpiry = notifyOnCertExpiry
        self.notifyOnPersistExpiry = notifyOnPersistExpiry
        self.allowRemoteInfoFetch = allowRemoteInfoFetch
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, defaultTerminal
        case notifyOnMasterDrop, notifyOnCertExpiry, notifyOnPersistExpiry
        case allowRemoteInfoFetch
    }

    // Forward- and backward-compatible decoding so partial files (e.g. written by
    // an older CLI version) preserve defaults for omitted keys.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        self.defaultTerminal = try c.decodeIfPresent(TerminalID.self, forKey: .defaultTerminal)
        self.notifyOnMasterDrop = try c.decodeIfPresent(Bool.self, forKey: .notifyOnMasterDrop) ?? true
        self.notifyOnCertExpiry = try c.decodeIfPresent(Bool.self, forKey: .notifyOnCertExpiry) ?? false
        self.notifyOnPersistExpiry = try c.decodeIfPresent(Bool.self, forKey: .notifyOnPersistExpiry) ?? false
        self.allowRemoteInfoFetch = try c.decodeIfPresent(Bool.self, forKey: .allowRemoteInfoFetch) ?? false
    }
}

/// Atomic file-backed store for `BastionPreferences`. Shared by the CLI and menu app
/// so updating one preference (e.g. `bastion terminal set`) never clobbers others.
public struct PreferencesStore: Sendable {
    public static let shared = PreferencesStore()
    public let file: URL

    public init(file: URL = Paths.preferencesFile) {
        self.file = file
    }

    public func load() -> BastionPreferences {
        guard FileManager.default.fileExists(atPath: file.path),
              let data = try? Data(contentsOf: file),
              let prefs = try? JSONDecoder().decode(BastionPreferences.self, from: data) else {
            return BastionPreferences()
        }
        return prefs
    }

    public func save(_ preferences: BastionPreferences) throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(preferences)
        try data.write(to: file, options: .atomic)
    }

    @discardableResult
    public func update(_ mutate: (inout BastionPreferences) -> Void) throws -> BastionPreferences {
        var prefs = load()
        mutate(&prefs)
        try save(prefs)
        return prefs
    }
}
