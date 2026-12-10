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
make version         # 查看当前版本号、距上次发版提交数与待发布更新日志
make release         # 启动交互式版本升级与发布向导（也可传 TO=minor DRY_RUN=1 / TAG=1 / PUSH=1）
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

# 唤起独立监控窗口或状态栏弹层并切到指定页面
# 支持：overview | dashboard | ports | processes | history | settings
Ticker.app/Contents/MacOS/Ticker --open dashboard      # 打开独立监控窗口
Ticker.app/Contents/MacOS/Ticker --open ports          # 唤起弹层并切到端口页

# 命令行采样输出 JSON（示例：每秒 1 次，共 5 次）
Ticker.app/Contents/MacOS/Ticker --sample 5 1000
```

> 重复打开已在运行的 `Ticker.app` 时，会自动把请求转发给现有实例并唤起独立监控窗口；如需运行隔离的测试实例，可设置 `TICKER_CONFIG=/path/to/config.json` 或传入 `--allow-multiple`。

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
- 状态栏弹层与独立监控窗口关闭时，立即停止对应的 SwiftUI 渲染、端口/进程扫描与预览动画，释放界面缓存；独立窗口切换标签页时按需懒加载并回收非活动页模型。
- 锁屏、息屏或电池供电时自动降频或暂停采集，恢复时重置差分基线。

个人电脑上的运行指标（Apple M1, macOS 15, arm64）：

<!--prettier-ignore-->
| 指标 | 实测参考 |
| --- | --- |
| `Ticker.app` 体积 | ~3.0 MB（分发 ZIP ~1.7 MB） |
| 空闲常驻内存（`phys_footprint`，弹层与窗口均关闭） | ~12–18 MB |
| 空闲 CPU（弹层与窗口均关闭） | < 0.3 % |
| 空闲唤醒频率 | < 1 /s |
| 冷启动耗时 | < 200 ms |
| 第三方运行时依赖 / 网络请求 | 0 / 默认 0 |

---

## 项目结构

```text
Ticker/
├── Makefile                    构建、打包、基准测试与发布入口
├── Package.swift               SwiftPM 清单
├── Resources/
│   ├── Info.plist              应用元信息与基础版本号
│   └── i18n.tsv                翻译译文表（简中 / 繁中 / 英文）
├── Sources/
│   ├── Ticker/
│   │   ├── main.swift / CLI.swift
│   │   ├── App/                状态项、菜单栏渲染器、DSL、快捷键、通知与 Runner 引擎
│   │   ├── Core/               单一定时器采样器、环形历史缓冲、配置、版本、告警与内置更新器
│   │   ├── Providers/          CPU / 内存 / 网络 / 磁盘 / 电池与供电 / 外设采集
│   │   ├── Ports/              按需端口与进程扫描、受保护的进程终止器
│   │   └── UI/
│   │       ├── Dashboard/      独立监控窗口与宽屏概览视图
│   │       ├── Panel/          状态栏弹层外壳与控制器
│   │       ├── Overview/       弹层概览卡片与外设组件
│   │       ├── Activity/       进程与端口列表及分栏详情检查器
│   │       ├── History/        90 天历史曲线、指标侧栏与 CSV 导出
│   │       ├── Settings/       模块化设置页、实时预览、素材库与关于/更新
│   │       └── DesignSystem/   共享卡片容器、动效令牌与原生图表控件
│   └── TickerHardware/         Rust `#![no_std]` 静态库
├── .github/workflows/          PR 构建与 Nightly / Release 自动打包发布工作流
├── Scripts/                    Rust 构建与基准测试辅助工具
└── docs/                       中英文开发/发布/底层采集文档与预览截图
```

---

## 关联文档

- [Apple Silicon 底层采集说明](private-apis.md)
- [发布指南](release.md)
