// The launcher commits a complete replacement journal before removing slots.
// Optional previous keeps ledgers written by earlier releases readable.
import Foundation

// Track logical bytes per volume without adding untrusted or very large
// sizes together. Leave space for the next atomic state.json replacement.
struct AOTSpace {
    private var remaining: UInt64

    init(available: UInt64, reserve: UInt64) throws {
        remaining = available
        try account(reserve)
        try account(1024)
    }

    init(directory: URL, reserve: UInt64) throws {
        let attrs = try? FileManager.default.attributesOfFileSystem(forPath: directory.path)
        guard let free = attrs?[.systemFreeSize] as? NSNumber else {
            throw AOTError.capacityUnavailable
        }
        try self.init(available: free.uint64Value, reserve: reserve)
    }

    mutating func account(_ size: UInt64) throws {
        guard size <= remaining else { throw AOTError.insufficientSpace }
        remaining -= size
    }

    // Account for both the installed framework copy and the replacement
    // executable until its atomic write finishes. Never follow bundle links.
    mutating func accountFramework(_ framework: URL) throws {
        var failed = false
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let files = FileManager.default.enumerator(at: framework,
            includingPropertiesForKeys: Array(keys), errorHandler: { _, _ in
                failed = true
                return false
            }) else { throw AOTError.capacityUnavailable }
        for case let url as URL in files {
            guard let values = try? url.resourceValues(forKeys: keys) else {
                throw AOTError.capacityUnavailable
            }
            if values.isSymbolicLink == true || values.isRegularFile != true { continue }
            guard let size = values.fileSize, size >= 0 else { throw AOTError.capacityUnavailable }
            try account(UInt64(size))
        }
        if failed { throw AOTError.capacityUnavailable }
    }
}

struct AOTLedger: Codable {
    var highest: UInt64 = 0
    var pending: UInt64?
    var confirmed: UInt64?
    var previous: UInt64?

    // Transient resource pressure is not evidence of a bad receipt.
    private static func resourceFailure(_ error: Error) -> Bool {
        if case AOTError.insufficientSpace = error { return true }
        if case AOTError.capacityUnavailable = error { return true }
        var cause: NSError? = error as NSError
        let temporary = [ENOSPC, EDQUOT, ENOMEM, EMFILE, ENFILE, EBUSY, EAGAIN]
        // Foundation can wrap a POSIX error. Bound traversal of nested errors.
        for _ in 0..<4 {
            guard let current = cause else { break }
            if current.domain == NSCocoaErrorDomain &&
                current.code == CocoaError.fileWriteOutOfSpace.rawValue {
                return true
            }
            if current.domain == NSPOSIXErrorDomain &&
                temporary.contains(where: { Int($0) == current.code }) {
                return true
            }
            cause = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    func recoveringConfirmed(_ number: UInt64, after error: Error) throws -> Self? {
        guard confirmed == number, pending == nil else { throw AOTError.stale }
        return Self.resourceFailure(error) ? nil : try withdrawing(number)
    }

    // Preparation validates a candidate and materializes files without loading
    // any executable code. Commit before handing the bundle to the loader.
    func prepareTrial<T>(_ number: UInt64, prepare: () throws -> T,
                         commit: (Self) throws -> Void) throws -> T? {
        guard pending == number else { throw AOTError.stale }
        let prepared: T
        do {
            prepared = try prepare()
        } catch {
            if Self.resourceFailure(error) { return nil }
            try commit(consumingTrial())
            throw error
        }
        try commit(consumingTrial())
        return prepared
    }

    func validated() throws -> Self {
        guard highest <= UInt64(Int64.max),
              pending == nil || pending == highest,
              pending == nil || highest > (confirmed ?? 0),
              confirmed == nil || (confirmed! > 0 && confirmed! <= highest),
              previous == nil || (previous! > 0 && previous! < (confirmed ?? 0))
        else { throw AOTError.corrupt }
        return self
    }

    func staging(_ number: UInt64) throws -> Self {
        guard number > highest else { throw AOTError.stale }
        var next = self
        next.highest = number
        next.pending = number
        return try next.validated()
    }

    func consumingTrial() -> Self {
        var next = self
        next.pending = nil
        return next
    }

    func confirming(_ number: UInt64) throws -> Self {
        guard number == highest, pending == nil, number > (confirmed ?? 0) else {
            throw AOTError.stale
        }
        var next = self
        next.previous = confirmed
        next.confirmed = number
        return try next.validated()
    }

    // Only the newest selectable patch may be withdrawn. Never lower highest.
    func withdrawing(_ number: UInt64) throws -> Self {
        guard number > 0, number == (pending ?? confirmed) else { throw AOTError.stale }
        if pending != nil { return consumingTrial() }
        var next = self
        next.confirmed = previous
        next.previous = nil
        return try next.validated()
    }
}
