# 发布指南

中文 | [English](en/release.md)

## 1. GitHub Actions 自动打包发布

仓库在 `.github/workflows/` 下提供两套工作流（运行于 `macos-15` Apple Silicon 环境）：

- **`ci.yml`**：向 `main` 发起 Pull Request 时自动运行 `make bundle`、签名校验，并将安装包与 `SHA256SUMS.txt` 上传为 Workflow Artifact。
- **`release.yml`**：构建 `Ticker-<fullVersion>-macos-arm64.zip` 与 `SHA256SUMS.txt` 并发布到 GitHub Releases，支持三种触发方式：
  1. **Nightly 自动跟随**：推送代码到 `main` 分支时自动构建并更新 `nightly` 预发布版本（仅改文档时跳过）。
  2. **正式版 / 预发布标签**：推送 `v*` 标签（如 `git tag v0.1.0 && git push origin v0.1.0`）自动创建对应 Release（含 `-` 后缀如 `v0.1.0-beta.1` 会自动标记为 Prerelease）。
  3. **手动触发（`workflow_dispatch`）**：可在 GitHub Actions 页面按需重发 `nightly` 或指定 `release` 标签。

> GitHub Actions 默认产出 **ad-hoc 签名**包，用户首次下载解压后运行一次 `xattr -dr com.apple.quarantine /Applications/Ticker.app` 即可打开。

---

## 2. 本地打包、签名与公证（可选）

若维护者在发布机上拥有 Apple Developer ID 证书，可使用 `Makefile` 提供的本地分发目标：

<!--prettier-ignore-->
| 阶段 | 命令 | 网络需求 | 凭据需求 |
| --- | --- | --- | --- |
| 本地离线归档 | `make release-local` | 无 | 无 |
| Developer ID 签名 | `make release-sign` | 需要时间戳服务 | `Developer ID Application` 证书 |
| Apple 公证与装订 | `make release-notarize` | 需要 Apple 网络 | `notarytool` Keychain profile |

### 本地离线归档

```sh
make release-local
```

将在 `.build/distribution/` 下生成 `Ticker-<version>-local.zip`，并自动校验 `codesign --verify --strict`。该归档适用于本机自测与验证。

### Developer ID 签名与公证

前置条件：

1. 在发布机钥匙串中安装有效的 `Developer ID Application` 证书与私钥（切勿将任何证书或凭据提交至仓库）。
2. 使用 `xcrun notarytool store-credentials` 配置 Keychain profile。
3. 在 `Resources/Info.plist` 中确认目标 `CFBundleShortVersionString`。

执行步骤：

```sh
DEVELOPER_ID='Developer ID Application: Your Name (TEAMID)' ALLOW_APPLE_NETWORK=1 make release-sign
NOTARY_PROFILE='your-notary-profile' ALLOW_APPLE_NETWORK=1 make release-notarize
```

公证流程会依次完成：签名完整性核验 → 提交 Apple 公证等待 `Accepted` → 装订（staple）票据 → 重新打包最终 ZIP 并打印 SHA-256 摘要。
