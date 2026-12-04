import WidgetKit
import SwiftUI

struct Entry: TimelineEntry {
    let date: Date
    let snapshot: Snapshot?
    let quotaPage:Int
    let selectedDay:String?
    let selectedPlatform:String?
    var quotaStyle=QuotaStyle.read()
}
struct Feed: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date:Date(),snapshot:Snapshot.read(),quotaPage:UserDefaults.standard.integer(forKey:"quotaPage"),selectedDay:UserDefaults.standard.string(forKey:"selectedDay"),selectedPlatform:UserDefaults.standard.string(forKey:"selectedPlatform")) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(placeholder(in:context)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let entry=placeholder(in:context)
        let next=entry.date.addingTimeInterval(entry.snapshot == nil || (entry.snapshot?.remaining ?? 0)>0 ? 300 : 3600)
        let midnight=Calendar8.day(entry.date,1)
        let expiry=(entry.snapshot?.balances ?? []).flatMap{$0.accounts ?? []}.map{Date(timeIntervalSince1970:$0.reset)}
            .filter{$0>entry.date}.min() ?? next
        completion(Timeline(entries:[entry],policy:.after(min(midnight,min(next,expiry)))))
    }
}
struct Face: View {
    @Environment(\.widgetFamily) var family
    let entry: Entry
    var body: some View {
        Group {
            if let s=entry.snapshot {
                Dashboard(snapshot:s,now:entry.date,selected:entry.selectedDay.flatMap(Calendar8.iso.date(from:)) ?? entry.date,wide:family == .systemExtraLarge,agent:entry.selectedPlatform.flatMap(PlatformID.init(rawValue:)),quotaPage:entry.quotaPage,quotaStyle:entry.quotaStyle)
            } else { Waiting() }
        }.containerBackground(Ink.bg,for:.widget)
         .widgetURL(detailURL(entry.selectedDay.flatMap(Calendar8.iso.date(from:)) ?? entry.date,entry.selectedPlatform.flatMap(PlatformID.init(rawValue:))))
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
