import SwiftUI
import AppKit
import IPABrowserUI

@main
struct IPAToolApp: App {
    init() {
        // Lets the SwiftPM executable behave like a normal windowed app.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup("IPA Browser") {
            RootView().frame(minWidth: 900, minHeight: 600)
        }
    }
}
