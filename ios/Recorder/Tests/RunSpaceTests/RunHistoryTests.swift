import Foundation
import Testing
@testable import RunSpace

private func run(_ key: String, title: String? = nil) throws -> RunSpace.Run {
    var activity = try JSONDecoder().decode(ActivityRecord.self, from: Data("""
    {"$type": "space.for-my.activity", "sport": "run", "startedAt": "2026-12-01T08:00:00Z", "createdAt": "2026-12-01T09:00:00Z"}
    """.utf8))
    activity.title = title
    return .init(key: key, activity: activity)
}

private func page(_ keys: [String], cursor: String? = nil) throws -> RunSpace.Page {
    .init(runs: try keys.map { try run($0) }, keys: keys, cursor: cursor)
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
    history.append(.init(runs: [try run("a", title: "New")], keys: ["a"], cursor: nil))
    #expect(history.entries == [.init(run: try run("a", title: "New"), isOnlyOnPhone: false)])
}

@Test func aRecordTheAppCannotReadIsNotMissing() throws {
    var history = RunHistory(copies: [try run("a")])
    history.append(.init(runs: [], keys: ["a"], cursor: nil))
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
