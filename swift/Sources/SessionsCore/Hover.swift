import CoreGraphics
import Foundation

// Decides from the pointer position when the tray hover card opens and closes.
// Ported from hover.js. The tray's own mouse-enter does not fire reliably, so
// the caller polls the cursor and feeds each reading to tick(). Pure apart from
// the tracker's own state: `now` is passed in (epoch milliseconds).

public enum HoverAction: Equatable {
    case show
    case hide
}

public final class HoverTracker {
    private let openDelay: Double
    private let closeDelay: Double
    private let activeMs: Double
    private let idleMs: Double

    private var overSince: Double?
    private var outsideSince: Double?
    private var suppressed = false
    private var lastVisible = false

    public init(openDelay: Double = 250, closeDelay: Double = 300, activeMs: Double = 80, idleMs: Double = 200) {
        self.openDelay = openDelay
        self.closeDelay = closeDelay
        self.activeMs = activeMs
        self.idleMs = idleMs
    }

    /// True when `p` is inside `rect`, grown by `pad` on every side.
    public static func pointIn(_ rect: CGRect, _ p: CGPoint, pad: Double = 0) -> Bool {
        p.x >= rect.minX - pad && p.x <= rect.maxX + pad && p.y >= rect.minY - pad && p.y <= rect.maxY + pad
    }

    /// Returns .show, .hide or nil. `visible` includes a card that is still loading.
    public func tick(now: Double, cursor: CGPoint, icon: CGRect?, card: CGRect?, visible: Bool) -> HoverAction? {
        lastVisible = visible
        let onIcon = icon.map { $0.width > 0 && HoverTracker.pointIn($0, cursor, pad: 2) } ?? false
        if visible {
            overSince = nil
            let onCard = card.map { HoverTracker.pointIn($0, cursor, pad: 6) } ?? false
            if onIcon || onCard {
                outsideSince = nil
                return nil
            }
            let since = outsideSince ?? now
            outsideSince = since
            if now - since < closeDelay { return nil }
            outsideSince = nil
            return .hide
        }
        outsideSince = nil
        if !onIcon {
            overSince = nil
            suppressed = false
            return nil
        }
        if suppressed { return nil }
        let since = overSince ?? now
        overSince = since
        if now - since < openDelay { return nil }
        overSince = nil
        return .show
    }

    /// After a click: stay closed until the pointer has left the icon.
    public func suppress() {
        suppressed = true
        overSince = nil
    }

    public func reset() {
        overSince = nil
        outsideSince = nil
        suppressed = false
        lastVisible = false
    }

    /// Milliseconds until the next poll: fast while the card is up, the rest of
    /// the dwell while waiting to open, otherwise idle.
    public func nextTickIn(now: Double) -> Double {
        if lastVisible { return activeMs }
        if let since = overSince { return max(10, openDelay - (now - since)) }
        return idleMs
    }
}
