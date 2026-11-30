import Foundation

/// Minimal canonical types that the rest of the codebase (and tests)
/// import via `BastionCore`. Filled out in commit 2 onwards as features
/// land; commit 1 just needs the module to compile.

public enum BastionCore {
    public static let schemaVersion = 1

    /// Canonical `user@hostname:port` display string (omitting `:22`).
    public static func formatEndpoint(user: String?, hostname: String, port: Int = 22) -> String {
        let userPart = user.map { "\($0)@" } ?? ""
        let portPart = port != 22 ? ":\(port)" : ""
        return "\(userPart)\(hostname)\(portPart)"
    }
}
