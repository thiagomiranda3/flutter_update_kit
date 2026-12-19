// Signed code-only patch for one exact runner, engine and embedded App binary.
// No remote filenames, archive extraction or changes to the installed app.
import Compression
import CryptoKit
import Foundation

enum AOTError: Error {
    case invalidPatch, incompatible, corrupt, stale, unavailable, busy
}

struct AOTPatch {
    static let limit = 128 * 1024 * 1024
    static let prefix = 248
    let sequence: UInt64
    let executable: Data
    let receipt: Data

    static func hash(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    static func read(_ file: URL, limit: Int = limit) throws -> Data {
        // Foundation can cache metadata on a URL between verifications.
        var current = file
        current.removeAllCachedResourceValues()
        let values = try current.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, size <= limit else { throw AOTError.corrupt }
        let data = try Data(contentsOf: file)
        guard data.count == size else { throw AOTError.corrupt }
        return data
    }

    init(data: Data, staged: Bool, key: Curve25519.Signing.PublicKey, runner: URL,
         engine: URL, base: URL) throws {
        guard data.count > Self.prefix, data.count <= Self.prefix + Self.limit,
              data.prefix(8) == Data("FUKAOT01".utf8),
              key.isValidSignature(data[184..<248], for: data.prefix(184)) else {
            throw AOTError.invalidPatch
        }
        let number = data[8..<16].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let size = data[16..<24].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard number > 0, size > 0, size <= Self.limit else { throw AOTError.invalidPatch }
        let original = try Self.read(base)
        guard try Self.hash(Self.read(runner)) == data[24..<56],
              try Self.hash(Self.read(engine)) == data[56..<88],
              Self.hash(original) == data[88..<120] else { throw AOTError.incompatible }
        let body = data.subdata(in: Self.prefix..<data.count)
        var result: Data
        if staged {
            result = body
        } else {
            guard Self.hash(body) == data[152..<184] else { throw AOTError.corrupt }
            // A spare byte distinguishes an exact match from truncated output.
            let capacity = Int(size) + 1
            result = Data(count: capacity)
            let count = result.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
                body.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
                    compression_decode_buffer(out.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                              input.bindMemory(to: UInt8.self).baseAddress!,
                                              input.count, nil, COMPRESSION_ZLIB)
                }
            }
            guard count == size else { throw AOTError.corrupt }
            result.count = count
            result.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
                original.withUnsafeBytes { (old: UnsafeRawBufferPointer) in
                    for i in 0..<min(out.count, old.count) { out[i] ^= old[i] }
                }
            }
        }
        guard result.count == size, Self.hash(result) == data[120..<152] else { throw AOTError.corrupt }
        sequence = number
        receipt = data.prefix(Self.prefix)
        executable = result
    }
}
