import CryptoKit
import Foundation
import RecorderCore

/// Everything an upload sends, fixed before the first attempt so that every retry is identical.
public struct PreparedRun: Codable, Sendable {
    public let key: String
    public let activity: ActivityRecord
    public let recordingFormat: Int
    public let recordingBytes: Int
    public let recordingSHA256: String
    let fileCID: String

    /// Writes the compressed recording to `file`. The location isn't kept, because iOS can move
    /// the app's folder between launches.
    public init(inspection: RecordingInspection, key: String, clientID: String, device: ActivityRecord.Device,
                file: URL, now: Date = .now) throws {
        let recording = try inspection.json()
        let sha256 = Self.hex(SHA256.hash(data: recording))
        activity = try ActivityRecord(inspection: inspection, metrics: RunMetricsCalculator.calculate(inspection),
                                      recordingSHA256: sha256, clientID: clientID, device: device, now: now)
        let compressed = try Gzip.compress(recording)
        try compressed.write(to: file, options: .atomic)
        self.key = key
        recordingFormat = inspection.run.formatVersion
        recordingBytes = recording.count
        recordingSHA256 = sha256
        fileCID = Self.cid(compressed)
    }

    /// Whether `file` is still the recording this run was prepared with.
    func matches(_ file: URL) -> Bool { (try? Data(contentsOf: file)).map(Self.cid) == fileCID }

    static func hex(_ digest: SHA256Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    /// The content ID a PDS gives a file: CIDv1, raw bytes, SHA-256, in base32.
    static func cid(_ file: Data) -> String {
        let bytes: [UInt8] = [0x01, 0x55, 0x12, 0x20] + SHA256.hash(data: file)
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")
        var text = "b", buffer = 0, bits = 0
        for byte in bytes {
            buffer = (buffer << 8 | Int(byte)) & 0xfff
            bits += 8
            while bits >= 5 { bits -= 5; text.append(alphabet[buffer >> bits & 31]) }
        }
        if bits > 0 { text.append(alphabet[buffer << (5 - bits) & 31]) }
        return text
    }
}
