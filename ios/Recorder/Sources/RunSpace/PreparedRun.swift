import CryptoKit
import Foundation
import RecorderCore

/// Everything an upload sends, fixed before the first attempt so that every retry is identical.
public struct PreparedRun: Codable, Sendable {
    public let key: String
    public internal(set) var activity: ActivityRecord
    public let fileSHA256: String
    /// Set if this phone still needs its recording after the upload, because the file couldn't hold all of it.
    let keepsRecording: Bool
    /// The recording an earlier build may already have saved under this key.
    let replacedSHA256: String?
    let fileCID: String

    /// Writes the run's FIT file to `file`. The location isn't kept, because iOS can move
    /// the app's folder between launches.
    public init(inspection: RecordingInspection, key: String, clientID: String, device: ActivityRecord.Device,
                file: URL, replacing: String? = nil, now: Date = .now) throws {
        guard inspection.run.state == .saved, inspection.run.endedAt != nil else { throw RunSpaceError.unfinished }
        var document = try RunDocument(inspection, now: now)
        document.activity.device = device
        document.activity.createdWith = .init(clientId: clientID)
        // What was written has to read back as a run before it can replace the recording.
        _ = try RunFile(document.file)
        try RunQueue.onDisk { try document.file.write(to: file, options: .atomic) }
        self.key = key
        activity = document.activity
        fileSHA256 = Self.hex(SHA256.hash(data: document.file))
        keepsRecording = !document.isComplete
        replacedSHA256 = replacing
        fileCID = Self.cid(document.file)
    }

    /// Whether `file` is still the one this run was prepared with.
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
