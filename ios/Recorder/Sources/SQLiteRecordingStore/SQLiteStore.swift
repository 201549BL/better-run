import Foundation
import CSQLite
import RecorderCore

public final class SQLiteStore: RecordingStore {
    private var database: OpaquePointer?
    // Dates in the database are seconds since 2001, unlike the ones in an exported recording.
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    public let url: URL

    public init(url: URL) throws(StoreError) {
        self.url = url
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            #if os(iOS)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.deletingLastPathComponent().path)
            #endif
        } catch { throw Self.fileError(error) }
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { throw failure() }
        sqlite3_busy_timeout(database, 1500)
        try execute("PRAGMA journal_mode=WAL")
        try execute("PRAGMA synchronous=FULL")
        try execute("PRAGMA foreign_keys=ON")
        try execute("""
            CREATE TABLE IF NOT EXISTS runs(id TEXT PRIMARY KEY, state TEXT NOT NULL, started REAL NOT NULL, body BLOB NOT NULL);
            CREATE UNIQUE INDEX IF NOT EXISTS one_unfinished ON runs((1)) WHERE state NOT IN ('saved','discarded');
            CREATE TABLE IF NOT EXISTS gps(run TEXT NOT NULL REFERENCES runs(id), id TEXT NOT NULL, observed REAL NOT NULL, body BLOB NOT NULL, PRIMARY KEY(run,id));
            CREATE INDEX IF NOT EXISTS gps_time ON gps(run,observed,id);
            CREATE TABLE IF NOT EXISTS hr(run TEXT NOT NULL REFERENCES runs(id), id TEXT NOT NULL, observed REAL NOT NULL, body BLOB NOT NULL, PRIMARY KEY(run,id));
            CREATE INDEX IF NOT EXISTS hr_time ON hr(run,observed,id);
            CREATE TABLE IF NOT EXISTS events(sequence INTEGER PRIMARY KEY, run TEXT NOT NULL REFERENCES runs(id), id TEXT NOT NULL UNIQUE, body BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS checkpoints(sequence INTEGER PRIMARY KEY, run TEXT NOT NULL REFERENCES runs(id), body BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS cursors(run TEXT PRIMARY KEY REFERENCES runs(id), body BLOB NOT NULL);
            PRAGMA user_version=1;
            """)
        try applyFileProtection()
    }
    deinit { sqlite3_close(database) }
    public func commit(_ batch: RecordingCommit) throws(StoreError) -> StoreReceipt {
        guard batch.run.canHold(batch.heartRates) else { throw .incompatibleEvidence }
        return try transaction("BEGIN IMMEDIATE") { () throws(StoreError) in
            try write("INSERT INTO runs(id,state,started,body) VALUES(?,?,?,?) ON CONFLICT(id) DO UPDATE SET state=excluded.state,body=excluded.body",
                      [.text(batch.run.id.description), .text(batch.run.state.rawValue), .number(batch.run.startedAt.timeIntervalSince1970), .data(try encode(batch.run))])
            for value in batch.locations {
                try write("INSERT OR IGNORE INTO gps(run,id,observed,body) VALUES(?,?,?,?)", [.text(batch.run.id.description), .text(value.id), .number(value.observedAt.timeIntervalSince1970), .data(try encode(value))])
            }
            for value in batch.heartRates {
                try write("INSERT OR IGNORE INTO hr(run,id,observed,body) VALUES(?,?,?,?)", [.text(batch.run.id.description), .text(value.id), .number(value.start.timeIntervalSince1970), .data(try encode(value))])
            }
            for value in batch.events {
                try write("INSERT OR IGNORE INTO events(run,id,body) VALUES(?,?,?)", [.text(batch.run.id.description), .text(value.id.uuidString), .data(try encode(value))])
            }
            try write("INSERT INTO checkpoints(run,body) VALUES(?,?)", [.text(batch.run.id.description), .data(try encode(batch.checkpoint))])
            if let cursor = batch.cursor {
                try write("INSERT INTO cursors(run,body) VALUES(?,?) ON CONFLICT(run) DO UPDATE SET body=excluded.body", [.text(batch.run.id.description), .data(cursor)])
            }
            try applyFileProtection()
            return StoreReceipt(gpsCount: try count("gps", run: batch.run.id), hrCount: try count("hr", run: batch.run.id))
        }
    }
    private func count(_ table: String, run: RunID) throws(StoreError) -> Int {
        let statement = try prepare("SELECT count(*) FROM \(table) WHERE run=?", [.text(run.description)])
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw failure() }
        return Int(sqlite3_column_int64(statement, 0))
    }
    public func latest() throws(StoreError) -> RunRecord? {
        try values("SELECT body FROM runs ORDER BY CASE WHEN state NOT IN ('saved','discarded') THEN 0 ELSE 1 END, started DESC LIMIT 1", []).first
    }
    public func savedRuns() throws(StoreError) -> [RunRecord] {
        try values("SELECT body FROM runs WHERE state='saved' ORDER BY started DESC,id DESC", [])
    }
    public func retireSaved(_ id: RunID, generation: UUID, revision: Int) throws(StoreError) -> Bool {
        try transaction("BEGIN IMMEDIATE") { () throws(StoreError) in
            let args: [Binding] = [.text(id.description)]
            let stored: [RunRecord] = try values("SELECT body FROM runs WHERE id=?", args)
            guard let run = stored.first else { return true }
            guard run.state == .saved, run.generation == generation, run.revision == revision else { return false }
            try write("DELETE FROM gps WHERE run=?", args)
            try write("DELETE FROM hr WHERE run=?", args)
            try write("DELETE FROM events WHERE run=?", args)
            try write("DELETE FROM checkpoints WHERE run=?", args)
            try write("DELETE FROM cursors WHERE run=?", args)
            try write("DELETE FROM runs WHERE id=?", args)
            return true
        }
    }
    public func inspect(_ id: RunID) throws(StoreError) -> RecordingInspection {
        try transaction("BEGIN DEFERRED") { () throws(StoreError) in
            let args: [Binding] = [.text(id.description)]
            let stored: [RunRecord] = try values("SELECT body FROM runs WHERE id=?", args)
            guard let run = stored.first else { throw .missing }
            return RecordingInspection(
                run: run,
                locations: try values("SELECT body FROM gps WHERE run=? ORDER BY observed,id", args),
                heartRates: try values("SELECT body FROM hr WHERE run=? ORDER BY observed,id", args),
                events: try values("SELECT body FROM events WHERE run=? ORDER BY sequence", args),
                checkpoints: try values("SELECT body FROM checkpoints WHERE run=? ORDER BY sequence", args),
                cursor: try rows("SELECT body FROM cursors WHERE run=?", args).first)
        }
    }
    public func protectionDescription() throws -> [String: String] {
        var result: [String: String] = [:]
        for path in [url.deletingLastPathComponent().path, url.path, url.path + "-wal", url.path + "-shm"] where FileManager.default.fileExists(atPath: path) {
            #if os(iOS)
            result[URL(fileURLWithPath: path).lastPathComponent] = String(describing: try FileManager.default.attributesOfItem(atPath: path)[.protectionKey])
            #else
            result[URL(fileURLWithPath: path).lastPathComponent] = "Host filesystem; iOS file protection unavailable"
            #endif
        }
        return result
    }
    private func applyFileProtection() throws(StoreError) {
        #if os(iOS)
        do {
            for path in [url.deletingLastPathComponent().path, url.path, url.path + "-wal", url.path + "-shm"] where FileManager.default.fileExists(atPath: path) {
                try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: path)
            }
        } catch { throw Self.fileError(error) }
        #endif
    }
    private enum Binding { case text(String), number(Double), data(Data) }
    private func prepare(_ sql: String, _ bindings: [Binding]) throws(StoreError) -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in bindings.enumerated() {
            let slot = Int32(index + 1)
            let code: Int32
            switch value {
            case .text(let string): code = sqlite3_bind_text(statement, slot, string, -1, transient)
            case .number(let number): code = sqlite3_bind_double(statement, slot, number)
            case .data(let data): code = data.withUnsafeBytes { sqlite3_bind_blob(statement, slot, $0.baseAddress, Int32($0.count), transient) }
            }
            if code != SQLITE_OK { sqlite3_finalize(statement); throw failure() }
        }
        return statement
    }
    private func write(_ sql: String, _ bindings: [Binding]) throws(StoreError) {
        let statement = try prepare(sql, bindings); defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
    }
    private func rows(_ sql: String, _ bindings: [Binding]) throws(StoreError) -> [Data] {
        let statement = try prepare(sql, bindings); defer { sqlite3_finalize(statement) }
        var result: [Data] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                result.append(Data(bytes: sqlite3_column_blob(statement, 0), count: Int(sqlite3_column_bytes(statement, 0))))
            case SQLITE_DONE: return result
            default: throw failure()
            }
        }
    }
    private func values<Value: Decodable>(_ sql: String, _ bindings: [Binding]) throws(StoreError) -> [Value] {
        let bodies = try rows(sql, bindings)
        do { return try bodies.map { try decoder.decode(Value.self, from: $0) } }
        catch { throw .damaged(cause: String(describing: error)) }
    }
    private func encode(_ value: some Encodable) throws(StoreError) -> Data {
        do { return try encoder.encode(value) } catch { throw .failed(cause: String(describing: error)) }
    }
    private func transaction<Result>(_ begin: String, _ work: () throws(StoreError) -> Result) throws(StoreError) -> Result {
        try execute(begin)
        do {
            let result = try work()
            try execute("COMMIT")
            return result
        } catch {
            // SQLite rolls back by itself if this fails, and the first failure is the one that matters.
            try? execute("ROLLBACK")
            throw error
        }
    }
    private func execute(_ sql: String) throws(StoreError) {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }
    private func failure() -> StoreError {
        guard let database else { return .failed(cause: "SQLite has no memory for a database.") }
        let cause = "SQLite \(sqlite3_extended_errcode(database)): \(String(cString: sqlite3_errmsg(database)))"
        return switch sqlite3_errcode(database) & 0xff {
        case SQLITE_FULL: .full
        case SQLITE_CORRUPT, SQLITE_NOTADB: .damaged(cause: cause)
        default: .failed(cause: cause)
        }
    }
    private static func fileError(_ error: any Error) -> StoreError {
        (error as? CocoaError)?.code == .fileWriteOutOfSpace ? .full : .failed(cause: String(describing: error))
    }
}
