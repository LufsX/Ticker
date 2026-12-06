# Ticker

中文 | [English](README.en.md)

待在 macOS 菜单栏里的轻量系统监视器。

[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B%20%7C%20Apple%20Silicon-black?logo=apple)](https://www.apple.com/macos/)
[![License](https://img.shields.io/badge/license-AGPL--3.0-blue.svg)](LICENSE)
[![Dependencies](https://img.shields.io/badge/runtime%20deps-0-brightgreen)](docs/development.md#设计原则与性能表现)

一个够轻、够顺眼的状态栏小工具，平时瞄一眼 CPU、内存、温度和功耗，写代码时顺手查个端口、看段历史曲线，想看得更全还能拉出独立的监控窗口，顺便在菜单栏上养一只跟着系统负载跑动的小宠物。它没有后台守护进程，不用 root，足够轻量纯净……它现在甚至连应用图标都没有！（

---

## 预览

### 独立窗口

| 实时概览 | 进程管理 |
| :---: | :---: |
| ![独立窗口概览](docs/screenshots/dashboard-overview.png) | ![独立窗口进程](docs/screenshots/dashboard-processes.png) |

| 历史曲线 | 菜单栏设置 |
| :---: | :---: |
| ![独立窗口历史](docs/screenshots/dashboard-history.png) | ![独立窗口设置](docs/screenshots/dashboard-settings.png) |

### 菜单栏弹窗

| 实时概览 | 历史曲线 |
| :---: | :---: |
| ![实时概览](docs/screenshots/overview.png) | ![历史曲线](docs/screenshots/history.png) |

| 菜单栏预设与动态图标 | 素材库与宠物包导入 |
| :---: | :---: |
| ![菜单栏预设与动态图标](docs/screenshots/menubar-settings.png) | ![素材库与宠物包导入](docs/screenshots/runner-library.png) |

> 注：截图中的「鲸娘」「Calico」均为在「素材库」中手动导入的外部自定义宠物包，**并非 Ticker 内置素材**，详见下方[宠物包说明与致谢](#宠物包说明与致谢)。

---

## 主要功能

- **自由排布的状态栏**：支持单行/双行堆叠、自定义模板和实时微图表，也能分开看性能核与能效核。阈值配色可以自由增删色档并实时预览，上传下载默认紧凑合并，也能一键拆分；调好的方案可以存成多套预设，右键菜单栏随时切换。
- **会动的菜单栏小宠物**：内置极简矢量剪影，也支持拖入外部 GIF、APNG、WebP、图片文件夹及多动作宠物包。可以跟着 CPU 占用、温度等指标自动变速或切动作，支持一键预览全部动画，空闲与锁屏时会自动歇着。
- **弹层与独立窗口随你切**：点状态栏或按快捷键唤起紧凑弹层，右键菜单栏或再次打开应用就能拉出宽屏的独立监控窗口，支持窗口置顶和暂停刷新。除了 CPU、GPU、神经引擎、内存、网络、温度、磁盘、电池功耗、蓝牙外设和风扇这些常规概览，也顺手塞进了分栏的进程和端口管理，以及带指标侧栏、最长 90 天的历史曲线和导出。
- **克制、原生、几乎不联网**：纯 Swift 搭配 Rust 底层采集库，零第三方运行时依赖，体积小、空闲占用低，还附带了一套顺手的命令行工具。不上传任何数据，默认不发任何网络请求，只在「关于与更新」里手动检查、或自行打开每日自动检查时才会访问 GitHub Releases。

---

## 安装与使用

> 仅支持 **Apple Silicon**，macOS 14.0+。部分数据采集依赖 Apple Silicon 专有接口，不支持 Intel Mac。

### 方式一：直接下载预构建包

仓库已通过 GitHub Actions 自动构建并发布 **Release** 与 **Nightly**：

1. 前往本仓库右侧的 **Releases** 页面，下载最新的 `Ticker-*-macos-arm64.zip`，想尝鲜最新改动可选 **Nightly**。
2. 解压后将 `Ticker.app` 拖进 `/Applications` 目录。
3. 目前自动构建包使用 **ad-hoc 签名**。首次打开如遇 macOS 提示“无法打开”或“已损坏”，在终端运行一次去除隔离属性即可：
   ```sh
   xattr -dr com.apple.quarantine /Applications/Ticker.app
   ```
4. 正常双击打开即可使用。左键点状态栏看弹窗，右键可以打开独立监控窗口或快速切预设；在「设置 → 通用」里能开自启、绑快捷键和检查更新，在「设置 → 菜单栏」里切布局与导入宠物包。

### 方式二：从源码编译

需要 **Apple Silicon Mac**、macOS 14.0+、**Xcode Command Line Tools** 和 **Rust 1.85+**，不需要装完整 Xcode：

```sh
make run       # 编译并启动 Ticker.app
make install   # 安装到 /Applications/Ticker.app 并启动
```

---

## 宠物包说明与致谢

Ticker 仓库本身**不包含任何第三方宠物图片或素材**，开箱只提供内置的极简矢量剪影。如需使用更丰富的角色动画，可在「设置 → 菜单栏 → 动态图标 → 素材库」中自行导入。

本项目的宠物包导入格式兼容以下上游项目与社区资源，特此说明并致谢：

- **`pack.json` 宠物包格式**：源自上游项目 **[dsh-go](https://github.com/ccch1mneyyy/dsh-go)**（[DSH-TUI](https://dshtui.com/) 生态，**AGPL-3.0**）。
- **截图演示中的「鲸娘」宠物包**：来源于 **[DSH-TUI 鲸娘页面](https://dshtui.com/pets/whale-girl-emoji/)**，为 DSH-TUI 吉祥物，角色与图像版权归原作者所有，仅作界面功能演示，未随本仓库分发。
- **`theme.json` 主题包格式**：兼容 **[clawd-on-desk](https://github.com/rullerzhou-afk/clawd-on-desk)** 桌宠主题格式，截图素材库列表中的 *Calico* 即为导入示例。
- **其他动图格式**：同时支持导入 **[RunCat RunnerGallery](https://runcat-dev.github.io/RunnerGallery/)** 动图包，以及常见的 GIF / APNG / WebP 和图片序列文件夹。

---

## 更多文档

- [开发与构建说明](docs/development.md) — Make 命令、项目结构、CLI 参数、配置文件与性能实测
- [底层采集说明](docs/private-apis.md) — Apple Silicon 下免 root 调用 IOReport / IOHID / SMC 的实现笔记
- [打包与发布指南](docs/release.md) — GitHub Actions 自动发布与本地签名公证
- [更新日志](CHANGELOG.md) — 每日功能演进记录
