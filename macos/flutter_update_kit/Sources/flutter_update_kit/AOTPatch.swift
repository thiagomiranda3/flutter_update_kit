// Signed code-only patch for one exact runner, engine and embedded App binary.
// No remote filenames, archive extraction or changes to the installed app.
import Compression
import CryptoKit
import Darwin
import Foundation

enum AOTError: Error {
    case invalidPatch, incompatible, corrupt, stale, unavailable, busy
    case insufficientSpace, capacityUnavailable
}

struct AOTPatch {
    static let limit = 128 * 1024 * 1024
    static let maxPrefix = 256
    let sequence: UInt64
    let executable: Data
    let receipt: Data

    static func hash(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    // Write the authenticated prefix and image separately, then publish the
    // complete receipt in one rename. Work files use the slot naming scheme
    // so a later launch can reclaim interrupted writes under the owner lock.
    func writeReceipt(to destination: URL, replace: Bool = false) throws {
        let pending = destination.deletingLastPathComponent()
            .appendingPathComponent("patch-work-\(UUID().uuidString).bin")
        let fd = open(pending.path, O_CREAT | O_WRONLY | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        var committed = false
        defer {
            if !committed { try? FileManager.default.removeItem(at: pending) }
        }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try output.write(contentsOf: receipt)
            try output.write(contentsOf: executable)
            try output.synchronize()
            try output.close()
        } catch {
            try? output.close()
            throw error
        }
        let flags = replace ? UInt32(0) : UInt32(RENAME_EXCL)
        guard renamex_np(pending.path, destination.path, flags) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        committed = true
    }

    private static func checkedSize(_ file: URL, limit: Int) throws -> Int {
        // Foundation can cache metadata on a URL between verifications.
        var current = file
        current.removeAllCachedResourceValues()
        let values = try current.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, size <= limit else { throw AOTError.corrupt }
        return size
    }

    static func read(_ file: URL, limit: Int = limit) throws -> Data {
        let size = try checkedSize(file, limit: limit)
        let data = try Data(contentsOf: file)
        guard data.count == size else { throw AOTError.corrupt }
        return data
    }

    // Installed binaries are identity inputs on a staged boot. Hash them
    // in bounded chunks instead of retaining an engine and a second App.
    private static func fingerprint(_ file: URL) throws -> (hash: Data, size: Int) {
        let size = try checkedSize(file, limit: limit)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var remaining = size
        var hasher = SHA256()
        while remaining > 0 {
            try autoreleasepool {
                guard let part = try handle.read(upToCount: min(remaining, 256 * 1024)),
                      !part.isEmpty else { throw AOTError.corrupt }
                hasher.update(data: part)
                remaining -= part.count
            }
        }
        guard try handle.read(upToCount: 1)?.isEmpty != false else { throw AOTError.corrupt }
        return (Data(hasher.finalize()), size)
    }

    // The offset table length depends only on the signed target length.
    // Decode each independently bounded 1 KiB block against the original.
    static func applyBlocks(_ bytes: inout Data, original: Data, size: Int) throws {
        guard size > 0, size <= limit else { throw AOTError.corrupt }
        let table = ((size + 1023) / 1024) * 4
        guard bytes.count == size + table else { throw AOTError.corrupt }
        try bytes.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
            try original.withUnsafeBytes { (old: UnsafeRawBufferPointer) in
                for i in stride(from: 0, to: size, by: 1024) {
                    let row = (i / 1024) * 4
                    var start = 0
                    for k in row..<(row + 4) { start = (start << 8) | Int(out[k]) }
                    if start == 0xffffffff { continue }
                    let count = min(size - i, 1024)
                    guard start + count <= old.count else { throw AOTError.corrupt }
                    for j in 0..<count { out[table + i + j] ^= old[start + j] }
                }
            }
        }
        bytes = bytes.dropFirst(table)
    }

    init(data: Data, staged: Bool, key: Curve25519.Signing.PublicKey, runner: URL,
         engine: URL, base: URL) throws {
        let extended = data.prefix(8) == Data("FUKAOT02".utf8)
        let header = extended ? 192 : 184
        let prefix = header + 64
        guard data.count > prefix, data.count <= prefix + Self.limit,
              extended || data.prefix(8) == Data("FUKAOT01".utf8),
              key.isValidSignature(data[header..<prefix], for: data.prefix(header)) else {
            throw AOTError.invalidPatch
        }
        let number = data[8..<16].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let size = data[16..<24].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard number > 0, size > 0, size <= Self.limit else { throw AOTError.invalidPatch }
        // v1 is same-offset XOR. v2 authenticates the codec and its parameter.
        let codec = extended ? data[184..<188].reduce(0) { ($0 << 8) | Int($1) } : 0
        let offset = extended ? data[188..<192].reduce(0) { ($0 << 8) | Int($1) } : Int(size)
        guard !extended || (codec == 1 && offset <= Int(size)) || ((codec == 2 || codec == 3) && offset == 0)
        else { throw AOTError.invalidPatch }
        guard try Self.fingerprint(runner).hash == data[24..<56],
              try Self.fingerprint(engine).hash == data[56..<88] else { throw AOTError.incompatible }
        let body = data.dropFirst(prefix)
        var result: Data
        if staged {
            let installed = try Self.fingerprint(base)
            guard installed.hash == data[88..<120] else { throw AOTError.incompatible }
            if codec == 1 && offset > installed.size { throw AOTError.invalidPatch }
            result = body
        } else {
            let original = try Self.read(base)
            guard Self.hash(original) == data[88..<120] else { throw AOTError.incompatible }
            if codec == 1 && offset > original.count { throw AOTError.invalidPatch }
            guard Self.hash(body) == data[152..<184] else { throw AOTError.corrupt }
            // A spare byte distinguishes an exact match from truncated output.
            let blockHeader = codec == 3 ? ((Int(size) + 1023) / 1024) * 4 : 0
            let capacity = Int(size) + blockHeader + 1
            result = Data(count: capacity)
            let count = result.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
                body.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
                    compression_decode_buffer(out.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                              input.bindMemory(to: UInt8.self).baseAddress!,
                                              input.count, nil, COMPRESSION_ZLIB)
                }
            }
            guard count == capacity - 1 else { throw AOTError.corrupt }
            result.count = count
            if codec == 3 {
                try Self.applyBlocks(&result, original: original, size: Int(size))
            } else if codec != 2 {
                result.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
                    original.withUnsafeBytes { (old: UnsafeRawBufferPointer) in
                        for i in 0..<min(offset, old.count) { out[i] ^= old[i] }
                        if codec == 1 {
                            let shift = out.count - old.count
                            for i in max(offset, offset + shift)..<out.count { out[i] ^= old[i - shift] }
                        }
                    }
                }
            }
        }
        guard result.count == size, Self.hash(result) == data[120..<152] else { throw AOTError.corrupt }
        sequence = number
        receipt = data.prefix(prefix)
        executable = result
    }
}
