# Packaging & Release Guide

[中文](../release.md) | English

## 1. Automated GitHub Actions Releases

Two workflows live under `.github/workflows/` (running on `macos-15` Apple Silicon runners):

- **`ci.yml`**: Runs `make bundle` and signature verification on Pull Requests to `main`, uploading the packaged zip and `SHA256SUMS.txt` as a Workflow Artifact (retained for 14 days).
- **`release.yml`**: Builds `Ticker-<fullVersion>-macos-arm64.zip` and `SHA256SUMS.txt` and publishes them to GitHub Releases under three triggers:
  1. **Automatic Nightly**: Pushing code to `main` automatically builds and updates the `nightly` prerelease (skipped for doc-only commits).
  2. **Versioned Release / Prerelease**: Pushing a `v*` tag (e.g., `git tag v0.1.0 && git push origin v0.1.0`) creates the matching Release (tags containing `-`, such as `v0.1.0-beta.1`, are automatically marked as Prerelease).
  3. **Manual Dispatch (`workflow_dispatch`)**: Manually trigger a `nightly` rebuild or publish a specified `release` tag from the GitHub Actions UI.

> GitHub Actions builds use **ad-hoc signing**. On first launch after downloading, run `xattr -dr com.apple.quarantine /Applications/Ticker.app` once in Terminal.

---

## 2. Local Packaging, Signing & Notarization (Optional)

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
3. Confirm `CFBundleShortVersionString` in `Resources/Info.plist`.

Run:

```sh
DEVELOPER_ID='Developer ID Application: Your Name (TEAMID)' ALLOW_APPLE_NETWORK=1 make release-sign
NOTARY_PROFILE='your-notary-profile' ALLOW_APPLE_NETWORK=1 make release-notarize
```

Notarization verifies signature integrity, submits the archive to Apple until `Accepted`, staples the ticket, repackages the final ZIP, and prints its SHA-256 digest.
