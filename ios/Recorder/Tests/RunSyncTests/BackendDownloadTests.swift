import Foundation
import Network
import Testing
@testable import RunSync

private let downloadFixtures = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().appendingPathComponent("Fixtures")

private let downloadSession = BackendSession(
    accountID: "00000000-0000-4000-8000-000000000004", token: "download-test-session", expiresAt: .greatestFiniteMagnitude
)

private struct DownloadFixture: Decodable {
    let file: String
    let runID: String
    let revision: Int
    let formatVersion: Int
    let sha256: String
    let summary: BackendSummary
}

private func loopbackRecording(_ bytes: Data, id: String, checksum: String) async throws -> (NWListener, URL) {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let listener = try NWListener(using: parameters)
    let queue = DispatchQueue.global(qos: .utility)
    let (states, ready) = AsyncThrowingStream<Void, any Error>.makeStream()
    let response = Data(
        "HTTP/1.1 200 OK\r\nContent-Length: \(bytes.count)\r\nX-Recording-SHA256: \(checksum)\r\nConnection: close\r\n\r\n".utf8
    ) + bytes

    listener.stateUpdateHandler = { state in
        switch state {
        case .ready:
            ready.yield(())
            ready.finish()
        case .failed(let error):
            ready.finish(throwing: error)
        default:
            break
        }
    }
    listener.newConnectionHandler = { connection in
        connection.start(queue: queue)
        serveRecording(connection, id: id, response: response)
    }
    listener.start(queue: queue)
    do {
        var iterator = states.makeAsyncIterator()
        try await iterator.next()
        let port = try #require(listener.port)
        let origin = try #require(URL(string: "http://127.0.0.1:\(port.rawValue)"))
        return (listener, origin)
    } catch {
        listener.cancel()
        throw error
    }
}

private func serveRecording(_ connection: NWConnection, id: String, response: Data, received: Data = Data()) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { chunk, _, complete, error in
        let request = received + (chunk ?? Data())
        guard error == nil, request.count <= 4096 else {
            connection.cancel()
            return
        }
        guard request.range(of: Data("\r\n\r\n".utf8)) != nil else {
            if complete { connection.cancel() }
            else { serveRecording(connection, id: id, response: response, received: request) }
            return
        }
        let headers = String(decoding: request, as: UTF8.self).lowercased()
        let matches = headers.hasPrefix("get /v1/runs/\(id)/recording http/1.1\r\n")
            && headers.contains("\r\nauthorization: bearer \(downloadSession.token)\r\n")
        let body = matches ? response : Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        connection.send(content: body, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}

@Test(arguments: ["legacy-healthkit.json", "bluetooth-r10.json"])
func backendDownloadPreservesRecordingBytesAndCalculatesMetrics(file: String) async throws {
    let fixtures = try JSONDecoder().decode(
        [DownloadFixture].self, from: Data(contentsOf: downloadFixtures.appendingPathComponent("index.json"))
    )
    let fixture = try #require(fixtures.first { $0.file == file })
    let bytes = try Data(contentsOf: downloadFixtures.appendingPathComponent(fixture.file))
    let (listener, origin) = try await loopbackRecording(bytes, id: fixture.runID, checksum: fixture.sha256)
    defer { listener.cancel() }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let client = try BackendClient(origin: origin, allowLoopbackHTTP: true)
    let copy = try await client.download(fixture.runID, session: downloadSession, into: directory)

    #expect(try Data(contentsOf: copy.fileURL) == bytes)
    #expect(copy.inspection.run.id.value.uuidString.lowercased() == fixture.runID)
    #expect(copy.inspection.run.formatVersion == fixture.formatVersion)
    #expect(copy.metrics.source.revision == fixture.revision)
    #expect(BackendSummary(copy.metrics.summary) == fixture.summary)
}

@Test func backendDownloadRejectsDifferentRecordingEvenWithMatchingChecksum() async throws {
    let bytes = try Data(contentsOf: downloadFixtures.appendingPathComponent("legacy-healthkit.json"))
    let requestedID = "00000000-0000-4000-8000-000000000003"
    let (listener, origin) = try await loopbackRecording(bytes, id: requestedID, checksum: digest(bytes))
    defer { listener.cancel() }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let client = try BackendClient(origin: origin, allowLoopbackHTTP: true)

    await #expect(throws: BackendIssue.integrity) {
        try await client.download(requestedID, session: downloadSession, into: directory)
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
}
