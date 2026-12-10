# 发布指南

中文 | [English](en/release.md)

## 1. 升级版本号与发布

应用版本号以 `Resources/Info.plist` 中的 `CFBundleShortVersionString` 为唯一事实源，日常使用 `make release` 交互式向导即可完成全流程：

```sh
# 查看当前版本号、距上次发版的提交数与待发布更新日志
make version

# 启动交互式发布向导（选择 patch / minor / major / 自定义版本 → 归档中英文 CHANGELOG → 提交 / 打标签 / 可选推送）
make release

# 预演交互流程（不写入任何文件，不执行 git 操作）
make release DRY_RUN=1
```

向导会自动预览 `CHANGELOG.md` 中 `Dev` 区块的待发布条目，写入后自动执行 `plutil -lint` 校验，并按你的选择完成提交、创建 `vX.Y.Z` annotated tag 或直接推送至远端触发 GitHub Actions 发布（若工作区存在未提交改动，会自动禁用自动提交与打标签以防误混入其他变更）。

需要非交互式单行执行时也可传参：

```sh
make release TO=minor DRY_RUN=1   # 仅预演升级到 0.2.0
make release TO=minor TAG=1       # 升级、归档日志、提交并打标签（不自动推送）
make release TO=minor PUSH=1      # 升级、提交、打标签并推送远端（加 NO_CHANGELOG=1 可跳过日志归档）
```

---

## 2. GitHub Actions 自动打包发布

仓库在 `.github/workflows/` 下提供两套工作流（运行于 `macos-15` Apple Silicon 环境）：

- **`ci.yml`**：向 `main` 发起 Pull Request 时自动运行 `make bundle`、签名校验，并将安装包与 `SHA256SUMS.txt` 上传为 Workflow Artifact。
- **`release.yml`**：构建 `Ticker-<fullVersion>-macos-arm64.zip`、`SHA256SUMS.txt` 与 `latest.json` 并发布到 GitHub Releases，支持三种触发方式：
  1. **Nightly 自动跟随**：推送代码到 `main` 分支时自动构建并更新 `nightly` 预发布版本（仅改文档时跳过）。
  2. **正式版 / 预发布标签**：推送 `v*` 标签（如 `git push origin main v0.2.0`）自动校验标签与仓库版本号一致、从 `CHANGELOG.md` 提取对应版本的更新说明并创建 Release（含 `-` 后缀如 `v0.2.0-beta.1` 会自动标记为 Prerelease）。
  3. **手动触发（`workflow_dispatch`）**：可在 GitHub Actions 页面按需重发 `nightly` 或指定 `release` 标签。

> GitHub Actions 默认产出 **ad-hoc 签名**包，用户首次下载解压后运行一次 `xattr -dr com.apple.quarantine /Applications/Ticker.app` 即可打开。

---

## 3. 本地打包、签名与公证（可选）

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
3. 运行 `make version` 确认目标版本号（必要时通过 `make release` 升级）。

执行步骤：

```sh
DEVELOPER_ID='Developer ID Application: Your Name (TEAMID)' ALLOW_APPLE_NETWORK=1 make release-sign
NOTARY_PROFILE='your-notary-profile' ALLOW_APPLE_NETWORK=1 make release-notarize
```

公证流程会依次完成：签名完整性核验 → 提交 Apple 公证等待 `Accepted` → 装订（staple）票据 → 重新打包最终 ZIP 并打印 SHA-256 摘要。
