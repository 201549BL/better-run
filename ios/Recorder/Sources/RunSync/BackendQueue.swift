import Foundation
import RecorderCore

public struct BackendOwner: Codable, Equatable, Sendable {
    public let origin: URL
    public let accountID: String

    public init(origin: URL, accountID: String) {
        self.origin = origin
        self.accountID = accountID
    }
}

public actor BackendQueue {
    public struct Item: Identifiable, Codable, Sendable {
        public let id: RunID
        public fileprivate(set) var generation: UUID
        public let owner: BackendOwner
        public let startedAt: Date
        fileprivate var revision: Int?
        fileprivate var sha256: String?
        fileprivate var declarationSHA256: String?
        fileprivate var receipt: BackendReceipt?
        fileprivate var deletionRequested: Bool?

        public var awaitingUpload: Bool { revision != nil && receipt == nil && !isDeleting }
        public var isConfirmed: Bool { receipt != nil }
        public var isDeleting: Bool { deletionRequested == true }
    }

    let root: URL
    private let recorder: Recorder

    public init(directory: URL, recorder: Recorder) throws {
        try protectedDirectory(directory)
        root = directory
        self.recorder = recorder
    }

    public func associate(_ run: RunRecord, owner: BackendOwner) throws {
        let directory = itemDirectory(run.id)
        if let item = try load(run.id) {
            guard item.generation == run.generation, item.owner == owner else { throw BackendIssue.conflict }
            return
        }
        let created = Item(id: run.id, generation: run.generation, owner: owner, startedAt: run.startedAt)
        try protectedDirectory(directory)
        try write(created)
        try synchronizeDirectory(root)
    }

    public func items() throws -> [Item] {
        try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .compactMap { url in
                guard let uuid = UUID(uuidString: url.lastPathComponent) else { return nil }
                return try load(RunID(uuid))
            }
            .sorted { $0.startedAt > $1.startedAt }
    }

    public func seal(_ id: RunID) async throws {
        guard let item = try load(id), item.revision == nil, !item.isDeleting else { return }
        let inspection = try await recorder.inspect(id)
        guard inspection.run.state == .saved else { return }
        let result = try await Task.detached(priority: .utility) {
            let detail = try BackendRunDetail(inspection: inspection, metrics: RunMetricsCalculator.calculate(inspection))
            let raw = try inspection.json()
            guard raw.count > 0, raw.count <= maximumRawBytes else { throw BackendIssue.sizeLimit }
            let declaration = BackendDeclaration(
                recordingFormat: inspection.run.formatVersion,
                recordingBytes: raw.count,
                recordingSha256: digest(raw),
                detail: detail
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return (raw, try encoder.encode(declaration), declaration.recordingSha256)
        }.value
        // Sealing can race a foreground retry or the post-finish task.
        guard var current = try load(id), current.generation == item.generation,
              current.owner == item.owner, current.revision == nil, !current.isDeleting else { return }
        try replace(result.0, at: itemDirectory(id).appendingPathComponent("recording.json"))
        try replace(result.1, at: itemDirectory(id).appendingPathComponent("declaration.json"))
        // Native recovery can change the generation without changing the run ID.
        current.generation = inspection.run.generation
        current.revision = inspection.run.revision
        current.sha256 = result.2
        current.declarationSHA256 = digest(result.1)
        try write(current)
    }

    @discardableResult public func upload(_ id: RunID, with client: BackendClient, session: BackendSession) async throws -> Bool {
        guard let item = try load(id), item.owner == BackendOwner(origin: client.origin, accountID: session.accountID),
              let sha256 = item.sha256, item.awaitingUpload else { return false }
        let directory = itemDirectory(id)
        let declaration = try Data(contentsOf: directory.appendingPathComponent("declaration.json"))
        guard declaration.count <= 128 * 1024, digest(declaration) == item.declarationSHA256 else { throw BackendIssue.integrity }
        let raw = directory.appendingPathComponent("recording.json")
        let receipt = try await client.save(id, declaration: declaration, rawFile: raw, session: session)
        guard receipt.status == "saved", receipt.runId == id.value.uuidString.lowercased(),
              receipt.recordingSha256 == sha256, receipt.savedAt > 0 else { throw BackendIssue.integrity }
        guard var current = try load(id), current.owner == item.owner, current.sha256 == sha256, !current.isDeleting else { return false }
        current.receipt = receipt
        // Commit the receipt before source reclamation. A relaunch can resume cleanup.
        try write(current)
        return true
    }

    public func markDeleted(_ owner: BackendOwner) throws {
        try replace(Data([1]), at: deletionMarker(owner))
    }

    public func reclaimDeleted(_ id: RunID) async throws -> Bool {
        guard let item = try load(id), item.isDeleting else { return false }
        let snapshot = await recorder.snapshot()
        if snapshot.run?.id == id, snapshot.run?.state.unfinished == true { return false }
        if let saved = try await recorder.savedRuns().first(where: { $0.id == id }) {
            guard try await recorder.retireSaved(id, generation: saved.generation, revision: saved.revision) else { return false }
        }
        if try load(id)?.isDeleting == true {
            try FileManager.default.removeItem(at: itemDirectory(id))
            try synchronizeDirectory(root)
        }
        return true
    }

    public func reclaim(_ id: RunID) async throws -> Bool {
        guard let item = try load(id), item.receipt != nil, let revision = item.revision else { return false }
        guard try await recorder.retireSaved(id, generation: item.generation, revision: revision) else { return false }
        let directory = itemDirectory(id)
        if let current = try load(id), current.receipt != nil, current.sha256 == item.sha256 {
            try FileManager.default.removeItem(at: directory)
            try synchronizeDirectory(root)
        }
        return true
    }

    public func removeDiscarded(_ id: RunID) throws {
        guard let item = try load(id), item.revision == nil else { return }
        try FileManager.default.removeItem(at: itemDirectory(id))
        try synchronizeDirectory(root)
    }

    private func itemDirectory(_ id: RunID) -> URL {
        root.appendingPathComponent(id.value.uuidString.lowercased(), isDirectory: true)
    }

    private func load(_ id: RunID) throws -> Item? {
        let url = itemDirectory(id).appendingPathComponent("item.json")
        do {
            var item = try JSONDecoder().decode(Item.self, from: Data(contentsOf: url))
            guard item.id == id else { throw BackendIssue.integrity }
            item.deletionRequested = FileManager.default.fileExists(atPath: deletionMarker(item.owner).path)
            return item
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    private func deletionMarker(_ owner: BackendOwner) -> URL {
        let identity = Data((owner.origin.absoluteString + "\n" + owner.accountID).utf8)
        return root.appendingPathComponent("deleted-" + digest(identity))
    }

    private func write(_ item: Item) throws {
        try replace(JSONEncoder().encode(item), at: itemDirectory(item.id).appendingPathComponent("item.json"))
    }

    private func replace(_ bytes: Data, at file: URL) throws {
        let parent = file.deletingLastPathComponent()
        let temporary = parent.appendingPathComponent(".write-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try durableWrite(bytes, to: temporary)
        if FileManager.default.fileExists(atPath: file.path) {
            _ = try FileManager.default.replaceItemAt(file, withItemAt: temporary, options: [.usingNewMetadataOnly])
        } else {
            try FileManager.default.moveItem(at: temporary, to: file)
        }
        try synchronizeDirectory(parent)
    }
}
