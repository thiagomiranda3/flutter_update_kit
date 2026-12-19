// The launcher commits a complete replacement journal before removing slots.
// Optional previous keeps ledgers written by earlier releases readable.
import Foundation

struct AOTLedger: Codable {
    var highest: UInt64 = 0
    var pending: UInt64?
    var confirmed: UInt64?
    var previous: UInt64?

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
