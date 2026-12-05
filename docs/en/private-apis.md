# Apple Silicon Telemetry Notes

[中文](../private-apis.md) | English

Ticker performs all hardware telemetry in user space via its Rust `#![no_std]` static library—no root privileges or privileged launchd helpers required.

---

## 1. Dynamic `IOReport` Loading

The public macOS SDK does not ship `IOReport.framework`, so linking `-framework IOReport` fails. Ticker loads it dynamically from the dyld shared cache at runtime:

```c
void *handle = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY);
```

Channel groups used:

<!--prettier-ignore-->
| Group | Purpose |
| --- | --- |
| `Energy Model` | Cumulative CPU / GPU / ANE energy (diffed into mW / W) |
| `CPU Stats` | E-core and P-core P-state residency counts and weighted frequencies |
| `GPU Stats` / `IOAccelerator` | GPU frequency and utilization |

---

## 2. IOKit HID Temperature Sensors

Apple Silicon temperatures are read rootless via the IOKit HID event system:

- Matching dictionary: `PrimaryUsagePage = 0xff00` (`AppleVendor`), `PrimaryUsage = 0x0005` (temperature sensor).
- Event type: `kIOHIDEventTypeTemperature = 15`, field `15 << 16`.
- Filtering: Discards invalid readings (`<= 0 °C` or `> 150 °C`) and averages sensors by name prefix (CPU / GPU / SoC / ANE).

---

## 3. AppleSMC Fans & Battery Power Telemetry

- **Fans**: Opens `AppleSMC` to read `FNum`, `F0Ac`, `F0Mn`, `F0Mx`, and `F0Tg`. Fanless models (such as MacBook Air) silently hide the fan card.
- **Battery & Power Input**: Reads `AppleSmartBattery` properties (`CurrentCapacity`, `MaxCapacity`, `Voltage`, `Amperage`, `AdapterDetails`) and `PowerTelemetryData` (`SystemPowerIn`, `SystemVoltageIn`, `SystemCurrentIn`, `SystemLoad`) for rootless real-time adapter input power and system power draw.
