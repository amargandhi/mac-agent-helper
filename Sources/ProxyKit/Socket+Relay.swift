import Darwin
import Foundation

extension Socket {
    private final class Lane {
        let from: Int32, to: Int32, reply: Bool
        var hush = false, buffer = [UInt8](repeating: 0, count: 65536), start = 0, end = 0, finished = false, left: Int?     // left: how much more may be sent. nil: no limit
        init(_ from: Int32, _ to: Int32, reply: Bool, left: Int? = nil) { self.from = from; self.to = to; self.reply = reply; self.left = left; finished = left == 0 }
        var waiting: Bool { start < end }

        /// False when the connection is broken.
        func fill(_ heard: (Int) -> Void) -> Bool {
            guard !waiting, !finished else { return true }
            let n = recv(from, &buffer, min(left ?? buffer.count, buffer.count), 0)
            if n > 0 { (start, end) = (0, n); hush = false; if reply { heard(n) }; if let l = left { left = l - n; finished = l == n }; return drain() }
            if n == 0, hush { return false }
            if n == 0 { finished = true; shutdown(to, SHUT_WR); return true }
            return errno == EAGAIN || errno == EINTR
        }
        func drain() -> Bool {
            while waiting {
                let n = buffer.withUnsafeBytes { Darwin.send(to, $0.baseAddress! + start, end - start, 0) }
                if n > 0 { start += n } else { return n < 0 && (errno == EAGAIN || errno == EINTR) }
            }
            return true
        }
    }

    /// Copies both ways until both sides have finished. A slow side only slows its own direction, and a quiet connection stays open as it would without a proxy.
    /// `hush`: a far side that ends without a word is not passed on. The caller decides what our side is told.
    func relay(to remote: Socket, atMost: Int? = nil, hush: Bool = false, heard: (Int) -> Void) {
        let out = Lane(fd, remote.fd, reply: false, left: atMost), back = Lane(remote.fd, fd, reply: true); back.hush = hush
        for s in [self, remote] {
            _ = fcntl(s.fd, F_SETFL, O_NONBLOCK)
            var on: Int32 = 1, idle: Int32 = 60
            setsockopt(s.fd, SOL_SOCKET, SO_KEEPALIVE, &on, 4); setsockopt(s.fd, IPPROTO_TCP, TCP_KEEPALIVE, &idle, 4)
        }
        while !(out.finished && back.finished && !out.waiting && !back.waiting) {
            func interest(_ inward: Lane, _ outward: Lane) -> pollfd {
                let events = (inward.finished || inward.waiting ? 0 : POLLIN) | (outward.waiting ? POLLOUT : 0)
                return pollfd(fd: events == 0 ? -1 : inward.from, events: Int16(events), revents: 0)
            }
            var ends = [interest(out, back), interest(back, out)]
            let half = out.finished || back.finished
            let ready = poll(&ends, 2, half ? 300_000 : -1)
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { return }
            for (i, (inward, outward)) in [(out, back), (back, out)].enumerated() where ends[i].revents != 0 {
                if outward.waiting, !outward.drain() { return }
                if !inward.fill(heard) { return }
                if ends[i].revents & Int16(POLLERR | POLLNVAL) != 0 { return }
            }
        }
    }
}
