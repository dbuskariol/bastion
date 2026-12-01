# Releasing

Releases are built, signed, notarized, packaged, and published automatically by GitHub Actions via [`dbuskariol/macos-release-kit`](https://github.com/dbuskariol/macos-release-kit) (`.github/workflows/release.yml`).

## Required GitHub Secrets (`release` environment)

Configure these secrets in the repository's `release` GitHub Actions environment:

| Secret | Purpose |
| :--- | :--- |
| `DEVELOPER_ID_P12_BASE64` | Base64-encoded Developer ID Application `.p12` |
| `DEVELOPER_ID_P12_PASSWORD` | Password for the `.p12` |
| `APPLE_DEVELOPMENT_TEAM` | 10-character Apple Team ID |
| `APP_STORE_CONNECT_KEY_P8_BASE64` | Base64-encoded App Store Connect API `.p8` key |
| `APP_STORE_CONNECT_KEY_ID` | App Store Connect API Key ID |
| `APP_STORE_CONNECT_ISSUER_ID` | App Store Connect API Issuer ID |
| `SPARKLE_PRIVATE_KEY_BASE64` | Base64-encoded Sparkle 2 EdDSA private key |

Ensure `App/Info.plist` contains the matching `SUFeedURL` and `SUPublicEDKey` for Sparkle 2 auto-updates before tagging a public release.

## Cutting a release

1. Update `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml` (and `BastionVersion.value` in `Sources/BastionIdentifiers/Version.swift` if bumping the CLI version), and update `CHANGELOG.md` / release notes.
2. Verify locally:
   ```sh
   make verify
   ```
3. Commit, tag, and push (or merge the `release-please` PR):
   ```sh
   git tag v0.2.0
   git push origin v0.2.0
   ```
4. GitHub Actions (`Release` workflow) automatically:
   - Generates `Bastion.xcodeproj` from `project.yml` via XcodeGen.
   - Builds a signed universal (`arm64` + `x86_64`) Release `Bastion.app` (with embedded `bastion` CLI, Hardened Runtime, and secure timestamp).
   - Notarizes and staples `Bastion.app` via `notarytool`.
   - Packages and signs the Sparkle 2 `.zip` and `appcast.xml`.
   - Builds, signs, notarizes, staples, and mount-verifies the `.dmg`.
   - Writes `SHA256SUMS` and `release.json`, uploads dSYMs and notarization logs as workflow artifacts, and publishes the GitHub Release.
