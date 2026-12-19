// Cross-language fixture. Decode the Dart publisher output with the actual
// pre-engine Swift verifier without loading any executable code.
import CryptoKit
import Foundation

@main
struct DecoderProbe {
    static func checkLedger() throws {
        var invalid = Data([0, 0, 0, 1, 0])
        do {
            try AOTPatch.applyBlocks(&invalid, original: Data([1]), size: 1)
            fatalError("Read past the original image")
        } catch AOTError.corrupt {}
        let old = Data(#"{"confirmed": 2, "highest": 2}"#.utf8)
        let initial = try JSONDecoder().decode(AOTLedger.self, from: old).validated()
        let waiting = try initial.staging(3)
        let cancelled = try waiting.withdrawing(3)
        precondition(cancelled.highest == 3 && cancelled.confirmed == 2 && cancelled.pending == nil)
        let trial = waiting.consumingTrial()
        let interrupted = try JSONDecoder().decode(AOTLedger.self, from: JSONEncoder().encode(trial)).validated()
        precondition(interrupted.confirmed == 2 && interrupted.highest == 3 && interrupted.pending == nil)
        let active = try trial.confirming(3)
        precondition(active.previous == 2 && active.confirmed == 3)
        let next = try active.staging(4).consumingTrial().confirming(4)
        precondition(next.previous == 3 && next.confirmed == 4)
        let diskFull = CocoaError(.fileWriteOutOfSpace)
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue,
                              userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC)])
        for failure: Error in [diskFull, wrapped, POSIXError(.ENOMEM), AOTError.insufficientSpace,
                               AOTError.capacityUnavailable] {
            let postponed: Int? = try waiting.prepareTrial(3, prepare: { throw failure },
                commit: { _ in fatalError("Consumed trial during resource pressure") })
            precondition(postponed == nil && waiting.pending == 3)
            let deferred = try next.recoveringConfirmed(4, after: failure)
            precondition(deferred == nil && next.confirmed == 4 && next.previous == 3)
        }
        var order: [String] = []
        let ready = try waiting.prepareTrial(3, prepare: {
            order.append("prepare")
            return 42
        }, commit: { record in
            precondition(record.pending == nil && record.confirmed == 2 && record.highest == 3)
            order.append("commit")
        })
        precondition(ready == 42 && order == ["prepare", "commit"])
        do {
            _ = try waiting.prepareTrial(3, prepare: { 42 }, commit: { _ in throw diskFull })
            fatalError("Exposed executable after failed journal commit")
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {}
        var consumed = false
        do {
            let _: Int? = try waiting.prepareTrial(3, prepare: { throw AOTError.corrupt },
                commit: { consumed = $0.pending == nil })
            fatalError("Accepted corrupt trial")
        } catch AOTError.corrupt {}
        precondition(consumed)
        let damaged = try next.recoveringConfirmed(4, after: AOTError.corrupt)
        precondition(damaged?.confirmed == 3 && damaged?.highest == 4)
        let reverted = try next.withdrawing(4)
        precondition(reverted.highest == 4 && reverted.confirmed == 3 && reverted.previous == nil)
        let bundled = try reverted.withdrawing(3)
        precondition(bundled.highest == 4 && bundled.confirmed == nil)
        do {
            _ = try reverted.staging(4)
            fatalError("Accepted replay after rollback")
        } catch AOTError.stale {}
        do {
            _ = try next.withdrawing(3)
            fatalError("Withdrew a stale selection")
        } catch AOTError.stale {}
        do {
            _ = try AOTLedger(highest: 9, confirmed: 9, previous: 9).validated()
            fatalError("Accepted cyclic journal")
        } catch AOTError.corrupt {}
    }

    static func main() throws {
        try checkLedger()
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        var space = try AOTSpace(available: 5120, reserve: 4096)
        do {
            try space.account(1)
            fatalError("Consumed reserved bytes")
        } catch AOTError.insufficientSpace {}
        do {
            _ = try AOTSpace(available: UInt64.max, reserve: UInt64.max)
            fatalError("Overflow in space preflight")
        } catch AOTError.insufficientSpace {}
        let tree = root.appendingPathComponent("framework-copy")
        try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: tree) }
        try Data("framework".utf8).write(to: tree.appendingPathComponent("resource"))
        try FileManager.default.createSymbolicLink(atPath: tree.appendingPathComponent("alias").path,
                                                    withDestinationPath: "resource")
        var exact = try AOTSpace(available: 1024 + 4096 + 9 + 127, reserve: 4096)
        try exact.accountFramework(tree)
        try exact.account(127)
        do {
            try exact.account(1)
            fatalError("Wrong framework size")
        } catch AOTError.insufficientSpace {}
        _ = try AOTSpace(directory: root, reserve: 1)
        let key = try Curve25519.Signing.PublicKey(rawRepresentation:
            Data(contentsOf: root.appendingPathComponent("key")))
        let bytes = try Data(contentsOf: root.appendingPathComponent("patch"))
        let runner = root.appendingPathComponent("base/Contents/MacOS/runner")
        let frameworks = root.appendingPathComponent("base/Contents/Frameworks")
        let engine = frameworks.appendingPathComponent("FlutterMacOS.framework/Versions/A/FlutterMacOS")
        let base = frameworks.appendingPathComponent("App.framework/Versions/A/App")

        func decode(_ data: Data, staged: Bool = false) throws -> AOTPatch {
            try AOTPatch(data: data, staged: staged, key: key,
                         runner: runner, engine: engine, base: base)
        }

        let expected = try Data(contentsOf: root.appendingPathComponent("expected"))
        var phase = "decode"
        do {
            let patch = try decode(bytes)
            precondition(patch.sequence == 7 && patch.executable == expected)
            let slot = root.appendingPathComponent("output.bin")
            try Data("uncommitted".utf8).write(to: slot)
            do {
                try patch.writeReceipt(to: slot)
                fatalError("Replaced an existing receipt without permission")
            } catch {
                let original = try Data(contentsOf: slot)
                precondition(original == Data("uncommitted".utf8))
            }
            try patch.writeReceipt(to: slot, replace: true)
            let attrs = try FileManager.default.attributesOfItem(atPath: slot.path)
            precondition(attrs[.posixPermissions] as? Int == 0o600)
            let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
            precondition(!files.contains { $0.hasPrefix("patch-work-") })
            var stored = try Data(contentsOf: slot)
            precondition(stored == patch.receipt + patch.executable)
            phase = "recheck stored"
            let checked = try decode(stored, staged: true)
            precondition(checked.executable == expected)
            stored[stored.count - 1] ^= 1
            do {
                _ = try decode(stored, staged: true)
                fatalError("Accepted corrupt slot")
            } catch AOTError.corrupt {}
            for file in [runner, engine, base] {
                phase = file.path
                let original = try Data(contentsOf: file)
                try Data("wrong build".utf8).write(to: file)
                do {
                    _ = try decode(bytes)
                    fatalError("Accepted incompatible host")
                } catch AOTError.incompatible {}
                try original.write(to: file)
            }
            var damaged = bytes
            damaged[191] ^= 1
            do {
                _ = try decode(damaged)
                fatalError("Accepted tampered header or signature")
            } catch AOTError.invalidPatch {}
            phase = "truncated"
            for length in [0, 183, 248] {
                do {
                    _ = try decode(bytes.prefix(length))
                    fatalError("Accepted truncated patch")
                } catch AOTError.invalidPatch {}
            }
        } catch {
            FileHandle.standardError.write(Data("\(phase) failed \(error)".utf8))
            exit(1)
        }
    }
}
