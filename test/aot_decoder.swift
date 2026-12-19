// Cross-language fixture. Decode the Dart publisher output with the actual
// pre-engine Swift verifier without loading any executable code.
import CryptoKit
import Foundation

@main
struct DecoderProbe {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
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
            var stored = patch.receipt + patch.executable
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
