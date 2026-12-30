import SQLite3

/// Which tables and indexes statements went through, and how many rows of each they looked at. For tests: SQLite counts it while a statement runs.
public final class StatementVisits: @unchecked Sendable {
    /// Touched only while the database that has it is held.
    public private(set) var rows: [String: Int] = [:]
    /// Loops SQLite gave an answer for. 0 means that this SQLite does not count, which says nothing about how much was read.
    public private(set) var loops = 0
    public init() {}

    func add(_ s: OpaquePointer?) {
        var i: Int32 = 0, n: Int64 = 0
        while sqlite3_stmt_scanstatus(s, i, SQLITE_SCANSTAT_NVISIT, &n) == 0 {
            var name: UnsafePointer<CChar>?
            if sqlite3_stmt_scanstatus(s, i, SQLITE_SCANSTAT_NAME, &name) == 0, let name { rows[String(cString: name), default: 0] += Int(n) }
            loops += 1; i += 1
        }
        // A statement that is used again goes on counting from here.
        sqlite3_stmt_scanstatus_reset(s)
    }
}
