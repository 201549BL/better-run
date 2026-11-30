import Foundation
import CryptoKit

let maximumRawBytes = 64 * 1024 * 1024

func digest(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }

func fileDigest(_ url: URL, limit: Int) throws -> (sha256: String, count: Int) {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var hasher = SHA256()
    var count = 0
    while let chunk = try file.read(upToCount: 64 * 1024), !chunk.isEmpty {
        count += chunk.count
        guard count <= limit else { throw BackendIssue.sizeLimit }
        hasher.update(data: chunk)
    }
    return (hasher.finalize().map { String(format: "%02x", $0) }.joined(), count)
}
