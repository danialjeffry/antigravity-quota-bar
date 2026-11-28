import AppKit
import Foundation
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private let store = QuotaStore()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        popover.behavior = .transient
        popover.animates = true
        let hosting = NSHostingController(rootView: QuotaPopoverView(store: store))
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting

        store.onMenuBarNeedsUpdate = { [weak self] in
            self?.updateStatusButton()
        }

        store.startPolling()
        updateStatusButton()
    }

    private func updateStatusButton() {
        guard let button = statusItem.button else { return }

        let symbolName: String
        let tintColor: NSColor
        switch store.healthLevel {
        case .healthy:
            symbolName = "bolt.circle.fill"
            tintColor = .systemGreen
        case .warning:
            symbolName = "bolt.circle.fill"
            tintColor = .systemOrange
        case .critical:
            symbolName = "exclamationmark.triangle.fill"
            tintColor = .systemRed
        }

        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            .applying(.init(paletteColors: [tintColor]))
        let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Antigravity Quota")?
            .withSymbolConfiguration(config)
        img?.isTemplate = false

        button.image = img
        button.imagePosition = .imageLeading
        button.title = store.menuBarTitleText
        button.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        button.toolTip = store.menuBarTooltip
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        if popover.isShown {
            popover.performClose(sender)
        } else if let button = statusItem.button {
            store.refreshLocalTelemetry()
            // Trigger fresh sync if last sync is > 2 minutes old
            store.syncFromBackendNow(force: false)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

@main
struct AntigravityQuotaBarMain {
    static func main() {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--self-test") {
            let scanner = TranscriptUsageScanner()
            let singleDir: URL? = (idx + 1 < args.count) ? URL(fileURLWithPath: args[idx + 1]) : nil
            let snap = scanner.scanLocalTelemetry(singleConversationDir: singleDir)
            print("SELF_TEST_OK turns24h=\(snap.turns24h) cacheHit=\(Int(round(snap.cacheHitRatio24h * 100)))%")
            return
        }

        let app = NSApplication.shared
        let delegate = MainActor.assumeIsolated { AppDelegate() }
        app.delegate = delegate
        app.run()
    }
}
