import SwiftUI

/// Only this window can start a visit. A second visible window keeps the shared model awake.
struct SetupSight: NSViewRepresentable {
    let guide: SetupGuide

    func makeNSView(context: Context) -> Watcher { Watcher(guide) }
    func updateNSView(_ view: Watcher, context: Context) {}

    final class Watcher: NSView {
        private let guide: SetupGuide
        init(_ guide: SetupGuide) { self.guide = guide; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let centre = NotificationCenter.default
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                         NSWindow.didDeminiaturizeNotification] {
                centre.removeObserver(self, name: name, object: nil)
                if let window { centre.addObserver(self, selector: #selector(check), name: name, object: window) }
            }
            check()
        }

        @objc private func check() {
            guide.sight(ordered: window?.isVisible == true, minimised: window?.isMiniaturized == true,
                        visible: window?.occlusionState.contains(.visible) == true)
        }
    }
}
