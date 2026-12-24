/// The runs an account lists, merged with this phone's copies of them.
///
/// Until the account answers, it holds only the copies. Take the copies before asking for the first
/// page: a run uploaded in between would otherwise look like one the account has lost.
public struct RunHistory: Sendable {
    public struct Entry: Equatable, Sendable {
        public let run: RunSpace.Run
        /// The account was asked and doesn't have this run. It lost the run, or another device deleted it.
        public let isOnlyOnPhone: Bool
    }

    /// Newest first.
    public private(set) var entries: [Entry] = []
    public private(set) var cursor: String?
    /// Whether the account has answered.
    public private(set) var isLoaded = false
    private var copies: [RunSpace.Run]
    private var saved: [String: RunSpace.Run] = [:]
    private var savedKeys: Set<String> = []
    private var lastKey: String?

    public init(copies: [RunSpace.Run] = []) {
        self.copies = copies
        merge()
    }

    public mutating func append(_ page: RunSpace.Page) {
        isLoaded = true
        cursor = page.cursor
        for run in page.runs { saved[run.key] = run }
        savedKeys.formUnion(page.keys)
        lastKey = page.keys.last ?? lastKey
        merge()
    }

    public mutating func remove(_ key: String) {
        copies.removeAll { $0.key == key }
        saved[key] = nil
        savedKeys.remove(key)
        merge()
    }

    private mutating func merge() {
        let local = copies.filter { saved[$0.key] == nil && isReached($0.key) }
            .map { Entry(run: $0, isOnlyOnPhone: isLoaded && !savedKeys.contains($0.key)) }
        entries = (saved.values.map { Entry(run: $0, isOnlyOnPhone: false) } + local).sorted { $0.run.key > $1.run.key }
    }

    /// Pages run from the newest key to the oldest, so a copy older than the last one may be on a later page.
    private func isReached(_ key: String) -> Bool {
        guard isLoaded, cursor != nil else { return true }
        return lastKey.map { key > $0 } ?? false
    }
}
