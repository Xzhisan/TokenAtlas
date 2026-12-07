import Foundation

@main enum SharePosterMathChecks {
    static func main() {
        // 16:00 UTC starts December 8 in the reporting timezone.
        let updated = ISO8601DateFormatter().date(from:"2026-12-07T16:00:00Z")!.timeIntervalSince1970
        let a = PosterSourceInput(provider:"codex", total:100,
                models:[PosterItem(label:"GPT 6.2 Sol",tokens:70)], parts:[30,30,20])
        let b = PosterSourceInput(provider:"anti", total:25,
                models:[PosterItem(label:"Gemini 4 Neon",tokens:25)], parts:nil)
        let bad = PosterSourceInput(provider:"unknown-private-account", total:10,
                models:[PosterItem(label:"user@private.invalid",tokens:10)], parts:[40,-10,0])
        let records = ["2026-11-25":[b], "2026-11-30":[a,b], "2026-12-01":[a],
                       "2026-12-06":[a], "2026-12-07":[a,b], "2026-12-08":[a,b,bad]]
        let report = PosterReport(updated:updated, lifetime:610, records:records, fullHistory:true,
                                  unmeteredDays:["2026-12-08"], selectedDay:"2026-12-07")
        precondition(report.asOfDay == "2026-12-08" && report.firstDay == "2026-11-25")
        precondition(report.lifetime == 610 && report.coveredTotal == 610 && report.historyComplete)
        precondition(report.elapsedDays == 14 && report.activeDays == 6 && report.days.count == 14)
        precondition(report.currentStreak == 3 && report.longestStreak == 3)
        precondition(report.selectedAvailable && report.selectedTotal == 125 && report.selectedSources.count == 2)
        precondition(report.hasUnmeteredActivity && !report.selectedHasUnmeteredActivity)
        precondition(report.recentWeek.count == 7 && report.previousWeek.count == 7)
        precondition(report.weekComparisonAvailable && report.previousWeekTotal == 250 && report.recentWeekTotal == 360)
        precondition(report.peaks.first == PosterDay(day:"2026-12-08", tokens:135))
        precondition(report.models.first == PosterItem(label:"GPT 6.2 Sol", tokens:350))
        precondition(report.selectedModels.first == PosterItem(label:"GPT 6.2 Sol", tokens:70))
        precondition(report.sources.first == PosterItem(label:"Codex", tokens:500))
        let stats = report.overview
        precondition(stats.identifiedModelCount == 2)
        precondition(stats.volumeLeader == PosterModelRecord(model:"GPT 6.2 Sol", tokens:350, days:5))
        precondition(stats.frequencyLeader == stats.volumeLeader && stats.modelRanking[0] == stats.volumeLeader)
        precondition(stats.modelPeak == PosterModelPeak(model:"GPT 6.2 Sol", day:"2026-11-30", tokens:70))
        precondition(stats.longestRun == PosterStreakRange(start:"2026-12-06", end:"2026-12-08", days:3))
        precondition(stats.meanActiveTokens == 102 && stats.medianActiveTokens == 113)
        precondition(stats.activeRate == 6.0/14.0 && stats.topFiveDayShare == 585.0/610.0)
        precondition(report.models.reduce(0) { $0 + $1.tokens } == 610)
        precondition(report.tokenParts.map(\.tokens) == [150,150,100,210])
        precondition(!report.models.contains { $0.label.contains("private") } &&
                     !report.sources.contains { $0.label.contains("private") })
        let old = PosterReport(updated:updated, lifetime:1_000, records:["2026-12-08":[a]], fullHistory:false,
                               unmeteredDays:[], selectedDay:"2026-12-01")
        precondition(old.lifetime == 1_000 && old.coveredTotal == 100 && !old.historyComplete)
        precondition(!old.selectedAvailable && !old.weekComparisonAvailable && old.elapsedDays == 1)
        precondition(old.tokenParts.map(\.tokens) == [30,30,20,920])
        let terra = PosterSourceInput(provider:"codex", total:10, models:[PosterItem(label:"GPT 6.1 Terra",tokens:10)], parts:nil)
        let otherModel = PosterReport(updated:updated, lifetime:10, records:["2026-12-08":[terra]], fullHistory:true, unmeteredDays:[])
        precondition(otherModel.models.first == PosterItem(label:"GPT 6.1 Terra",tokens:10))
        let empty = PosterReport(updated:updated, lifetime:0, records:[:], fullHistory:true, unmeteredDays:[])
        precondition(empty.days.isEmpty && empty.firstDay == nil && empty.elapsedDays == 0 && empty.currentStreak == 0)
        precondition(empty.selectedTotal == 0 && empty.selectedDay == "2026-12-08")
        precondition(empty.overview.volumeLeader == nil && empty.overview.medianActiveTokens == nil && empty.overview.activeRate == nil)
        func call(_ name: String, _ amount: Int64, provider: String = "codex") -> PosterSourceInput {
            PosterSourceInput(provider:provider, total:amount, models:[PosterItem(label:name, tokens:amount)], parts:nil)
        }
        let claude = call("claude-sonnet-4-20250514", 80, provider:"claude")
        let gemini = call("gemini-2.5-flash", 25, provider:"gemini")
        let importedOnly = PosterReport(updated:updated, lifetime:155, records:[
            "2026-12-06":[gemini], "2026-12-07":[gemini], "2026-12-08":[claude, gemini]
        ], fullHistory:true, unmeteredDays:[])
        precondition(importedOnly.historyComplete && importedOnly.coveredTotal == 155 && importedOnly.currentStreak == 3)
        precondition(importedOnly.sources == [PosterItem(label:"Claude", tokens:80), PosterItem(label:"Gemini", tokens:75)])
        precondition(importedOnly.overview.volumeLeader == PosterModelRecord(model:"Claude Sonnet 4 20250514", tokens:80, days:1))
        precondition(importedOnly.overview.frequencyLeader == PosterModelRecord(model:"Gemini 2.5 Flash", tokens:75, days:3))
        precondition(importedOnly.overview.modelPeak == PosterModelPeak(model:"Claude Sonnet 4 20250514", day:"2026-12-08", tokens:80))
        let providerOnly = PosterReport(updated:updated, lifetime:90, records:[
            "2026-12-08":[call("Gemini", 30, provider:"gemini"), call("Claude", 30, provider:"claude"),
                          call("claude-sonnet-4-20250631", 30, provider:"claude")]
        ], fullHistory:true, unmeteredDays:[])
        precondition(providerOnly.overview.volumeLeader == nil && providerOnly.overview.identifiedModelCount == 0)
        precondition(providerOnly.models.allSatisfy { !PosterReport.isSpecificModel($0.label) })
        let duplicateModel = ["2026-12-01":[call("GPT 6.2 Sol",600_000),call("gpt-6.2-sol",600_000,provider:"openai")],
                              "2026-12-02":[call("GPT 6.2 Sol",5),call("Codex Auto Review",12_000_000)],
                              "2026-12-07":[call("GPT Auto",15_000_000),call("private-deployment",20_000_000)],
                              "2026-12-08":[call("Gemini 4 Neon",2_000_000,provider:"anti")]]
        let reconciled = PosterReport(updated:updated, lifetime:50_200_005, records:duplicateModel, fullHistory:true, unmeteredDays:[])
        precondition(reconciled.historyComplete)
        precondition(reconciled.overview.volumeLeader == PosterModelRecord(model:"Gemini 4 Neon", tokens:2_000_000, days:1))
        precondition(reconciled.overview.frequencyLeader == PosterModelRecord(model:"GPT 6.2 Sol", tokens:1_200_005, days:2))
        precondition(reconciled.overview.modelRanking.count == 2 && reconciled.overview.identifiedModelCount == 2)
        precondition(reconciled.overview.modelPeak == PosterModelPeak(model:"Gemini 4 Neon", day:"2026-12-08", tokens:2_000_000))
        precondition(reconciled.overview.longestRun == PosterStreakRange(start:"2026-12-01",end:"2026-12-02",days:2))
        precondition(reconciled.overview.milestones == [PosterMilestone(day:"2026-12-01",tokens:1_000_000),
                                                       PosterMilestone(day:"2026-12-02",tokens:10_000_000),
                                                       PosterMilestone(day:"2026-12-08",tokens:50_000_000)])
        precondition(reconciled.overview.latestMilestone == PosterMilestone(day:"2026-12-08", tokens:50_000_000))
        let partial = PosterReport(updated:updated, lifetime:80_000_000, records:duplicateModel, fullHistory:false, unmeteredDays:[])
        precondition(partial.overview.milestones.isEmpty && partial.coveredTotal == reconciled.coveredTotal)
        let ties = PosterReport(updated:updated, lifetime:3_000_000, records:[
            "2026-12-01":[call("GPT 6.2 Sol",500_000),call("gpt-6.2-sol",500_000,provider:"openai"),
                          call("Gemini 4 Neon",1_000_000,provider:"anti")],
            "2026-12-03":[call("GPT 6.2 Sol",1_000_000)]], fullHistory:true, unmeteredDays:[])
        precondition(ties.overview.modelPeak == PosterModelPeak(model:"GPT 6.2 Sol", day:"2026-12-01", tokens:1_000_000))
        precondition(ties.overview.modelRanking[0].days == 2 && ties.overview.frequencyLeader?.days == 2)
        precondition(ties.overview.milestones.map(\.tokens) == [1_000_000,3_000_000])
        precondition(PosterKind.allCases.first == .overview && PosterKind.overview.title == "AI 使用长报")
        precondition(PosterKind.singles.count == 10 && !PosterKind.singles.contains(.overview))
        precondition(Set(PosterKind.allCases.map(\.title)).count == 11)
        print("Verified UTC+8 dates, history coverage, 11 poster formats, concrete model leaders, cross-source day deduplication, peak and streak ties, milestones, privacy and older snapshots.")
    }
}
