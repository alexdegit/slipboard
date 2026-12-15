import Foundation
import SQLite3

public struct StoreError: LocalizedError, CustomStringConvertible, Equatable {
    public let description: String
    public var errorDescription: String? { description }

    public static let alreadyOpen = StoreError(description: "拾贴已经在运行")
    public static let wrongKey = StoreError(description: "密钥与历史记录不匹配。历史文件没有改动。")
}

/// SQLite 的最小封装。非线程安全，由 ClipStore 的队列保护。
final class Database {
    enum Value { case text(String), int(Int64), real(Double), blob(Data) }

    struct Row {
        let statement: OpaquePointer
        func text(_ i: Int32) -> String { sqlite3_column_text(statement, i).map { String(cString: $0) } ?? "" }
        func int(_ i: Int32) -> Int64 { sqlite3_column_int64(statement, i) }
        func blob(_ i: Int32) -> Data {
            sqlite3_column_blob(statement, i).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(statement, i))) } ?? Data()
        }
        func real(_ i: Int32) -> Double { sqlite3_column_double(statement, i) }
    }

    private var handle: OpaquePointer?

    init(path: String) throws {
        guard sqlite3_open(path, &handle) == SQLITE_OK else {
            sqlite3_close(handle)
            handle = nil
            throw StoreError(description: "打不开数据库 \(path)")
        }
        sqlite3_busy_timeout(handle, 3000)
    }

    deinit { sqlite3_close(handle) }

    func run(_ sql: String, _ values: [Value] = []) throws {
        _ = try query(sql, values) { _ in }
    }

    func query<T>(_ sql: String, _ values: [Value] = [], map: (Row) -> T) throws -> [T] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure(sql) }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, value) in values.enumerated() {
            let n = Int32(i + 1)
            switch value {
            case .text(let s): sqlite3_bind_text(statement, n, s, -1, transient)
            case .int(let v): sqlite3_bind_int64(statement, n, v)
            case .real(let v): sqlite3_bind_double(statement, n, v)
            case .blob(let d): _ = d.withUnsafeBytes { sqlite3_bind_blob(statement, n, $0.baseAddress, Int32(d.count), transient) }
            }
        }
        var rows: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: rows.append(map(Row(statement: statement)))
            case SQLITE_DONE: return rows
            default: throw failure(sql)
            }
        }
    }

    var lastInsertID: Int64 { sqlite3_last_insert_rowid(handle) }

    private func failure(_ sql: String) -> StoreError {
        StoreError(description: "\(String(cString: sqlite3_errmsg(handle))) — \(sql)")
    }
}
