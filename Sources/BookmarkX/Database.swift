import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct DBError: Error, CustomStringConvertible {
    let description: String
}

struct Row {
    fileprivate let stmt: OpaquePointer

    func string(_ i: Int32) -> String? {
        guard let c = sqlite3_column_text(stmt, i) else { return nil }
        return String(cString: c)
    }

    func double(_ i: Int32) -> Double? {
        sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, i)
    }

    func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(stmt, i)) }
}

/// Thin SQLite wrapper. Used from the main thread only.
final class Database {
    private var db: OpaquePointer?

    init(path: String) throws {
        guard sqlite3_open(path, &db) == SQLITE_OK else { throw DBError(description: lastError) }
        try exec("PRAGMA journal_mode=WAL;")
        try exec("""
        CREATE TABLE IF NOT EXISTS items(
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL,
            title TEXT NOT NULL DEFAULT '',
            url TEXT,
            file TEXT,
            thumb TEXT,
            note TEXT NOT NULL DEFAULT '',
            keywords TEXT NOT NULL DEFAULT '',
            created REAL NOT NULL,
            updated REAL NOT NULL,
            aspect REAL
        );
        CREATE INDEX IF NOT EXISTS items_created ON items(created DESC);
        CREATE VIRTUAL TABLE IF NOT EXISTS items_fts USING fts5(
            id UNINDEXED, keywords, title, body, tokenize='unicode61'
        );
        """)
        let version = try query("PRAGMA user_version") { $0.int(0) }.first ?? 0
        if version < 1 {
            try exec("""
            ALTER TABLE items ADD COLUMN ocr TEXT NOT NULL DEFAULT '';
            ALTER TABLE items ADD COLUMN labels TEXT NOT NULL DEFAULT '';
            ALTER TABLE items ADD COLUMN analyzed INTEGER NOT NULL DEFAULT 0;
            ALTER TABLE items ADD COLUMN enriched INTEGER NOT NULL DEFAULT 0;
            PRAGMA user_version = 1;
            """)
        }
        if version < 2 {
            // Colours are new: mark everything for one more analysis pass.
            try exec("""
            ALTER TABLE items ADD COLUMN colors TEXT NOT NULL DEFAULT '';
            UPDATE items SET analyzed = 0;
            PRAGMA user_version = 2;
            """)
        }
        if version < 3 {
            try exec("""
            CREATE TABLE IF NOT EXISTS folders(id TEXT PRIMARY KEY, name TEXT NOT NULL, position INTEGER NOT NULL DEFAULT 0);
            CREATE TABLE IF NOT EXISTS item_folders(item_id TEXT NOT NULL, folder_id TEXT NOT NULL, PRIMARY KEY(item_id, folder_id));
            CREATE INDEX IF NOT EXISTS item_folders_folder ON item_folders(folder_id);
            PRAGMA user_version = 3;
            """)
        }
    }

    deinit { sqlite3_close(db) }

    private var lastError: String { db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown" }

    func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw DBError(description: lastError) }
    }

    func run(_ sql: String, _ params: [Any?] = []) throws {
        _ = try query(sql, params) { _ in () }
    }

    func query<T>(_ sql: String, _ params: [Any?] = [], map: (Row) -> T) throws -> [T] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DBError(description: lastError)
        }
        defer { sqlite3_finalize(stmt) }

        for (offset, value) in params.enumerated() {
            let i = Int32(offset + 1)
            switch value {
            case nil: sqlite3_bind_null(stmt, i)
            case let v as String: sqlite3_bind_text(stmt, i, v, -1, SQLITE_TRANSIENT)
            case let v as Double: sqlite3_bind_double(stmt, i, v)
            case let v as Int: sqlite3_bind_int64(stmt, i, Int64(v))
            default: throw DBError(description: "unsupported bind type")
            }
        }

        var out: [T] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW { out.append(map(Row(stmt: stmt))) }
            else if rc == SQLITE_DONE { break }
            else { throw DBError(description: lastError) }
        }
        return out
    }
}
