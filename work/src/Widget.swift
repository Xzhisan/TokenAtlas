import WidgetKit
import SwiftUI

struct Entry: TimelineEntry {
    var date: Date
    let snapshot: Snapshot?
    let quotaPage:Int
    let selectedDay:String?
    let selectedPlatform:String?
    var usage = UsagePanelState(defaults: .standard)
    var quotaStyle=QuotaStyle.read()
}
// Each timeline entry archives the entire interactive heatmap. Only enqueue
// clock dates that can change a displayed quota or its freshness color.
struct WidgetQuotaSchedule {
    let expiries: Set<Date>
    let nextCaptionChange: Date?

    init(snapshot: Snapshot?, start: Date, end: Date) {
        let rows = (snapshot?.balances ?? []) + (snapshot?.expiredBalances ?? [])
        let histories = snapshot?.quotaTracks ?? [:]
        let from = start.timeIntervalSince1970, until = end.timeIntervalSince1970
        var hard = Set<Double>(), candidates = Set<Double>()
        for row in rows {
            let resets = row.accounts?.map(\.reset) ?? [row.reset ?? row.observed + 7 * 86400]
            hard.formUnion(resets.filter { $0 > from && $0 <= until })
            guard row.unit == "%" else { continue }
            // Dashboard keeps a recently expired percentage row for one day.
            let removal = (row.reset ?? row.observed) + 86400
            if removal > from && removal <= until { hard.insert(removal) }
            let samples = row.accounts?.map(\.observed) ?? [row.observed]
            candidates.formUnion(samples.map { $0 + 181 }.filter { $0 > from && $0 <= until })
            let lastFresh = min(until, (samples.max() ?? row.observed) + 181)
            guard lastFresh > from else { continue }
            for track in histories[row.id] ?? [] where row.primaryWindow == nil || track.label == row.primaryWindow {
                guard let reset = track.points.last?.reset, reset > from else { continue }
                // countdown() uses ceil(relative seconds / 60), so the step
                // is aligned to the reset's seconds, even between wall minutes.
                var next = reset - floor((reset - from) / 60) * 60
                if next <= from { next += 60 }
                while next <= min(lastFresh, reset) { candidates.insert(next); next += 60 }
            }
        }
        expiries = Set(hard.map(Date.init(timeIntervalSince1970:)))
        func captions(at date: Date) -> [String] {
            rows.filter { $0.unit == "%" }.map { row in
                let current = row.current(at: date)
                let item = current ?? row
                let observed = item.accounts?.map(\.observed).min() ?? item.observed
                let text = QuotaClock.caption(tracks: histories[row.id] ?? [], primary: item.primaryWindow,
                                             slots: item.accounts?.map(\.slot) ?? [], observed: observed,
                                             expired: current == nil, now: date)
                // Expired rows can retain the same caption as their color ages.
                return (date.timeIntervalSince1970 - observed > 180 ? "1" : "0") + text
            }
        }
        var last = captions(at: start), nextChange: Date?
        for timestamp in candidates.union(hard).sorted() {
            let date = Date(timeIntervalSince1970: timestamp)
            let current = captions(at: date)
            if current != last && !hard.contains(timestamp) {
                nextChange = date
                break
            }
            last = current
        }
        nextCaptionChange = nextChange
    }
}
struct Feed: TimelineProvider {
    func placeholder(in context: Context) -> Entry {
        let now = Date()
        let empty = Snapshot(updated: now.timeIntervalSince1970, reportAt: nil, remaining: 0, issues: [],
                             codexAvailable: true, antiLive: true, antiAvailable: true,
                             leaderboardRank: nil, leaderboardDay: nil, balances: nil,
                             extraDays: nil, models: nil, days: [:])
        return Entry(date: now, snapshot: empty, quotaPage: 0, selectedDay: nil, selectedPlatform: nil,
                     usage: UsagePanelState(), quotaStyle: .sectors)
    }

    private func currentEntry() -> Entry {
        let defaults = UserDefaults.standard
        return Entry(date: Date(), snapshot: Snapshot.read(), quotaPage: defaults.integer(forKey: "quotaPage"),
                     selectedDay: defaults.string(forKey: "selectedDay"), selectedPlatform: defaults.string(forKey: "selectedPlatform"),
                     usage: UsagePanelState(defaults: defaults), quotaStyle: QuotaStyle.read())
    }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(currentEntry()) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Self.timeline(for: currentEntry()))
    }

    static func timeline(for entry: Entry) -> Timeline<Entry> {
        let midnight=Calendar8.day(entry.date,1)
        let loading = entry.snapshot == nil || (entry.snapshot?.remaining ?? 0) > 0
        var nextRead = min(midnight, entry.date.addingTimeInterval(loading ? 5 * 60 : 15 * 60))
        // Keep known expiry transitions available if macOS defers the next data read.
        let end = min(midnight, entry.date.addingTimeInterval(3600))
        let schedule = WidgetQuotaSchedule(snapshot: entry.snapshot, start: entry.date, end: end)
        var expiries = schedule.expiries
        // Prepare tomorrow only when this timeline would otherwise run into it.
        // A chart tapped at 23:00 should not rebuild tomorrow for a full hour.
        if nextRead == midnight { expiries.insert(midnight) }
        var entries = [entry]
        // A soft countdown or age label requests a read. Only a hard change
        // needs a second archived card in case WidgetKit delays that request.
        if let tick = schedule.nextCaptionChange { nextRead = min(nextRead, tick) }
        if let expiry = expiries.min() { nextRead = min(nextRead, expiry) }
        for date in expiries.sorted() {
            var expired = entry
            expired.date = date
            entries.append(expired)
        }
        return Timeline(entries: entries, policy: .after(nextRead))
    }
}
struct Face: View {
    @Environment(\.widgetFamily) var family
    let entry: Entry
    var body: some View {
        let selected = entry.selectedDay.flatMap(Calendar8.iso.date(from:)) ?? entry.date
        let platform = entry.selectedPlatform.flatMap(PlatformID.init(rawValue:))
        Group {
            if let s=entry.snapshot {
                Dashboard(snapshot:s,now:entry.date,selected:selected,wide:family == .systemExtraLarge,
                          agent:platform,quotaPage:entry.quotaPage,quotaStyle:entry.quotaStyle,usage:.constant(entry.usage))
            } else { Waiting() }
        }.containerBackground(Ink.bg,for:.widget)
         .widgetURL(entry.usage.interactiveURL(day: selected, agent: platform))
    }
}
struct UsageWidget: Widget {
    let kind = TokenAtlasIdentity.widgetKind
    var body: some WidgetConfiguration {
        StaticConfiguration(kind:kind,provider:Feed()) { Face(entry:$0) }
            .configurationDisplayName("Agent 用量").description("Codex 与 Anti-Gravity 每日合计，含用量热力图与近 14 天走势。")
            .supportedFamilies([.systemLarge,.systemExtraLarge])
    }
}

@main struct AgentWidgetBundle: WidgetBundle {
    var body: some Widget { UsageWidget() }
}
