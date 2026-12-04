import AppIntents
import SwiftUI
import WidgetKit

struct SelectUsage: AppIntent {
    static var title: LocalizedStringResource { "选择用量日期或来源" }
    static var openAppWhenRun:Bool {false}
    @Parameter(title:"选项") var value:String
    init() {}
    init(value:String){ self.value=value }
    func perform() async throws -> some IntentResult {
        let defaults=UserDefaults.standard
        if value.hasPrefix("quota-page-"), let n=Int(value.dropFirst(11)), n>=0 {defaults.set(n,forKey:"quotaPage")} else if value=="today" {
            defaults.removeObject(forKey:"selectedDay")
        } else if let d=Calendar8.iso.date(from:value), Calendar8.key(d)==value {
            if Calendar8.key(Date())==value {defaults.removeObject(forKey:"selectedDay")}
            else {defaults.set(value,forKey:"selectedDay")}
        } else if let agent=PlatformID(rawValue:value) {
            defaults.set(agent.rawValue,forKey:"selectedPlatform")
        } else if value=="all" {defaults.removeObject(forKey:"selectedPlatform")}
        WidgetCenter.shared.reloadTimelines(ofKind:TokenAtlasIdentity.widgetKind)
        return .result()
    }
}
struct DayTarget:View {
    let day:Date,now:Date
    var body:some View {
        if day<=now {
            Button(intent:SelectUsage(value:Calendar8.key(day))){
                Color.white.opacity(0.001).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(Calendar8.key(day))
        } else {Color.clear}
    }
}
