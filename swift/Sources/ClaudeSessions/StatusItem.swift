import AppKit
import SwiftUI
import SessionsCore

// The menu bar icon and the popup window, ported from tray-icon.js and the
// window part of popup.js. Main-thread only, like the AppKit code around it.

/// What the menu bar icon shows. Mirrors tray-icon.js.
///
/// - `state` is the colour to draw. With a badge it is the most urgent state
///   among the sessions (needs, error or done). Without one it is `.working`
///   when any session works, and anything else gives a gray dot. nil means no
///   sessions: a gray ring.
/// - `badge` counts the sessions that need you, failed or finished. Above 9 it reads "9+".
/// - `dnd` marks do-not-disturb. tray-icon.js has no such mark, so this is an addition.
struct TrayIcon: Equatable {
    var state: SessionState?
    var badge: Int
    var dnd: Bool
}

/// Draws the tray icon into an NSImage, as tray-icon.js does with its PNGs.
/// The colours are kept, so the image is not a template.
enum TrayIconRenderer {
    static let size: CGFloat = 18

    private enum Shape { case square, dot, ring }

    private struct Spec {
        var shape: Shape
        var color: NSColor
        var text: String?
    }

    private static func rgb(_ r: Int, _ g: Int, _ b: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
    }

    private static let needs = rgb(245, 158, 11)
    private static let error = rgb(239, 68, 68)
    private static let done = rgb(34, 197, 94)
    private static let working = rgb(59, 130, 246)
    private static let idle = rgb(156, 163, 175)

    /// 5x7 glyphs, one byte per row, as tray-icon.js has them.
    private static let glyphs: [Character: [UInt8]] = [
        "0": [0x0E, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0E],
        "1": [0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E],
        "2": [0x0E, 0x11, 0x01, 0x0E, 0x10, 0x10, 0x1F],
        "3": [0x0E, 0x11, 0x01, 0x0E, 0x01, 0x11, 0x0E],
        "4": [0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02],
        "5": [0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E],
        "6": [0x0E, 0x10, 0x10, 0x1E, 0x11, 0x11, 0x0E],
        "7": [0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08],
        "8": [0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E],
        "9": [0x0E, 0x11, 0x11, 0x0F, 0x01, 0x01, 0x0E],
        "+": [0x00, 0x04, 0x04, 0x1F, 0x04, 0x04, 0x00],
    ]
    private static let glyphW = 5
    private static let glyphH = 7

    static func image(for icon: TrayIcon) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            draw(icon, in: rect)
            return true
        }
        image.isTemplate = false
        return image
    }

    private static func spec(_ icon: TrayIcon) -> Spec {
        if icon.badge > 0 {
            let color: NSColor
            switch icon.state {
            case .needs: color = needs
            case .error: color = error
            case .working: color = working
            case .idle: color = idle
            case .done, .ended, nil: color = done
            }
            return Spec(shape: .square, color: color, text: icon.badge > 9 ? "9+" : String(icon.badge))
        }
        if let state = icon.state {
            return Spec(shape: .dot, color: state == .working ? working : idle, text: nil)
        }
        return Spec(shape: .ring, color: idle, text: nil)
    }

    private static func draw(_ icon: TrayIcon, in rect: NSRect) {
        let s = spec(icon)
        let c = size / 2
        s.color.setFill()
        s.color.setStroke()
        switch s.shape {
        case .square:
            let r = size * 0.22
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
        case .dot:
            let r = size * 0.34
            NSBezierPath(ovalIn: NSRect(x: c - r, y: c - r, width: 2 * r, height: 2 * r)).fill()
        case .ring:
            // Ring between radius r - w and r, as in tray-icon.js: stroke centred half a width inside.
            let w = max(1.5, size * 0.11)
            let r = size * 0.34 - w / 2
            let path = NSBezierPath(ovalIn: NSRect(x: c - r, y: c - r, width: 2 * r, height: 2 * r))
            path.lineWidth = w
            path.stroke()
        }
        if let text = s.text { drawText(text) }
        if icon.dnd { drawDnd() }
    }

    /// White glyphs on the pixel grid, centred, one point per glyph pixel (the 1x layout of tray-icon.js).
    private static func drawText(_ text: String) {
        let chars = text.compactMap { ch -> [UInt8]? in glyphs[ch] }
        guard !chars.isEmpty else { return }
        let n = Int(size)
        let scale = max(1, n / 16)
        let w = (chars.count * (glyphW + 1) - 1) * scale
        let h = glyphH * scale
        let x0 = (n - w) / 2
        let y0 = (n - h) / 2
        NSColor.white.setFill()
        for (k, rows) in chars.enumerated() {
            for row in 0..<glyphH {
                for col in 0..<glyphW where rows[row] & (1 << (glyphW - 1 - col)) != 0 {
                    for sy in 0..<scale {
                        for sx in 0..<scale {
                            let x = x0 + (k * (glyphW + 1) + col) * scale + sx
                            let yTop = y0 + row * scale + sy // top-down, as in the JS
                            NSBezierPath(rect: NSRect(x: x, y: n - yTop - 1, width: 1, height: 1)).fill()
                        }
                    }
                }
            }
        }
    }

    /// A small disc in the bottom-right corner: white with a dark rim.
    private static func drawDnd() {
        let d: CGFloat = 6
        let rect = NSRect(x: size - d, y: 0, width: d, height: d)
        let path = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
        NSColor.white.setFill()
        path.fill()
        NSColor(white: 0.15, alpha: 1).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

/// A borderless panel that can become key (for the rename and alias fields),
/// and reports Escape.
final class PopupPanel: NSPanel {
    var onEscape: (() -> Void)?
    /// Sees every key press before the window's controls do; true means it was used.
    var onKey: ((NSEvent, _ typing: Bool) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey?(event, firstResponder is NSText) == true { return }
        super.sendEvent(event)
    }
}

/// Owns the status item and the popup window. The popup is a borderless
/// non-activating panel hosting `PopupView`, placed under the icon.
final class StatusController {
    /// Called on each change of popup visibility.
    var onPopupVisibilityChanged: ((Bool) -> Void)?
    /// Called after a right-click on the icon. The popup is dismissed first.
    var onRightClick: (() -> Void)?

    private let store: PopupStore
    private var popupWidth: CGFloat { store.cardWidth + 2 * popupFramePadding }
    private static let gap: CGFloat = 4   // between the menu bar and the popup
    private static let margin: CGFloat = 8

    private let statusItem: NSStatusItem
    private let panel: PopupPanel
    private let hosting: NSHostingView<PopupView>
    private var outsideMonitor: Any?
    private var lastIcon: TrayIcon?

    init(store: PopupStore) {
        self.store = store
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        hosting = NSHostingView(rootView: PopupView(store: store))
        hosting.frame = NSRect(x: 0, y: 0, width: popupCardWidth + 2 * popupFramePadding, height: 200)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor

        panel = PopupPanel(
            contentRect: NSRect(x: 0, y: 0, width: popupCardWidth + 2 * popupFramePadding, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isMovable = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .utilityWindow
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = hosting
        panel.onEscape = { [weak self] in self?.dismissPopup() }
        // Next turn of the run loop, when SwiftUI has laid out the new size.
        store.onResize = { [weak self] in DispatchQueue.main.async { self?.resizePopup(toFit: true) } }
        panel.onKey = { [weak store] event, typing in
            guard let store else { return false }
            let flags = event.modifierFlags.intersection([.command, .control, .option])
            let chars = event.charactersIgnoringModifiers ?? ""
            if flags == .command, chars == "f" { return store.handleKey(.find, typing: typing) }
            guard flags.isEmpty else { return false }
            switch event.keyCode {
            case 126: return store.handleKey(.up, typing: typing)
            case 125: return store.handleKey(.down, typing: typing)
            case 123: return store.handleKey(.left, typing: typing)
            case 124: return store.handleKey(.right, typing: typing)
            case 36, 76: return store.handleKey(.enter, typing: typing)
            default: return chars == "/" ? store.handleKey(.slash, typing: typing) : false
            }
        }

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(iconClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
        }
    }

    var isPopupShown: Bool { panel.isVisible }

    /// Frame of the icon in screen coordinates, nil before the icon has a window.
    var statusItemFrameOnScreen: NSRect? {
        guard let button = statusItem.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    /// Sets the icon and its tooltip. Redraws only when the icon changes.
    func update(icon: TrayIcon, tooltip: String) {
        if icon != lastIcon || statusItem.button?.image == nil {
            statusItem.button?.image = TrayIconRenderer.image(for: icon)
            lastIcon = icon
        }
        statusItem.button?.toolTip = tooltip
    }

    func togglePopup() {
        if isPopupShown { dismissPopup() } else { showPopup() }
    }

    func showPopup() {
        guard !isPopupShown, statusItemFrameOnScreen != nil else { return }
        resizePopup(toFit: true)
        // A menu bar app is not active, so the panel is made key without activating the app.
        panel.makeKeyAndOrderFront(nil)
        installOutsideMonitor()
        onPopupVisibilityChanged?(true)
    }

    func dismissPopup() {
        guard isPopupShown else { return }
        panel.orderOut(nil)
        removeOutsideMonitor()
        onPopupVisibilityChanged?(false)
    }

    /// Sizes the popup under the icon. toFit true sizes it to the content, up to
    /// the space below the menu bar. toFit false gives the whole space, for lists
    /// that scroll. Does nothing before the icon is placed on screen.
    func resizePopup(toFit: Bool) {
        guard let anchor = statusItemFrameOnScreen else { return }
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: anchor.midX, y: anchor.midY)) }
            ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }

        let top = anchor.minY - Self.gap
        let maxHeight = max(80, top - visible.minY - Self.margin)
        var height = maxHeight
        if toFit {
            hosting.frame.size.width = popupWidth
            let fit = hosting.fittingSize.height
            height = min(max(fit, 80), maxHeight)
        }
        let left = isPopupShown ? panel.frame.maxX - popupWidth : anchor.midX - popupWidth / 2
        let x = min(max(left, visible.minX + Self.margin),
                    visible.maxX - popupWidth - Self.margin)
        let frame = NSRect(x: x, y: top - height, width: popupWidth, height: height)
        panel.setFrame(frame, display: true)
        hosting.frame = NSRect(x: 0, y: 0, width: popupWidth, height: height)
    }

    @objc private func iconClicked(_ sender: Any?) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            dismissPopup()
            onRightClick?()
        } else {
            togglePopup()
        }
    }

    /// Clicks outside the app close the popup. Clicks on the icon never reach
    /// this monitor, since they land in this app.
    private func installOutsideMonitor() {
        guard outsideMonitor == nil else { return }
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            self?.dismissPopup()
        }
    }

    private func removeOutsideMonitor() {
        if let monitor = outsideMonitor {
            NSEvent.removeMonitor(monitor)
            outsideMonitor = nil
        }
    }
}
