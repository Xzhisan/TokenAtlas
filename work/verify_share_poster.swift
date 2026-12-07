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
        precondition(PosterKind.allCases.count == 10 && Set(PosterKind.allCases.map(\.title)).count == 10)
        print("Verified UTC+8 dates, inclusive history, gap filling, rankings, peaks, weekly totals, streaks, token composition, sharing privacy and older snapshots.")
    }
}
