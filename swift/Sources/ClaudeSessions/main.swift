import Foundation
import SessionsCore
if runPopupPreviewIfRequested() { exit(0) }
import AppKit

// Entry point: a menu bar app with no Dock icon and no app menu.
let app = NSApplication.shared
let controller = AppController()
app.delegate = controller
app.setActivationPolicy(.accessory)
withExtendedLifetime(controller) {
    app.run()
}
