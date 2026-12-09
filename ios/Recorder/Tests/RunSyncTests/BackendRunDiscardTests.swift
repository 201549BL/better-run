import Foundation
import Testing
@testable import RunSync

private struct RunDiscardResponseTransport: BackendTransport {
    let status: Int

    func send(_ request: URLRequest, upload: URL?, download: URL?, maximumResponseBytes: Int) async throws -> HTTPResult {
        #expect(request.httpMethod == "DELETE")
        #expect(request.url?.path == "/v1/runs/af000000-0000-4000-8000-000000000001")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-session")
        #expect(request.httpBody == nil)
        return HTTPResult(status: status, headers: [:], body: Data())
    }
}

@Test(arguments: [
    (202, Optional<BackendIssue>.none),
    (200, .integrity),
    (401, .authentication),
    (404, .integrity),
    (503, .network),
])
func backendDiscardRunRequiresAcknowledgement(status: Int, expectedIssue: BackendIssue?) async throws {
    let client = try BackendClient(origin: testEndpoint, transport: RunDiscardResponseTransport(status: status))
    let session = BackendSession(accountID: testAccountID, token: "fixture-session", expiresAt: .greatestFiniteMagnitude)
    do {
        try await client.discardRun("AF000000-0000-4000-8000-000000000001", session: session)
        #expect(expectedIssue == nil)
    } catch {
        #expect(expectedIssue != nil)
        #expect(BackendClient.issue(for: error) == expectedIssue)
    }
}
