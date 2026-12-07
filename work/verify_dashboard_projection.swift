import Foundation

@main enum DashboardProjectionChecks {
    static func main() throws {
        let date = Calendar8.iso.date(from: "2026-12-07")!
        let yesterday = Calendar8.key(Calendar8.day(date, -1)), today = Calendar8.key(date)
        var snapshot = Snapshot(updated: date.timeIntervalSince1970, reportAt: nil, remaining: 0, issues: [],
                                codexAvailable: true, antiLive: true, antiAvailable: true,
                                leaderboardRank: nil, leaderboardDay: nil, balances: nil,
                                extraDays: ["cursor": [today: ["a": 30]], "custom": [today: ["x": 1]]],
                                models: [today: [["gpt-a": 8], [:]]],
                                days: [yesterday: [2, 3], today: [10, 11]],
                                tokenParts: [today: ["codex": [1, 2, 3]]])
        let chart = snapshot.chart(ending: date.addingTimeInterval(3600), weeks: 26)
        precondition(chart === snapshot.chart(ending: date.addingTimeInterval(86399), weeks: 26))
        precondition(chart.dates.count == 182 && chart.bars.count == 14)
        precondition(chart.heatTotals[chart.todayIndex] == 52)
        precondition(chart.bars.last?.amounts.reduce(0,+) == 51)
        precondition(chart.heatTotals[(chart.todayIndex + 1)...].allSatisfy { $0 == 0 })
        precondition(chart.index(of: date.addingTimeInterval(-0.1)) == chart.todayIndex - 1)
        precondition(chart.index(of: chart.first.addingTimeInterval(-0.1)) == nil)
        precondition(chart.rarities.filter { $0 != .none } == [.below, .below])
        precondition(UsageRarity.forTokens(.min) == .none && UsageRarity.forTokens(.max) == .mythic)
        precondition(UsageRarity.forTokens(0) == .none && UsageRarity.forTokens(1) == .below)
        precondition(UsageRarity.positive.map(\.minimumTokens) == [
            1_000_000, 5_000_000, 10_000_000, 50_000_000, 100_000_000, 500_000_000, 1_000_000_000
        ])
        var previousTier: UsageRarity = .below
        for tier in UsageRarity.positive {
            precondition(UsageRarity.forTokens(tier.minimumTokens) == tier)
            precondition(UsageRarity.forTokens(tier.minimumTokens - 1) == previousTier)
            previousTier = tier
        }
        // Confirm the actual color channels and the independent alpha consumed by SwiftUI and CoreGraphics.
        let sourceSaturations: [Double] = [0, 0, 0, 0, 0.67, 0.75, 0.57, 0.88, 0.87]
        for (tier, original) in zip(UsageRarity.allCases, sourceSaturations) {
            let channels = tier.rgb
            let maximum = max(channels.red, channels.green, channels.blue)
            let minimum = min(channels.red, channels.green, channels.blue)
            precondition(abs((maximum-minimum)/maximum - original*0.75) < 0.000001)
            precondition(tier.opacity == 0.70)
        }
        precondition(snapshot.chart(ending: date, weeks: 13).dates.count == 91)
        precondition(snapshot.chart(ending: Calendar8.day(date,1), weeks: 26) !== chart)
        precondition(snapshot.lifetime == 57)
        precondition(snapshot.lifetimeSources == [.cursor, .anti, .codex])
        precondition(snapshot.tokenMix(day: nil, provider: nil).counts == [1,2,3,50])
        let original = snapshot
        snapshot.tokenParts = [today: ["codex": [5,0,0]]]
        precondition(original.tokenMix(day: nil, provider: .codex).counts == [1,2,3,6])
        precondition(snapshot.tokenMix(day: nil, provider: .codex).counts == [5,0,0,7])
        let amounts = snapshot.shareData(on: date).sources
        precondition(amounts.map(\.id) == [.cursor, .anti, .codex] && amounts.first?.models.map(\.value).reduce(0,+) == 30)
        let codex = amounts.first { $0.id == .codex }!
        precondition(codex.dayTotal == 52 && codex.dayShare == "19.2%")
        precondition(codex.help.contains("8 Token (15.4%)") && codex.help.contains("2 Token (3.8%)"))
        let fixture = Snapshot(updated: date.timeIntervalSince1970, reportAt: nil, remaining: 0, issues: [],
                               codexAvailable: true, antiLive: true, antiAvailable: true,
                               leaderboardRank: nil, leaderboardDay: nil, balances: nil,
                               extraDays: nil, models: [today: [["gpt-6.2-astra": 406], [:]]],
                               days: [yesterday: [5, 0], today: [586, 414]])
        let share = fixture.shareData(on: date).sources.first { $0.id == .codex }!
        precondition(share.help.contains("586 Token (58.6%)") && share.help.contains("406 Token (40.6%)"))
        precondition(share.help.contains("未标注　180 Token (18.0%)"))
        precondition(fixture.shareData(on: Calendar8.day(date, -1)).sources.first?.dayShare == "100.0%")
        precondition(fixture.shareData(on: Calendar8.day(date, 1)).sources.isEmpty)
        precondition(snapshot.shareData(on: Calendar8.day(date,-1)).sources.count == 2)

        // A pre-discovery snapshot on a Claude/Gemini machine used to contain two
        // synthetic missing-provider notices, irrespective of its measured tokens.
        let legacy = Snapshot(updated: date.timeIntervalSince1970, reportAt: nil, remaining: 0,
                              issues: ["Codex 数据源不可用", "Anti-Gravity 实时来源未全部就绪"],
                              codexAvailable: false, antiLive: false, antiAvailable: false,
                              leaderboardRank: nil, leaderboardDay: nil, balances: nil,
                              extraDays: ["claude":[yesterday:["sonnet":12], today:["sonnet":2]],
                                          "gemini":[today:["pro":2]]], models: nil, days: [:])
        precondition(legacy.detectedSources == [.claude, .gemini] && legacy.lifetimeSources == [.claude, .gemini])
        precondition(legacy.sources(on: date) == [.claude, .gemini] && !legacy.partial(date) && legacy.coverageIssues.isEmpty)
        precondition(legacy.sources(on: Calendar8.day(date, 1)).isEmpty && legacy.detectedSources.count == 2)
        var discovery = legacy
        discovery.sourceDiscovery = ["cursor": SourceDiscovery(paths: ["/example/cursor"], hasUsage: false, hasBalance: false)]
        precondition(discovery.detectedSources == [.claude, .gemini, .cursor])
        let roundTrip = try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(discovery))
        precondition(roundTrip.sourceDiscovery?["cursor"]?.paths == ["/example/cursor"])
        var billed = legacy
        billed.sourceMetrics = try JSONDecoder().decode(SourceMetrics.self, from: Data(#"{"cursorCostUSD":{"2026-12-06":0.50}}"#.utf8))
        precondition(billed.detectedSources.contains(.cursor) && !billed.lifetimeSources.contains(.cursor))
        discovery.workActivityWithoutTokens = [today: date.timeIntervalSince1970]
        precondition(discovery.detectedSources.contains(.codex) && discovery.partial(date) && !discovery.partial(Calendar8.day(date, -1)))
        func sampleBalance(_ id: String, _ provider: String) -> Balance {
            Balance(id: id, provider: provider, title: id, value: 70, unit: "%", observed: date.timeIntervalSince1970,
                    limit: 100, reset: nil, note: "")
        }
        let inputRows = [sampleBalance("other", "gemini"), sampleBalance("large", "claude"), sampleBalance("idle", "codex")]
        let rankedBalances = legacy.balancesByUsage(inputRows)
        precondition(rankedBalances.map(\.id) == ["large", "other", "idle"])
        precondition(QuotaOrder(ids: ["idle", "other", "large"]).arranged(rankedBalances).map(\.id) == ["idle", "other", "large"])
        let reportOnly = Snapshot(updated: date.timeIntervalSince1970, reportAt: date.timeIntervalSince1970, remaining: 0,
                                issues: [], codexAvailable: false, antiLive: false, antiAvailable: true,
                                leaderboardRank: nil, leaderboardDay: nil, sourceDiscovery: ["anti": SourceDiscovery(paths: ["/example/report"], hasUsage: true, hasBalance: false)],
                                balances: nil, extraDays: nil, models: nil, days: [today:[0,12]])
        precondition(reportOnly.partial(date) && !reportOnly.partial(Calendar8.day(date,-1)))
        let readError = Snapshot(updated: date.timeIntervalSince1970, reportAt: nil, remaining: 0,
                                 issues: ["claude 目录读取失败"], codexAvailable: false, antiLive: false, antiAvailable: false,
                                 leaderboardRank: nil, leaderboardDay: nil, balances: nil, extraDays: nil, models: nil, days: [:])
        precondition(readError.partial(date) && !readError.coverageIssues.isEmpty)
        precondition(Snapshot.modelName("claude-sonnet-4-20250514", for: .claude) == "Claude Sonnet 4 20250514")
        precondition(Snapshot.modelName("claude-sonnet-4-5-20250929", for: .claude) == "Claude Sonnet 4.5 20250929")
        try verifySourceActivity()

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("summary.json")
        let bytes = try JSONEncoder().encode(snapshot)
        let object = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
        precondition(object["projections"] == nil)
        try bytes.write(to: file, options: .atomic)
        let one = Snapshot.read(file)!, two = Snapshot.read(file)!
        precondition(one.projections === two.projections)
        try JSONEncoder().encode(original).write(to: file, options: .atomic)
        // The collection timestamp and day totals can be unchanged in a replacement.
        let replacement = Snapshot.read(file)!
        precondition(replacement.projections !== one.projections)
        precondition(replacement.tokenMix(day:nil,provider:.codex) == original.tokenMix(day:nil,provider:.codex))
        try Data("invalid".utf8).write(to: file, options: .atomic)
        precondition(Snapshot.read(file) == nil)
        try FileManager.default.removeItem(at: file)
        precondition(Snapshot.read(file) == nil)
        print("Passed dashboard day boundaries, colors, multi-source totals, composition, snapshot replacement, and cache round trip.")
    }

    private static func verifySourceActivity() throws {
        let today = "2026-12-08", oldestRecent = "2026-11-09", historical = "2026-11-08"
        precondition(Calendar8.validDay("2000-02-29", through: today) && !Calendar8.validDay("1900-02-29", through: today))
        precondition(!Calendar8.validDay("2026-+2-01", through: today) && !Calendar8.validDay("2026-04-31", through: today))
        let midnight = Calendar8.iso.date(from: today)!
        let detected = SourceDiscovery(paths: ["/fixture"], hasUsage: false, hasBalance: false)
        var snapshot = Snapshot(updated: midnight.timeIntervalSince1970, reportAt: nil, remaining: 0, issues: [],
                                codexAvailable: true, antiLive: false, antiAvailable: true,
                                leaderboardRank: nil, leaderboardDay: nil,
                                sourceDiscovery: ["devin": detected, "qwen": detected],
                                balances: nil, extraDays: [
                                    "claude": [oldestRecent: ["Sonnet": 20], historical: ["Sonnet": 75]],
                                    "gemini": [today: ["Pro": 15]],
                                    "deepseek": [historical: ["Chat": 150]],
                                    "kimi": ["2026-12-09": ["Kimi": 1000]],
                                    "openai": ["2026-02-31": ["GPT": 10], today: ["GPT": 0]]
                                ], models: nil, days: [today: [5, 0]])
        snapshot.sourceMetrics = try JSONDecoder().decode(SourceMetrics.self,
            from: Data(#"{"cursorActiveDates":["2026-12-01","2026-12-08","2026-12-10"],"cursorCostUSD":{"2026-12-09":0.4}}"#.utf8))
        snapshot.lastActivityDays = ["anti": oldestRecent, "deepseek": historical, "openai":"2026-12-99"]
        func rows(_ date: Date) -> [PlatformID: SourceActivity] {
            Dictionary(uniqueKeysWithValues: snapshot.sourceActivity(asOf: date).map { ($0.provider, $0) })
        }
        let now = midnight.addingTimeInterval(86399)
        var current = rows(now)
        precondition(snapshot.sourceActivity(asOf: now).map(\.provider) == [.gemini,.codex,.cursor,.claude,.anti,.deepseek,.devin,.qwen])
        precondition(current[.claude]?.recentTokens == 20 && current[.claude]?.totalTokens == 95)
        precondition(current[.cursor]?.lastUsedDay == today && current[.cursor]?.totalTokens == 0)
        precondition(current[.deepseek]?.group == .historical && current[.deepseek]?.lastUsedDay == historical)
        precondition(current[.devin]?.group == .unconfirmed && current[.devin]?.lastUsedDay == nil)
        precondition(current[.openai] == nil && current[.kimi] == nil)
        let next = rows(now.addingTimeInterval(1))
        precondition(next[.anti]?.group == .historical && next[.claude]?.recentTokens == 0)
        precondition(next[.kimi]?.group == .recent && next[.kimi]?.recentTokens == 1000)
        precondition(rows(midnight.addingTimeInterval(-1))[.gemini] == nil)
        let saved = snapshot
        snapshot.lastActivityDays = ["devin": today]
        current = rows(now)
        precondition(current[.devin]?.group == .recent && current[.devin]?.totalTokens == 0)
        precondition(saved.sourceActivity(asOf: now).first { $0.provider == .devin }?.group == .unconfirmed)
        // Old snapshots have no lastActivityDays. Imported money, cloud updates and
        // quota observations alone cannot create a last-used date.
        var legacy = Snapshot(updated: 1, reportAt: nil, remaining: 0, issues: [], codexAvailable: false,
                              antiLive: false, antiAvailable: false, leaderboardRank: nil, leaderboardDay: nil,
                              balances: nil, extraDays: nil, models: nil, days: [:])
        legacy.sourceMetrics = try JSONDecoder().decode(SourceMetrics.self, from: Data(#"{"cursorCostUSD":{"2026-12-08":99}}"#.utf8))
        legacy.workActivityWithoutTokens = [today: midnight.timeIntervalSince1970]
        precondition(legacy.sourceActivity(asOf: now) == [SourceActivity(provider: .cursor)])
        legacy.codexUnmeteredActivity = [today: midnight.timeIntervalSince1970]
        precondition(legacy.sourceActivity(asOf: now).first?.provider == .codex && legacy.sourceActivity(asOf: now).first?.lastUsedDay == today)
        let roundTrip = try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(saved))
        precondition(roundTrip.sourceActivity(asOf: now) == saved.sourceActivity(asOf: now))
    }

}
