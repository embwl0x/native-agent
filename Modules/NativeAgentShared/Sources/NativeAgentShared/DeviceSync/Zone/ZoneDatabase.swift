import Foundation
import SQLite3
import Synchronization
// Blueprint: | `ZoneDatabase.swift` | The one SQLite handle under a zone store: a statement run whole, and a write two processes cannot interleave |

@safe final class ZoneDatabase: @unchecked Sendable {
    enum Value: Sendable, Equatable {
        case text(String), real(Double), int(Int64), data(Data), null

        init(_ text: String?) { self = text.map(Value.text) ?? .null }
        init(_ real: Double?) { self = real.map(Value.real) ?? .null }
        init(_ data: Data?) { self = data.map(Value.data) ?? .null }

        var text: String? { if case .text(let value) = self { value } else { nil } }
        var data: Data? { if case .data(let value) = self { value } else { nil } }
        var int: Int64? { if case .int(let value) = self { value } else { nil } }
        var real: Double? {
            switch self {
            case .real(let value): value
            case .int(let value): Double(value)
            default: nil
            }
        }
    }

    struct Failure: Error, LocalizedError {
        let code: Int32
        let reason: String
        var errorDescription: String? { "The conversation on this device could not be read or saved (\(code)): \(reason)" }
    }

    private let turn = Mutex(())
    private var handle: OpaquePointer?

    let protectWrite: (@Sendable () throws -> @Sendable () -> Void)?

    init(_ url: URL, prepared: Bool = false, borrowing: Bool = false,
         protectWrite: (@Sendable () throws -> @Sendable () -> Void)? = nil) throws {
        self.protectWrite = protectWrite
        if !prepared {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | (prepared ? 0 : SQLITE_OPEN_CREATE)
        guard unsafe sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK else { throw failure() }
        if !borrowing { unsafe sqlite3_busy_timeout(handle, 5000) }
        if !prepared { _ = try step("PRAGMA journal_mode=WAL", []) }
        _ = try step("PRAGMA synchronous=NORMAL", [])
    }

    deinit { close() }

    func close() {
        turn.withLock { _ in
            if let handle = unsafe handle {
                unsafe sqlite3_close_v2(handle)
                unsafe self.handle = nil
            }
        }
    }

    func read(_ sql: String, _ values: [Value] = []) throws -> [[Value]] {
        try turn.withLock { _ in try step(sql, values) }
    }

    func write<Result: Sendable>(_ work: (_ run: (String, [Value]) throws -> [[Value]]) throws -> Result) throws -> Result {
        try turn.withLock { _ in
            if protectWrite != nil { try Task.checkCancellation() }
            let end = try protectWrite?()
            defer { end?() }
            _ = try step("BEGIN IMMEDIATE", [])
            do {
                let result = try work(step)
                _ = try step("COMMIT", [])
                return result
            } catch {
                _ = try? step("ROLLBACK", [])
                throw error
            }
        }
    }

    private func step(_ sql: String, _ values: [Value]) throws -> [[Value]] {
        guard unsafe handle != nil else { throw CancellationError() }
        var statement: OpaquePointer?
        defer { unsafe sqlite3_finalize(statement) }
        guard unsafe sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw failure() }
        for (index, value) in values.enumerated() {
            let slot = Int32(index + 1), copied = unsafe unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            let bound = switch value {
            case .text(let text): unsafe sqlite3_bind_text(statement, slot, text, Int32(text.utf8.count), copied)
            case .real(let real): unsafe sqlite3_bind_double(statement, slot, real)
            case .int(let int): unsafe sqlite3_bind_int64(statement, slot, int)
            case .data(let data): unsafe data.withUnsafeBytes {
                unsafe sqlite3_bind_blob(statement, slot, $0.baseAddress, Int32($0.count), copied)
            }
            case .null: unsafe sqlite3_bind_null(statement, slot)
            }
            guard bound == SQLITE_OK else { throw failure() }
        }
        var rows: [[Value]] = []
        while true {
            switch unsafe sqlite3_step(statement) {
            case SQLITE_DONE: return rows
            case SQLITE_ROW:
                rows.append((0..<(unsafe sqlite3_column_count(statement))).map { unsafe cell(statement, $0) })
            default: throw failure()
            }
        }
    }

    private func cell(_ statement: OpaquePointer?, _ column: Int32) -> Value {
        switch unsafe sqlite3_column_type(statement, column) {
        case SQLITE_INTEGER: return .int(unsafe sqlite3_column_int64(statement, column))
        case SQLITE_FLOAT: return .real(unsafe sqlite3_column_double(statement, column))
        case SQLITE_NULL: return .null
        case SQLITE_BLOB:
            let count = Int(unsafe sqlite3_column_bytes(statement, column))
            return .data(unsafe sqlite3_column_blob(statement, column).map { unsafe Data(bytes: $0, count: count) } ?? Data())
        default:
            let count = Int(unsafe sqlite3_column_bytes(statement, column))
            return .text(unsafe sqlite3_column_text(statement, column).map {
                unsafe String(decoding: UnsafeBufferPointer(start: $0, count: count), as: UTF8.self)
            } ?? "")
        }
    }

    private func failure() -> Failure {
        unsafe Failure(code: sqlite3_extended_errcode(handle), reason: String(cString: sqlite3_errmsg(handle)))
    }
}
