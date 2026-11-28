import Foundation

// MARK: - Live Server Quota Models (from `agy` `/quota`)

struct ServerQuotaLimit: Codable, Sendable, Identifiable {
    var id: String { key }
    let key: String          // "five_hour", "daily", "weekly"
    let label: String        // "5-Hour", "Daily", "Weekly"
    let full_label: String
    let remaining_pct: Double
    let used_pct: Double
    let refresh_note: String
}

struct ServerQuotaGroup: Codable, Sendable, Identifiable {
    let id: String
    let name: String
    let is_third_party: Bool
    let models_summary: String
    let limits: [ServerQuotaLimit]

    func limit(forKey key: String) -> ServerQuotaLimit? {
        limits.first { $0.key == key }
    }
}

struct ServerQuotaPayload: Codable, Sendable {
    let ok: Bool
    let synced_at: String
    let account: String
    let tier: String
    let cli_version: String
    let groups: [ServerQuotaGroup]
    let error: String?

    var primaryGeminiGroup: ServerQuotaGroup? {
        groups.first { !$0.is_third_party } ?? groups.first
    }

    var thirdPartyGroup: ServerQuotaGroup? {
        groups.first { $0.is_third_party }
    }

    var lowestRemainingPercent: Double? {
        let all = groups.flatMap { $0.limits.map(\.remaining_pct) }
        return all.min()
    }

    var geminiLowestRemainingPercent: Double? {
        primaryGeminiGroup?.limits.map(\.remaining_pct).min()
    }
}

// MARK: - Local Session Telemetry Models (Supplementary 24h Activity)

struct TurnUsageEvent: Sendable {
    let timestamp: Date
    let model: String
    let inputTokens: Int
    let cacheReadTokens: Int
    let outputTokens: Int

    var activeTokens: Int { inputTokens + outputTokens }
}

struct SessionUsageRow: Identifiable, Sendable {
    var id: String { conversationId }
    let conversationId: String
    let title: String
    let isSubagent: Bool
    let lastActive: Date
    let turns24h: Int
    let activeTokens24h: Int
}

struct LocalTelemetrySnapshot: Sendable {
    let scannedConversations: Int
    let turns5h: Int
    let turns24h: Int
    let activeTokens24h: Int
    let cacheHitRatio24h: Double
    let latestTurnAt: Date?
    let recentSessions: [SessionUsageRow]

    static let empty = LocalTelemetrySnapshot(
        scannedConversations: 0,
        turns5h: 0,
        turns24h: 0,
        activeTokens24h: 0,
        cacheHitRatio24h: 0,
        latestTurnAt: nil,
        recentSessions: []
    )
}

private struct RawTranscriptLine: Decodable {
    let type: String?
    let created_at: String?
    let model: String?
    let input_tokens: Int?
    let cache_read_tokens: Int?
    let output_tokens: Int?
    let content: String?
}

final class TranscriptUsageScanner {
    private struct CachedConv {
        let size: UInt64
        let mtime: TimeInterval
        let title: String
        let isSubagent: Bool
        let turns: [TurnUsageEvent]
    }

    private var cache: [String: CachedConv] = [:]
    private let isoBasic: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private let decoder = JSONDecoder()

    func scanLocalTelemetry(singleConversationDir: URL? = nil, now: Date = Date()) -> LocalTelemetrySnapshot {
        let fm = FileManager.default
        var files: [(String, URL)] = []

        if let single = singleConversationDir {
            let u = single.appendingPathComponent(".system_generated/logs/transcript.jsonl")
            if fm.fileExists(atPath: u.path) {
                files.append((single.lastPathComponent, u))
            }
        } else {
            let home = fm.homeDirectoryForCurrentUser
            let roots = [
                home.appendingPathComponent(".gemini/antigravity-cli/brain", isDirectory: true),
                home.appendingPathComponent(".gemini/antigravity/brain", isDirectory: true),
            ]
            for root in roots where fm.fileExists(atPath: root.path) {
                if let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    for dir in entries {
                        let u = dir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
                        if fm.fileExists(atPath: u.path) {
                            files.append((dir.lastPathComponent, u))
                        }
                    }
                }
            }
        }

        let cutoff24h = now.addingTimeInterval(-24 * 3600)
        let cutoff5h = now.addingTimeInterval(-5 * 3600)

        var turns5h = 0
        var turns24h = 0
        var inTok24h = 0
        var cacheTok24h = 0
        var outTok24h = 0
        var latestTurn: Date? = nil
        var sessions: [SessionUsageRow] = []
        var validCount = 0

        for (convId, url) in files {
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let mtime = attrs[.modificationDate] as? Date,
                  let sizeNum = attrs[.size] as? NSNumber else { continue }
            if mtime < cutoff24h.addingTimeInterval(-12 * 3600) { continue }

            let size = sizeNum.uint64Value
            let mtimeSec = mtime.timeIntervalSince1970
            let parsed: CachedConv
            if let hit = cache[url.path], hit.size == size && hit.mtime == mtimeSec {
                parsed = hit
            } else if let fresh = parseFile(convId: convId, url: url, size: size, mtime: mtime) {
                cache[url.path] = fresh
                parsed = fresh
            } else {
                continue
            }

            validCount += 1
            var sTurns24h = 0
            var sActive24h = 0
            var sLast = mtime

            for t in parsed.turns {
                if latestTurn == nil || t.timestamp > latestTurn! {
                    latestTurn = t.timestamp
                }
                if t.timestamp > sLast { sLast = t.timestamp }
                if t.timestamp >= cutoff5h { turns5h += 1 }
                if t.timestamp >= cutoff24h {
                    turns24h += 1
                    inTok24h += t.inputTokens
                    cacheTok24h += t.cacheReadTokens
                    outTok24h += t.outputTokens
                    sTurns24h += 1
                    sActive24h += t.activeTokens
                }
            }

            if sTurns24h > 0 {
                sessions.append(
                    SessionUsageRow(
                        conversationId: convId,
                        title: parsed.title,
                        isSubagent: parsed.isSubagent,
                        lastActive: sLast,
                        turns24h: sTurns24h,
                        activeTokens24h: sActive24h
                    )
                )
            }
        }

        sessions.sort { $0.lastActive > $1.lastActive }
        let denom = Double(inTok24h + cacheTok24h)
        let hitRatio = denom > 0 ? Double(cacheTok24h) / denom : 0.0

        return LocalTelemetrySnapshot(
            scannedConversations: validCount,
            turns5h: turns5h,
            turns24h: turns24h,
            activeTokens24h: inTok24h + outTok24h,
            cacheHitRatio24h: hitRatio,
            latestTurnAt: latestTurn,
            recentSessions: Array(sessions.prefix(4))
        )
    }

    private func parseDate(_ s: String?) -> Date? {
        guard let s = s, !s.isEmpty else { return nil }
        return isoBasic.date(from: s) ?? isoFrac.date(from: s)
    }

    private func parseFile(convId: String, url: URL, size: UInt64, mtime: Date) -> CachedConv? {
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
              let content = String(data: data, encoding: .utf8) else { return nil }

        var title: String? = nil
        var isSubagent = false
        var turns: [TurnUsageEvent] = []

        content.enumerateLines { line, _ in
            let isPlanner = line.contains("\"PLANNER_RESPONSE\"")
            let needTitle = title == nil && (line.contains("\"USER_INPUT\"") || line.contains("\"SYSTEM_MESSAGE\""))
            if !isPlanner && !needTitle { return }

            guard let d = line.data(using: .utf8),
                  let obj = try? self.decoder.decode(RawTranscriptLine.self, from: d) else { return }

            let ts = self.parseDate(obj.created_at) ?? mtime
            if title == nil, let txt = obj.content {
                if obj.type == "SYSTEM_MESSAGE" && txt.contains("sender=") {
                    isSubagent = true
                }
                title = Self.cleanTitle(txt)
            }
            if obj.type == "PLANNER_RESPONSE" {
                let i = obj.input_tokens ?? 0
                let c = obj.cache_read_tokens ?? 0
                let o = obj.output_tokens ?? 0
                if i > 0 || c > 0 || o > 0 {
                    turns.append(TurnUsageEvent(timestamp: ts, model: obj.model ?? "unknown", inputTokens: i, cacheReadTokens: c, outputTokens: o))
                }
            }
        }

        return CachedConv(
            size: size,
            mtime: mtime.timeIntervalSince1970,
            title: title ?? "Session \(convId.prefix(8))",
            isSubagent: isSubagent,
            turns: turns
        )
    }

    private static func cleanTitle(_ raw: String) -> String? {
        if let s = raw.range(of: "<USER_REQUEST>"),
           let e = raw.range(of: "</USER_REQUEST>"),
           s.upperBound < e.lowerBound {
            let inner = raw[s.upperBound..<e.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\n", with: " ")
            if !inner.isEmpty { return String(inner.prefix(42)) }
        }
        if raw.contains("MOOMOO 24/7 OVERSEER") || raw.contains("Overseer Cycle") {
            return "Moomoo 24/7 Overseer"
        }
        return nil
    }
}
