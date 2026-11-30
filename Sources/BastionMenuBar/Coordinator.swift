import AppKit
import Foundation
import SwiftUI
import Combine
import BastionCore
import BastionIdentifiers

/// Shared state for the host editor window. Owned by AppCoordinator
/// so opening the editor from anywhere (popover '+' button, host
/// context menu, expanded-card Edit) hands the draft into a single
/// Window scene that survives popover dismissal.
@MainActor
final class HostEditorState: ObservableObject {
    @Published var draft: ManagedHost = ManagedHost(alias: "new-host", hostname: "")
    @Published var originalAlias: String? = nil
}

/// Single source-of-truth observable state for the menu app. Polls
/// in-process `ConnectionEngine` on an adaptive cadence (5s open / 30s closed).
@MainActor
final class AppCoordinator: ObservableObject {

    @Published var status: StatusReport = StatusReport(appVersion: BastionVersion.value)
    @Published var lastMessage: String = "Loading…"
    @Published var defaultTerminal: TerminalID? = nil
    @Published var isRefreshing: Bool = false
    @Published var lastError: String? = nil

    /// Derived view-model the status-item badge reads instead of `status`
    /// directly. Equatable so we only re-publish when the badge changes.
    @Published private(set) var menuBarBadge: MenuBarBadge = .empty

    /// Cached installed terminals so the popover picker does not probe the
    /// filesystem on every 5-second refresh.
    @Published private(set) var installedTerminals: [TerminalSnapshot] = []

    /// Per-host transient auth state for interactive (FIDO/SSO) bootstrap UX.
    enum InteractiveAuthState: Equatable {
        case notRequired
        case authenticating(since: Date)
        case ready
        case failed(String)
    }

    @Published var interactiveAuthStates: [String: InteractiveAuthState] = [:]
    @Published var orphansByAlias: [String: [OrphanReaper.Orphan]] = [:]
    @Published var fidoMigrationCandidates: [HostSnapshot] = []
    @Published var fidoMigrationDialogPresented: Bool = false

    let engine = ConnectionEngine()
    let detector: TerminalDetector
    let factory = TerminalLauncherFactory()
    let preferences = MenuBarPreferences()
    let editorState = HostEditorState()

    /// Generation counter for `refreshNow()`. Stale in-flight snapshots drop
    /// their assignment if a newer refresh has already started.
    private var refreshGeneration: Int = 0
    private var refreshTask: Task<Void, Never>?
    private var bootstrapTasks: [String: Task<Void, Never>] = [:]
    private var popoverIsOpen: Bool = false
    private var pathWatcher: PathChangeWatcher?
    private var lastAliveHosts: Set<String> = []
    private var notifiedAt: [String: Date] = [:]

    init() {
        self.detector = TerminalDetector(
            whichResolver: WhichResolver(pathResolver: engine.pathResolver)
        )
        self.installedTerminals = detector.snapshots().filter(\.installed)
        self.defaultTerminal = preferences.defaultTerminal
            ?? detector.suggestedDefault()
        Task { await self.refreshNow() }
        startPolling()
        startPathWatcher()
    }

    deinit {
        refreshTask?.cancel()
        for task in bootstrapTasks.values { task.cancel() }
    }

    private func startPathWatcher() {
        let watcher = PathChangeWatcher { [weak self] in
            await self?.refreshNow()
        }
        watcher.start()
        self.pathWatcher = watcher
    }

    // MARK: - Lifecycle

    func popoverDidOpen() {
        popoverIsOpen = true
        Task { await refreshNow() }
    }

    func popoverDidClose() {
        popoverIsOpen = false
    }

    // MARK: - Polling

    private func startPolling() {
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                let interval: TimeInterval = (self?.popoverIsOpen ?? false) ? 5 : 30
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { break }
                await self?.refreshNow()
            }
        }
    }

    @discardableResult
    func refreshNow() async -> StatusReport {
        refreshGeneration += 1
        let myGen = refreshGeneration

        isRefreshing = true
        defer { isRefreshing = false }
        let report = await engine.snapshot(appVersion: BastionVersion.value)

        guard myGen == refreshGeneration else { return report }

        await detectAndNotifyTransitions(newReport: report)
        let newBadge = MenuBarBadge(
            anyMasterAlive: report.hosts.contains { $0.controlMaster.status == .running },
            anyWarning: report.iCloudSyncSuspected || !report.includeInstalled
        )
        self.status = report
        self.lastMessage = "Updated \(report.generatedAt.formatted(date: .omitted, time: .standard))"
        if newBadge != self.menuBarBadge {
            self.menuBarBadge = newBadge
        }

        // Scan for orphaned `ssh -fNM` processes only for hosts whose master is
        // not currently running, off the main actor.
        let aliasesNeedingScan = report.hosts
            .filter { $0.controlMaster.status != .running }
            .map(\.alias)
        if !aliasesNeedingScan.isEmpty {
            let scanned = await Self.scanOrphans(forAliases: aliasesNeedingScan)
            guard myGen == refreshGeneration else { return report }
            self.orphansByAlias = scanned
        } else {
            self.orphansByAlias = [:]
        }

        // FIDO migration scan: flag hosts where requiresInteractiveAuth is true
        // but registry-level controlMaster is not .on.
        if !fidoMigrationAcked {
            let registry = (try? engine.loadRegistry())?.hosts ?? []
            let needsMigration = Set(
                registry
                    .filter { $0.requiresInteractiveAuth && $0.controlMaster != .on }
                    .map { $0.alias.lowercased() }
            )
            let candidates = report.hosts.filter { needsMigration.contains($0.alias.lowercased()) }
            self.fidoMigrationCandidates = candidates
            if !candidates.isEmpty && !fidoMigrationDialogPresented {
                fidoMigrationDialogPresented = true
            } else if candidates.isEmpty {
                fidoMigrationDialogPresented = false
            }
        }

        return report
    }

    private nonisolated static func scanOrphans(forAliases aliases: [String]) async -> [String: [OrphanReaper.Orphan]] {
        var byAlias: [String: [OrphanReaper.Orphan]] = [:]
        for alias in aliases {
            if Task.isCancelled { break }
            let found = OrphanReaper.scan(forAlias: alias)
            if !found.isEmpty { byAlias[alias] = found }
        }
        return byAlias
    }

    // MARK: - FIDO migration & orphan cleanup

    var fidoMigrationAcked: Bool {
        FileManager.default.fileExists(atPath: Paths.fidoMigrationAckedMarker.path)
    }

    func fidoMigrationFixAll() {
        Task {
            for candidate in fidoMigrationCandidates {
                guard var host = (try? engine.loadRegistry())?.host(named: candidate.alias) else { continue }
                host.controlMaster = .on
                if case .inherit = host.controlPersist {
                    host.controlPersist = .defaultChoice
                }
                _ = await upsertHost(host, skipIntegrationPass: true)
            }
            ackFidoMigration()
            await refreshNow()
        }
    }

    func ackFidoMigration() {
        try? Paths.ensureAppSupportDirectoryExists()
        let dir = Paths.fidoMigrationAckedMarker.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? Data().write(to: Paths.fidoMigrationAckedMarker, options: .atomic)
        fidoMigrationDialogPresented = false
    }

    func reapOrphans(for alias: String) {
        let orphans = orphansByAlias[alias] ?? []
        guard !orphans.isEmpty else { return }
        Task {
            let result = await OrphanReaper.reap(
                alias: alias,
                pids: orphans.map(\.pid),
                engine: engine
            )
            if !result.pidsFailed.isEmpty {
                lastError = "Couldn't reap \(result.pidsFailed.count) orphan(s) — they may have already exited or escalated privileges."
            }
            await refreshNow()
        }
    }

    // MARK: - Registry mutations

    @discardableResult
    func upsertHost(_ host: ManagedHost, skipIntegrationPass: Bool = false) async -> ManagedConfigWriteResult? {
        do {
            let result = try await engine.upsertHost(host, skipIntegrationPass: skipIntegrationPass)
            await refreshNow()
            return result
        } catch {
            lastError = "Save failed: \(error)"
            return nil
        }
    }

    func deleteHost(_ alias: String) {
        cancelBootstrap(for: alias)
        Task {
            var pruned = status
            pruned.hosts.removeAll { $0.alias.lowercased() == alias.lowercased() }
            self.status = pruned
            interactiveAuthStates.removeValue(forKey: alias)
            do {
                try await engine.removeHost(alias)
                await refreshNow()
            } catch {
                lastError = "Delete failed for \(alias): \(error)"
                await refreshNow()
            }
        }
    }

    func installSSHConfigInclude() {
        Task {
            do {
                _ = try engine.scanner.ensureIncludeInstalled()
                await refreshNow()
            } catch {
                lastError = "Couldn't install Include: \(error)"
            }
        }
    }

    @discardableResult
    func applyImportCandidates(
        _ candidates: [ImportCandidate],
        controlMaster: ControlMasterChoice = .on,
        controlPersist: ControlPersistChoice = .inherit
    ) async -> (applied: Int, skipped: Int) {
        var applied = 0
        var skipped = 0
        for candidate in candidates where !candidate.alreadyManaged {
            let host = ManagedHost(
                alias: candidate.suggestedAlias,
                hostname: candidate.hostname,
                user: candidate.user,
                port: candidate.port,
                identityFiles: candidate.identityFiles,
                controlMaster: controlMaster,
                controlPersist: controlPersist
            )
            do {
                _ = try await engine.upsertHost(host, skipIntegrationPass: true)
                applied += 1
            } catch {
                skipped += 1
                lastError = "Skipped \(candidate.suggestedAlias): \(error)"
            }
        }
        if applied > 0 {
            await refreshNow()
        }
        return (applied, skipped)
    }

    // MARK: - Notifications

    private func detectAndNotifyTransitions(newReport: StatusReport) async {
        let alive = Set(newReport.hosts.filter { $0.controlMaster.status == .running }.map(\.alias))
        defer { lastAliveHosts = alive }
        guard preferences.notifyOnMasterDrop else { return }
        let dropped = lastAliveHosts.subtracting(alive)
        let connected = alive.subtracting(lastAliveHosts)
        let now = Date()
        for alias in dropped {
            if let last = notifiedAt[alias], now.timeIntervalSince(last) < 60 { continue }
            notifiedAt[alias] = now
            await NotificationDispatcher.shared.post(
                category: .masterDropped,
                host: alias,
                body: "Authentication expired. Open Bastion and click Unlock for the day to re-authenticate."
            )
        }
        for alias in connected {
            if let last = notifiedAt[alias], now.timeIntervalSince(last) < 60 { continue }
            notifiedAt[alias] = now
            let persistLabel: String = {
                guard let snap = newReport.hosts.first(where: { $0.alias == alias }),
                      let persist = snap.controlMaster.persistSeconds, persist > 0 else {
                    return "the persist window"
                }
                let h = persist / 3600
                if h > 0 { return "\(h) hour\(h == 1 ? "" : "s")" }
                let m = persist / 60
                return "\(m) minute\(m == 1 ? "" : "s")"
            }()
            await NotificationDispatcher.shared.post(
                category: .masterReady,
                host: alias,
                body: "Connects will be instant for \(persistLabel)."
            )
        }
    }

    // MARK: - Actions & Connect / Unlock

    func openHostEditor(for alias: String? = nil) {
        if let alias,
           let existing = ((try? engine.loadRegistry()) ?? HostRegistry()).host(named: alias) {
            editorState.draft = existing
            editorState.originalAlias = existing.alias
        } else {
            editorState.draft = ManagedHost(alias: "new-host", hostname: "")
            editorState.originalAlias = nil
        }
    }

    func setDefaultTerminal(_ id: TerminalID) {
        preferences.defaultTerminal = id
        self.defaultTerminal = id
    }

    func authState(for host: HostSnapshot) -> InteractiveAuthState {
        if let stored = interactiveAuthStates[host.alias] {
            switch stored {
            case .authenticating, .failed:
                return stored
            case .notRequired, .ready:
                break
            }
        }
        if host.requiresInteractiveAuth && host.controlMaster.status == .running {
            return .ready
        }
        return .notRequired
    }

    func connect(_ alias: String, newWindow: Bool = false) {
        guard !isAuthenticating(alias) else { return }
        bootstrapTasks[alias] = Task { [weak self] in
            defer { self?.bootstrapTasks.removeValue(forKey: alias) }
            await self?.connectImpl(alias, newWindow: newWindow)
        }
    }

    func unlockMaster(_ alias: String) {
        guard !isAuthenticating(alias) else { return }
        interactiveAuthStates[alias] = .authenticating(since: Date())
        bootstrapTasks[alias] = Task { [weak self] in
            defer { self?.bootstrapTasks.removeValue(forKey: alias) }
            await self?.unlockMasterImpl(alias)
        }
    }

    private func isAuthenticating(_ alias: String) -> Bool {
        if case .authenticating(let since) = interactiveAuthStates[alias],
           Date().timeIntervalSince(since) < 180 {
            return true
        }
        return false
    }

    private func cancelBootstrap(for alias: String) {
        bootstrapTasks.removeValue(forKey: alias)?.cancel()
    }

    private func connectImpl(_ alias: String, newWindow: Bool) async {
        guard let terminalID = defaultTerminal else {
            lastError = "No default terminal set. Open Setup to pick one."
            return
        }
        let launcher = factory.launcher(for: terminalID)
        let env = engine.pathResolver.environment()
        let host = (try? engine.loadRegistry())?.host(named: alias)

        // Pre-flight effective config with a 500ms timeout before flipping UI state.
        let preflight = await engine.reader.effectiveConfigWithTimeout(forAlias: alias, timeout: 0.5)
        if host?.requiresInteractiveAuth == true,
           let pf = preflight,
           !(pf.controlMasterEnabled && pf.usableControlPath != nil) {
            interactiveAuthStates[alias] = .failed(
                "ControlMaster not configured for this FIDO host — open the editor and switch ControlMaster to On."
            )
            lastError = "FIDO host \(alias) needs ControlMaster=On. Open the editor."
            return
        }

        // Fast path 1: master already alive → multiplex into a shell.
        let state = (try? await engine.checkMaster(alias)) ?? ControlMasterState(status: .unknown)
        if state.status == .running {
            if host?.requiresInteractiveAuth == true {
                interactiveAuthStates[alias] = .ready
            }
            launch(launcher: launcher, argv: ["ssh", alias], newWindow: newWindow, env: env)
            return
        }

        // Fast path 2: BatchMode bootstrap with hard 2s timeout.
        if state.enabled,
           let bg = await engine.establishBackgroundMasterWithTimeout(alias, timeout: 2.0),
           bg.exitCode == 0 {
            if host?.requiresInteractiveAuth == true {
                interactiveAuthStates[alias] = .ready
            }
            launch(launcher: launcher, argv: ["ssh", alias], newWindow: newWindow, env: env)
            await refreshNow()
            return
        }

        if host?.requiresInteractiveAuth == true {
            await bootstrapMasterInTerminal(
                alias: alias,
                launcher: launcher,
                env: env,
                openShellOnSuccess: true
            )
            return
        }

        // Non-FIDO fallback: open the terminal so prompts happen visibly.
        launch(launcher: launcher, argv: ["ssh", alias], newWindow: newWindow, env: env)
    }

    private func unlockMasterImpl(_ alias: String) async {
        guard let terminalID = defaultTerminal else {
            lastError = "No default terminal set."
            interactiveAuthStates.removeValue(forKey: alias)
            return
        }
        let launcher = factory.launcher(for: terminalID)
        let env = engine.pathResolver.environment()

        try? Paths.ensureSocketsDirectoryExists()

        if let bg = await engine.establishBackgroundMasterWithTimeout(alias, timeout: 2.0),
           bg.exitCode == 0 {
            await markMasterReadyAndNotify(alias: alias, openShell: nil)
            return
        }

        await bootstrapMasterInTerminal(
            alias: alias,
            launcher: launcher,
            env: env,
            openShellOnSuccess: false
        )
    }

    /// Shared foreground `ssh -fNM` bootstrap + `awaitMaster` polling for both
    /// `connect` (FIDO hosts) and `unlockMaster`.
    private func bootstrapMasterInTerminal(
        alias: String,
        launcher: TerminalLauncher,
        env: [String: String],
        openShellOnSuccess: Bool
    ) async {
        try? Paths.ensureSocketsDirectoryExists()
        interactiveAuthStates[alias] = .authenticating(since: Date())
        launch(
            launcher: launcher,
            argv: ["ssh", "-fNM",
                   "-o", "ServerAliveInterval=60",
                   "-o", "ServerAliveCountMax=3",
                   alias],
            newWindow: false,
            env: env
        )
        let outcome = await engine.awaitMaster(alias, timeout: 180)
        guard !Task.isCancelled else { return }

        switch outcome {
        case .alive:
            let shellLaunch: (() -> Void)? = openShellOnSuccess
                ? { [self] in self.launch(launcher: launcher, argv: ["ssh", alias], newWindow: true, env: env) }
                : nil
            await markMasterReadyAndNotify(alias: alias, openShell: shellLaunch)
        case .timeout:
            interactiveAuthStates[alias] = .failed("Authentication didn't complete in 3 minutes.")
            if openShellOnSuccess {
                await NotificationDispatcher.shared.post(
                    category: .masterDropped,
                    host: alias,
                    body: "Authentication timed out. Click Connect to retry."
                )
            }
        case .staleAfterHeal(let socket):
            interactiveAuthStates[alias] = .failed(
                "Stale socket at \(socket) couldn't be cleared automatically. Try `ssh -O exit \(alias)` or remove the socket file manually."
            )
        case .preflightFailed(let reason):
            interactiveAuthStates[alias] = .failed("Master configuration broken: \(reason). Open the editor.")
        }
    }

    private func markMasterReadyAndNotify(alias: String, openShell: (() -> Void)?) async {
        interactiveAuthStates[alias] = .ready
        notifiedAt[alias] = Date()
        let body: String
        if openShell != nil {
            body = "Authentication complete. Opening shell…"
        } else {
            let host = (try? engine.loadRegistry())?.host(named: alias)
            let persistLabel = host.map { Self.formatPersist($0.controlPersist) } ?? "the persist window"
            body = "Connects will be instant for \(persistLabel)."
        }
        await NotificationDispatcher.shared.post(category: .masterReady, host: alias, body: body)
        openShell?()
        await refreshNow()
    }

    private static func formatPersist(_ choice: ControlPersistChoice) -> String {
        switch choice {
        case .inherit:        return "the persist window"
        case .minutes(let m): return "\(m) minute\(m == 1 ? "" : "s")"
        case .hours(let h):   return "\(h) hour\(h == 1 ? "" : "s")"
        case .indefinite:     return "the session"
        case .disabled:       return "this connection only"
        }
    }

    private func launch(launcher: TerminalLauncher, argv: [String], newWindow: Bool, env: [String: String]) {
        do {
            try launcher.launch(argv: argv, newWindow: newWindow, environment: env)
            lastError = nil
        } catch let error as TerminalLaunchError {
            lastError = error.description
        } catch {
            lastError = error.localizedDescription
        }
    }

    func disconnectMaster(_ alias: String) {
        cancelBootstrap(for: alias)
        if case .authenticating = interactiveAuthStates[alias] {
            interactiveAuthStates.removeValue(forKey: alias)
        }
        Task {
            _ = try? await engine.stopMaster(alias)
            await refreshNow()
        }
    }

    func copyConnectCommand(_ alias: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("ssh \(alias)", forType: .string)
    }

    func copyDiagnostics() {
        let report = status
        var lines: [String] = []
        lines.append("=== Bastion diagnostics ===")
        lines.append("app:         \(report.appVersion)")
        if let v = report.sshBinaryVersion { lines.append("ssh:         \(v)") }
        lines.append("agent:       \(report.agentReachable ? "reachable" : "unavailable")")
        if report.oneOnePasswordAgentDetected {
            lines.append("agent-1pwd:  yes")
        }
        lines.append("include:     \(report.includeInstalled ? "installed" : "MISSING")")
        if report.iCloudSyncSuspected {
            lines.append("icloud:      ~/.ssh appears synced across Macs")
        }
        lines.append("hosts:       \(report.hosts.count)")
        for h in report.hosts {
            let masterState = h.controlMaster.status.rawValue
            let sessions = h.controlMaster.attachedSessions.map(String.init) ?? "—"
            lines.append("  - \(h.alias) → \(h.hostname):\(h.port) master=\(masterState) sessions=\(sessions)")
            if let err = h.lastError {
                lines.append("    last error: \(err.stderrTail.prefix(120))")
            }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        lastMessage = "Diagnostics copied to clipboard"
    }

    func openManagedConfig() {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-t", Paths.managedConfigFile.path]
        try? proc.run()
    }
}

// MARK: - Supporting menu-bar models

/// Derived view-model of the only fields the status-item badge reads.
struct MenuBarBadge: Equatable, Sendable {
    var anyMasterAlive: Bool
    var anyWarning: Bool
    static let empty = MenuBarBadge(anyMasterAlive: false, anyWarning: false)
}

/// Observable wrapper around `BastionCore.PreferencesStore` for SwiftUI.
@MainActor
final class MenuBarPreferences: ObservableObject {
    private let store: PreferencesStore

    @Published var defaultTerminal: TerminalID? { didSet { persist() } }
    @Published var notifyOnMasterDrop: Bool { didSet { persist() } }
    @Published var notifyOnCertExpiry: Bool { didSet { persist() } }
    @Published var notifyOnPersistExpiry: Bool { didSet { persist() } }
    @Published var allowRemoteInfoFetch: Bool { didSet { persist() } }

    init(store: PreferencesStore = .shared) {
        self.store = store
        let loaded = store.load()
        self.defaultTerminal = loaded.defaultTerminal
        self.notifyOnMasterDrop = loaded.notifyOnMasterDrop
        self.notifyOnCertExpiry = loaded.notifyOnCertExpiry
        self.notifyOnPersistExpiry = loaded.notifyOnPersistExpiry
        self.allowRemoteInfoFetch = loaded.allowRemoteInfoFetch
    }

    private func persist() {
        try? store.save(BastionPreferences(
            defaultTerminal: defaultTerminal,
            notifyOnMasterDrop: notifyOnMasterDrop,
            notifyOnCertExpiry: notifyOnCertExpiry,
            notifyOnPersistExpiry: notifyOnPersistExpiry,
            allowRemoteInfoFetch: allowRemoteInfoFetch
        ))
    }
}
