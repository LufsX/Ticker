import Darwin
import Foundation

enum TerminateError: Error, LocalizedError, Equatable {
    case protected
    case notFound
    case permissionDenied
    case posix(Int32)

    init(posixCode: Int32) {
        switch posixCode {
        case EPERM: self = .protected
        case ESRCH: self = .notFound
        case EACCES: self = .permissionDenied
        default: self = .posix(posixCode)
        }
    }

    var errorDescription: String? {
        let code: Int32
        switch self {
        case .protected: code = EPERM
        case .notFound: code = ESRCH
        case .permissionDenied: code = EACCES
        case .posix(let raw): code = raw
        }
        return NSError(domain: NSPOSIXErrorDomain, code: Int(code)).localizedDescription
    }
}

enum Killer {
    typealias TerminateError = Ticker.TerminateError
    private static var lock = os_unfair_lock()
    private static var protectedCache: [ProcessRow.ID: Bool] = [:]
    private static var cacheUpdatedAt = 0.0

    static func signal(pid: Int32, start: UInt64, force: Bool) throws {
        let error = ticker_process_signal(pid, start, force)
        guard error == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(error))
        }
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
    ) -> Result<Int, TerminateError> {
        if rootPID <= 1 || rootPID == getpid() {
            return .failure(.protected)
        }
        if ticker_process_alive(rootPID, rootStart) && ticker_process_protected(rootPID, rootStart) {
            return .failure(.protected)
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
        if let lastError { return .failure(TerminateError(posixCode: lastError)) }
        return .failure(.notFound)
    }

    static func terminateTree(
        rootPID: Int32,
        rootStart: UInt64,
        allRows: [ProcessRow],
        force: Bool
    ) -> Result<Int, TerminateError> {
        let targets = collectTreeTargets(rootPID: rootPID, rootStart: rootStart, allRows: allRows)
        return terminateTargets(targets, rootPID: rootPID, rootStart: rootStart, force: force)
    }

    static func isAlive(pid: Int32, start: UInt64) -> Bool {
        ticker_process_alive(pid, start)
    }

    static func isProtected(pid: Int32, start: UInt64) -> Bool {
        let key = ProcessRow.ID(pid: pid, start: start)
        let now = ProcessInfo.processInfo.systemUptime
        os_unfair_lock_lock(&lock)
        if now - cacheUpdatedAt >= 15.0 || protectedCache.count >= 512 {
            protectedCache.removeAll(keepingCapacity: true)
            cacheUpdatedAt = now
        } else if let cached = protectedCache[key] {
            os_unfair_lock_unlock(&lock)
            return cached
        }
        os_unfair_lock_unlock(&lock)

        let value = ticker_process_protected(pid, start)
        os_unfair_lock_lock(&lock)
        protectedCache[key] = value
        os_unfair_lock_unlock(&lock)
        return value
    }

    static func clearProtectedCache() {
        os_unfair_lock_lock(&lock)
        protectedCache.removeAll(keepingCapacity: false)
        cacheUpdatedAt = 0
        os_unfair_lock_unlock(&lock)
    }
}

enum ProcessActionState {
    struct Target: Equatable {
        let pid: Int32
        let start: UInt64
        let name: String
    }
}
