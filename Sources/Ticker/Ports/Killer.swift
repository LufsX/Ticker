import Darwin
import Foundation
import os

enum Killer {
    private static let cacheLock = OSAllocatedUnfairLock(initialState: [ProcessRow.ID: Bool]())

    static func signal(pid: Int32, start: UInt64, force: Bool) throws {
        let error = ticker_process_signal(pid, start, force)
        guard error == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(error))
        }
    }

    static func setSuspended(pid: Int32, start: UInt64, suspended: Bool) throws {
        let error = ticker_process_suspend(pid, start, suspended)
        guard error == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(error))
        }
    }

    static func lowerPriority(pid: Int32, start: UInt64, nice: Int32 = 10) throws {
        let error = ticker_process_renice(pid, start, nice)
        guard error == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(error))
        }
    }

    static func sendReload(pid: Int32, start: UInt64) throws {
        let error = ticker_process_reload(pid, start)
        guard error == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(error)) }
    }

    static func collectTreeTargets(
        rootPID: Int32,
        rootStart: UInt64,
        allRows: [ProcessRow]
    ) -> [(pid: Int32, start: UInt64)] {
        var childrenByParent: [Int32: [ProcessRow]] = [:]
        for row in allRows where row.pid > 0 && row.ppid > 0 && row.pid != row.ppid {
            childrenByParent[row.ppid, default: []].append(row)
        }

        // BFS from root, then reverse so descendants are signaled strictly bottom-up.
        var order: [(pid: Int32, start: UInt64)] = [(rootPID, rootStart)]
        var visited: Set<Int32> = [rootPID]
        var head = 0
        while head < order.count {
            let parentPID = order[head].pid
            head += 1
            if let children = childrenByParent[parentPID] {
                for child in children where visited.insert(child.pid).inserted {
                    order.append((child.pid, child.start))
                }
            }
        }
        return Array(order.reversed())
    }

    static func terminateTargets(
        _ targets: [(pid: Int32, start: UInt64)],
        rootPID: Int32,
        rootStart: UInt64,
        force: Bool
    ) -> Result<Int, NSError> {
        func posixError(_ code: Int32) -> NSError {
            NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        if rootPID <= 1 || rootPID == getpid() {
            return .failure(posixError(EPERM))
        }
        if ticker_process_alive(rootPID, rootStart) && ticker_process_protected(rootPID, rootStart) {
            return .failure(posixError(EPERM))
        }

        var signaled = 0
        var lastError: Int32?
        for target in targets {
            let rc = ticker_process_signal(target.pid, target.start, force)
            if rc == 0 {
                signaled += 1
            } else if target.pid == rootPID {
                if rc == ESRCH && signaled > 0 {
                    continue
                }
                lastError = rc
            } else if rc != ESRCH && lastError == nil {
                lastError = rc
            }
            // Protected, unowned, or already-exited descendants are skipped unless nothing succeeded.
        }
        if signaled > 0 { return .success(signaled) }
        return .failure(posixError(lastError ?? ESRCH))
    }

    static func isAlive(pid: Int32, start: UInt64) -> Bool {
        ticker_process_alive(pid, start)
    }

    static func isProtected(pid: Int32, start: UInt64) -> Bool {
        let key = ProcessRow.ID(pid: pid, start: start)
        if let cached = cacheLock.withLock({ $0[key] }) {
            return cached
        }
        let value = ticker_process_protected(pid, start)
        cacheLock.withLock { cache in
            if cache.count >= 2048 {
                cache.removeAll(keepingCapacity: true)
            }
            cache[key] = value
        }
        return value
    }

    static func clearProtectedCache() {
        cacheLock.withLock { $0.removeAll(keepingCapacity: false) }
    }
}

enum ProcessActionState {
    struct Target: Equatable {
        let pid: Int32
        let start: UInt64
        let name: String
    }
}
