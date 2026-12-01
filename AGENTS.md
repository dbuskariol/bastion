# AGENTS.md

This file is the repository-wide operating guide for coding agents working on Bastion. Direct user instructions always take precedence.

## Product and engineering intent

Bastion is a native macOS menu-bar app (`BastionMenuBar`) and companion CLI (`bastion`) for managing SSH connections, ControlMaster keepalive, FIDO/SSO bootstrap, and terminal launches. It is built with Swift, SwiftUI, AppKit, Foundation, Network, Security, ServiceManagement, and Sparkle 2 (EdDSA-verified updates).

Treat these as non-negotiable product invariants:

- **Menu-bar-first surface:** Bastion is an `LSUIElement` menu-bar app using `NSStatusItem` + `NSPopover` + `NSHostingController` (preserving dynamic popover sizing across supported macOS versions), with dedicated Setup and Host Editor windows that temporarily promote activation policy to `.regular` only while visible.
- **CLI parity:** Every host, master, terminal, config, import, and uninstall operation available in the UI has an equivalent `bastion` CLI command backed by `BastionCore`.
- **Single-file SSH config ownership:** Bastion writes only `~/.ssh/config.d/bastion.conf` (regenerated wholesale from `hosts.json`) and one sentinel-guarded `Include` block (`# BEGIN BASTION MANAGED` … `# END BASTION MANAGED`) at the top of `~/.ssh/config`. Never disturb user-owned SSH config blocks, symlinks, keys, or `known_hosts`.
- **Two-pass validation and rollback:** Config writes are atomic (`0600`), validated via isolation (`ssh -F <tmp> -G`) and optional integration (`ssh -G`), and rolled back to `bastion.conf.prev` on failure.
- **Socket segmentation and shared-master parity:** Managed `ControlPath` is `~/.ssh/sockets/bastion-<12hex>-%p-%r` inside a `0700` directory. The `-%p-%r` tokens are load-bearing security primitives preventing cross-user/cross-port mux attachment. Parallel `Match host <hostname>` blocks share one master across alias and FQDN invocations without over-matching globs.
- **First-class FIDO/SSO bootstrap:** FIDO hosts require `ControlMaster=On`. Connect tries `ssh -O check`, then a bounded BatchMode fast-path (`ProcessTimeout` that kills timed-out subprocesses), then foreground `ssh -fNM` in the user's terminal with `awaitMaster` polling (single stale-socket self-heal + fast-fail if `ssh` exits early).
- **Local-first privacy and persistence safety:** Shell history is read only in memory during import and never persisted beyond user-selected hosts. `hosts.json` uses atomic temp→fsync→rename writes, `.prev` recovery, and GFS backups. `preferences.json` is shared between the menu app and CLI via `BastionCore.PreferencesStore` with forward-compatible decoding. Private-key passphrases use `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`. Notifications are strictly opt-in.

## Native Mac quality bar

- Keep Bastion strictly menu-bar-first: native macOS materials, typography, spacing, SF Symbols, standard alerts/sheets/popovers/context menus, and no custom chrome without a concrete product benefit.
- Keyboard navigation is first-class: discoverable shortcuts (`⌘N` Add host, `⌘R` Refresh, `⌘Q` Quit, Return/Escape in sheets and editors), clear primary action hierarchy (`.borderedProminent` + `.defaultAction`), and no duplicated actions in the same context.
- Accessibility is part of every control contract: stable `.accessibilityLabel` on all icon-only controls, non-color status descriptions, native `Button` controls instead of pointer-only `.onTapGesture`, and reduced-motion respect.
- Let the system own privacy and permission surfaces (`SMAppService` Login Items, `UNUserNotificationCenter`, Apple Events TCC). Never register a Login Item from a translocated bundle or outside `/Applications/Bastion.app`.

## Performance and resource discipline

- Keep `ConnectionEngine` subprocess probes off the main actor with bounded concurrency (max 8 concurrent host probes in `snapshot`) and explicit hard timeouts (`ProcessTimeout`) that terminate/kill hung subprocesses.
- Never block SwiftUI body evaluation on filesystem scans or subprocesses (cache discovered terminals on `AppCoordinator`; load `~/.ssh/` keys asynchronously in `.task`).
- Cancel stale async work cleanly: use generation guards for `refreshNow()`, track and cancel in-flight bootstrap tasks on disconnect/delete/deinit, and cancel transient UI timers on view disappear.
- Prefer event-driven observation (`NWPathMonitor`, `NSWindow` notifications, `NSPopoverDelegate`) alongside adaptive polling (5s popover open / 30s closed).

## Repository map

- `Sources/BastionIdentifiers`: bundle ID, Keychain service, version constant, translocation check.
- `Sources/BastionCore`: shared domain models, `HostRegistryStore`, `PreferencesStore`, `ConnectionEngine`, `BastionConfigWriter`, `ManagedConfigWriter`, `UserSSHConfigScanner`, `SSHGReader`, `ImportEngine`, terminal detection/launchers, and system utilities.
- `Sources/bastion`: CLI entrypoint (`BastionCLI`), flag parser, and command implementations.
- `Sources/BastionMenuBar`: AppKit status item/popover (`AppDelegate`), `AppCoordinator`, SwiftUI views, host editor, onboarding flow, and Sparkle updater wrapper.
- `Tests/BastionCoreTests`: Swift Testing coverage for models, persistence, SSH config writer/scanner, import parsers, terminal launchers, and engine utilities.
- `App`: `Info.plist` and Hardened Runtime entitlements.
- `project.yml`: XcodeGen specification generating `Bastion.xcodeproj` (app, embedded `bastion` CLI, Sparkle, and `BastionCoreTests`).
- `Makefile`: standardized local dev interface (`make generate`, `make build`, `make test`, `make run`, `make verify`, `make clean`) plus CLI helpers (`install`, `uninstall`, `status`, `doctor`, `icon`).
- `.github/workflows/`: thin callers to `dbuskariol/macos-release-kit` (`ci.yml`, `release.yml`, `release-please.yml`).

## Verification

Run verification commands in proportion to the change and report exact results:

```sh
make verify
swift test --parallel
```

Tests must remain hermetic: persistence and SSH config tests operate on temporary directories and must never write to the user's real `~/.ssh` or `~/Library/Application Support/Bastion`.

## Release safety

Do not tag, push, publish, notarize, or rotate credentials unless explicitly requested by the user. Releases are tag-driven via `.github/workflows/release.yml` (`dbuskariol/macos-release-kit`). Never expose Developer ID identities, Sparkle private keys, App Store Connect credentials, or Keychain secrets in logs or commits.
