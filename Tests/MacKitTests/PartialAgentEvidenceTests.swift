import Darwin
import Foundation
import Testing
import HelperCore
@testable import MacKit

struct PartialAgentEvidenceTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func process(_ pid: Int32, parent: Int32 = 1) -> Proc {
        Proc(pid: pid, parent: parent, uid: getuid(), name: "codex", started: start)
    }

    @Test func descriptorRacesAndReusedNumbersCannotConfirmAnEmptyServer() {
        let key = process(101).key
        var files = ProcInfo.OpenFiles(paths: ["/synthetic/rollout-one.jsonl"])
        files.missed(EBADF)
        #expect(files.state == .changed && !files.complete)
        files.missed(EACCES)
        let partial = files.checked(key, started: start, error: 0)
        #expect(partial.paths == files.paths && partial.state == .incomplete)
        let denied = files.checked(key, started: nil, error: EPERM)
        let exited = files.checked(key, started: nil, error: ESRCH)
        let reused = files.checked(key, started: start.addingTimeInterval(0.1), error: 0)
        #expect(denied.state == .incomplete && exited.state == .exited && reused.state == .reused)
        for stale in [denied, exited, reused] { #expect(stale.paths.isEmpty && !stale.complete) }
    }

    @Test func missingChatsCannotEndWorkAndASecondServerCanStillProveActivity() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rollout = folder.appending(path: "rollout-one.jsonl")
        let header = #"{"type":"session_meta","payload":{"id":"one"}}"#
        let began = #"{"type":"event_msg","payload":{"type":"task_started"}}"#
        try Data((header + "\n" + began + "\n").utf8).write(to: rollout)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-300)], ofItemAtPath: rollout.path)
        let scanner = AgentScanner(), a = process(101), b = process(102)
        func look(_ first: ProcInfo.OpenFiles, second: Bool = false) -> ([AgentRun], Bool) {
            let list = second ? [a, b] : [a]
            let found = list.map { AgentScanner.Found(proc: $0, tool: "codex", shape: .server) }
            let (rows, complete) = scanner.assemble(found, ProcessTable(list), [:], []) { f in
                f.proc == a ? first : .init(paths: [rollout.path])
            }
            return (rows.map(\.run), complete)
        }
        let open = ProcInfo.OpenFiles(paths: [rollout.path])
        let original = look(open)
        #expect(original.1 && original.0.map(\.needsTheMac) == [true])
        for failure in [ProcInfo.OpenFiles(state: .incomplete), .init(state: .changed),
                        .init(paths: [folder.appending(path: "missing.jsonl").path])] {
            let missing = look(failure), mixed = look(failure, second: true)
            #expect(!missing.1 && missing.0.isEmpty)
            #expect(!mixed.1 && mixed.0.filter(\.needsTheMac).map(\.pid) == [b.pid])
        }
        let partial = look(.init(paths: open.paths, state: .incomplete))
        #expect(!partial.1 && partial.0.map(\.needsTheMac) == [true])
        let recovered = look(open)
        #expect(recovered.1 && recovered.0 == original.0)
        let closed = look(.init())
        #expect(closed.1 && closed.0.isEmpty)
    }

    @Test func aFileLostBetweenStatAndTurnReadIsUnknown() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data("{}\n".utf8).write(to: file)
        let stamp = try #require(SessionFiles.Stamp(file.path))
        try FileManager.default.removeItem(at: file)
        #expect(ChatLooks().codexTurnOpen(file.path, observed: stamp) == nil)
    }

    @Test func aPartialStartIsUnknownUntilTheNextAppend() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let looks = ChatLooks()
        let start = #"{"type":"event_msg","payload":{"type":"turn_started"}}"#
        try Data(start.utf8).write(to: file)
        #expect(looks.codexTurnOpen(file.path) == nil)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n".utf8))
        #expect(looks.codexTurnOpen(file.path) == true)
        let bytes = looks.turnBytes
        #expect(looks.codexTurnOpen(file.path) == true && looks.turnBytes == bytes)
        try handle.write(contentsOf: Data((#"{"type":"event_msg","payload":{"type":"turn_complete"}}"# + "\n").utf8))
        #expect(looks.codexTurnOpen(file.path) == false)
    }

    @Test func aMissingOpenDatabaseAndAnUnreadableClaudeRecordAreGaps() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let sessions = folder.appending(path: "sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = AgentScanner.Found(proc: process(103), tool: "antigravity", shape: .server)
        let path = folder.appending(path: "chat.db").path
        func read(_ wal: Bool = false) -> Bool {
            AgentScanner().assemble([server], ProcessTable([server.proc]), [:], []) { _ in .init(paths: wal ? [path, path + "-wal"] : [path]) }.1
        }
        #expect(!read())
        try Data().write(to: URL(filePath: path))
        #expect(read(), "A database need not have a WAL file")
        #expect(!read(true), "A WAL observed open disappeared before it could be dated")
        try Data("{".utf8).write(to: sessions.appending(path: "103.json"))
        var complete = true
        _ = SessionFiles.claudeRecord(pid: 103, started: .distantPast, homes: [folder]) { complete = false }
        #expect(!complete)
    }

    @Test func unlinkedOpenWALUsesTheKernelWriteTimeWithoutHidingOtherGaps() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "chat.db").path, wal = path + "-wal"
        try Data().write(to: URL(filePath: path))
        try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(-60)], ofItemAtPath: path)
        var files = ProcInfo.OpenFiles(paths: [path, wal])
        var vnode = vinfo_stat()
        vnode.vst_ino = 17; vnode.vst_mtime = Int64(start.timeIntervalSince1970)
        vnode.vst_nlink = 1
        files.detached(wal, vnode)
        #expect(files.detachedWrites.isEmpty)
        vnode.vst_nlink = 0
        files.detached(wal, vnode)
        var gaps = 0
        let newest = SessionFiles.databaseWrite(path, observed: Set(files.paths), detached: files.detachedWrites) { gaps += 1 }
        #expect(gaps == 0 && newest == start)
        let server = AgentScanner.Found(proc: process(104), tool: "antigravity", shape: .server)
        func check(_ open: ProcInfo.OpenFiles) -> Bool {
            AgentScanner().assemble([server], ProcessTable([server.proc]), [:], []) { _ in open }.1
        }
        #expect(check(files))
        var incomplete = files
        incomplete.missed(EACCES)
        #expect(!check(incomplete))
        #expect(files.checked(server.proc.key, started: start.addingTimeInterval(1), error: 0).detachedWrites.isEmpty)
        // A replacement WAL can be newer still.
        try Data().write(to: URL(filePath: wal))
        let replacement = start.addingTimeInterval(30)
        try FileManager.default.setAttributes([.modificationDate: replacement], ofItemAtPath: wal)
        #expect(SessionFiles.databaseWrite(path, observed: Set(files.paths), detached: files.detachedWrites) { gaps += 1 } == replacement)
        #expect(gaps == 0)
    }

    @Test func anImmediateCommandFailureIsDifferentFromRulingOutAnAgent() async {
        let p = process(900_001), table = ProcessTable([p])
        var scanner = AgentScanner()
        _ = scanner.notePrograms([p], Date(), path: { _ in "/synthetic/codex" })
        let unknown = await scanner.liveRuns([], table, command: { _, _ in nil }, ended: { _ in false })
        #expect(unknown == nil)
        let excluded = await scanner.liveRuns([], table) { _, _ in .some(nil) }
        #expect(excluded?.isEmpty == true)
    }

    @Test func missingDescendantCountersDoNotMeasureZero() throws {
        let a = process(101), child = process(102, parent: a.pid), table = ProcessTable([a, child])
        let use = ProcUse(cpu: 1, ended: 0, memory: 42, disk: 3)
        var meter = AgentMeter()
        func look(_ t: Double, childUse: ProcUse?) -> AgentMeter.Tree? {
            var counters = [a.pid: use]
            counters[child.pid] = childUse
            let sample = AgentMeter.Look(at: start.addingTimeInterval(t), awake: t, table: table, use: counters, gpu: nil)
            return meter.measure(sample, roots: [a.key: "codex"], name: \.name)?.trees[a.pid]
        }
        _ = look(1, childUse: use)
        let gap = try #require(look(2, childUse: nil))
        #expect(!gap.known && gap.memory == nil && gap.disk == nil)
        #expect(look(3, childUse: use)?.known == false)
        #expect(look(4, childUse: use)?.known == true)
    }
}
