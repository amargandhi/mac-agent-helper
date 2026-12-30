import AppKit
import SwiftUI

extension View {
    /// A picker may take the keys into the popover, or they may stay on the table behind it.
    func keyboardPopover<Contents: View>(isPresented: Binding<Bool>, arrowEdge: Edge, @ViewBuilder content: @escaping () -> Contents) -> some View {
        endsWithEscape(isPresented)
            .popover(isPresented: isPresented, arrowEdge: arrowEdge) {
                content()
                    .onExitCommand { isPresented.wrappedValue = false }
                    .endsWithEscape(isPresented)
            }
    }

    /// Also respond to a cancel key equivalent when no control has focus.
    func endsWithEscape(_ isOpen: Binding<Bool>) -> some View {
        background {
            if isOpen.wrappedValue {
                PopoverEscape(isOpen: isOpen)
                Button("") { isOpen.wrappedValue = false }.keyboardShortcut(.cancelAction)
                    .buttonStyle(.plain).frame(width: 0, height: 0).opacity(0).focusable(false).accessibilityHidden(true)
            }
        }
    }
}

/// The table behind a popover may handle Escape before SwiftUI sees it. Only listen while open,
/// in the window containing this anchor. Menus, sheets and other windows keep their own keys.
struct PopoverEscape: NSViewRepresentable {
    let isOpen: Binding<Bool>
    func makeNSView(context: Context) -> Anchor { let v = Anchor(); v.isOpen = isOpen; return v }
    func updateNSView(_ v: Anchor, context: Context) { v.isOpen = isOpen }
    static func dismantleNSView(_ v: Anchor, coordinator: ()) { v.stop() }

    final class Anchor: NSView {
        var isOpen = Binding.constant(false)
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let handled = MainActor.assumeIsolated { self?.dismiss(for: event) == true }
                return handled ? nil : event
            }
        }

        func dismiss(for event: NSEvent) -> Bool {
            guard event.type == .keyDown, event.keyCode == 53,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  let window, event.window === window, window.isKeyWindow, window.attachedSheet == nil,
                  (window.firstResponder as? NSTextView)?.hasMarkedText() != true, isOpen.wrappedValue else { return false }
            isOpen.wrappedValue = false
            return true
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
