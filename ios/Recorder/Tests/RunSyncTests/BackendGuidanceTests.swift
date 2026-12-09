import Foundation
import Testing
@testable import RunSync

private struct GuidanceResponseTransport: BackendTransport {
    let status: Int

    func send(_ request: URLRequest, upload: URL?, download: URL?, maximumResponseBytes: Int) async throws -> HTTPResult {
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/v1/runs/00000000-0000-4000-8000-000000000001/guidance")
        return HTTPResult(status: status, headers: [:], body: Data())
    }
}

@Test(arguments: [
    (429, "Too many coaching requests. Try again later."),
    (503, "Coaching is temporarily unavailable. Try again in a moment."),
])
func backendGuidanceReportsCoachingFailures(status: Int, message: String) async throws {
    let client = try BackendClient(origin: testEndpoint, transport: GuidanceResponseTransport(status: status))
    let session = BackendSession(accountID: testAccountID, token: "session", expiresAt: .greatestFiniteMagnitude)
    do {
        _ = try await client.guidance("00000000-0000-4000-8000-000000000001", session: session, context: .init())
        Issue.record("Expected guidance to fail with status \(status)")
    } catch {
        #expect((error as? LocalizedError)?.errorDescription == message)
    }
}
