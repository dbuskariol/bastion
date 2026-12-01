# Contributing

Bastion is a small focused utility. Contributions are welcome but the surface area is intentionally tight.

## Building locally

Requires Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`):

```sh
make build   # Debug build for host arch
make run     # Build and open the Debug Bastion.app
make test    # Run unit tests (no signing required)
make verify  # Tests + git diff --check + unsigned universal Release build
```

Local builds are unsigned/ad-hoc signed. Sparkle stays inert unless both `SUFeedURL` and `SUPublicEDKey` are configured in `App/Info.plist`.

Release builds are automated via GitHub Actions (`dbuskariol/macos-release-kit`) when maintainers push a version tag (`v*`). Forks cannot run the release workflow — signing secrets are scoped to the repository's `release` environment.

## Pull requests

- Run `make verify` locally before opening the PR (runs the XcodeGen generation, Debug unit test suite, `git diff --check`, and an unsigned universal Release build).
- Keep changes scoped. Identifier constants live in `Sources/BastionIdentifiers/`; do not duplicate them.
- The SSH config writer (`BastionCore/SSH/ConfigWriter`) and config scanner (`BastionCore/SSH/ConfigScanner`) are golden-file-tested. Any change to their output needs an updated golden file plus a new fixture covering the change.

## Releasing

Maintainers only. See `RELEASING.md`.
