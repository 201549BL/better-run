/// The runs an account lists, merged with this phone's copies of them. Shows each workout once,
/// whichever apps saved it and wherever.
///
/// Until the account answers, it holds only the copies. Take the copies before asking for the first
/// page: a run uploaded in between would otherwise look like one the account has lost.
public struct RunHistory: Sendable {
    public struct Entry: Equatable, Sendable {
        public let run: RunSpace.Run
        /// The account was asked and has no record of this workout. It lost the run, or another device deleted it.
        public let isOnlyOnPhone: Bool
    }

    /// Newest first.
    public private(set) var entries: [Entry] = []
    public private(set) var cursor: RunSpace.Cursor?
    /// Whether the account has answered.
    public private(set) var isLoaded = false
    /// The ring was read, but some of the runner's public records couldn't be.
    public private(set) var missesPublicRuns = false
    private var copies: [RunSpace.Run]
    private var saved: [RunSpace.Run] = []
    private var ringKeys: Set<String> = []
    private var lastRingKey: String?

    public init(copies: [RunSpace.Run] = []) {
        self.copies = copies
        merge()
    }

    public mutating func append(_ page: RunSpace.Page) {
        isLoaded = true
        cursor = page.cursor
        missesPublicRuns = missesPublicRuns || page.missesPublicRuns
        // A run saved between two pages can move another one onto both.
        saved.removeAll { old in page.runs.contains { $0.key == old.key && $0.isPublic == old.isPublic } }
        saved += page.runs
        ringKeys.formUnion(page.ringKeys)
        lastRingKey = page.ringKeys.last ?? lastRingKey
        merge()
    }

    /// Removes a run deleted from the ring. A public record of the same workout stays.
    public mutating func remove(_ key: String) {
        copies.removeAll { $0.key == key }
        saved.removeAll { $0.key == key && !$0.isPublic }
        ringKeys.remove(key)
        merge()
    }

    private mutating func merge() {
        let readable = Set(saved.filter { !$0.isPublic }.map(\.key))
        let local = copies.filter { !readable.contains($0.key) && isReached($0.key) }
        let missing = Set(local.map(\.key)).subtracting(ringKeys)
        entries = RunSpace.merged(saved + local).map { run in
            Entry(run: run, isOnlyOnPhone: isLoaded && ([run] + run.copies).allSatisfy { !$0.isPublic && missing.contains($0.key) })
        }
    }

    /// The ring's pages run from the newest key to the oldest, so a copy older than the last one may be on a later page.
    private func isReached(_ key: String) -> Bool {
        guard isLoaded, cursor?.ring != nil else { return true }
        return lastRingKey.map { key > $0 } ?? false
    }
}
