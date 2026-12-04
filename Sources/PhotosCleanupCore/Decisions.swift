import Foundation
import SQLite3

/// Every photo Apply deleted or kept: one row per photo, the latest decision winning; `ts` stays
/// the first one's, so the counts' start date never moves. Not Sendable: the `Cleanup` actor owns
/// it, so there is one writer.
final class DecisionStore {
    static let file = "decisions.sqlite"

    struct Row: Equatable {
        var uuid: String
        var decision: String
        var kind: String?
        var verdictKind: String?
        var verdictKeep: Bool?
    }

    struct Counts: Sendable, Equatable {
        var kept = 0
        var removed = 0
        /// When the first decision was recorded; nil before any.
        var since: Date?
    }

    private let db: OpaquePointer

    /// nil when the file can't be opened or created.
    init?(dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var db: OpaquePointer?
        let path = dir.appendingPathComponent(Self.file).path
        guard sqlite3_open(path, &db) == SQLITE_OK, let db else {
            sqlite3_close(db)
            return nil
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        self.db = db
        guard
            exec(
                """
                CREATE TABLE IF NOT EXISTS decisions(
                  uuid TEXT PRIMARY KEY, decision TEXT NOT NULL, kind TEXT,
                  verdict_kind TEXT, verdict_keep INTEGER, ts REAL NOT NULL)
                """)
        else { return nil }
    }

    deinit { sqlite3_close(db) }

    /// One transaction; false when the write failed.
    @discardableResult
    func record(_ rows: [Row], at date: Date = .now) -> Bool {
        guard !rows.isEmpty, exec("BEGIN") else { return rows.isEmpty }
        let ok = prepare(
            """
            INSERT INTO decisions VALUES (?1, ?2, ?3, ?4, ?5, ?6) ON CONFLICT(uuid) DO UPDATE SET
              decision = ?2, kind = ?3, verdict_kind = ?4, verdict_keep = ?5
            """
        ) { stmt in
            rows.allSatisfy { r in
                sqlite3_reset(stmt)
                bind(stmt, 1, r.uuid)
                bind(stmt, 2, r.decision)
                bind(stmt, 3, r.kind)
                bind(stmt, 4, r.verdictKind)
                if let k = r.verdictKeep { sqlite3_bind_int(stmt, 5, k ? 1 : 0) } else { sqlite3_bind_null(stmt, 5) }
                sqlite3_bind_double(stmt, 6, date.timeIntervalSince1970)
                return sqlite3_step(stmt) == SQLITE_DONE
            }
        }
        return exec(ok == true ? "COMMIT" : "ROLLBACK") && ok == true
    }

    func counts() -> Counts? {
        prepare("SELECT decision, COUNT(*), MIN(ts) FROM decisions GROUP BY decision") { stmt in
            var c = Counts()
            while sqlite3_step(stmt) == SQLITE_ROW {
                let n = Int(sqlite3_column_int64(stmt, 1))
                let ts = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
                switch text(stmt, 0) {
                case "delete": c.removed = n
                case "keep": c.kept = n
                default: continue
                }
                c.since = min(c.since ?? ts, ts)
            }
            return c
        }
    }

    func rows() -> [Row] {
        prepare("SELECT uuid, decision, kind, verdict_kind, verdict_keep FROM decisions ORDER BY uuid") { stmt in
            var out: [Row] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(
                    Row(
                        uuid: text(stmt, 0) ?? "", decision: text(stmt, 1) ?? "", kind: text(stmt, 2),
                        verdictKind: text(stmt, 3),
                        verdictKeep: sqlite3_column_type(stmt, 4) == SQLITE_NULL
                            ? nil : sqlite3_column_int(stmt, 4) != 0))
            }
            return out
        } ?? []
    }

    private func exec(_ sql: String) -> Bool { sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK }

    private func prepare<T>(_ sql: String, _ body: (OpaquePointer) -> T) -> T? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        return body(stmt)
    }
}

// SQLITE_TRANSIENT: SQLite copies the string before the Swift buffer goes away.
private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

private func bind(_ stmt: OpaquePointer, _ i: Int32, _ s: String?) {
    if let s { sqlite3_bind_text(stmt, i, s, -1, transient) } else { sqlite3_bind_null(stmt, i) }
}

private func text(_ stmt: OpaquePointer, _ i: Int32) -> String? {
    sqlite3_column_text(stmt, i).map { String(cString: $0) }
}
