import SwiftUI

struct QuotaPopoverView: View {
    @ObservedObject var store: QuotaStore
    /// Masks the account email and session titles (used for public README screenshots).
    var redact: Bool = false
    @State private var showSettings: Bool = false
    @State private var copiedSlashQuota: Bool = false

    private var statusColor: Color {
        switch store.healthLevel {
        case .healthy: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            headerSection

            if let err = store.lastSyncError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                    Text(err)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            }

            if let sq = store.serverQuota, sq.ok {
                ForEach(sq.groups) { group in
                    ServerGroupCard(group: group)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Syncing live quota from Antigravity (/quota)…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .center)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
            }

            localActivityStrip

            if showSettings {
                settingsSection
            }

            Divider()

            footerActionsSection
        }
        .padding(.top, 24)
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
        .frame(width: 392)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 8) {
            Image(systemName: "bolt.shield.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(statusColor)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                    Text("Antigravity Quota")
                        .font(.system(size: 14, weight: .semibold))
                    if !redact, let tier = store.serverQuota?.tier, !tier.isEmpty {
                        Text(tier)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.blue)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.blue.opacity(0.12), in: Capsule())
                    }
                }

                HStack(spacing: 4) {
                    if let acc = store.serverQuota?.account, !acc.isEmpty {
                        Text(redact ? "you@example.com" : acc)
                            .lineLimit(1)
                        Text("•")
                    }
                    if store.isSyncingServer {
                        Text("Syncing /quota…")
                            .foregroundStyle(.blue)
                    } else if let d = store.lastSyncDate {
                        Text(redact ? "Synced just now" : "Synced \(d.formatted(date: .omitted, time: .shortened))")
                    } else {
                        Text("Not synced yet")
                    }
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                store.syncFromBackendNow(force: true)
            } label: {
                if store.isSyncingServer {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 16, height: 16)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12.5, weight: .semibold))
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(store.isSyncingServer)
            .help("Sync live quota from Antigravity backend now")
        }
    }

    // MARK: - Local 24h Telemetry Strip

    private var localActivityStrip: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("LOCAL MAC ACTIVITY (LAST 24H)")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(redact ? "42 turns (5h) • 120 turns (24h) • 85% cached" : "\(store.localTelemetry.turns5h) turns (5h) • \(store.localTelemetry.turns24h) turns (24h) • \(Int(round(store.localTelemetry.cacheHitRatio24h * 100)))% cached")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            if !store.localTelemetry.recentSessions.isEmpty {
                VStack(spacing: 4) {
                    ForEach(Array(store.localTelemetry.recentSessions.prefix(3).enumerated()), id: \.element.id) { idx, sess in
                        HStack(spacing: 6) {
                            Image(systemName: sess.isSubagent ? "gearshape.2.fill" : "bubble.left.and.bubble.right.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(sess.isSubagent ? .purple : .blue)
                                .frame(width: 13)
                            Text(redact ? ["Refactor the login flow", "Fix failing unit tests", "Write release notes"][idx % 3] : sess.title)
                                .font(.system(size: 10.5))
                                .lineLimit(1)
                            Spacer()
                            Text(redact ? ["64t", "18t", "9t"][idx % 3] : "\(sess.turns24h)t")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Text(redact ? ["412.0K", "96.5K", "23.1K"][idx % 3] : TokenFormatter.compact(sess.activeTokens24h))
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .frame(width: 44, alignment: .trailing)
                        }
                    }
                }
                .padding(7)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    // MARK: - Settings

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("PREFERENCES")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.secondary)

            VStack(spacing: 7) {
                HStack {
                    Text("Top Bar Display")
                        .font(.system(size: 11))
                    Spacer()
                    Picker("", selection: $store.displayMode) {
                        ForEach(MenuBarDisplayMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 215)
                    .controlSize(.small)
                }

                Stepper(value: $store.syncIntervalMinutes, in: 2...30, step: 1) {
                    HStack {
                        Text("Auto-Sync Every")
                            .font(.system(size: 11))
                        Spacer()
                        Text("\(store.syncIntervalMinutes) min")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    }
                }
                .controlSize(.small)

                Toggle("Launch at macOS Login", isOn: $store.launchAtLogin)
                    .font(.system(size: 11))
                    .controlSize(.small)
            }
            .padding(9)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    // MARK: - Footer

    private var footerActionsSection: some View {
        HStack(spacing: 8) {
            Button {
                store.copySlashQuotaCommand()
                copiedSlashQuota = true
                store.openLiveQuotaInTerminal()
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    copiedSlashQuota = false
                }
            } label: {
                Label(copiedSlashQuota ? "Copied /quota!" : "Open agy CLI", systemImage: "terminal")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    showSettings.toggle()
                }
            } label: {
                Image(systemName: showSettings ? "slider.horizontal.3" : "gearshape")
                    .font(.system(size: 12))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Configure menu bar text and sync frequency")

            Spacer()

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .font(.system(size: 11))
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
        }
    }
}

struct ServerGroupCard: View {
    let group: ServerQuotaGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: group.is_third_party ? "cube.transparent.fill" : "sparkles")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(group.is_third_party ? .purple : .blue)

                Text(group.name.uppercased())
                    .font(.system(size: 10.5, weight: .bold))

                if group.is_third_party {
                    Text("3rd Party")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.purple)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.purple.opacity(0.12), in: Capsule())
                }

                Spacer()
            }

            if !group.models_summary.isEmpty {
                Text(group.models_summary)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            VStack(spacing: 8) {
                ForEach(group.limits) { lim in
                    LimitProgressBarRow(limit: lim)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct LimitProgressBarRow: View {
    let limit: ServerQuotaLimit

    private var barColor: Color {
        if limit.remaining_pct <= 15.0 { return .red }
        if limit.remaining_pct <= 40.0 { return .orange }
        return .green
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(limit.label) Remaining")
                    .font(.system(size: 11, weight: .semibold))

                Spacer()

                if !limit.refresh_note.isEmpty {
                    Text(limit.refresh_note)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }

                Text(String(format: "%.2f%%", limit.remaining_pct))
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(barColor)
                    .frame(width: 58, alignment: .trailing)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.10))
                        .frame(height: 7)
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(4, geo.size.width * CGFloat(min(1.0, max(0.0, limit.remaining_pct / 100.0)))), height: 7)
                }
            }
            .frame(height: 7)
        }
    }
}
