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

/// Renders the real popover UI (with live data) to a PNG. Used for README screenshots:
///   AntigravityQuotaBar --screenshot docs/screenshot.png
@MainActor
func renderPopoverScreenshot(to url: URL) {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    let store = QuotaStore()
    store.refreshLocalTelemetry()
    store.syncFromBackendNow(force: true)

    // Wait (max 45s) for the live /quota sync to finish.
    let deadline = Date().addingTimeInterval(45)
    while store.isSyncingServer && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    }

    let root = QuotaPopoverView(store: store, redact: true)
        .background(Color(nsColor: .windowBackgroundColor))
    let hosting = NSHostingView(rootView: root)
    let size = hosting.fittingSize
    hosting.frame = NSRect(origin: .zero, size: size)

    let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = hosting
    window.orderFrontRegardless()
    RunLoop.main.run(until: Date().addingTimeInterval(0.6))
    hosting.layoutSubtreeIfNeeded()

    guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
        print("SCREENSHOT_FAILED: no bitmap rep")
        return
    }
    hosting.cacheDisplay(in: hosting.bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else {
        print("SCREENSHOT_FAILED: png encode")
        return
    }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    do {
        try png.write(to: url)
        print("SCREENSHOT_OK \(url.path) \(Int(size.width))x\(Int(size.height))")
    } catch {
        print("SCREENSHOT_FAILED: \(error.localizedDescription)")
    }
}

@main
struct AntigravityQuotaBarMain {
    static func main() {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--screenshot"), idx + 1 < args.count {
            let out = URL(fileURLWithPath: args[idx + 1])
            MainActor.assumeIsolated { renderPopoverScreenshot(to: out) }
            return
        }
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
