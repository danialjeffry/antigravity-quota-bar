import AppKit
import Combine
import Foundation

enum MenuBarDisplayMode: String, CaseIterable, Identifiable {
    case geminiBoth = "gemini_both"
    case gemini5h = "gemini_5h"
    case geminiWeekly = "gemini_weekly"
    case geminiAndThirdParty = "gem_and_3p"
    case iconOnly = "icon_only"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .geminiBoth: return "5h + Weekly (e.g. 59% · W:30%)"
        case .gemini5h: return "Gemini 5-Hour Left %"
        case .geminiWeekly: return "Gemini Weekly Left %"
        case .geminiAndThirdParty: return "Gemini + Claude/GPT Weekly"
        case .iconOnly: return "Icon Only"
        }
    }
}

enum QuotaHealthLevel {
    case healthy
    case warning
    case critical

    var statusText: String {
        switch self {
        case .healthy: return "Healthy"
        case .warning: return "Moderate"
        case .critical: return "Low Quota"
        }
    }
}

@MainActor
final class QuotaStore: ObservableObject {
    @Published private(set) var serverQuota: ServerQuotaPayload? = nil
    @Published private(set) var localTelemetry: LocalTelemetrySnapshot = .empty
    @Published private(set) var isSyncingServer: Bool = false
    @Published private(set) var lastSyncDate: Date? = nil
    @Published private(set) var lastSyncError: String? = nil

    @Published var displayMode: MenuBarDisplayMode {
        didSet {
            UserDefaults.standard.set(displayMode.rawValue, forKey: "displayMode_v2")
            onMenuBarNeedsUpdate?()
        }
    }
    @Published var syncIntervalMinutes: Int {
        didSet {
            UserDefaults.standard.set(syncIntervalMinutes, forKey: "syncIntervalMinutes")
            restartTimers()
        }
    }
    @Published var launchAtLogin: Bool {
        didSet {
            updateLaunchAgent(enabled: launchAtLogin)
        }
    }

    var onMenuBarNeedsUpdate: (() -> Void)?

    private let scanner = TranscriptUsageScanner()
    private var localTimer: Timer?
    private var serverTimer: Timer?
    private var lastObservedTurnAt: Date? = nil
    private var lastServerFetchTriggeredAt: Date = .distantPast

    init() {
        let savedMode = UserDefaults.standard.string(forKey: "displayMode_v2") ?? MenuBarDisplayMode.geminiBoth.rawValue
        self.displayMode = MenuBarDisplayMode(rawValue: savedMode) ?? .geminiBoth

        let savedMins = UserDefaults.standard.integer(forKey: "syncIntervalMinutes")
        self.syncIntervalMinutes = savedMins > 0 ? savedMins : 5

        self.launchAtLogin = Self.isLaunchAgentInstalled()

        loadCachedServerQuota()
    }

    func startPolling() {
        refreshLocalTelemetry()
        syncFromBackendNow(force: true)
        restartTimers()
    }

    private func restartTimers() {
        localTimer?.invalidate()
        serverTimer?.invalidate()

        // Fast 15s local check; if new turns occurred and >=90s passed since last backend sync, auto-sync!
        localTimer = Timer.scheduledTimer(withTimeInterval: 15.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshLocalTelemetry()
            }
        }

        let sec = TimeInterval(max(2, syncIntervalMinutes) * 60)
        serverTimer = Timer.scheduledTimer(withTimeInterval: sec, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.syncFromBackendNow(force: false)
            }
        }
    }

    func refreshLocalTelemetry() {
        let snap = scanner.scanLocalTelemetry()
        self.localTelemetry = snap

        if let newest = snap.latestTurnAt {
            if let prev = lastObservedTurnAt, newest > prev {
                // An AI turn completed since last check — trigger a debounced backend sync if >=90s since last sync
                if Date().timeIntervalSince(lastServerFetchTriggeredAt) >= 90 {
                    syncFromBackendNow(force: false)
                }
            }
            lastObservedTurnAt = newest
        }
        onMenuBarNeedsUpdate?()
    }

    func syncFromBackendNow(force: Bool = true) {
        if isSyncingServer { return }
        if !force && Date().timeIntervalSince(lastServerFetchTriggeredAt) < 60 { return }

        isSyncingServer = true
        lastServerFetchTriggeredAt = Date()
        onMenuBarNeedsUpdate?()

        let scriptPath = Self.resolveFetcherScriptPath()

        Task.detached(priority: .utility) {
            let result = Self.runFetcherScript(at: scriptPath)
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                self.isSyncingServer = false
                switch result {
                case .success(let payload):
                    if payload.ok {
                        self.serverQuota = payload
                        self.lastSyncDate = Date()
                        self.lastSyncError = nil
                        self.saveCachedServerQuota(payload)
                    } else {
                        self.lastSyncError = payload.error ?? "Failed to read /quota"
                    }
                case .failure(let err):
                    self.lastSyncError = err.localizedDescription
                }
                self.onMenuBarNeedsUpdate?()
            }
        }
    }

    private static func resolveFetcherScriptPath() -> String {
        if let bundled = Bundle.main.path(forResource: "fetch_agy_quota", ofType: "py") {
            return bundled
        }
        return "/Users/danial/agy-quota-bar/scripts/fetch_agy_quota.py"
    }

    nonisolated private static func runFetcherScript(at path: String) -> Result<ServerQuotaPayload, Error> {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = [path]

        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["HOME"] = home
        env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        proc.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
            proc.waitUntilExit()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            if data.isEmpty {
                let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "Empty output from agy"
                return .failure(NSError(domain: "QuotaSync", code: 1, userInfo: [NSLocalizedDescriptionKey: String(errStr.prefix(140))]))
            }
            let decoded = try JSONDecoder().decode(ServerQuotaPayload.self, from: data)
            return .success(decoded)
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Computed Status & Menu Bar Title

    var healthLevel: QuotaHealthLevel {
        guard let lowest = serverQuota?.geminiLowestRemainingPercent ?? serverQuota?.lowestRemainingPercent else {
            return .healthy
        }
        if lowest <= 15.0 { return .critical }
        if lowest <= 40.0 { return .warning }
        return .healthy
    }

    var menuBarTitleText: String {
        guard let sq = serverQuota, sq.ok else {
            return isSyncingServer ? " …" : " --%"
        }
        let gem = sq.primaryGeminiGroup
        let gem5h = gem?.limit(forKey: "five_hour") ?? gem?.limit(forKey: "daily")
        let gemWk = gem?.limit(forKey: "weekly")
        let tpWk = sq.thirdPartyGroup?.limit(forKey: "weekly")

        switch displayMode {
        case .geminiBoth:
            if let h = gem5h, let w = gemWk {
                return String(format: " %.0f%% · W:%.0f%%", h.remaining_pct, w.remaining_pct)
            } else if let w = gemWk {
                return String(format: " W:%.0f%%", w.remaining_pct)
            }
            return ""
        case .gemini5h:
            if let h = gem5h {
                return String(format: " %.1f%%", h.remaining_pct)
            }
            return ""
        case .geminiWeekly:
            if let w = gemWk {
                return String(format: " %.1f%%", w.remaining_pct)
            }
            return ""
        case .geminiAndThirdParty:
            let gStr = gemWk.map { String(format: "G:%.0f%%", $0.remaining_pct) } ?? "G:--"
            let cStr = tpWk.map { String(format: "3P:%.0f%%", $0.remaining_pct) } ?? "3P:--"
            return " \(gStr) \(cStr)"
        case .iconOnly:
            return ""
        }
    }

    var menuBarTooltip: String {
        guard let sq = serverQuota, sq.ok else {
            return "Antigravity Quota — Syncing..."
        }
        var parts: [String] = []
        for g in sq.groups {
            let lims = g.limits.map { String(format: "%@: %.1f%% left", $0.label, $0.remaining_pct) }.joined(separator: ", ")
            parts.append("\(g.name) (\(lims))")
        }
        return parts.joined(separator: " | ")
    }

    func openLiveQuotaInTerminal() {
        let script = """
        tell application "Terminal"
            activate
            do script "export PATH=\\"$HOME/.local/bin:$PATH\\"; agy"
        end tell
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]
        try? proc.run()
    }

    func copySlashQuotaCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("/quota", forType: .string)
    }

    // MARK: - Local Cache Persistence

    private static var cacheFileURL: URL {
        let appSup = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSup.appendingPathComponent("AntigravityQuotaBar/latest_quota.json")
    }

    private func loadCachedServerQuota() {
        guard let data = try? Data(contentsOf: Self.cacheFileURL),
              let decoded = try? JSONDecoder().decode(ServerQuotaPayload.self, from: data),
              decoded.ok else { return }
        self.serverQuota = decoded
        if let attrs = try? FileManager.default.attributesOfItem(atPath: Self.cacheFileURL.path),
           let mtime = attrs[.modificationDate] as? Date {
            self.lastSyncDate = mtime
        }
    }

    private func saveCachedServerQuota(_ payload: ServerQuotaPayload) {
        let url = Self.cacheFileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: - LaunchAgent

    private static var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/com.danial.antigravity-quota-bar.plist")
    }

    private static func isLaunchAgentInstalled() -> Bool {
        FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    private func updateLaunchAgent(enabled: Bool) {
        let url = Self.launchAgentURL
        if !enabled {
            try? FileManager.default.removeItem(at: url)
            return
        }
        guard let execPath = Bundle.main.executablePath else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "Label": "com.danial.antigravity-quota-bar",
            "ProgramArguments": [execPath],
            "RunAtLoad": true,
            "KeepAlive": false,
            "ProcessType": "Interactive",
        ]
        if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

enum TokenFormatter {
    static func compact(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000.0)
        }
        return "\(count)"
    }
}
