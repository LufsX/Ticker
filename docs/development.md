# 开发与构建说明

中文 | [English](en/development.md)

## 前置环境

- Apple Silicon 的 Mac，macOS 14.0+
- Xcode Command Line Tools
- Rust 1.85+

---

## 常用命令

```sh
make build           # 编译 Rust 硬件核心并构建 Release 版 Swift 二进制
make bundle          # 组装 Ticker.app
make run             # 构建并重启 Ticker.app
make install         # 安装到 /Applications/Ticker.app 并启动（可用 INSTALL_DIR 覆盖）
make bench           # 运行 60 秒基准测试，输出启动耗时、RSS / footprint、CPU 与唤醒次数
make hardware-check  # 运行 Rust 硬件核心与工具链单元测试
make clean           # 清理构建产物
```

---

## 命令行接口

```sh
# 查看帮助与完整版本号（格式：<semver>-r<commitCount>-<shortHash>）
Ticker.app/Contents/MacOS/Ticker --help
Ticker.app/Contents/MacOS/Ticker --version

# 列出内置图标与素材库所有 icon ID；传入 <id> 可查看该宠物包的全部动作名（支持 --json）
Ticker.app/Contents/MacOS/Ticker --icons
Ticker.app/Contents/MacOS/Ticker --icons whale-girl-66a37c

# 通过 Ticker 发送系统通知（自动附带当前宠物包/图标缩略图，可用 --action / --icon 指定动作或素材）
Ticker.app/Contents/MacOS/Ticker --notify "构建完成" "Ticker.app 打包成功"
Ticker.app/Contents/MacOS/Ticker --notify --title "构建完成" --body "耗时 12s" --action happy --silent
Ticker.app/Contents/MacOS/Ticker --notify "换个宠物提醒" --icon calico --action notification

# 切换或查询动态图标状态、开关、菜单栏预设与主题
Ticker.app/Contents/MacOS/Ticker --set-state working   # 锁定状态（传 auto 恢复自动，不传则查询当前）
Ticker.app/Contents/MacOS/Ticker --runner toggle       # 开关动态图标（on|off|toggle，不传则查询）
Ticker.app/Contents/MacOS/Ticker --preset              # 列出所有预设；传入预设名即可一键切换
Ticker.app/Contents/MacOS/Ticker --theme dark          # 查询或切换主题（system|light|dark）
Ticker.app/Contents/MacOS/Ticker --open ports          # 唤起运行中的弹层并切到指定页面

# 命令行采样输出 JSON（示例：每秒 1 次，共 5 次）
Ticker.app/Contents/MacOS/Ticker --sample 5 1000
```

---

## 配置文件

所有偏好设置均保存在单一 JSON 文件中，修改后即时热生效；若文件损坏，启动时会自动备份为 `.bak` 并回退默认值：

```text
~/Library/Application Support/Ticker/config.json
```

也可以在「设置 → 通用」中直接打开、定位、导出或导入配置。

---

## 设计原则与性能表现

Ticker 保持零第三方运行时依赖，并遵循单定时器与按需唤醒原则：

- 全进程仅维护唯一一个 `DispatchSourceTimer`，统一调度分层采样、按需端口/进程扫描与菜单栏动画。
- 弹层关闭时立即停止 SwiftUI 渲染、端口扫描与预览动画，释放界面缓存。
- 锁屏、息屏或电池供电时自动降频或暂停采集，恢复时重置差分基线。

个人电脑上的运行指标（Apple M1, macOS 15, arm64）：

<!--prettier-ignore-->
| 指标 | 实测参考 |
| --- | --- |
| `Ticker.app` 体积 | ~2.3 MB |
| 空闲常驻内存（`phys_footprint`，面板关闭） | ~13–18 MB |
| 空闲 CPU（面板关闭） | < 0.3 % |
| 空闲唤醒频率 | < 1 /s |
| 冷启动耗时 | < 200 ms |
| 第三方运行时依赖 / 网络请求 | 0 / 默认 0（仅手动检查更新或开启自动检查后访问 GitHub Releases，每天最多一次） |

---

## 项目结构

```text
Ticker/
├── Makefile                    构建、打包、基准测试与发布入口
├── Package.swift               SwiftPM 清单
├── Resources/
│   ├── Info.plist              应用元信息与基础版本号
│   └── i18n.tsv                翻译译文表
├── Sources/
│   ├── Ticker/
│   │   ├── main.swift / CLI.swift
│   │   ├── App/                状态项、菜单栏渲染器、DSL、快捷键、通知与 Runner 引擎
│   │   ├── Core/               单一定时器采样器、环形历史缓冲、配置、版本与告警规则
│   │   ├── Providers/          CPU / 内存 / 网络 / 磁盘 / 电池与供电 / 外设采集
│   │   ├── Ports/              按需端口与进程扫描、受保护的进程终止器
│   │   └── UI/                 弹层外壳、概览、活动、90 天历史与模块化设置界面
│   └── TickerHardware/         Rust `#![no_std]` 静态库
├── .github/workflows/          PR 构建与 Nightly / Release 自动打包发布工作流
├── Scripts/                    Rust 构建辅助工具
└── docs/                       中英文开发/发布/底层采集文档与预览截图
```

---

## 关联文档

- [Apple Silicon 底层采集说明](private-apis.md)
- [发布指南](release.md)
