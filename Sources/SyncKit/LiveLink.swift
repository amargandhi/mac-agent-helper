import Foundation
import HelperCore

/// One program that goes on writing lines: ssh to another Mac while somebody looks at it here. All state is touched on `q` only.
/// It ends when it is stopped, when the program ends, or when nothing came for longer than `silence`. Time asleep counts too, so after a sleep nobody waits on a connection that is gone.
final class LiveLink: @unchecked Sendable {
    /// More than one whole window. A program that writes without end must not fill the memory.
    static let longest = 256 * 1024, beat = 10.0, farewell = 0.5
    private let q = DispatchQueue(label: "com.agenthelper.livelink", qos: .userInitiated), p = Process()
    private var text = Data(), from: DispatchSourceRead?, into: FileHandle?, timer: UInt64?, beats: UInt64?, over = false, silence: Double
    private let put: AsyncStream<Data>.Continuation
    let lines: AsyncStream<Data>
    private var code: Int32?
    init(silence: Double) { self.silence = silence; (lines, put) = AsyncStream.makeStream() }
    /// How it ended by itself. nil: it was stopped here, or went silent.
    var status: Int32? { q.sync { code } }

    func start(_ s: LinkStream) throws {
        guard let o = Pipe.whole(), let i = Pipe.whole() else { throw Failure(.failed, "Too many files are open here. Try again in a minute.", retry: "safe") }
        p.executableURL = URL(fileURLWithPath: s.tool); p.arguments = s.args
        p.environment = ProcessInfo.processInfo.environment.merging(s.env) { $1 }.filter { $0.key != "AGENTHELPER_CHILD" }
        p.standardOutput = o; p.standardError = FileHandle.nullDevice; p.standardInput = i
        p.terminationHandler = { [self] p in q.async { [self] in
            guard !over else { return }
            code = p.terminationStatus; if from != nil { read(o.fileHandleForReading.fileDescriptor) }; finish()
        } }
        try p.run()
        let f = o.fileHandleForReading, d = DispatchSource.makeReadSource(fileDescriptor: f.fileDescriptor, queue: q); _ = fcntl(f.fileDescriptor, F_SETFL, O_NONBLOCK)
        // A peer can leave while a keepalive or Stop is in flight.
        _ = fcntl(i.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        _ = fcntl(i.fileHandleForWriting.fileDescriptor, F_SETFL, O_NONBLOCK)
        q.async { [self] in
            d.setEventHandler { [self] in read(f.fileDescriptor) }; d.setCancelHandler { try? f.close() }; d.resume()
            guard !over else { d.cancel(); try? i.fileHandleForWriting.close(); return }
            from = d; into = i.fileHandleForWriting; listen(); again()
        }
    }
    func stop() { q.async { [self] in finish() } }
    /// From the next line on.
    func expect(within seconds: Double) { q.async { [self] in silence = seconds } }

    /// A word for the other end. It must be short: what does not fit at once is left out.
    func say(_ word: String) { q.async { [self] in guard !over, let f = into?.fileDescriptor else { return }; _ = (word + "\n").withCString { write(f, $0, strlen($0)) } } }

    /// An empty line now and then. Without it the other end takes this Mac for gone, and stops looking.
    private func again() { beats = Deadlines.shared.after(Self.beat, slack: 1, asleep: true) { [weak self] in self?.q.async { [weak self] in guard let self, !over else { return }; if let f = into?.fileDescriptor { var end: UInt8 = 10; _ = write(f, &end, 1) }; again() } } }
    private func listen() {
        if let timer { Deadlines.shared.cancel(timer) }
        timer = Deadlines.shared.after(silence, slack: 0.2, asleep: true) { [weak self] in self?.stop() }
    }
    private func read(_ f: Int32) {
        guard !over else { return }
        while true {
            let got = withUnsafeTemporaryAllocation(byteCount: 32_768, alignment: 1) { b in let n = Darwin.read(f, b.baseAddress, b.count); if n > 0 { text.append(contentsOf: b[..<n]) }; return n }
            if got < 0, errno == EINTR { continue }
            // Its output is over, so it is about to end and to say how.
            if got <= 0 { if got == 0 { from?.cancel(); from = nil; Deadlines.shared.after(1) { [weak self] in self?.stop() } }; break }
            guard text.count <= Self.longest else { finish(); return }
        }
        while let end = text.firstIndex(of: 10) {
            let line = text[..<end]; text = Data(text[(end + 1)...])
            if !line.isEmpty { put.yield(Data(line)); listen() }
        }
    }
    private func finish() {
        guard !over else { return }; over = true
        for t in [timer, beats].compactMap({ $0 }) { Deadlines.shared.cancel(t) }
        // The far end hears that nobody looks, and ends by itself. The end of its input says the same to an older one.
        if p.isRunning, let f = into?.fileDescriptor { _ = (LiveWord.stop + "\n").withCString { write(f, $0, strlen($0)) } }
        from?.cancel(); from = nil; try? into?.close(); into = nil
        if p.isRunning { let p = p; Deadlines.shared.after(Self.farewell, slack: 0.1) { if p.isRunning { p.terminate() } }; Deadlines.shared.after(2) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } } }
        put.finish()
    }
}
