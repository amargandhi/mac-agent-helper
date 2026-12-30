import AppKit
import HelperCore
import Network
import SwiftUI
import Testing
import dnssd
@testable import AppUI

@MainActor @Suite struct NearbyMacPickerTests {
    @Test func onlySingleLocalHostLabelsCanBeConfirmed() {
        let longest = String(repeating: "a", count: 63)
        #expect(NearbySignpost.localHost("Office-Mac-7.LOCAL.") == "office-mac-7.local")
        #expect(NearbySignpost.localHost("x.local") == "x.local")
        #expect(NearbySignpost.localHost(longest + ".local") == longest + ".local")
        let invalid: [String?] = [
            nil, "", ".local", "mac", "mac.example", "mac.local..", "a.b.local", "127.0.0.1",
            "user@mac.local", " mac.local", "mac.local ", "-mac.local", "mac-.local",
            "mác.local", "mac\n.local", longest + "a.local"
        ]
        for host in invalid {
            #expect(NearbySignpost.localHost(host) == nil)
        }
    }

    @Test func saveRequiresTheSameNewMacThatWasChecked() {
        let add = PeerAdd(expectedUUID: "checked")
        #expect(add.accepts(uuid: "checked", isNew: true))
        #expect(!add.accepts(uuid: "changed", isNew: true))
        #expect(!add.accepts(uuid: "", isNew: true))
        #expect(!add.accepts(uuid: "checked", isNew: false))
        #expect(!PeerAdd(expectedUUID: "").accepts(uuid: "", isNew: true))
        #expect(PeerAdd(replacing: "existing").accepts(uuid: "existing", isNew: false))
    }

    @Test func denialAndRetryInvalidateThePreviousChoice() throws {
        var callbacks: [NearbyMacBrowser.Receive] = []
        let browser = NearbyMacBrowser { receive in
            callbacks.append(receive)
            return {}
        }
        browser.start()
        defer { browser.stop() }
        let old = try #require(callbacks.first)
        old(.results([.service(name: "MAH-123456", type: "_mah-pair._tcp", domain: "local.", interface: nil)]))
        let choice = try #require(browser.peers.first)
        old(.state(.waiting(.dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied)))))
        #expect(browser.denied && !browser.peers.contains(choice))
        browser.start()
        let current = try #require(callbacks.dropFirst().first)
        old(.state(.ready))
        old(.results([choice.endpoint]))
        #expect(browser.searching && !browser.denied && browser.peers.isEmpty)
        current(.results([choice.endpoint]))
        #expect(browser.peers == [choice])
    }

    @Test func previewSheetFitsAtItsIntendedWidth() throws {
        let store = SettingsStore(model: PanelPreview.busy.store.model, preview: .ready)
        try #require(store.model.isPreview)
        let host = NSHostingView(rootView: NearbyMacPicker(store: store))
        let size = host.intrinsicContentSize
        #expect(abs(size.width - 510) <= 1)
        #expect(size.height > 100 && size.height < 800)
    }
}
