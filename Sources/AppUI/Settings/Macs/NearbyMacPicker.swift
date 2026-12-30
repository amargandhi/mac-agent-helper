import SwiftUI
import HelperCore
import Network
import dnssd
import struct SwiftUI.Text

/// A short-lived signpost to Remote Login. Publishing a DNS record does not open a listener.
/// No machine name, account, address or key in the instance name or TXT data.
@MainActor @Observable final class NearbySignpost: NSObject, @preconcurrency NetServiceDelegate {
    static let service = "_mah-pair._tcp."
    private var advert: NetService?
    @ObservationIgnored private var lookup: DNSServiceRef?
    private var timeout: Task<Void, Never>?
    private(set) var generation = 0
    private var expiry: Task<Void, Never>?
    private(set) var name: String?
    private(set) var published = false
    private(set) var selected: NearbyMacBrowser.Peer?
    private(set) var host: String?
    var problem: String?

    static func localHost(_ raw: String?) -> String? {
        guard var host = raw?.lowercased() else { return nil }
        if host.hasSuffix(".") { host.removeLast() }
        guard host.hasSuffix(".local") else { return nil }
        let label = host.dropLast(6)
        guard (1...63).contains(label.utf8.count), label.first != "-", label.last != "-",
              label.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }) else { return nil }
        return host
    }

    func show() {
        hide()
        problem = nil
        let label = "MAH-" + String(Int.random(in: 100000...999999))
        let service = NetService(domain: "local.", type: Self.service, name: label, port: 22)
        name = label
        advert = service
        service.delegate = self
        service.publish(options: .noAutoRename)
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            self?.hide()
        }
    }

    func hide() {
        expiry?.cancel(); expiry = nil
        advert?.delegate = nil; advert?.stop(); advert = nil
        name = nil; published = false
    }

    func resolve(_ peer: NearbyMacBrowser.Peer) {
        clear()
        guard case let .service(label, _, _, interface) = peer.endpoint, label != name else { return }
        hide()
        selected = peer
        // Pin resolution to the selected link. One main queue owns the reference and callbacks.
        var ref: DNSServiceRef?
        let index = UInt32(interface?.index ?? 0)
        let error = DNSServiceResolve(&ref, 0, index, label, Self.service, "local.", {
            ref, _, link, code, _, target, port, _, _, context in
            guard let context, let ref else { return }
            let owner = Unmanaged<NearbySignpost>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                guard owner.lookup == ref else { return }
                guard code == 0, UInt16(bigEndian: port) == 22, let target,
                      let address = NearbySignpost.localHost(String(cString: target)) else { owner.lost(); return }
                owner.endLookup()
                owner.host = address
            }
        }, Unmanaged.passUnretained(self).toOpaque())
        guard error == 0, let ref else { lost(); return }
        lookup = ref
        guard DNSServiceSetDispatchQueue(ref, .main) == 0 else { lost(); return }
        // Retain the callback owner until the reference is closed, even if a sheet is torn down.
        timeout = Task { [self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            if lookup == ref { lost() }
        }
    }

    private func endLookup() {
        timeout?.cancel(); timeout = nil
        if let lookup { DNSServiceRefDeallocate(lookup); self.lookup = nil }
    }

    private func lost() { clear(); problem = say("Nearby.gone") }

    func clear() {
        generation &+= 1
        endLookup()
        selected = nil; host = nil; problem = nil
    }

    func netServiceDidPublish(_ sender: NetService) {
        guard sender === advert else { return }
        published = true
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        guard sender === advert else { return }
        hide(); problem = say("Nearby.publishFailed")
    }


}

struct NearbyMacPicker: View {
    let store: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var browser = NearbyMacBrowser()
    @State private var sign = NearbySignpost()
    @State private var checked: PeerCheck?
    @State private var saving = false
    @State private var verifying = false
    private let key = "nearby-add"

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                LiveFace(.noMacs, side: 40, toward: .init(dx: 1, dy: 0), once: "nearbyMacs")
                VStack(alignment: .leading, spacing: 3) {
                    Text(SettingsWords.findMacs).font(.title2.bold())
                    Text(SettingsWords.nearbyDetail).foregroundStyle(.secondary)
                }
            }
            Divider()
            if let peer = sign.selected {
                selection(peer)
            } else {
                Text(say("Nearby.instructions")).fixedSize(horizontal: false, vertical: true)
                results
                Divider()
                HStack {
                    if let name = sign.name {
                        if sign.published { Text(verbatim: name).font(.headline.monospacedDigit()) }
                        else { ProgressView().controlSize(.small) }
                        Spacer()
                        Button(say("Nearby.hide")) { sign.hide() }
                    } else {
                        Button(say("Nearby.show")) { sign.show(); browser.ownName = sign.name }
                            .disabled(store.model.isPreview || browser.denied)
                    }
                }
            }
            if let issue = sign.problem { Text(issue).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if sign.selected != nil { Button(say("Nearby.back")) { reset() }.disabled(saving) }
                Spacer()
                Button(SettingsWords.close) { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                if let peer = checked?.peer, checked?.isNew == true, let uuid = peer.uuid, let host = sign.host {
                    Button(SettingsWords.addMac) {
                        saving = true
                        Task {
                            defer { saving = false }
                            if await store.savePeer(key, id: nil, title: peer.title, hosts: [host], syncChats: false, expectedUUID: uuid) {
                                dismiss()
                            } else { reset(); sign.problem = say("Nearby.changed") }
                        }
                    }.buttonStyle(.borderedProminent).disabled(saving || verifying || !browser.peers.contains(where: { $0 == sign.selected }))
                }
            }
        }
        .padding(24).frame(width: 510).interactiveDismissDisabled(saving)
        .onAppear { if !store.model.isPreview { browser.start() } }
        .onDisappear { stop() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in stop() }
        .onChange(of: browser.peers) { _, peers in
            if !saving, let selected = sign.selected, !peers.contains(selected) { reset(); sign.problem = say("Nearby.gone") }
        }
    }

    @ViewBuilder private var results: some View {
        if browser.denied || browser.failed || !browser.searching {
            Text(browser.denied ? say("Nearby.permission") : say("Nearby.retryDetail"))
            Button(say("Nearby.retry")) { browser.start() }.disabled(store.model.isPreview)
        } else if browser.peers.isEmpty {
            Label(SettingsWords.looking, systemImage: "bonjour").foregroundStyle(.secondary)
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(browser.peers) { peer in
                        HStack {
                            Label(SettingsWords.quote(peer.label), systemImage: "desktopcomputer")
                            Spacer()
                            Button(say("Nearby.choose")) { sign.resolve(peer) }.disabled(verifying)
                        }
                    }
                }
            }.frame(height: min(148, 36 * CGFloat(browser.peers.count)))
        }
    }

    @ViewBuilder private func selection(_ peer: NearbyMacBrowser.Peer) -> some View {
        Label(SettingsWords.quote(peer.label), systemImage: "desktopcomputer").font(.headline)
        if let host = sign.host {
            Text(verbatim: host).textSelection(.enabled)
            if let checked {
                Text(checked.peer.title).font(.headline)
                Text(checked.isNew ? say("Nearby.confirm") : say("MacDiscovery.listed"))
            } else {
                Text(say("Nearby.checkDetail")).fixedSize(horizontal: false, vertical: true)
                if verifying { ProgressView().controlSize(.small) }
                else { Button(say("Nearby.check")) { verify(peer, host) }.buttonStyle(.borderedProminent) }
            }
        } else { ProgressView().controlSize(.small) }
    }

    private func verify(_ peer: NearbyMacBrowser.Peer, _ host: String) {
        guard !verifying, !store.model.isPreview else { return }
        verifying = true; sign.problem = nil
        let session = sign.generation
        Task {
            defer { verifying = false }
            let result = await store.run(key, "peer-add", ["hosts": .array([.string(host)]), "use_mac_name": true, "test_only": true], reloads: false)
            guard session == sign.generation, sign.selected == peer, sign.host == host else { return }
            guard let data = result?.data, let check = try? Wire.decode(PeerCheck.self, from: data),
                  check.peer.uuid?.isEmpty == false else { sign.problem = say("Nearby.noSSH"); return }
            checked = check
        }
    }

    private func reset() { checked = nil; sign.clear() }
    private func stop() { browser.stop(); sign.hide(); reset() }
}
