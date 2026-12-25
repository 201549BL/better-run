import Foundation
import Testing
@testable import Atproto

@Test func signInBindsTheAccountAndSurvivesARelaunch() async throws {
    let host = FakeHost(), store = MemoryStore()
    let session = try await signedIn(host, store: store)
    #expect(try await session.account() == FakeHost.did)
    #expect(await host.pushed["code_challenge_method"] == "S256")
    let relaunched = makeSession(host, store: store)
    #expect(try await relaunched.account() == FakeHost.did)
}

@Test func signInRefusesAForgedCallback() async throws {
    let host = FakeHost()
    let session = makeSession(host)
    let forged: [@Sendable (URL) async -> URL] = [
        { await host.approve($0, state: "someone-elses") },
        { await host.approve($0, issuer: "https://evil.test") },
        { _ in await host.approve(URL(string: "https://evil.test/oauth/callback")!) },
    ]
    for reply in forged {
        await #expect(throws: AtprotoError.denied) { try await session.signIn(handle: "runner.host.test") { _, callback in await reply(callback) } }
    }
    #expect(try await session.account() == nil)
}

@Test func signInRefusesAnotherAccountsTokensAndUnclaimedHandles() async throws {
    let host = FakeHost()
    await host.configure { $0.subject = "did:plc:zzzzzzzzzzzzzzzzzzzzzzzz" }
    await #expect(throws: AtprotoError.denied) { _ = try await signedIn(host) }
    await host.configure { $0.subject = FakeHost.did; $0.claimedHandle = "someone.host.test" }
    await #expect(throws: AtprotoError.unknownHandle) { _ = try await signedIn(host) }
}

/// A handle can be in DNS or on its own site. Only when both have answered do we know that it doesn't exist.
@Test(arguments: [
    (404, 404, AtprotoError.unknownHandle), (503, 503, .unavailable), (503, 404, .unconfirmedHandle), (404, 503, .unconfirmedHandle),
])
func aHandleIsOnlyUnknownWhenBothPlacesAnswered(dns: Int, site: Int, expected: AtprotoError) async throws {
    let host = FakeHost()
    await host.configure { $0.dnsStatus = dns; $0.siteStatus = site }
    await #expect(throws: expected) { _ = try await signedIn(host) }
}

@Test func anAccountWithoutAUsableServerIsNotAMistypedHandle() async throws {
    let host = FakeHost()
    await host.configure { $0.hostsAccounts = false }
    await #expect(throws: AtprotoError.unusableHost) { _ = try await signedIn(host) }
}

@Test func simultaneousCallsShareOneRefresh() async throws {
    let host = FakeHost()
    let session = try await signedIn(host)
    await host.expireAccessToken()
    await withTaskGroup(of: Void.self) { group in
        for _ in 0..<8 {
            // The ring doesn't exist, so a call that gets through is told so.
            group.addTask { await #expect(throws: AtprotoError.rejected(status: 400, name: "SpaceNotFound")) {
                try await session.call("com.atproto.space.getSpace", as: FakeHost.did, query: ["space": "none"])
            } }
        }
    }
    #expect(await host.refreshes == 1)
}

@Test func cancellingACallKeepsTheRefreshedSession() async throws {
    let host = FakeHost(), store = MemoryStore()
    let session = try await signedIn(host, store: store)
    let before = store.read()
    let call = Task { try await session.refresh() }
    while await host.refreshes == 0 { await Task.yield() }
    call.cancel()
    _ = await call.result
    while store.read() == before { await Task.yield() }
    try await session.refresh()
    #expect(await host.refreshes == 2)
}

@Test func onlyARefusedGrantEndsTheSession() async throws {
    let host = FakeHost()
    let session = try await signedIn(host)
    // Our own server failing must never sign the runner out.
    for status in [400, 429, 503] {
        await host.configure { $0.assertionStatus = status }
        await #expect(throws: AtprotoError.signInServerUnavailable) { try await session.refresh() }
    }
    await host.configure { $0.assertionStatus = 200; $0.tokenError = "invalid_client" }
    await #expect(throws: AtprotoError.unavailable) { try await session.refresh() }
    #expect(try await session.account() == FakeHost.did)

    await host.configure { $0.tokenError = "invalid_grant" }
    await #expect(throws: AtprotoError.signedOut) { try await session.refresh() }
    #expect(try await session.account() == nil)
}

/// The runner still has a session, so the app must not say they are signed out.
@Test func aHostThatRefusesANewTokenDoesNotEndTheSession() async throws {
    let host = FakeHost()
    let session = try await signedIn(host)
    await host.configure { $0.refusals = ["com.atproto.space.getSpace": 401] }
    await #expect(throws: AtprotoError.rejected(status: 401, name: "Refused")) { try await session.call("com.atproto.space.getSpace", as: FakeHost.did) }
    #expect(await host.refreshes == 1)
    #expect(try await session.account() == FakeHost.did)
}

/// The runner can switch accounts while something still works on the one before.
@Test func workForAnotherAccountIsNotDoneAsThisOne() async throws {
    let host = FakeHost(), session = try await signedIn(host)
    let before = await host.calls
    await #expect(throws: AtprotoError.signedOut) { try await session.call("com.atproto.space.getSpace", as: "did:plc:bbbbbbbbbbbbbbbbbbbbbbbb") }
    #expect(await host.calls == before)
}

@Test func signingOutForgetsTheSession() async throws {
    let store = MemoryStore()
    let session = try await signedIn(FakeHost(), store: store)
    try await session.signOut()
    #expect(store.read() == nil)
    await #expect(throws: AtprotoError.signedOut) { try await session.call("com.atproto.space.listSpaces", as: FakeHost.did) }
}

@Test(arguments: ["http://pds.host.test", "https://127.0.0.1", "https://localhost", "https://user@pds.host.test", "https://pds.host.test/path"])
func privateAndInsecureHostsAreRefused(_ address: String) {
    #expect(AtprotoIdentity.publicOrigin(address) == nil)
}
