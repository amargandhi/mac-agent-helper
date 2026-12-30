import Darwin
import Foundation
import Testing
@testable import HelperCore

@Suite struct OrphansTests {
    @Test func arguments() {
        func block(_ args: [String], _ env: [String]) -> [UInt8] {
            var bytes = withUnsafeBytes(of: Int32(args.count)) { Array($0) }
            bytes += "/bin/sh\0\0\0".utf8
            for field in args + env { bytes += field.utf8; bytes.append(0) }
            return bytes
        }
        func read(_ bytes: [UInt8], _ tool: String = "sh") -> Orphans.Mark? {
            bytes.withUnsafeBytes { Orphans.read($0, executable: tool) }
        }
        let key = "AGENTHELPER_CHILD=", mark = key + "42.123.7", args = ["sh", "/tmp/agy", "", key + "5.6.7"]
        let bytes = block(args, ["A=1", mark])
        #expect(read(bytes) == Orphans.Mark(pid: 42, seconds: 123, session: 7))
        for i in bytes.indices { #expect(read(Array(bytes.prefix(i))) == nil) }
        #expect(read(block(["/tmp/agy"], [mark])) != nil)
        #expect(read(block(["/tmp/other"], [mark]), "git") != nil)
        #expect(read(block(["sh", "/tmp/other", "agy"], [mark])) == nil)
        #expect(read(block(["sh", "-c", "open ."], [mark])) == nil)
        for tool in ["ssh", "open", "osascript", "launchctl", "agent-helperd", "agentbar"] {
            #expect(read(bytes, tool) == nil)
        }
        for bad in ["", "X=" + mark, "X" + mark, mark + ".1", mark + "x", key + "0.1.7", key + "3.4", key + "3.4.", key + "99999999999.1.7"] {
            #expect(read(block(args, [bad])) == nil)
        }
    }

    @Test func orphans() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        var ids = [pid_t]()
        defer {
            for pid in ids where kill(pid, 0) == 0 { kill(pid, SIGKILL) }
            try? FileManager.default.removeItem(at: folder)
        }
        // A real program: macOS hides the environment of its own ones, so a script in its shell would tell nothing.
        let source = folder.appending(path: "hang.c")
        try Data("#include <signal.h>\n#include <fcntl.h>\n#include <unistd.h>\nint main(int n,char**v){signal(SIGTERM,SIG_IGN);close(open(v[1],O_CREAT|O_WRONLY,0600));sleep(15);return 0;}\n".utf8).write(to: source)
        for name in ["agy", "other"] {
            let cc = Process(); cc.executableURL = URL(fileURLWithPath: "/usr/bin/cc"); cc.arguments = ["-o", folder.appending(path: name).path, source.path]
            try cc.run(); cc.waitUntilExit(); try #require(cc.terminationStatus == 0)
        }
        let live = try #require(Orphans.own)
        let middle = Process()
        middle.executableURL = URL(fileURLWithPath: "/bin/sh")
        middle.currentDirectoryURL = folder
        middle.environment = ["LIVE": live.value, "SID": "\(getsid(0))", "AGENTHELPER_HOME": folder.path]
        middle.arguments = ["-c", """
            AGENTHELPER_CHILD=$$.1.$SID ./agy ready0 & echo $!
            ./agy ready1 & echo $!
            AGENTHELPER_CHILD=$LIVE ./agy ready2 & echo $!
            AGENTHELPER_CHILD=$$.1.1 ./agy ready3 & echo $!
            AGENTHELPER_CHILD=$$.1.$SID ./other ready4 & echo $!
            """]
        let file = folder.appending(path: "ids")
        try Data().write(to: file)
        let output = try FileHandle(forWritingTo: file)
        middle.standardOutput = output
        middle.standardError = FileHandle.nullDevice
        middle.standardInput = FileHandle.nullDevice
        try middle.run()
        middle.waitUntilExit()
        try output.close()
        ids = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").compactMap { pid_t($0) }.filter { $0 > 1 }
        try #require(ids.count == 5)
        func ready() -> Bool { ids.indices.allSatisfy { FileManager.default.fileExists(atPath: folder.appending(path: "ready\($0)").path) } }
        for _ in 0..<100 where !ready() { try await Task.sleep(for: .milliseconds(20)) }
        try #require(ready())
        try #require(kill(middle.processIdentifier, 0) == -1)
        try #require(ids.allSatisfy { kill($0, 0) == 0 })
        await Orphans.end(ids)
        for _ in 0..<100 where kill(ids[0], 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(kill(ids[0], 0) == -1)
        for pid in ids.dropFirst() { #expect(kill(pid, 0) == 0) }
    }
}
