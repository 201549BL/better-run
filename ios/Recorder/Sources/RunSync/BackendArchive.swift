import Foundation
import RecorderCore

public struct BackendArchive: Sendable {
    public let runID: RunID
    public let recordingSHA256: String
    public let recordingBytes: Int

    private let file: URL
    private let declaration: Data

    /// Prepare an existing Saved run as-is. The file is never re-encoded.
    public init(file: URL) throws {
        let observed = try fileDigest(file, limit: maximumRawBytes)
        let raw = try Data(contentsOf: file, options: .mappedIfSafe)
        guard raw.count == observed.count, digest(raw) == observed.sha256 else { throw BackendIssue.integrity }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let inspection = try decoder.decode(RecordingInspection.self, from: raw)
        let metrics = RunMetricsCalculator.calculate(inspection)
        let detail = try BackendRunDetail(inspection: inspection, metrics: metrics)
        let body = BackendDeclaration(recordingFormat: inspection.run.formatVersion, recordingBytes: observed.count,
                                      recordingSha256: observed.sha256, detail: detail)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        declaration = try encoder.encode(body)

        self.file = file
        runID = inspection.run.id
        recordingSHA256 = observed.sha256
        recordingBytes = observed.count
    }

    public func upload(to client: BackendClient, session: BackendSession, expectedSHA256: String) async throws {
        guard expectedSHA256 == recordingSHA256 else { throw BackendIssue.integrity }
        try await client.verifyAccount(session)
        let receipt = try await client.save(runID, declaration: declaration, rawFile: file, session: session)
        guard receipt.runId == runID.value.uuidString.lowercased(),
              receipt.recordingSha256 == recordingSHA256,
              receipt.savedAt > 0, receipt.status == "saved" else { throw BackendIssue.integrity }
    }
}
