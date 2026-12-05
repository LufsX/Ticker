# Apple Silicon 底层采集说明

中文 | [English](en/private-apis.md)

Ticker 通过 Rust `#![no_std]` 静态库在普通用户权限下完成全部硬件采集，无需 root 权限或特权 Helper。

---

## 1. IOReport 动态加载

公开 macOS SDK 中不包含 `IOReport.framework`，请勿直接链接 `-framework IOReport`。Ticker 在运行时通过 `dlopen` 从 dyld 共享缓存加载：

```c
void *handle = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY);
```

核心使用通道组：

<!--prettier-ignore-->
| Group | 用途说明 |
| --- | --- |
| `Energy Model` | CPU / GPU / ANE 能量累计（差分换算为 mW / W） |
| `CPU Stats` | E/P 簇 P-state 驻留计数与加权频率 |
| `GPU Stats` / `IOAccelerator` | GPU 频率与图形利用率 |

---

## 2. IOKit HID 温度传感器

Apple Silicon 温度通过 IOKit HID 客户端免 root 读取：

- 匹配条件：`PrimaryUsagePage = 0xff00`（`AppleVendor`）、`PrimaryUsage = 0x0005`（温度传感器）。
- 事件类型：`kIOHIDEventTypeTemperature = 15`，读取字段 `15 << 16`。
- 异常过滤：忽略 `<= 0 °C` 或 `> 150 °C` 的无效传感器读数，再按传感器名称前缀分组求均值（CPU / GPU / SoC / ANE）。

---

## 3. AppleSMC 风扇与电池供电

- **风扇**：打开 `AppleSMC` 服务读取 `FNum`、`F0Ac`、`F0Mn`、`F0Mx`、`F0Tg`；无风扇机型（如 MacBook Air）自动静默隐藏风扇卡片。
- **电池与充电**：读取 `AppleSmartBattery` 的 `CurrentCapacity` / `MaxCapacity` / `Voltage` / `Amperage` / `AdapterDetails` 与 `PowerTelemetryData`（`SystemPowerIn`、`SystemVoltageIn`、`SystemCurrentIn`、`SystemLoad`），无需 root 即可获取实时输入功率与整机功耗。
