import Foundation
import Testing
@testable import HelperCore

/// What the app and the command make of an answer that did not arrive whole.
@Suite struct ClientTests {
    /// Answers one connection with these bytes, then hangs up.
    private func serve(gap: UInt32 = 0, reads: Bool = true, _ reply: @escaping @Sendable (Request) -> Data) throws -> String {
        let path = "/tmp/ahk-" + UUID().uuidString.prefix(8), l = socket(AF_UNIX, SOCK_STREAM, 0); var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &a.sun_path) { p in path.utf8CString.withUnsafeBytes { p.copyMemory(from: $0) } }
        let rc = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(l, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }; #expect(rc == 0 && listen(l, 1) == 0)
        Thread.detachNewThread {
            let fd = accept(l, nil, nil); defer { close(fd); close(l); unlink(path) }; if !reads { sleep(4); return }; var d = Data(), b = [UInt8](repeating: 0, count: 4096)
            while d.last != 10 { let n = read(fd, &b, b.count); if n <= 0 { return }; d.append(contentsOf: b[0..<n]) }
            guard let r = try? Wire.decoder().decode(Request.self, from: d) else { return }
            let out = reply(r); if gap > 0 { var on: Int32 = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4); for x in out { var x = x; if write(fd, &x, 1) != 1 { return }; usleep(gap) }; return }; _ = out.withUnsafeBytes { write(fd, $0.baseAddress, out.count) }
        }
        return path
    }
    private func ask(_ verb: String, _ reply: @escaping @Sendable (Request) -> Data) throws -> Result<Answer, Failure> {
        let path = try serve(reply), r = Request(verb: verb, caller: Caller(agent: "x", pid: 0))
        do { return .success(try HelperClient.send(r, socket: path, timeout: 5)) } catch let f as Failure { return .failure(f) }
    }
    private static func bytes(_ a: Answer) -> Data { ((try? a.written()) ?? Data()) + [10] }
    private func code(_ r: Result<Answer, Failure>) -> ErrorCode? { if case .failure(let f) = r { f.code } else { nil } }

    @Test func aLostAnswerToAnActIsLookedUpFirst() throws {
        let broken: [@Sendable (Request) -> Data] = [{ _ in Data() }, { r in Self.bytes(Answer(req: r.id, text: "Done.")).prefix(30) }, { _ in Self.bytes(Answer(req: "r_other", text: "Done.")) }, { r in var a = Answer(req: r.id); a.schema = "agentbar/9"; return Self.bytes(a) }]
        for b in broken {
            guard case .failure(let f) = try ask("label", b) else { Issue.record("taken"); continue }
            #expect(f.code == .unconfirmed && f.retry == "look_up_first" && f.fix?.hasPrefix("MacAgentHelper show request r_") == true)
            #expect(code(try ask("now", b)) == .failed)                  // a read did nothing, so there is nothing to look up
        }
    }
    // late-answers 11
    @Test func aLostLookupIsAboutTheFirstRequest() throws {
        let path = try serve { _ in Data() }, r = Request(verb: "show", args: ["topic": "request", "id": "r_first"], caller: Caller(agent: "x", pid: 0))
        do { _ = try HelperClient.send(r, socket: path, timeout: 5); Issue.record("taken") } catch let f as Failure { #expect(f.code == .unconfirmed && f.retry == "look_up_first" && f.fix == "MacAgentHelper show request r_first") }
    }
    @Test func aRefusalBeforeTheRequestWasReadIsNotInDoubt() throws {
        guard case .success(let a) = try ask("label", { _ in Self.bytes(Answer(req: "", outcome: .notDone, text: "Too big.", error: Failure(.usage, "Too big."))) }) else { Issue.record("lost"); return }
        #expect(a.error?.code == .usage && a.req.hasPrefix("r_"))
        guard case .success(let b) = try ask("label", { r in Self.bytes(Answer(req: r.id, text: "Done.")) }) else { Issue.record("lost"); return }; #expect(b.text == "Done.")
    }
    /// The limit is for the whole exchange: a byte now and then does not buy more time, and neither does a helper that stops reading.
    @Test func oneTimeLimitForTheWholeExchange() throws {
        func timed(_ verb: String, _ path: String, text: String = "") -> (Failure?, Double) {
            let t = Date(), r = Request(verb: verb, args: ["text": .string(text)], caller: Caller(agent: "x", pid: 0))
            do { _ = try HelperClient.send(r, socket: path, timeout: 1); return (nil, Date().timeIntervalSince(t)) } catch { return (error as? Failure, Date().timeIntervalSince(t)) }
        }
        for (verb, code) in [("label", ErrorCode.unconfirmed), ("now", .failed)] {
            let (f, s) = timed(verb, try serve(gap: 100_000) { r in Self.bytes(Answer(req: r.id, text: "Done.")) }); #expect(f?.code == code && s > 0.9 && s < 2.5, "\(s)")
        }
        let (f, s) = timed("label", try serve(reads: false) { _ in Data() }, text: String(repeating: "a", count: 900_000)); #expect(f?.code == .unconfirmed && s > 0.9 && s < 2.5, "\(s)")
        #expect(timed("now", try serve(gap: 1000) { r in Self.bytes(Answer(req: r.id, text: "Done.")) }).0 == nil)
    }
    @Test func idsDoNotRepeat() { let all = (0..<2000).map { _ in Request.newID() }; #expect(Set(all).count == 2000 && all.allSatisfy(Request.isID)) }
}
