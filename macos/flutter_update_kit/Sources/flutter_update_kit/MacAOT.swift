// Opt-in, single-process macOS prototype. The runner calls start before
// creating its first engine. Only a healthy Dart launch can promote a trial.
import CryptoKit
import FlutterMacOS
import Foundation
import Security

public final class MacAOT {
    private static var instance: MacAOT?
    private static let queue = DispatchQueue(label: "flutter_update_kit.aot", qos: .utility)
    private let root: URL
    private let runner: URL
    private let framework: URL
    private let engine: URL
    private let key: Curve25519.Signing.PublicKey
    private let lock: FileHandle
    private let reserveBytes: UInt64
    private var state: AOTLedger
    private var trial: UInt64?
    private var running: UInt64?
    private var ledger: URL { root.appendingPathComponent("state.json") }
    private let files = FileManager.default

    private init(reserveBytes: UInt64) throws {
        self.reserveBytes = reserveBytes
        let host = Bundle.main
        guard let text = host.object(forInfoDictionaryKey: "FlutterUpdateKitAOTPublicKey") as? String,
              let raw = Data(base64Encoded: text), let executable = host.executableURL,
              let frameworks = host.privateFrameworksURL, let identifier = host.bundleIdentifier else {
            throw AOTError.unavailable
        }
        key = try Curve25519.Signing.PublicKey(rawRepresentation: raw)
        runner = executable
        framework = frameworks.appendingPathComponent("App.framework")
        engine = frameworks.appendingPathComponent("FlutterMacOS.framework/Versions/A/FlutterMacOS")
        let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
        root = support.appendingPathComponent(identifier).appendingPathComponent("flutter_update_kit/aot-v1")
        try files.createDirectory(at: root, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let fd = open(root.appendingPathComponent("owner").path,
                      O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw AOTError.unavailable }
        lock = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw AOTError.busy }
        state = AOTLedger()
        if files.fileExists(atPath: ledger.path) {
            state = try JSONDecoder().decode(AOTLedger.self, from: AOTPatch.read(ledger, limit: 1024)).validated()
        }
    }

    private func save(_ next: AOTLedger) throws {
        try JSONEncoder().encode(next).write(to: ledger, options: .atomic)
        state = next
    }

    private func decode(_ data: Data, staged: Bool) throws -> AOTPatch {
        try AOTPatch(data: data, staged: staged, key: key, runner: runner, engine: engine,
                     base: framework.appendingPathComponent("Versions/A/App"))
    }

    private func slot(_ sequence: UInt64) -> URL {
        root.appendingPathComponent("patch-\(sequence).bin")
    }

    private func stage(_ data: Data) throws {
        guard trial == nil, running == state.confirmed else { throw AOTError.busy }
        let patch = try decode(data, staged: false)
        let next = try state.staging(patch.sequence)
        if reserveBytes > 0 {
            var space = try AOTSpace(directory: root, reserve: reserveBytes)
            try space.account(UInt64(patch.receipt.count))
            try space.account(UInt64(patch.executable.count))
        }
        try patch.writeReceipt(to: slot(patch.sequence), replace: true)
        do {
            try save(next)
        } catch {
            // This sequence is strictly newer than every retained selection.
            try? files.removeItem(at: slot(patch.sequence))
            throw error
        }
        prune()
    }

    private func prune() {
        let keep = Set([state.pending, state.confirmed, state.previous, trial].compactMap { $0 }.map { slot($0).lastPathComponent })
        for file in (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            let name = file.lastPathComponent
            if name.hasPrefix("patch-"), name.hasSuffix(".bin"), !keep.contains(name) {
                try? files.removeItem(at: file)
            }
        }
    }

    private func prepare(_ sequence: UInt64) throws -> Bundle {
        let bytes = try AOTPatch.read(slot(sequence), limit: AOTPatch.limit + AOTPatch.maxPrefix)
        let patch = try decode(bytes, staged: true)
        guard patch.sequence == sequence else { throw AOTError.corrupt }
        if reserveBytes > 0 {
            var space = try AOTSpace(directory: root, reserve: reserveBytes)
            try space.account(UInt64(patch.executable.count))
            try space.accountFramework(framework)
        }
        // Never trust a persisted framework or its links. Clone installed
        // resources and materialize only authenticated bytes on each boot.
        let copy = root.appendingPathComponent("launch-\(UUID().uuidString)/App.framework")
        try files.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: false)
        var complete = false
        defer {
            if !complete { try? files.removeItem(at: copy.deletingLastPathComponent()) }
        }
        try files.copyItem(at: framework, to: copy)
        let binary = copy.appendingPathComponent("Versions/A/App")
        try patch.executable.write(to: binary, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(copy as CFURL, [], &code) == errSecSuccess,
              let code = code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil) == errSecSuccess,
              let bundle = Bundle(url: copy),
              bundle.executableURL?.resolvingSymlinksInPath() == binary.resolvingSymlinksInPath()
        else { throw AOTError.corrupt }
        complete = true
        return bundle
    }

    private func load(_ bundle: Bundle) throws -> FlutterDartProject {
        try bundle.loadAndReturnError()
        return FlutterDartProject(precompiledDartBundle: bundle)
    }

    private func select() throws -> FlutterDartProject? {
        for file in try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            where file.lastPathComponent.hasPrefix("launch-") {
            try? files.removeItem(at: file)
        }
        defer { prune() }
        if let candidate = state.pending {
            do {
                guard let bundle = try state.prepareTrial(candidate, prepare: {
                    try prepare(candidate)
                }, commit: save) else {
                    NSLog("Update Kit deferred AOT preparation after a resource failure")
                    return nil
                }
                let project = try load(bundle)
                running = candidate
                trial = candidate
                return project
            } catch {
                // A failed journal write must prevent the handoff.
                if state.pending != nil { throw error }
                NSLog("Update Kit rejected AOT trial: %@", String(describing: error))
            }
        }
        while let active = state.confirmed {
            do {
                let project = try load(prepare(active))
                running = active
                return project
            }
            catch {
                guard let recovered = try state.recoveringConfirmed(active, after: error) else {
                    NSLog("Update Kit deferred confirmed AOT after a resource failure")
                    return nil
                }
                NSLog("Update Kit rejected confirmed AOT: %@", String(describing: error))
                try save(recovered)
            }
        }
        return nil
    }

    /// Call once on the main thread, before creating the FlutterViewController.
    public static func start() -> FlutterDartProject? {
        start(reserveBytes: 0)
    }

    /// Reserve free space on the Application Support volume at stage and boot.
    /// A positive value enables preflight. Pressure defers a pending trial.
    public static func start(reserveBytes: UInt64) -> FlutterDartProject? {
        precondition(Thread.isMainThread && instance == nil)
        do {
            let store = try MacAOT(reserveBytes: reserveBytes)
            let project = try store.select()
            instance = store
            return project
        } catch {
            NSLog("Update Kit using bundled Dart: %@", String(describing: error))
            return nil
        }
    }

    static func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let store = instance else {
            result(FlutterError(code: "aot_unavailable", message: "Enable MacAOT in the runner.", details: nil))
            return
        }
        queue.async {
            do {
                if call.method == "aotStage", let bytes = call.arguments as? FlutterStandardTypedData {
                    try store.stage(bytes.data)
                } else if call.method == "aotConfirm" {
                    if let current = store.trial {
                        try store.save(store.state.confirming(current))
                        store.trial = nil
                        store.prune()
                    }
                } else if call.method == "aotStatus" {
                    let fields = [
                        "highest": store.state.highest, "pending": store.state.pending,
                        "confirmed": store.state.confirmed, "previous": store.state.previous,
                        "running": store.running, "trial": store.trial
                    ].compactMapValues { $0.map { NSNumber(value: $0) } }
                    DispatchQueue.main.async { result(fields) }
                    return
                } else if call.method == "aotRollback", let number = call.arguments as? NSNumber,
                          number.int64Value > 0 {
                    if let trial = store.trial {
                        guard number.uint64Value == trial else { throw AOTError.stale }
                        // The journal already points at the last confirmed slot.
                        store.trial = nil
                    } else {
                        if store.state.pending == nil && store.running != store.state.confirmed {
                            throw AOTError.busy
                        }
                        try store.save(store.state.withdrawing(number.uint64Value))
                    }
                    store.prune()
                } else { throw AOTError.invalidPatch }
                DispatchQueue.main.async { result(nil) }
            } catch {
                DispatchQueue.main.async {
                    result(FlutterError(code: "aot_rejected", message: String(describing: error), details: nil))
                }
            }
        }
    }
}
