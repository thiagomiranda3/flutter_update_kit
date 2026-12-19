// Compile with AOTPatch.swift. Only verifies bytes, never loads a bundle.
// Use separate processes for preparation and measurement so peak RSS from
// decompression is excluded from the staged launch measurement.
import CryptoKit
import Foundation

@main
struct MeasureReceipt {
    static func main() {
        do {
            try run()
        } catch {
            FileHandle.standardError.write(Data("Receipt measurement failed: \(error)\n".utf8))
            exit(1)
        }
    }

    private static func run() throws {
        let args = CommandLine.arguments
        guard args.count == 5 || args.count == 6,
              let rawKey = Data(base64Encoded: args[4]),
              !args[2].isEmpty, args[2] != ".", args[2] != "..", !args[2].contains("/")
        else {
            FileHandle.standardError.write(Data(
                "usage: measure_receipt APP RUNNER INPUT PUBLIC_KEY [NEW_RECEIPT]\n".utf8
            ))
            exit(64)
        }

        let key = try Curve25519.Signing.PublicKey(rawRepresentation: rawKey)
        let contents = URL(fileURLWithPath: args[1]).appendingPathComponent("Contents")
        let runner = contents.appendingPathComponent("MacOS").appendingPathComponent(args[2])
        let engine = contents.appendingPathComponent("Frameworks/FlutterMacOS.framework/Versions/A/FlutterMacOS")
        let base = contents.appendingPathComponent("Frameworks/App.framework/Versions/A/App")
        let staged = args.count == 5
        let file = URL(fileURLWithPath: args[3])
        let start = DispatchTime.now().uptimeNanoseconds
        let data = try AOTPatch.read(file, limit: AOTPatch.limit + AOTPatch.maxPrefix)
        let patch = try AOTPatch(data: data, staged: staged, key: key, runner: runner,
                                 engine: engine, base: base)
        if !staged {
            let output = URL(fileURLWithPath: args[5])
            try (patch.receipt + patch.executable).write(to: output, options: .withoutOverwriting)
        }
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw AOTError.unavailable }
        let report: [String: Any] = [
            "sequence": patch.sequence, "imageBytes": patch.executable.count,
            (staged ? "verifyMicroseconds" : "stageMicroseconds"): elapsed / 1000,
            "peakProcessRssBytes": usage.ru_maxrss
        ]
        let result = try JSONSerialization.data(withJSONObject: report, options: .sortedKeys)
        print(String(decoding: result, as: UTF8.self))
    }
}
