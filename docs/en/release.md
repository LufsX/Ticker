# Packaging & Release Guide

[中文](../release.md) | English

## 1. Bumping the App Version & Releasing

`Resources/Info.plist` (`CFBundleShortVersionString`) is the single source of truth for the app version. Use the interactive `make release` wizard for day-to-day releases:

```sh
# Inspect current version, commits since the last tag, and pending changelog entries
make version

# Launch the interactive release wizard (pick patch/minor/major/custom -> archive changelogs -> commit/tag/optional push)
make release

# Preview the wizard flow without writing files or running git commands
make release DRY_RUN=1
```

The wizard previews pending entries in the `Dev` changelog section, validates `Info.plist` with `plutil -lint` after updating, and lets you choose between files-only, commit + annotated tag `vX.Y.Z`, or pushing immediately to trigger GitHub Actions. If the working tree has uncommitted changes, automatic commit/tag/push options are disabled to avoid mixing unrelated edits.

For non-interactive use:

```sh
make release TO=minor DRY_RUN=1   # Preview bump to 0.2.0
make release TO=minor TAG=1       # Update files, archive changelogs, commit, and tag (no push)
make release TO=minor PUSH=1      # Update, commit, tag, and push (add NO_CHANGELOG=1 to skip changelog archiving)
```

---

## 2. Automated GitHub Actions Releases

Two workflows live under `.github/workflows/` (running on `macos-15` Apple Silicon runners):

- **`ci.yml`**: Runs `make bundle` and signature verification on Pull Requests to `main`, uploading the packaged zip and `SHA256SUMS.txt` as a Workflow Artifact (retained for 14 days).
- **`release.yml`**: Builds `Ticker-<fullVersion>-macos-arm64.zip`, `SHA256SUMS.txt`, and `latest.json` and publishes them to GitHub Releases under three triggers:
  1. **Automatic Nightly**: Pushing code to `main` automatically builds and updates the `nightly` prerelease (skipped for doc-only commits).
  2. **Versioned Release / Prerelease**: Pushing a `v*` tag (e.g., `git push origin main v0.2.0`) verifies the tag matches the repository version, extracts matching notes from `CHANGELOG.md`, and creates the Release (tags containing `-`, such as `v0.2.0-beta.1`, are automatically marked as Prerelease).
  3. **Manual Dispatch (`workflow_dispatch`)**: Manually trigger a `nightly` rebuild or publish a specified `release` tag from the GitHub Actions UI.

> GitHub Actions builds use **ad-hoc signing**. On first launch after downloading, run `xattr -dr com.apple.quarantine /Applications/Ticker.app` once in Terminal.

---

## 3. Local Packaging, Signing & Notarization (Optional)

If you have an Apple Developer ID certificate on your release machine, use the built-in `Makefile` distribution targets:

<!--prettier-ignore-->
| Stage | Command | Network | Credentials |
| --- | --- | --- | --- |
| Local offline archive | `make release-local` | None | None |
| Developer ID signing | `make release-sign` | Timestamp server | `Developer ID Application` certificate |
| Apple notarization & stapling | `make release-notarize` | Apple notary API | `notarytool` Keychain profile |

### Local Offline Archive

```sh
make release-local
```

Outputs `Ticker-<version>-local.zip` under `.build/distribution/` and verifies `codesign --verify --strict`.

### Developer ID Signing & Notarization

Prerequisites:

1. Install a valid `Developer ID Application` certificate and private key in your local Keychain (never commit certificates or credentials).
2. Configure a Keychain profile via `xcrun notarytool store-credentials`.
3. Run `make version` to confirm the target version (or bump via `make release`).

Run:

```sh
DEVELOPER_ID='Developer ID Application: Your Name (TEAMID)' ALLOW_APPLE_NETWORK=1 make release-sign
NOTARY_PROFILE='your-notary-profile' ALLOW_APPLE_NETWORK=1 make release-notarize
```

Notarization verifies signature integrity, submits the archive to Apple until `Accepted`, staples the ticket, repackages the final ZIP, and prints its SHA-256 digest.
