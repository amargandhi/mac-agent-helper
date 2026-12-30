import Synchronization

/// What reading chats has cost since the helper started, for measuring. Counts only.
enum ReadWork {
    /// Chat files opened, bytes read from them, files and folders whose size and date were asked for one by one or in a walk of the folders, and folders whose names were read.
    static let opened = Atomic<Int>(0), bytes = Atomic<Int>(0), looked = Atomic<Int>(0), listed = Atomic<Int>(0)
    static func add(_ n: Int, to what: borrowing Atomic<Int>) { what.wrappingAdd(n, ordering: .relaxed) }
    static var now: (opened: Int, bytes: Int, looked: Int, listed: Int) { (opened.load(ordering: .relaxed), bytes.load(ordering: .relaxed), looked.load(ordering: .relaxed), listed.load(ordering: .relaxed)) }
}
