import Darwin

typealias TickerPortCallback = @convention(c) (
    UnsafePointer<UInt64>?,
    UnsafePointer<UnsafePointer<UInt8>?>?,
    UnsafePointer<Int>?,
    UnsafeMutableRawPointer?
) -> Void

typealias TickerProcessCallback = @convention(c) (
    UnsafePointer<UInt64>?,
    UnsafePointer<UInt8>?,
    Int,
    UnsafeMutableRawPointer?
) -> Void

@_extern(c, "ticker_report_create")
func ticker_report_create() -> UnsafeMutableRawPointer?

@_extern(c, "ticker_report_peak_mhz")
func ticker_report_peak_mhz(_ handle: UnsafeRawPointer?, _ out: UnsafeMutablePointer<Double>)

@_extern(c, "ticker_report_read_v2")
func ticker_report_read_v2(_ handle: UnsafeMutableRawPointer?, _ flags: UInt32, _ out: UnsafeMutablePointer<Double>)

@_extern(c, "ticker_report_release_mem_bw")
func ticker_report_release_mem_bw(_ handle: UnsafeMutableRawPointer?)

@_extern(c, "ticker_report_read_mem_bw")
func ticker_report_read_mem_bw(_ handle: UnsafeMutableRawPointer?) -> Double

@_extern(c, "ticker_report_reset")
func ticker_report_reset(_ handle: UnsafeMutableRawPointer?)

@_extern(c, "ticker_report_destroy")
func ticker_report_destroy(_ handle: UnsafeMutableRawPointer?)

@_extern(c, "ticker_thermal_create")
func ticker_thermal_create() -> UnsafeMutableRawPointer?

@_extern(c, "ticker_thermal_read_masked")
func ticker_thermal_read_masked(_ handle: UnsafeMutableRawPointer?, _ mask: UInt32, _ out: UnsafeMutablePointer<Double>) -> Int32

@_extern(c, "ticker_thermal_read_fans")
func ticker_thermal_read_fans(_ handle: UnsafeMutableRawPointer?, _ out: UnsafeMutablePointer<Double>, _ maxFans: Int32) -> Int32

@_extern(c, "ticker_power_read")
func ticker_power_read(_ handle: UnsafeMutableRawPointer?, _ flags: UInt32, _ out: UnsafeMutablePointer<Double>) -> Int32

@_extern(c, "ticker_soc_power_read")
func ticker_soc_power_read(_ handle: UnsafeMutableRawPointer?, _ mask: UInt32, _ out: UnsafeMutablePointer<Double>) -> Int32

typealias TickerSensorCallback = @convention(c) (
    UnsafePointer<UInt8>?,
    Int,
    Double,
    UnsafeMutableRawPointer?
) -> Void

@_extern(c, "ticker_thermal_destroy")
func ticker_thermal_destroy(_ handle: UnsafeMutableRawPointer?)

@_extern(c, "ticker_thermal_scan_open")
func ticker_thermal_scan_open() -> UnsafeMutableRawPointer?

@_extern(c, "ticker_thermal_scan_all")
func ticker_thermal_scan_all(_ handle: UnsafeMutableRawPointer?, _ callback: TickerSensorCallback?,
                             _ context: UnsafeMutableRawPointer?) -> Int32

@_extern(c, "ticker_thermal_scan_close")
func ticker_thermal_scan_close(_ handle: UnsafeMutableRawPointer?)

@_extern(c, "ticker_ports_scan_strict")
func ticker_ports_scan_strict(_ pid: Int32, _ callback: TickerPortCallback?, _ context: UnsafeMutableRawPointer?) -> Int32

@_extern(c, "ticker_ports_scan")
func ticker_ports_scan(_ pid: Int32, _ callback: TickerPortCallback?, _ context: UnsafeMutableRawPointer?) -> Int32

@_extern(c, "ticker_port_scanner_create")
func ticker_port_scanner_create() -> UnsafeMutableRawPointer?

@_extern(c, "ticker_port_scanner_scan")
func ticker_port_scanner_scan(
    _ handle: UnsafeMutableRawPointer?,
    _ pid: Int32,
    _ callback: TickerPortCallback?,
    _ context: UnsafeMutableRawPointer?
) -> Int32

@_extern(c, "ticker_port_scanner_destroy")
func ticker_port_scanner_destroy(_ handle: UnsafeMutableRawPointer?)

@_extern(c, "ticker_processes_scan")
func ticker_processes_scan(_ callback: TickerProcessCallback?, _ context: UnsafeMutableRawPointer?) -> Int32

@_extern(c, "ticker_process_scanner_create")
func ticker_process_scanner_create() -> UnsafeMutableRawPointer?

@_extern(c, "ticker_process_scanner_scan")
func ticker_process_scanner_scan(
    _ handle: UnsafeMutableRawPointer?,
    _ callback: TickerProcessCallback?,
    _ context: UnsafeMutableRawPointer?
) -> Int32

@_extern(c, "ticker_process_scanner_destroy")
func ticker_process_scanner_destroy(_ handle: UnsafeMutableRawPointer?)

@_extern(c, "ticker_process_path")
func ticker_process_path(_ pid: Int32, _ start: UInt64, _ buffer: UnsafeMutablePointer<CChar>?, _ size: Int) -> Int32

@_extern(c, "ticker_process_cwd")
func ticker_process_cwd(_ pid: Int32, _ start: UInt64, _ buffer: UnsafeMutablePointer<CChar>?, _ size: Int) -> Int32

@_extern(c, "ticker_process_details")
func ticker_process_details(
    _ pid: Int32,
    _ start: UInt64,
    _ cmdBuffer: UnsafeMutablePointer<CChar>?,
    _ cmdSize: Int,
    _ rssOut: UnsafeMutablePointer<UInt64>?
) -> Int32

@_extern(c, "ticker_process_alive")
func ticker_process_alive(_ pid: Int32, _ start: UInt64) -> Bool

@_extern(c, "ticker_process_start")
func ticker_process_start(_ pid: Int32) -> UInt64

@_extern(c, "ticker_process_protected")
func ticker_process_protected(_ pid: Int32, _ start: UInt64) -> Bool

@_extern(c, "ticker_process_reload")
func ticker_process_reload(_ pid: Int32, _ start: UInt64) -> Int32

@_extern(c, "ticker_process_signal")
func ticker_process_signal(_ pid: Int32, _ start: UInt64, _ force: Bool) -> Int32

@_extern(c, "ticker_process_suspend")
func ticker_process_suspend(_ pid: Int32, _ start: UInt64, _ suspend: Bool) -> Int32

@_extern(c, "ticker_process_renice")
func ticker_process_renice(_ pid: Int32, _ start: UInt64, _ nice: Int32) -> Int32
