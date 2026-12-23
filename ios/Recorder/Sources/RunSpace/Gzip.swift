import Foundation
import zlib

/// Recordings are about 4 MB an hour as JSON, and a PDS accepts 5 MB files by default.
enum Gzip {
    static func compress(_ data: Data) throws -> Data {
        let deflated = try (data as NSData).compressed(using: .zlib) as Data
        // No file name or time, so the same recording always gives the same file.
        return Data([0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff]) + deflated + littleEndian(checksum(data)) + littleEndian(UInt32(truncatingIfNeeded: data.count))
    }

    static func decompress(_ data: Data) throws -> Data {
        guard data.count >= 18, data.prefix(4).elementsEqual([0x1f, 0x8b, 8, 0]) else { throw RunSpaceError.damaged }
        guard let plain = try? (data.dropFirst(10).dropLast(8) as NSData).decompressed(using: .zlib) as Data,
              data.suffix(8).prefix(4).elementsEqual(littleEndian(checksum(plain))) else { throw RunSpaceError.damaged }
        return plain
    }

    private static func checksum(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { UInt32(crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt($0.count))) }
    }

    private static func littleEndian(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
}
