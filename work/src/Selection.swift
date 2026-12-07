import AppIntents
import SwiftUI
import WidgetKit

private extension UserDefaults {
    var usageDayKey: String {
        let selected = string(forKey: "selectedDay").flatMap(Calendar8.iso.date(from:))
        return Calendar8.key(selected ?? Date())
    }
}

extension UsagePanelState {
    init(defaults: UserDefaults) {
        page = defaults.string(forKey: "usagePage").flatMap(UsagePage.init(rawValue:)) ?? .sources
        cumulative = page != .sources && defaults.bool(forKey: "usageCumulative")
        session = defaults.string(forKey: "usageSession")
        sharePage = max(0, defaults.integer(forKey: "usageSharePage"))
        if page == .sources, let key = defaults.string(forKey: "usageModelDetail") {
            modelDetail = UsageModelSelection(key: key, on: defaults.usageDayKey,
                                              page: defaults.integer(forKey: "usageModelPage"))
        }
    }

    func save(to defaults: UserDefaults, replacing old: Self? = nil) {
        if old?.page != page { defaults.set(page.rawValue, forKey: "usagePage") }
        if old?.cumulative != cumulative { defaults.set(cumulative, forKey: "usageCumulative") }
        if old == nil || old?.session != session { defaults.set(session, forKey: "usageSession") }
        if old?.sharePage != sharePage { defaults.set(sharePage, forKey: "usageSharePage") }
        // A detail captured yesterday can no longer be reconstructed from the
        // current day. Clear that stale stored selection before returning to it.
        let staleDetail = modelDetail == nil && defaults.string(forKey: "usageModelDetail") != nil
        if old == nil || staleDetail || old?.modelDetail?.key != modelDetail?.key {
            defaults.set(modelDetail?.key, forKey: "usageModelDetail")
        }
        if old == nil || staleDetail || old?.modelDetail?.page != modelDetail?.page {
            defaults.set(modelDetail?.page, forKey: "usageModelPage")
        }
    }

    func interactiveURL(day: Date, agent: PlatformID?) -> URL {
        var link = URLComponents()
        link.scheme = "tokenatlas"
        link.host = "insights"
        let date = Calendar8.key(day)
        var query = [URLQueryItem(name: "day", value: cumulative ? "all" : date),
                     URLQueryItem(name: "date", value: date), URLQueryItem(name: "page", value: page.rawValue)]
        if let agent { query.append(URLQueryItem(name: "agent", value: agent.rawValue)) }
        if page == .sessions, let session { query.append(URLQueryItem(name: "session", value: session)) }
        link.queryItems = query
        return link.url!
    }
}

struct RefreshUsageWidget: AppIntent {
    static var title: LocalizedStringResource { "刷新看板" }
    static var openAppWhenRun: Bool { false }

    func perform() async throws -> some IntentResult {
        // WidgetKit reloads the tapped widget as soon as the intent returns.
        return .result()
    }
}

struct SelectUsage: AppIntent {
    static var title: LocalizedStringResource { "切换看板内容" }
    static var openAppWhenRun:Bool {false}
    @Parameter(title:"选项") var value:String
    init() {}
    init(value:String){ self.value=value }
    @MainActor
    func perform() async throws -> some IntentResult {
        let defaults = UserDefaults.standard
        if value.hasPrefix("quota-page-"), let n=Int(value.dropFirst(11)), n>=0 {
            defaults.set(n,forKey:"quotaPage")
            return .result()
        }
        let previous = UsagePanelState(defaults: defaults)
        var panel = previous
        if value.hasPrefix("share-page-"), let n = Int(value.dropFirst(11)), n >= 0 {
            panel.sharePage = n
        } else if value == "models-back" {
            panel.modelDetail = nil
        } else if value.hasPrefix("models-page-"), let n = Int(value.dropFirst("models-page-".count)), n >= 0 {
            panel.modelDetail?.page = n
        } else if panel.page == .sources, value.hasPrefix("models-"),
                  let detail = UsageModelSelection(key: String(value.dropFirst("models-".count)), on: defaults.usageDayKey) {
            panel.modelDetail = detail
        } else if value.hasPrefix("page-"), let page = UsagePage(rawValue: String(value.dropFirst(5))) {
            panel.selectTab(page)
        } else if value == "lifetime" {
            panel.select(.parts)
            panel.setCumulative(true)
            defaults.removeObject(forKey: "selectedPlatform")
        } else if value == "scope-all" || value == "scope-day" {
            panel.setCumulative(value == "scope-all")
        } else if value.hasPrefix("session-") {
            let id = String(value.dropFirst(8))
            panel.session = id.isEmpty ? nil : id
        } else if value=="today" {
            panel.setCumulative(false)
            defaults.removeObject(forKey:"selectedDay")
        } else if let agent=PlatformID(rawValue:value) {
            panel.session = nil
            panel.modelDetail = nil
            panel.sharePage = 0
            defaults.set(agent.rawValue,forKey:"selectedPlatform")
        } else if value=="all" {
            panel.sharePage = 0
            panel.modelDetail = nil
            panel.session = nil
            defaults.removeObject(forKey:"selectedPlatform")
        } else if let d=Calendar8.iso.date(from:value), Calendar8.key(d)==value {
            panel.setCumulative(false)
            if Calendar8.key(Date())==value {defaults.removeObject(forKey:"selectedDay")}
            else {defaults.set(value,forKey:"selectedDay")}
        }
        panel.save(to: defaults, replacing: previous)
        return .result()
    }
}
struct DayTarget: View {
    let day: Date, now: Date
    var formattedKey: String? = nil

    var body: some View {
        if day <= now {
            let key = formattedKey ?? Calendar8.key(day)
            Button(intent: SelectUsage(value: key)) {
                Color.white.opacity(0.001).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: key))
        } else {
            Color.clear
        }
    }
}
