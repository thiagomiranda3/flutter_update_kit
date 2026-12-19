// The launcher commits a complete replacement journal before removing slots.
// Optional previous keeps ledgers written by earlier releases readable.
import Foundation

struct AOTLedger: Codable {
    var highest: UInt64 = 0
    var pending: UInt64?
    var confirmed: UInt64?
    var previous: UInt64?

    // Transient resource pressure is not evidence of a bad receipt.
    private static func resourceFailure(_ error: Error) -> Bool {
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
