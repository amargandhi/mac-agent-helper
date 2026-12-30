import Foundation
import dnssd

/// One local Remote Login browse. DNS-SD delivers callbacks and requires deallocation on this
/// same serial queue. Only the cancellation request crosses queues, never a service reference.
final class SSHDiscoveryBrowser: @unchecked Sendable {
    private struct Service: Hashable { let name: String, interface: UInt32 }
    private let queue = DispatchQueue(label: "AgentHelper.sshDiscovery", qos: .userInitiated)
    private var browser: DNSServiceRef?
    private var resolving: [Service: DNSServiceRef] = [:]
    private var hosts: [Service: String] = [:]
    private var timer: DispatchSourceTimer?
    private var reply: CheckedContinuation<[String], Never>?
    private var ended = false

    static func nearby() async -> [String] {
        let search = SSHDiscoveryBrowser()
        return await search.collect { search.browse() }
    }

    /// One deadline covers browsing and all resolutions. A cancelled caller waits for cleanup.
    func collect(start: @escaping @Sendable () -> Bool) async -> [String] {
        guard !Task.isCancelled else { return [] }
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<[String], Never>) in
                queue.async { [self] in
                    guard !ended, reply == nil else { c.resume(returning: []); return }
                    reply = c
                    guard start() else { finish([]); return }
                    let limit = DispatchSource.makeTimerSource(queue: queue)
                    limit.schedule(deadline: .now() + .milliseconds(2500))
                    limit.setEventHandler { [self] in finish(Set(hosts.values).sorted()) }
                    timer = limit
                    limit.activate()
                }
            }
        } onCancel: {
            self.queue.async { self.finish([]) }
        }
        return Task.isCancelled ? [] : result
    }

    private func finish(_ result: [String]) {
        guard !ended else { return }
        ended = true
        timer?.cancel(); timer = nil
        if let browser { DNSServiceRefDeallocate(browser); self.browser = nil }
        for ref in resolving.values { DNSServiceRefDeallocate(ref) }
        resolving.removeAll()
        let waiting = reply
        reply = nil
        waiting?.resume(returning: result)
    }

    private func browse() -> Bool {
        var ref: DNSServiceRef?
        let error = DNSServiceBrowse(&ref, 0, 0, "_ssh._tcp", "local.", { _, flags, index, error, name, _, _, context in
            guard let context else { return }
            let search = Unmanaged<SSHDiscoveryBrowser>.fromOpaque(context).takeUnretainedValue()
            guard error == 0, let name else { search.finish([]); return }
            let service = Service(name: String(cString: name), interface: index)
            if flags & DNSServiceFlags(kDNSServiceFlagsAdd) != 0 { search.resolve(service) }
            else { search.remove(service) }
        }, Unmanaged.passUnretained(self).toOpaque())
        guard error == 0, let ref else { return false }
        browser = ref
        return DNSServiceSetDispatchQueue(ref, queue) == 0
    }

    private func remove(_ service: Service) {
        hosts[service] = nil
        if let ref = resolving.removeValue(forKey: service) { DNSServiceRefDeallocate(ref) }
    }

    private func resolve(_ service: Service) {
        guard resolving[service] == nil, hosts[service] == nil, resolving.count + hosts.count < 48 else { return }
        var ref: DNSServiceRef?
        let error = DNSServiceResolve(&ref, 0, service.interface, service.name, "_ssh._tcp.", "local.",
                                      { ref, _, _, error, _, target, _, _, _, context in
            guard let context, let ref else { return }
            let search = Unmanaged<SSHDiscoveryBrowser>.fromOpaque(context).takeUnretainedValue()
            guard let key = search.resolving.first(where: { $0.value == ref })?.key else { return }
            if error == 0, let target { search.hosts[key] = Discovery.bonjourHost(String(cString: target)) }
            search.resolving[key] = nil
            DNSServiceRefDeallocate(ref)
        }, Unmanaged.passUnretained(self).toOpaque())
        guard error == 0, let ref else { return }
        guard DNSServiceSetDispatchQueue(ref, queue) == 0 else { DNSServiceRefDeallocate(ref); return }
        resolving[service] = ref
    }
}
