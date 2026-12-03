import Foundation

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case en

    var id: String { rawValue }

    enum Resolved: Equatable {
        case zhHans
        case zhHant
        case en
    }

    var resolved: Resolved {
        switch self {
        case .zhHans: return .zhHans
        case .zhHant: return .zhHant
        case .en: return .en
        case .system:
            for code in Locale.preferredLanguages {
                let lower = code.lowercased()
                if lower.hasPrefix("zh") {
                    if lower.contains("hant") || lower.contains("tw") || lower.contains("hk") || lower.contains("mo") {
                        return .zhHant
                    }
                    return .zhHans
                }
                if lower.hasPrefix("en") { return .en }
            }
            return .en
        }
    }

    var nativeTitle: String {
        switch self {
        case .system: return L("跟随系统")
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .en: return "English"
        }
    }
}

final class L10n: ObservableObject {
    static let shared = L10n()

    private static let lock = NSLock()
    private static var currentResolved: AppLanguage.Resolved = AppLanguage.system.resolved

    @MainActor @Published private(set) var language: AppLanguage = .system
    @MainActor @Published private(set) var revision: Int = 0

    static var resolved: AppLanguage.Resolved {
        lock.lock()
        defer { lock.unlock() }
        return currentResolved
    }

    @MainActor @discardableResult
    func setLanguage(_ spec: String) -> Bool {
        let next = AppLanguage(rawValue: spec) ?? .system
        let nextResolved = next.resolved
        let changed: Bool = Self.lock.withLock {
            let diff = Self.currentResolved != nextResolved
            Self.currentResolved = nextResolved
            return diff
        }
        if language != next { language = next }
        if changed { revision &+= 1 }
        return changed
    }

    static func string(_ key: String) -> String {
        switch resolved {
        case .zhHans: return key
        case .zhHant: return zhHantTable[key] ?? key
        case .en: return enTable[key] ?? key
        }
    }

    static func format(_ key: String, _ args: [CVarArg]) -> String {
        String(format: string(key), arguments: args)
    }

    // MARK: - Grammar-Aware Helpers

    static func duration(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        switch resolved {
        case .en:
            if clamped < 60 { return "\(clamped)s" }
            if clamped % 86400 == 0 { return "\(clamped / 86400)d" }
            if clamped >= 86400 {
                let d = clamped / 86400
                let h = (clamped % 86400) / 3600
                return h > 0 ? "\(d)d \(h)h" : "\(d)d"
            }
            if clamped % 3600 == 0 { return "\(clamped / 3600)h" }
            if clamped % 60 == 0 { return "\(clamped / 60)m" }
            if clamped >= 3600 {
                let h = clamped / 3600
                let m = (clamped % 3600) / 60
                return m > 0 ? "\(h)h \(m)m" : "\(h)h"
            }
            let m = clamped / 60
            let s = clamped % 60
            return "\(m)m \(s)s"
        case .zhHant:
            if clamped < 60 { return "\(clamped) 秒" }
            if clamped % 86400 == 0 { return "\(clamped / 86400) 天" }
            if clamped >= 86400 {
                let d = clamped / 86400
                let h = (clamped % 86400) / 3600
                return h > 0 ? "\(d) 天 \(h) 時" : "\(d) 天"
            }
            if clamped % 3600 == 0 { return "\(clamped / 3600) 小時" }
            if clamped % 60 == 0 { return "\(clamped / 60) 分鐘" }
            if clamped >= 3600 {
                let h = clamped / 3600
                let m = (clamped % 3600) / 60
                return m > 0 ? "\(h) 小時 \(m) 分" : "\(h) 小時"
            }
            let m = clamped / 60
            let s = clamped % 60
            return "\(m) 分 \(s) 秒"
        case .zhHans:
            if clamped < 60 { return "\(clamped) 秒" }
            if clamped % 86400 == 0 { return "\(clamped / 86400) 天" }
            if clamped >= 86400 {
                let d = clamped / 86400
                let h = (clamped % 86400) / 3600
                return h > 0 ? "\(d) 天 \(h) 时" : "\(d) 天"
            }
            if clamped % 3600 == 0 { return "\(clamped / 3600) 小时" }
            if clamped % 60 == 0 { return "\(clamped / 60) 分钟" }
            if clamped >= 3600 {
                let h = clamped / 3600
                let m = (clamped % 3600) / 60
                return m > 0 ? "\(h) 小时 \(m) 分" : "\(h) 小时"
            }
            let m = clamped / 60
            let s = clamped % 60
            return "\(m) 分 \(s) 秒"
        }
    }

    static func ago(_ seconds: Int) -> String {
        let d = duration(seconds)
        switch resolved {
        case .en: return "\(d) ago"
        case .zhHant, .zhHans: return "\(d)前"
        }
    }

    static func relativeOffset(_ seconds: Int) -> String {
        switch resolved {
        case .en: return "−\(seconds)s"
        case .zhHant, .zhHans: return "−\(seconds)秒"
        }
    }

    static func todayPrefix(_ text: String) -> String {
        switch resolved {
        case .en: return "Today \(text)"
        case .zhHant, .zhHans: return "今天 \(text)"
        }
    }

    static func resolutionBadge(bucketSeconds: Double, count: Int) -> String {
        if bucketSeconds >= 3600 { return string("1 小时均值") }
        if bucketSeconds >= 300 { return string("5 分钟均值") }
        if bucketSeconds >= 10 { return string("10 秒均值") }
        return format("%d 个采样", [count])
    }

    static func pressureAxisTicks() -> [(Double, String)] {
        switch resolved {
        case .en: return [(1, "Norm"), (2, "Warn"), (4, "Crit")]
        case .zhHant: return [(1, "正常"), (2, "警告"), (4, "嚴重")]
        case .zhHans: return [(1, "正常"), (2, "警告"), (4, "严重")]
        }
    }

    static func alertSummary(metricName: String, op: String, value: String, durationSeconds: Int) -> String {
        switch resolved {
        case .en:
            let suffix = durationSeconds > 0 ? " for \(durationSeconds)s" : ""
            return "Notify when \(metricName) \(op) \(value)\(suffix)"
        case .zhHant:
            let suffix = durationSeconds > 0 ? " 持續 \(durationSeconds) 秒" : ""
            return "當 \(metricName) \(op) \(value)\(suffix)時通知"
        case .zhHans:
            let suffix = durationSeconds > 0 ? " 持续 \(durationSeconds) 秒" : ""
            return "当 \(metricName) \(op) \(value)\(suffix)时通知"
        }
    }

    static func coreName(_ id: Substring) -> String {
        switch resolved {
        case .en: return "CPU Core " + id
        case .zhHant, .zhHans: return "CPU 核心 " + id
        }
    }

    private static let zhHantTable = parseTranslations(traditional: true)
    private static let enTable = parseTranslations(traditional: false)

    private static func parseTranslations(traditional: Bool) -> [String: String] {
        var table = [String: String](minimumCapacity: 460)
        for line in translations.split(separator: "\n") {
            guard let first = line.firstIndex(of: "\t"), let last = line.lastIndex(of: "\t"), last > first else { continue }
            let text = traditional ? line[line.index(after: first)..<last] : line[line.index(after: last)...]
            if !text.isEmpty { table[String(line[..<first])] = String(text) }
        }
        return table
    }

    // Each row contains the Simplified Chinese key, Traditional Chinese and English.
    private static let translations = """
概览	概覽	Overview
概览…	概覽…	Overview…
端口	連接埠	Ports
端口占用…	連接埠佔用…	Ports…
历史	歷史	History
历史曲线…	歷史曲線…	History…
设置	設定	Settings
设置…	設定…	Settings…
打开配置文件…	開啟設定檔…	Open Config File…
退出 Ticker	結束 Ticker	Quit Ticker
关闭窗口	關閉視窗	Close Window
编辑	編輯	Edit
撤销	還原	Undo
重做		Redo
剪切	剪下	Cut
拷贝	拷貝	Copy
粘贴	貼上	Paste
全选	全選	Select All
视图	顯示方式	View
查看设置	檢視設定	Settings
菜单栏	選單列	Menu Bar
面板		Panel
通用	一般	General
采样	取樣	Sampling
告警	警示	Alerts
内存	記憶體	Memory
交换空间	交換空間	Swap
网络	網路	Network
温度与功耗	溫度與功耗	Thermal
风扇	風扇	Fan
磁盘	磁碟	Disk
电池	電池	Battery
GPU 与神经引擎	GPU 與神經引擎	GPU & ANE
内存与交换	記憶體與交換	Memory & Swap
其他		Other
占用率、簇频率、功耗与核心负载	使用率、叢集頻率、功耗與核心負載	Usage, cluster frequency, power & cores
图形占用、功耗与神经引擎	圖形使用率、功耗與神經引擎	GPU usage, power & Neural Engine
已用、固定、压缩内存与压力状态	已用、固定、壓縮記憶體與壓力狀態	Used, wired, compressed & pressure
虚拟内存交换占用	虛擬記憶體交換空間使用量	Virtual memory swap usage
实时下行与上行速率	即時下載與上傳速率	Live download & upload throughput
芯片各传感器温度与总计算功耗	晶片各感測器溫度與總運算功耗	Die sensors & total compute power
转速与目标值（无风扇机型自动隐藏）	轉速與目標值（無風扇機型自動隱藏）	RPM & target (hidden on fanless Macs)
可用容量（含可释放）与读写速率	可用容量（含可釋放）與讀寫速率	Available (incl. purgeable) & I/O
电量百分比与充放电功率	電量百分比與充放電功率	Charge level & battery wattage
CPU 使用率		CPU Usage
CPU 频率	CPU 頻率	CPU Frequency
能效核频率	節能核心頻率	E-Core Freq
性能核频率	效能核心頻率	P-Core Freq
CPU 功耗		CPU Power
GPU 使用率		GPU Usage
GPU 功耗		GPU Power
神经引擎功耗	神經引擎功耗	ANE Power
计算功耗	運算功耗	Compute Power
CPU 温度	CPU 溫度	CPU Temp
GPU 温度	GPU 溫度	GPU Temp
SoC 温度	SoC 溫度	SoC Temp
神经引擎温度	神經引擎溫度	ANE Temp
内存使用率	記憶體使用率	Memory Usage
已用内存	已用記憶體	Memory Used
已用物理内存	已用實體記憶體	Physical Memory
固定内存	固定記憶體	Wired Memory
压缩内存	壓縮記憶體	Compressed
内存压力	記憶體壓力	Memory Pressure
已用交换空间	已用交換空間	Swap Used
交换空间总量	交換空間總量	Swap Total
↑ 上行网速	↑ 上傳速率	↑ Upload
↓ 下行网速	↓ 下載速率	↓ Download
风扇转速	風扇轉速	Fan Speed
最低风扇转速	最低風扇轉速	Min Fan Speed
最高风扇转速	最高風扇轉速	Max Fan Speed
目标风扇转速	目標風扇轉速	Target Fan Speed
可用磁盘空间	可用磁碟空間	Disk Available
直接剩余空间	直接剩餘空間	Disk Free (Raw)
可释放空间	可釋放空間	Purgeable Space
磁盘总容量	磁碟總容量	Disk Capacity
磁盘读写速率	磁碟讀寫速率	Disk I/O
磁盘读取速率	磁碟讀取速率	Disk Read
磁盘写入速率	磁碟寫入速率	Disk Write
电池电量	電池電量	Battery
电池功率	電池功率	Battery Power
尚未选择概览卡片	尚未選擇概覽卡片	No Overview Cards Selected
在设置中勾选想要监控的硬件卡片	在設定中勾選要監控的硬體卡片	Enable hardware cards in Settings to display them here
前往设置	前往設定	Open Settings
正在采集硬件数据…	正在採集硬體資料…	Collecting Hardware Metrics…
首次采样通常在 1 秒内完成	首次取樣通常在 1 秒內完成	The first sample usually arrives within 1 second
总占用率	總使用率	Total Usage
图形占用	圖形使用率	GPU Load
已用交换	已用交換	Swap Used
交换总量	交換總量	Swap Total
下行速率	下載速率	Download
上行速率	上傳速率	Upload
CPU 芯片	CPU 晶片	CPU Die
GPU 传感器	GPU 感測器	GPU Sensor
SoC 封装	SoC 封裝	SoC Package
神经引擎	神經引擎	Neural Engine
总计算功耗	總運算功耗	Total Power
当前转速	目前轉速	Current RPM
目标转速	目標轉速	Target RPM
最低转速	最低轉速	Min RPM
最高转速	最高轉速	Max RPM
可用空间	可用空間	Available
直接剩余	直接剩餘	Free (Raw)
读取速率	讀取速率	Read Rate
写入速率	寫入速率	Write Rate
剩余电量	剩餘電量	Charge
点击查看「%@」历史曲线	點擊檢視「%@」歷史曲線	Inspect history for %@
点击查看「内存压力」历史曲线	點擊檢視「記憶體壓力」歷史曲線	Inspect Memory Pressure history
核心 %d %d%%		Core %d %d%%
正常		Normal
警告		Warning
严重	嚴重	Critical
未知		Unknown
正在扫描端口…	正在掃描連接埠…	Scanning Ports…
当前用户没有可见端口	目前使用者沒有可見連接埠	No visible ports for current user
未发现运行中的开发服务	未發現執行中的開發服務	No running dev servers found
没有符合筛选条件的端口	沒有符合篩選條件的連接埠	No ports match the current filters
搜索进程、PID 或 port:3000	搜尋處理程序、PID 或 port:3000	Search process, PID, or port:3000
清空搜索	清除搜尋	Clear search
监听	監聽	Listen
连接	連線	Estab
开发	開發	Dev
刷新	重新整理	Refresh
匹配 Node、Python、Go、数据库及本地开发服务	符合 Node、Python、Go、資料庫與本機開發服務	Matches Node, Python, Go, databases & local dev servers
可切换筛选或检查排除端口	可切換篩選條件或檢查排除連接埠	Try adjusting filters or excluded ports
支持进程名、PID 或 port:3000	支援處理程序名稱、PID 或 port:3000	Filter by process name, PID, or port:3000
显示全部	顯示全部	Show All
强制结束 (SIGKILL)	強制結束 (SIGKILL)	Force Kill (SIGKILL)
请求退出 (SIGTERM)	要求結束 (SIGTERM)	Terminate (SIGTERM)
PID %d · 该进程的全部网络连接将被关闭。	PID %d · 此處理程序的全部網路連線將被關閉。	PID %d · All network connections of this process will close.
取消		Cancel
强制结束	強制結束	Force Kill
确认结束	確認結束	Terminate
正在等待 %@（PID %d）退出…	正在等待 %@（PID %d）結束…	Waiting for %@ (PID %d) to exit…
立即强制	立即強制	Force Now
仅显示当前用户 %@ 的端口	僅顯示目前使用者 %@ 的連接埠	Showing ports owned by %@
本地端点	本機端點	Local
远程端点	遠端端點	Remote
工作目录	工作目錄	Working Dir
可执行文件	執行檔	Executable
无法读取	無法讀取	Unavailable
在访达中显示	在 Finder 中顯示	Reveal in Finder
系统保护进程	系統保護程序	Protected Process
结束进程…	結束處理程序…	End Process…
已复制	已拷貝	Copied
复制%@	拷貝%@	Copy %@
返回概览 (⌘[)	返回概覽 (⌘[)	Back to Overview (⌘[)
指标	指標	Metric
正在加载历史采样…	正在載入歷史取樣…	Loading History…
请稍候片刻以收集足够的数据点	請稍候片刻以收集足夠的資料點	Waiting for samples to populate
当前窗口暂无采样数据	目前時間區間尚無取樣資料	No Data in This Window
切换更短的时间窗口或等待新数据写入	切換較短的時間區間或等待新資料寫入	Switch to a shorter window or wait for new samples
现在	現在	Now
均值		Avg
末点	末點	Last
当前	目前	Current
最新		Latest
平均		Average
最低		Min
最高		Max
1 小时均值	1 小時均值	1h avg
5 分钟均值	5 分鐘均值	5m avg
10 秒均值		10s avg
%d 个采样	%d 個取樣	%d pts
完整窗口	完整區間	Full Span
适配已有	適配已有	Fit Data
切回完整 %@ 时间轴	切回完整 %@ 時間軸	Return to full %@ timeline
缩放时间轴以铺满已记录的 %@	縮放時間軸以填滿已記錄的 %@	Zoom timeline to fit recorded %@
已记录 %@	已記錄 %@	Recorded %@
阴影为时段峰谷	陰影為時段峰谷	Shaded band = min–max
悬停图表查看各时段均值与峰谷	懸停圖表檢視各時段均值與峰谷	Hover chart to inspect values & ranges
高于均值	高於均值	Above avg
低于均值	低於均值	Below avg
范围 %@ – %@	範圍 %@ – %@	Range %@ – %@
外观	外觀	Appearance
跟随系统	跟隨系統	System
浅色	淺色	Light
深色		Dark
语言	語言	Language
界面显示语言，保存后立即生效	介面顯示語言，儲存後立即生效	Display language, applied immediately on save
登录时启动	登入時啟動	Launch at Login
开机自动运行，切换即生效	開機自動執行，切換即生效	Start automatically on login, applies immediately
需在系统设置中允许	需在系統設定中允許	Approval required in System Settings
打开登录项	開啟登入項目	Open Login Items
无法更改登录项。%@	無法變更登入項目。%@	Could not update login item. %@
全局快捷键	全域快速鍵	Global Hotkey
配置文件	設定檔	Config File
打开 JSON	開啟 JSON	Open JSON
按下组合键（Esc 取消）	按下組合鍵（Esc 取消）	Press shortcut (Esc to cancel)
点击录制快捷键	點擊錄製快速鍵	Click to record shortcut
录制中	錄製中	Recording
更改	變更	Change
停用全局快捷键	停用全域快速鍵	Disable global hotkey
当前快捷键「%@」格式不受支持，请重新录制。	目前快速鍵「%@」格式不受支援，請重新錄製。	Shortcut \"%@\" is not supported. Please record again.
请至少搭配一个修饰键（⌃ ⌥ ⇧ ⌘）	請至少搭配一個修飾鍵（⌃ ⌥ ⇧ ⌘）	Include at least one modifier (⌃ ⌥ ⇧ ⌘)
此按键暂不支持作为全局快捷键	此按鍵暫不支援作為全域快速鍵	This key is not supported as a global hotkey
无法识别组合键 %@	無法識別組合鍵 %@	Unrecognized shortcut %@
菜单栏预览	選單列預覽	Menu Bar Preview
告警色	警示色	Alert Tint
深色背景		Dark Backdrop
浅色背景	淺色背景	Light Backdrop
预设	預設組合	Presets
双行经典	雙行經典	Stacked
极简单行	極簡單行	Minimal
开发全览	開發全覽	Developer
迷你曲线	迷你曲線	Sparkline
动态图标	動態圖示	Animated Runner
速度随负载实时变化（类 RunCat）	速度隨負載即時變化（類 RunCat）	Animation speed scales with system load (RunCat-style)
启用奔跑动画	啟用奔跑動畫	Enable Runner
空闲或锁屏时自动降频暂停	閒置或鎖定螢幕時自動降頻暫停	Automatically slows when idle and pauses on lock/sleep
动画样式	動畫樣式	Style
驱动指标	驅動指標	Driven By
显示位置	顯示位置	Position
小猫	小貓	Cat
小狗		Dog
飞鸟	飛鳥	Bird
涡轮	渦輪	Turbine
左侧	左側	Left
右侧	右側	Right
排版		Layout
排列方式		Style
双行标签	雙行標籤	Stacked
单行紧凑	單行緊湊	Single Line
分隔符		Separator
竖线 │	直線 │	Bar │
圆点 ·	圓點 ·	Dot ·
空格		Space
无	無	None
自定义「%@」	自訂「%@」	Custom \"%@\"
默认字体	預設字體	Font
默认字重	預設字重	Weight
默认字号	預設字號	Size
左边距	左邊距	Left
右边距	右邊距	Right
项间距	項目間距	Gap
项目间距	項目間距	Item Spacing
空闲时隐藏	閒置時隱藏	Hide When Idle
60 秒无操作后收起为圆点	60 秒無操作後收合為圓點	Collapse to a dot after 60s of inactivity
显示项目	顯示項目	Items
拖拽排序，点右侧按钮自定义样式	拖曳排序，點右側按鈕自訂樣式	Drag to reorder; click the slider button to style
阈值配色	閾值配色	Thresholds
按原始单位比较	按原始單位比較	Evaluated in native raw units
阈值与颜色	閾值與顏色	Thresholds & Colors
细体	細體	Light
常规	常規	Regular
中等		Medium
半粗		Semibold
粗体	粗體	Bold
特粗		Heavy
暂无显示项目	尚無顯示項目	No Menu Bar Items
点击下方添加指标	點擊下方新增指標	Add a metric below
添加项目	新增項目	Add Item
快速添加 %@	快速新增 %@	Quick-add %@
拖拽调整顺序	拖曳調整順序	Drag to reorder
无标签	無標籤	No Label
曲线	曲線	Spark
上移		Move Up
下移		Move Down
复制项目	複製項目	Duplicate
移除项目	移除項目	Remove
收起样式设置	收合樣式設定	Collapse style options
展开样式与格式	展開樣式與格式	Expand style & format
监控指标	監控指標	Metric
单位	單位	Unit
显示格式	顯示格式	Format
例如 {v}{u}		e.g. {v}{u}
恢复默认	恢復預設	Reset
插入占位符	插入佔位符	Insert
值		Val
低		Min
高		Max
底部标签	底部標籤	Caption
留空隐藏	留空隱藏	Blank to hide
默认：合并网速	預設：合併網速	Default: Paired Net
默认：%@	預設：%@	Default: %@
自定义底部标签	自訂底部標籤	Custom caption
字体覆写	字體覆寫	Font
字重字号	字重字號	Style
字重		Weight
字号	字號	Size
跟随默认	跟隨預設	Inherit
双行布局中，带底部标签最高 12 pt，合并网速最高 10 pt	雙行排版中，帶底部標籤最高 12 pt，合併網速最高 10 pt	In stacked mode: max 12 pt with caption, 10 pt for paired network
显示迷你曲线	顯示迷你曲線	Show sparkline
暂无阈值规则	尚無閾值規則	No threshold rules
添加阈值规则	新增閾值規則	Add Threshold
原始单位：%@	原始單位：%@	Raw unit: %@
移除此阈值规则	移除此閾值規則	Remove threshold rule
警告 ≥		Warn ≥
严重 ≥	嚴重 ≥	Crit ≥
警告阈值须小于或等于严重阈值	警告閾值須小於或等於嚴重閾值	Warning threshold must be ≤ critical threshold
自定义颜色	自訂顏色	Custom
字体	字體	Font
跟随默认字体	跟隨預設字體	Inherit Default
系统字体	系統字體	System Font
系统字体（粗体）	系統字體（粗體）	System Font (Bold)
浏览全部系统字体	瀏覽全部系統字體	Browse all system fonts
搜索系统字体…	搜尋系統字體…	Search system fonts…
选择颜色	選擇顏色	Pick color
常用告警色	常用警示色	Alert Colors
更多颜色…	更多顏色…	More Colors…
自动关闭	自動關閉	Auto-Close
点击外部关闭	點擊外部關閉	Close on Click Outside
点击弹窗外自动关闭	點擊彈出視窗外自動關閉	Close on Click Outside
关闭后弹窗固定显示	關閉後彈出視窗固定顯示	Keep popover pinned when disabled
闲置自动关闭	閒置自動關閉	Auto-Close When Idle
闲置自动关闭时间	閒置自動關閉時間	Idle Auto-Close Timeout
无操作超时自动收起	無操作逾時自動收合	Dismiss automatically after inactivity
自定义	自訂	Custom
秒		s
面板宽度	面板寬度	Panel Width
标准 420	標準 420	Standard 420
舒适 480	舒適 480	Comfy 480
宽屏 540	寬螢幕 540	Wide 540
概览卡片	概覽卡片	Overview Cards
卡片顺序	卡片順序	Card Order
隐藏卡片	隱藏卡片	Hidden Cards
拖拽排序，开关控制显隐	拖曳排序，開關控制顯示與隱藏	Drag to reorder, toggle visibility
历史记录	歷史記錄	History
曲线窗口	曲線區間	Time Windows
重启后保留历史	重新啟動後保留歷史	Persist History on Disk
本地定期缓存，最长 %d 天	本機定期快取，最長 %d 天	Periodic local cache, up to %d days
本地缓存 %@	本機快取 %@	Local cache %@
清除缓存	清除快取	Clear Cache
清除缓存失败：%@	清除快取失敗：%@	Failed to clear cache: %@
快速添加	快速新增	Quick Add
自定义（如 12h、14d、30d）	自訂（如 12h、14d、30d）	Custom (e.g. 12h, 14d, 30d)
添加	新增	Add
均衡默认	均衡預設	Balanced
极致省电	極致省電	Eco
高频监控	高頻監控	Fast
采样间隔	取樣間隔	Sampling Intervals
0.25–60 秒，间隔越长越省电	0.25–60 秒，間隔越長越省電	0.25–60s; longer intervals save battery
正常间隔	正常間隔	Active Interval
接电使用	接電使用	On AC power
电池供电	電池供電	On Battery
未接电源	未接電源	Unplugged
面板打开	面板開啟	Panel Open
弹窗可见时	彈出視窗可見時	While popover is visible
空闲	閒置	Idle
空闲间隔	閒置間隔	Idle Interval
60 秒无操作后	60 秒無操作後	After 60s of inactivity
默认筛选	預設篩選	Default Filters
进入端口页时的初始筛选，列表顶部仍可随时临时切换	進入連接埠頁時的初始篩選，清單頂部仍可隨時切換	Initial filters when opening Ports; can be toggled anytime
监听与绑定	監聽與繫結	Listening & Bound
显示监听端口	顯示監聽連接埠	Show Listening Ports
已建立连接	已建立連線	Established
显示已建立的连接	顯示已建立的連線	Show Established Connections
仅开发服务	僅開發服務	Dev Services Only
默认仅显示开发服务	預設僅顯示開發服務	Show Dev Services Only by Default
Node、Python、Go 及本地数据库等	Node、Python、Go 與本機資料庫等	Node, Python, Go & local databases
协议类型	通訊協定類型	Transport
默认协议筛选	預設通訊協定篩選	Default Transport Filter
全部		All
仅 TCP	僅 TCP	TCP Only
仅 UDP	僅 UDP	UDP Only
扫描与结束	掃描與結束	Scanning & Termination
刷新间隔	重新整理間隔	Refresh Interval
仅端口页可见时扫描	僅連接埠頁可見時掃描	Scans only while Ports tab is open
结束前确认	結束前確認	Confirm Before Kill
结束进程前确认	結束處理程序前確認	Confirm Before Killing Process
优先优雅退出	優先優雅結束	Graceful First
优先请求进程正常退出	優先要求處理程序正常結束	Send SIGTERM Before SIGKILL
先发 SIGTERM 等待 3 秒	先發送 SIGTERM 等待 3 秒	Send SIGTERM and wait 3s before force-kill
排除端口	排除連接埠	Excluded Ports
始终隐藏的本地端口号	始終隱藏的本機連接埠號	Local port numbers always hidden
暂无排除端口	尚無排除連接埠	No excluded ports
输入端口号 (0–65535)	輸入連接埠號 (0–65535)	Port number (0–65535)
添加排除	新增排除	Exclude
告警规则	警示規則	Alert Rules
越过阈值且持续达标时通知一次	超過閾值且持續達標時通知一次	Notify once when a condition holds for the duration
尚未设置告警规则	尚未設定警示規則	No Alert Rules
当 CPU、温度或内存压力超过阈值时自动发出系统通知	當 CPU、溫度或記憶體壓力超過閾值時自動發出系統通知	Send system notifications when CPU, temp, or pressure spikes
删除规则	刪除規則	Delete rule
条件	條件	Op
等级	等級	Level
触发值	觸發值	Value
持续时间	持續時間	Duration
秒（0 表示立即触发）	秒（0 表示立即觸發）	s (0 = immediate)
添加告警规则	新增警示規則	Add Alert Rule
配置文件格式异常	設定檔格式異常	Invalid Configuration File
无法解析当前 config.json，点击右下角恢复默认设置（原文件将自动备份为 .bak）。	無法解析目前 config.json，點擊右下角恢復預設設定（原檔案將自動備份為 .bak）。	Could not parse config.json. Click Reset to restore defaults (original saved as .bak).
配置文件无法解析。可一键恢复默认设置，原文件会自动保留为 .bak 备份。	設定檔無法解析。可一鍵恢復預設設定，原檔案會自動保留為 .bak 備份。	Config file could not be parsed. Reset to restore defaults (backup saved as .bak).
还原	還原	Revert
保存	儲存	Save
未保存（⌘S）	未儲存（⌘S）	Unsaved (⌘S)
已保存	已儲存	Saved
放弃未保存的更改并重新载入？	放棄未儲存的變更並重新載入？	Discard unsaved changes and reload?
放弃并重载	放棄並重載	Discard & Reload
当前编辑中的改动将被丢弃，并恢复为磁盘上的配置。	目前編輯中的變更將被捨棄，並恢復為磁碟上的設定。	Your pending edits will be discarded and replaced by the file on disk.
磁盘配置已在外部修改，当前编辑已保留。可复制内容后点击重新载入。	磁碟設定已在外部修改，目前編輯已保留。可拷貝內容後點擊重新載入。	Config changed on disk. Your edits were kept; copy any changes and reload.
%@需要有效数字。	%@需要有效數字。	%@ requires a valid number.
配置版本必须为 1。	設定版本必須為 1。	Config version must be 1.
主题必须为 system、light 或 dark。	主題必須為 system、light 或 dark。	Theme must be system, light, or dark.
语言必须为 system、zh-Hans、zh-Hant 或 en。	語言必須為 system、zh-Hans、zh-Hant 或 en。	Language must be system, zh-Hans, zh-Hant, or en.
采样间隔须在 0.25 至 60 秒之间。	取樣間隔須在 0.25 至 60 秒之間。	Sampling intervals must be between 0.25 and 60 seconds.
端口刷新间隔须至少为 0.25 秒。	連接埠重新整理間隔須至少為 0.25 秒。	Port refresh interval must be at least 0.25 seconds.
端口协议筛选须为 all、tcp 或 udp。	連接埠通訊協定篩選須為 all、tcp 或 udp。	Port transport filter must be all, tcp, or udp.
快捷键需要支持的修饰键和按键，例如 ctrl+opt+t；留空可停用。	快速鍵需要支援的修飾鍵與按鍵，例如 ctrl+opt+t；留空可停用。	Hotkey needs modifiers + key (e.g. ctrl+opt+t); leave blank to disable.
面板宽度须至少为 240 点。	面板寬度須至少為 240 點。	Panel width must be at least 240 pt.
闲置自动关闭时间须在 0 至 3600 秒之间（0 为关闭）。	閒置自動關閉時間須在 0 至 3600 秒之間（0 為關閉）。	Idle auto-close timeout must be between 0 and 3600 seconds (0 disables).
曲线窗口需要至少一个 1 至 %d 之间的整数秒数（最长 %d 天）。	曲線區間需要至少一個 1 至 %d 之間的整數秒數（最長 %d 天）。	Curve windows need at least one integer from 1 to %d seconds (max %d days).
排除端口须在 0 到 65535 之间。	排除連接埠須在 0 到 65535 之間。	Excluded ports must be between 0 and 65535.
请选择双行或单行布局。	請選擇雙行或單行排版。	Layout must be stacked or single.
菜单栏需要字体名称和 6 至 16 点的字号。	選單列需要字體名稱和 6 至 16 點的字號。	Menu bar requires a font name and size from 6 to 16 pt.
菜单栏字重须为 light、regular、medium、semibold、bold 或 heavy。	選單列字重須為 light、regular、medium、semibold、bold 或 heavy。	Menu bar weight must be light, regular, medium, semibold, bold, or heavy.
菜单栏间距须为 0 至 24 之间的整数点。	選單列間距須為 0 至 24 之間的整數點。	Menu bar spacing must be an integer from 0 to 24 pt.
动态图标样式须为 cat、dog、bird 或 turbine。	動態圖示樣式須為 cat、dog、bird 或 turbine。	Runner style must be cat, dog, bird, or turbine.
动态图标位置须为 leading 或 trailing。	動態圖示位置須為 leading 或 trailing。	Runner position must be leading or trailing.
动态图标驱动指标无效。	動態圖示驅動指標無效。	Invalid metric for animated runner.
菜单栏项目需要指标名称，迷你曲线宽度须为 2 至 256 点。	選單列項目需要指標名稱，迷你曲線寬度須為 2 至 256 點。	Menu bar items require a metric and sparkline width from 2 to 256 pt.
项目字号须为 6 至 16 点。	項目字號須為 6 至 16 點。	Item font size must be from 6 to 16 pt.
项目字重须为 light、regular、medium、semibold、bold 或 heavy。	項目字重須為 light、regular、medium、semibold、bold 或 heavy。	Item font weight must be light, regular, medium, semibold, bold, or heavy.
%@ 的显示单位无效。	%@ 的顯示單位無效。	Invalid display unit for %@.
阈值 %@ 需要 warn ≤ crit 及三个颜色（null 或 #RRGGBB）。	閾值 %@ 需要 warn ≤ crit 及三個顏色（null 或 #RRGGBB）。	Threshold %@ requires warn ≤ crit and 3 colors (null or #RRGGBB).
告警 %@ 需要数值。mem.pressure 也可使用 normal、warning 或 critical。	警示 %@ 需要數值。mem.pressure 也可使用 normal、warning 或 critical。	Alert %@ requires a number (mem.pressure also accepts normal, warning, critical).
告警需要指标、比较符、非负持续时间及 notify 动作。	警示需要指標、比較運算子、非負持續時間及 notify 動作。	Alert requires metric, operator, non-negative duration, and notify action.
磁盘配置已修改。请保留所需编辑，再重新载入。	磁碟設定已修改。請保留所需編輯，再重新載入。	Config changed on disk. Keep your edits and reload.
设置已写入，先前的磁盘版本保留在 %@	設定已寫入，先前的磁碟版本保留在 %@	Settings saved; previous disk version kept at %@
磁盘配置已修改。当前编辑已保留，请重新载入。	磁碟設定已修改。目前編輯已保留，請重新載入。	Config changed on disk. Pending edits were kept; please reload.
配置读取失败，已恢复默认显示。 %@	設定讀取失敗，已恢復預設顯示。 %@	Failed to read config; restored defaults. %@
不支持的快捷键 %@。	不支援的快速鍵 %@。	Unsupported hotkey %@.
无法安装快捷键处理程序（%d）。	無法安裝快速鍵處理常式（%d）。	Failed to install hotkey handler (%d).
无法注册快捷键 %@（%d）。	無法註冊快速鍵 %@（%d）。	Failed to register hotkey %@ (%d).
%d 帧	%d 幀	%d frames
ZIP 压缩包中未找到支持的图片帧。	ZIP 壓縮檔中未找到支援的圖片幀。	No supported image frames found in the ZIP archive.
仅支持 GIF、PNG/APNG、WebP、图片文件夹或 RunCat ZIP 动画包。	僅支援 GIF、PNG/APNG、WebP、圖片資料夾或 RunCat ZIP 動畫包。	Supports GIF, PNG/APNG, WebP, frame folders, or RunCat ZIP packs.
低于起步时暂停	低於起步時暫停	Pause Below Start
低于起步阈值时静止待命，减少空闲唤醒	低於起步閾值時靜止待命，減少閒置喚醒	Rest on frame 0 below start threshold to save wakeups
动态图标样式须为 cat、dog、bird、turbine 或 custom。	動態圖示樣式須為 cat、dog、bird、turbine 或 custom。	Runner style must be cat, dog, bird, turbine, or custom.
动态图标的起步与满速阈值须为不相等的有效数字。	動態圖示的起步與滿速閾值須為不相等的有效數字。	Runner start and max thresholds must be distinct numbers.
单色剪影随深浅色与告警色自动着色	單色剪影隨深淺色與警示色自動著色	Tint silhouette for Light/Dark mode & alert colors
导入…	匯入…	Import…
导入自定义动画	匯入自訂動畫	Import Custom Runner
所选文件不存在或无法读取。	所選檔案不存在或無法讀取。	Selected file does not exist or cannot be read.
所选文件夹中未找到支持的图片帧。	所選資料夾中未找到支援的圖片幀。	No supported image frames found in the selected folder.
支持 GIF、APNG、WebP、图片文件夹或 RunCat 动画包 (.zip)	支援 GIF、APNG、WebP、圖片資料夾或 RunCat 動畫包 (.zip)	Supports GIF, APNG, WebP, frame folders, or RunCat packs (.zip)
支持 GIF、APNG、WebP、多张 PNG 帧、帧文件夹或 RunCat 动画包 (.zip)	支援 GIF、APNG、WebP、多張 PNG 幀、幀資料夾或 RunCat 動畫包 (.zip)	Choose a GIF, APNG, WebP, PNG frames, folder, or RunCat pack (.zip)
无法解压该 ZIP 动画包。	無法解壓縮此 ZIP 動畫包。	Could not extract the ZIP archive.
无法解析动画包中的图片帧。	無法解析動畫包中的圖片幀。	Could not decode frames from the runner pack.
无法解析所选图片序列。	無法解析所選圖片序列。	Could not decode the selected image sequence.
无法解析所选图片或动画文件。	無法解析所選圖片或動畫檔案。	Could not decode the selected image or animation.
无法解析所选文件夹中的图片帧。	無法解析所選資料夾中的圖片幀。	Could not decode frames from the selected folder.
更换…	更換…	Replace…
未找到支持的图片文件。	未找到支援的圖片檔案。	No supported image files found.
未选择可导入的动画或图片文件。	未選擇可匯入的動畫或圖片檔案。	No animation or image file selected.
满速	滿速	Max
满速阈值	滿速閾值	Max Speed Threshold
移除自定义动画	移除自訂動畫	Remove custom runner
绑定指标	綁定指標	Metric
自定义动画	自訂動畫	Custom Runner
自适应单色模板	自適應單色範本	Adaptive Monochrome Template
起步		Min
起步阈值	起步閾值	Start Threshold
速度阈值	速度閾值	Speed Range
速度随绑定指标变化，支持导入 GIF / RunCat 动画包	速度隨綁定指標變化，支援匯入 GIF / RunCat 動畫包	Speed scales with any metric; import GIF or RunCat packs
默认	預設	Reset
"""
}

func L(_ key: String) -> String {
    L10n.string(key)
}

func L(_ key: String, _ args: CVarArg...) -> String {
    L10n.format(key, args)
}
