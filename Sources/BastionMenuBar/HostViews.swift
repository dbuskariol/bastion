import SwiftUI
import BastionCore

/// Compact summary row for a host in the popover list.
struct HostRow: View {
    let host: HostSnapshot
    @Binding var expanded: Bool
    let authState: AppCoordinator.InteractiveAuthState
    let onConnect: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            statusDot
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(host.alias)
                        .font(.system(size: 13, weight: .semibold))
                    authChip
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let channels = host.controlMaster.attachedSessions, channels > 0 {
                Text("\(channels)")
                    .font(.caption2.monospacedDigit())
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.tertiary, in: RoundedRectangle(cornerRadius: 4))
            }
            Button(action: onConnect) {
                Image(systemName: "terminal.fill")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Connect to \(host.alias)")
            .help("Connect")
            Button(action: { expanded.toggle() }) {
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(expanded ? "Collapse details for \(host.alias)" : "Expand details for \(host.alias)")
            .help(expanded ? "Hide details" : "Show details")
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { expanded.toggle() }
    }

    private var subtitle: String {
        BastionCore.formatEndpoint(user: host.user, hostname: host.hostname, port: host.port)
    }

    private var statusAccessibilityLabel: String {
        switch host.controlMaster.status {
        case .running where (host.controlMaster.attachedSessions ?? 0) > 0:
            return "ControlMaster active with \(host.controlMaster.attachedSessions ?? 0) session(s)"
        case .running:  return "ControlMaster running"
        case .stale:    return "ControlMaster socket stale"
        case .down:     return "ControlMaster idle"
        case .disabled: return "ControlMaster disabled"
        case .unknown:  return "ControlMaster status unknown"
        }
    }

    @ViewBuilder
    private var statusDot: some View {
        let color: Color = {
            switch host.controlMaster.status {
            case .running where (host.controlMaster.attachedSessions ?? 0) > 0:
                return .blue
            case .running:    return .green
            case .stale:      return .yellow
            case .down:       return .secondary
            case .disabled:   return .secondary
            case .unknown:    return .secondary
            }
        }()
        Circle()
            .fill(color)
            .accessibilityLabel(statusAccessibilityLabel)
    }

    @ViewBuilder
    private var authChip: some View {
        switch authState {
        case .notRequired:
            EmptyView()
        case .ready:
            // Industry-standard "session token" chip — shows remaining
            // ControlPersist lifetime like `gh auth status` /
            // `aws sso login` countdowns. Computed from the snapshot
            // (master's establishedAt + ControlPersist) so the value
            // is correct across menu-app restarts.
            HStack(spacing: 3) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.caption2)
                Text(authReadyLabel)
                    .font(.caption2.weight(.medium))
            }
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(.green.opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
            .foregroundStyle(.green)
        case .authenticating:
            HStack(spacing: 3) {
                ProgressView().controlSize(.mini)
                Text("authenticating")
                    .font(.caption2.weight(.medium))
            }
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(.blue.opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
        case .failed:
            Text("auth failed")
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(.red.opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
        }
    }

    /// "auth · 7h 42m" / "auth · 23m" / "auth · indefinite"
    private var authReadyLabel: String {
        let persist = host.controlMaster.persistSeconds ?? 0
        if persist == 0 {
            // ControlPersist yes (indefinite) or unparsed.
            return "auth · indefinite"
        }
        let uptime = host.uptimeSeconds ?? 0
        let remaining = max(0, persist - uptime)
        if remaining == 0 {
            return "auth · expiring"
        }
        return "auth · " + Self.shortDuration(remaining)
    }

    private static func shortDuration(_ seconds: Int) -> String {
        let h = seconds / 3600
        let m = (seconds % 3600) / 60
        if h > 0 && m > 0 { return "\(h)h \(m)m left" }
        if h > 0          { return "\(h)h left" }
        if m > 0          { return "\(m)m left" }
        return "<1m left"
    }
}

/// Expanded diagnostics card for a host. Vigil's `ExpandableDiagnosticsCard`
/// pattern. Polls remote info on-demand only. Each `row` is tap-to-copy
/// with a fade-in / fade-out "Copied!" overlay.
struct HostDetailCard: View {
    let host: HostSnapshot
    let onDisconnect: () -> Void
    let onConnect: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    let onUnlock: () -> Void
    let orphanCount: Int
    let onReapOrphans: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copiedField: String? = nil
    @State private var copyResetTask: Task<Void, Never>? = nil
    @State private var confirmingDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Resolved address row.
            copyableRow(key: "Address", value: "\(host.hostname):\(host.port)")
            if let user = host.user { copyableRow(key: "User", value: user) }
            if !host.identityFiles.isEmpty {
                copyableRow(key: "Identity", value: host.identityFiles.joined(separator: ", "))
            }
            copyableRow(key: "SSH command", value: "ssh \(host.alias)")
            // Master block (only when configured).
            if host.controlMaster.enabled {
                Divider().padding(.vertical, 2)
                row(key: "Master", value: host.controlMaster.status.rawValue.capitalized)
                if let pid = host.controlMaster.pid {
                    copyableRow(key: "PID", value: "\(pid)")
                }
                if let channels = host.controlMaster.attachedSessions {
                    row(key: "Sessions", value: "\(channels)")
                }
                if let persist = host.controlMaster.persistSeconds, persist > 0 {
                    row(key: "Persist", value: "\(persist / 60)m")
                }
                if let uptimeSeconds = host.uptimeSeconds, uptimeSeconds > 0 {
                    row(key: "Uptime", value: formatDuration(uptimeSeconds))
                }
                if let lastChecked = host.controlMaster.lastCheckedAt {
                    row(key: "Checked", value: lastChecked.formatted(date: .omitted, time: .shortened))
                }
                if let socketPath = host.controlMaster.controlPath {
                    copyableRow(key: "Socket", value: socketPath)
                    // Parity check: when Bastion's writer emits
                    // `ControlPath ~/.ssh/sockets/bastion-<id>-%p-%r`
                    // but `ssh -G` resolves to something else, the
                    // user's `~/.ssh/config` has an override (e.g.
                    // a `Host *` block above Bastion's Include
                    // setting its own ControlPath). That's fine; it
                    // means every ssh client sees a consistent path,
                    // it's just not OURS.
                    let socketsPrefix = NSString(string: "~/.ssh/sockets/bastion-").expandingTildeInPath
                    if !socketPath.hasPrefix(socketsPrefix) {
                        HStack(alignment: .top, spacing: 4) {
                            Image(systemName: "info.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(.blue)
                            Text("Your ~/.ssh/config overrides Bastion's ControlPath — that's fine, every ssh client (git, vscode, CLI) sees the same path.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let lastError = host.lastError {
                Divider().padding(.vertical, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Last error")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(lastError.stderrTail)
                        .font(.caption.monospaced())
                        .foregroundStyle(.red)
                        .lineLimit(3)
                }
            }
            if orphanCount > 0 {
                // Detect-only surface for stranded `ssh -fNM <alias>`
                // processes from previous failed bootstraps. User
                // initiates the cleanup; never auto-reap to avoid
                // racing a legitimate spawning master.
                Divider().padding(.vertical, 2)
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.bubble.fill")
                        .foregroundStyle(.orange)
                    Text("\(orphanCount) orphaned `ssh -fNM` from previous attempt")
                        .font(.caption)
                    Spacer()
                    Button("Clean up", action: onReapOrphans)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            HStack(spacing: 8) {
                // For FIDO hosts whose master isn't running, promote
                // "Unlock for the day" to the primary action — matches
                // the industry-standard "establish session token" UX of
                // `gh auth login`, `aws sso login`, `op signin`.
                if host.requiresInteractiveAuth && host.controlMaster.status != .running {
                    Button(action: onUnlock) {
                        Label("Unlock for the day", systemImage: "lock.open.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .help("Authenticate now so every subsequent connect for the persist window is instant.")
                }
                Button(host.controlMaster.status == .running ? "Open shell" : "Open Terminal", action: onConnect)
                    .buttonStyle(.bordered)
                Button("Edit", action: onEdit)
                    .buttonStyle(.bordered)
                if host.controlMaster.status == .running || host.controlMaster.status == .stale {
                    Button("Disconnect", role: .destructive, action: onDisconnect)
                        .buttonStyle(.bordered)
                }
                Spacer()
                Button(role: .destructive) {
                    confirmingDelete = true
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Delete \(host.alias)")
                .help("Delete this host")
            }
            .font(.caption)
        }
        .padding(8)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
        .confirmationDialog(
            "Delete \(host.alias)?",
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete \(host.alias)", role: .destructive) { onDelete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the host from Bastion (hosts.json) and from ~/.ssh/config.d/bastion.conf. Generated SSH keys in ~/.ssh/ are left in place.")
        }
    }

    // MARK: - Row builders

    /// Non-interactive row (e.g. Master status).
    @ViewBuilder
    private func row(key: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(key).font(.caption).foregroundStyle(.secondary)
                .frame(width: 70, alignment: .leading)
            Text(value).font(.caption.monospaced())
            Spacer()
        }
    }

    /// Tap-to-copy row using a native `Button` for keyboard and VoiceOver access.
    @ViewBuilder
    private func copyableRow(key: String, value: String) -> some View {
        Button {
            copy(key: key, value: value)
        } label: {
            HStack(alignment: .firstTextBaseline) {
                Text(key).font(.caption).foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .leading)
                Text(value).font(.caption.monospaced())
                Spacer()
                Image(systemName: copiedField == key ? "checkmark" : "doc.on.doc")
                    .font(.caption2)
                    .foregroundStyle(copiedField == key ? Color.green : Color.secondary)
                    .frame(width: 12, height: 12)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: copiedField == key)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Copy \(key): \(value)")
        .help("Click to copy")
    }

    private func copy(key: String, value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        copyResetTask?.cancel()
        if reduceMotion {
            copiedField = key
        } else {
            withAnimation(.easeInOut(duration: 0.15)) {
                copiedField = key
            }
        }
        copyResetTask = Task {
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            if reduceMotion {
                if copiedField == key { copiedField = nil }
            } else {
                withAnimation(.easeInOut(duration: 0.15)) {
                    if copiedField == key { copiedField = nil }
                }
            }
        }
    }

    private func formatDuration(_ seconds: Int) -> String {
        if seconds >= 3600 {
            let h = seconds / 3600
            let m = (seconds % 3600) / 60
            return "\(h)h \(m)m"
        }
        if seconds >= 60 {
            return "\(seconds / 60)m \(seconds % 60)s"
        }
        return "\(seconds)s"
    }
}
