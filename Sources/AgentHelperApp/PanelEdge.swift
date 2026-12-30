import AppKit
import QuartzCore
import SwiftUI

/// Moves the lower edge of a window on one spring, the same as `Motion.move`, so the panel's edge goes with the rows inside it. Sent somewhere new half way it keeps its speed.
/// Its clock is there only while the edge moves.
@MainActor final class PanelEdge: NSObject {
    private weak var window: NSWindow?
    private var link: CADisplayLink?, height = 0.0, speed = 0.0, to = 0.0, top = NSPoint.zero, late = 0.0
    static func spring(isTurn: Bool) -> Spring { Spring(duration: isTurn ? 0.18 : 0.3, bounce: 0) }
    private var spring = PanelEdge.spring(isTurn: false)
    init(_ w: NSWindow) { window = w }
    var isMoving: Bool { link != nil }
    /// `top` is the upper left corner, which stays where it is.
    func go(to h: CGFloat, top: NSPoint, animated: Bool, isTurn: Bool = false) {
        guard let window else { return }
        self.top = top; to = h; spring = Self.spring(isTurn: isTurn)
        guard animated, window.isVisible, let view = window.contentView else { stop(); height = h; place(); return }
        if link == nil { height = window.frame.height; speed = 0; late = h < height ? CACurrentMediaTime() : 0; let l = view.displayLink(target: self, selector: #selector(tick)); l.add(to: .main, forMode: .common); link = l }
    }
    func stop() { link?.invalidate(); link = nil; speed = 0; late = 0 }
    @objc private func tick(_ l: CADisplayLink) {
        var dt = min(max(l.targetTimestamp - l.timestamp, 1 / 240), 1 / 30)
        // The rows started to close when this was asked for, a frame or two before the first tick. The edge makes that up at once, or it stands under them with nothing in between.
        if late > 0 { dt = min(max(dt, l.targetTimestamp - late), 1 / 15); late = 0 }
        spring.update(value: &height, velocity: &speed, target: to, deltaTime: dt)
        if abs(height - to) < 0.5, abs(speed) < 20 { height = to; stop() }
        place()
    }
    private func place() {
        let h = (height * 2).rounded() / 2, f = NSRect(x: top.x, y: top.y - h, width: window?.frame.width ?? 0, height: h)
        if let window, window.frame != f { window.setFrame(f, display: false) }
    }
}
