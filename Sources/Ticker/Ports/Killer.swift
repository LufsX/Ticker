import Foundation
import TickerHardware

enum Killer {
    static func signal(pid: Int32, start: UInt64, force: Bool) throws {
        let error = ticker_process_signal(pid, start, force)
        guard error == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(error))
        }
    }

    static func isAlive(pid: Int32, start: UInt64) -> Bool {
        ticker_process_alive(pid, start)
    }

    static func isProtected(pid: Int32, start: UInt64) -> Bool {
        ticker_process_protected(pid, start)
    }
}
