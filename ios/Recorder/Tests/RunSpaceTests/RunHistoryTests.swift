import Foundation
import Testing
@testable import RunSpace

private func run(_ key: String, title: String? = nil, metres: String? = nil, isPublic: Bool = false) throws -> RunSpace.Run {
    var activity = try JSONDecoder().decode(ActivityRecord.self, from: Data("""
    {"$type": "space.for-my.activity", "sport": "run", "startedAt": "2026-12-01T08:00:00Z", "createdAt": "2026-12-01T09:00:00Z"}
    """.utf8))
    activity.title = title
    activity.distance = metres
    return .init(key: key, activity: activity, isPublic: isPublic)
}

private func page(_ keys: [String], cursor: String? = nil) throws -> RunSpace.Page {
    .init(runs: try keys.map { try run($0) }, ringKeys: keys, cursor: cursor.map { .init(ring: $0, shared: nil) }, missesPublicRuns: false)
}

private extension RunHistory {
    var keys: [String] { entries.map(\.run.key) }
    var onlyOnPhone: [String] { entries.filter(\.isOnlyOnPhone).map(\.run.key) }
}

@Test func copiesShowUnmarkedUntilTheAccountAnswers() throws {
    var history = RunHistory(copies: [try run("c"), try run("a")])
    #expect(history.keys == ["c", "a"])
    #expect(history.onlyOnPhone.isEmpty)
    #expect(!history.isLoaded)

    history.append(try page(["d", "c"]))
    #expect(history.keys == ["d", "c", "a"])
    #expect(history.onlyOnPhone == ["a"])
}

@Test func anEmptyAccountDoesNotHideTheCopies() throws {
    var history = RunHistory(copies: [try run("b"), try run("a")])
    history.append(try page([]))
    #expect(history.onlyOnPhone == ["b", "a"])
}

@Test func aCopyWaitsForThePageItCouldBeOn() throws {
    var history = RunHistory(copies: [try run("e"), try run("b"), try run("a")])
    history.append(try page(["f", "d"], cursor: "more"))
    #expect(history.keys == ["f", "e", "d"])
    #expect(history.onlyOnPhone == ["e"])

    history.append(try page(["c", "b"]))
    #expect(history.keys == ["f", "e", "d", "c", "b", "a"])
    #expect(history.onlyOnPhone == ["e", "a"])
}

@Test func theAccountsVersionWins() throws {
    var history = RunHistory(copies: [try run("a", title: "Old")])
    history.append(.init(runs: [try run("a", title: "New")], ringKeys: ["a"], cursor: nil, missesPublicRuns: false))
    #expect(history.entries == [.init(run: try run("a", title: "New"), isOnlyOnPhone: false)])
}

@Test func aRecordTheAppCannotReadIsNotMissing() throws {
    var history = RunHistory(copies: [try run("a")])
    history.append(.init(runs: [], ringKeys: ["a"], cursor: nil, missesPublicRuns: false))
    #expect(history.keys == ["a"])
    #expect(history.onlyOnPhone.isEmpty)
}

@Test func aRemovedRunStaysGone() throws {
    var history = RunHistory(copies: [try run("b"), try run("a")])
    history.append(try page(["b"], cursor: "more"))
    history.remove("b")
    history.remove("a")
    history.append(try page([]))
    #expect(history.entries.isEmpty)
}

@Test func aCopyWithAPublicRecordIsNotOnlyOnThePhone() throws {
    var history = RunHistory(copies: [try run("a", metres: "5000")])
    history.append(.init(runs: [try run("b", metres: "5010", isPublic: true)], ringKeys: [], cursor: nil, missesPublicRuns: false))
    #expect(history.keys == ["a"])
    #expect(history.onlyOnPhone.isEmpty)
    // Deleting this phone's copy leaves the public record, which the app never changes.
    history.remove("a")
    #expect(history.entries.map(\.run.isPublic) == [true])
}

@Test func aCopyWaitsOnlyForTheRingsPages() throws {
    var history = RunHistory(copies: [try run("a")])
    history.append(.init(runs: [try run("b")], ringKeys: ["b"], cursor: .init(ring: nil, shared: "more"), missesPublicRuns: true))
    #expect(history.onlyOnPhone == ["a"])
    #expect(history.missesPublicRuns)
}
