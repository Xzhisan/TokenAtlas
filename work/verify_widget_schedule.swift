// Run these commands in zsh from the personal work directory.
// out=$(mktemp -d)
// xcrun swiftc -module-cache-path "$out/cache" -parse-as-library -DUSAGE_WIDGET -enable-testing \
//   -module-name WidgetScheduleTestsSupport -emit-library -emit-module \
//   -emit-module-path "$out/WidgetScheduleTestsSupport.swiftmodule" \
//   src/{Widget,Selection,Dashboard,UsagePanel,Model,Balances,AccountTiers,Shares}.swift \
//   phone/UsageInsights.swift -o "$out/libWidgetScheduleTestsSupport.dylib"
// xcrun swiftc -module-cache-path "$out/cache" -parse-as-library -I "$out" -L "$out" \
//   -lWidgetScheduleTestsSupport -Xlinker -rpath -Xlinker "$out" verify_widget_schedule.swift -o "$out/verify"
// "$out/verify"
import Foundation
import WidgetKit
@testable import WidgetScheduleTestsSupport

@main enum VerifyWidgetSchedule {
    static let start = Calendar8.iso.date(from: "2026-12-01")!.addingTimeInterval(12 * 3600)

    static func timeline(resetAfter: Int, at offset: Int = 0) -> Timeline<Entry> {
        let observed = start.timeIntervalSince1970
        let reset = observed + Double(resetAfter)
        let quota = Balance(id: "weekly", provider: "codex", title: "Codex", value: 64, unit: "%",
                            observed: observed, limit: 100, reset: reset, note: "", primaryWindow: "周")
        let track = QuotaTrack(slot: 0, label: "周", points: [QuotaPoint(at: observed, value: 64, reset: reset)])
        let snapshot = Snapshot(updated: observed, reportAt: nil, remaining: 0, issues: [], codexAvailable: true,
                                antiLive: true, antiAvailable: true, leaderboardRank: nil, leaderboardDay: nil,
                                balances: [quota], extraDays: nil, models: nil, days: [:], quotaTracks: [quota.id: [track]])
        let entry = Entry(date: start.addingTimeInterval(Double(offset)), snapshot: snapshot, quotaPage: 0,
                          selectedDay: nil, selectedPlatform: nil, usage: UsagePanelState(), quotaStyle: .sectors)
        return Feed.timeline(for: entry)
    }

    static func main() {
        let weekly = timeline(resetAfter: 6 * 86400 + 420)
        precondition(weekly.entries.map(\.date) == [start], "A weekly meter should archive just the current page")
        precondition(weekly.policy == .after(start.addingTimeInterval(181)), "Request a read when freshness changes")

        let resetOffset = 137
        let reset = start.addingTimeInterval(Double(resetOffset))
        let near = timeline(resetAfter: resetOffset)
        precondition(near.entries.map(\.date) == [start, reset], "Only the hard expiry needs a backup page")
        precondition(near.policy == .after(start.addingTimeInterval(17)), "A minute change should only schedule a read")
        let lastRead = timeline(resetAfter: resetOffset, at: 77)
        precondition(lastRead.policy == .after(reset), "Request a fresh measurement when the quota resets")
        let expired = near.entries[1]
        guard let quota = expired.snapshot?.balances?.first else { preconditionFailure("Fixture is missing its quota") }
        precondition(quota.current(at: expired.date) == nil, "The archived expiry must stop displaying the old quota")
        let midnight = Calendar8.day(start, 1)
        let earlyEvening = timeline(resetAfter: 6 * 86400, at: 11 * 3600)
        precondition(earlyEvening.entries.count == 1, "Do not archive tomorrow an hour early")
        let beforeMidnight = timeline(resetAfter: 6 * 86400, at: 12 * 3600 - 300)
        precondition(beforeMidnight.entries.last?.date == midnight && beforeMidnight.policy == .after(midnight),
                     "Preload tomorrow when the normal read interval crosses midnight")
        print("Verified single weekly page, soft changes, hard quota expiry and midnight rollover.")
    }
}
