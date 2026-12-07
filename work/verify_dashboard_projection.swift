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
        precondition(snapshot.lifetimeSources == [.codex, .anti, .cursor])
        precondition(snapshot.tokenMix(day: nil, provider: nil).counts == [1,2,3,50])
        let original = snapshot
        snapshot.tokenParts = [today: ["codex": [5,0,0]]]
        precondition(original.tokenMix(day: nil, provider: .codex).counts == [1,2,3,6])
        precondition(snapshot.tokenMix(day: nil, provider: .codex).counts == [5,0,0,7])
        let amounts = snapshot.shareData(on: date).sources
        precondition(amounts.first?.models.map(\.value).reduce(0,+) == 10)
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
}
