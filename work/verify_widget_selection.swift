import Foundation

// Run from work/ as a standalone executable with its own preferences domain.
// bin="$(mktemp -d)/verify_widget_selection-$(uuidgen)"
// xcrun swiftc -O -DUSAGE_WIDGET src/{Selection,UsagePanel,Dashboard,Model,Balances,AccountTiers,Shares}.swift phone/UsageInsights.swift verify_widget_selection.swift -o "$bin" && "$bin"
@main enum VerifyWidgetSelection {
    static func select(_ option: String) async throws {
        _ = try await SelectUsage(value: option).perform()
    }

    static func main() async throws {
        let name = ProcessInfo.processInfo.processName
        // SelectUsage uses .standard. The executable name gives this test its own
        // domain, and the bundle guard prevents running it inside the app or widget.
        guard Bundle.main.bundleIdentifier == nil, name.hasPrefix("verify_widget_selection-") else {
            fatalError("Compile a standalone verify_widget_selection-<unique ID> executable.")
        }
        let defaults = UserDefaults.standard
        defer { defaults.removePersistentDomain(forName: name) }

        // Changing the quota page and changing the usage page commute. Regardless of
        // scheduling, none of the quota actions may restore the previous usage page.
        let simultaneous = ["quota-page-0", "quota-page-1", "page-sessions",
                            "quota-page-2", "quota-page-3", "quota-page-4", "quota-page-5"]
        var lost = 0
        for _ in 0..<320 {
            UsagePanelState().save(to: defaults)
            try await withThrowingTaskGroup(of: Void.self) { group in
                for option in simultaneous {
                    group.addTask { try await select(option) }
                }
                try await group.waitForAll()
            }
            if UsagePanelState(defaults: defaults).page != .sessions { lost += 1 }
        }
        let ordered = ["page-sources", "page-sessions", "session-example", "page-sessions", "page-sources"]
        for _ in 0..<100 {
            for option in ordered {
                try await select(option)
                let state = UsagePanelState(defaults: defaults)
                if option == "page-sources" {
                    precondition(state.page == .sources && !state.cumulative && state.session == nil)
                } else {
                    precondition(state.page == .sessions)
                }
            }
        }

        try await select("page-sessions")
        try await select("scope-all")
        try await select("session-example")
        try await select("page-sessions")
        let retained = UsagePanelState(defaults: defaults)
        precondition(retained.page == .sessions && retained.cumulative && retained.session == "example")
        _ = try await RefreshUsageWidget().perform()
        precondition(UsagePanelState(defaults: defaults) == retained)
        // An archived sector identifies its date and tool. A click arriving after the
        // user navigates to another date or page must not reopen outdated details.
        let day = "2026-11-10"
        try await select("page-sources")
        try await select(day)
        try await select("share-page-2")
        try await select("models-" + day + "/anti")
        try await select("models-page-1")
        let opened = UsagePanelState(defaults: defaults)
        precondition(opened.page == .sources && opened.modelDetail?.source == .anti)
        precondition(opened.modelDetail?.day == day && opened.modelDetail?.page == 1)
        _ = try await RefreshUsageWidget().perform()
        precondition(UsagePanelState(defaults: defaults) == opened)
        try await select("models-back")
        let overview = UsagePanelState(defaults: defaults)
        precondition(overview.modelDetail == nil && overview.sharePage == 2)
        try await select("models-" + day + "/codex")
        try await select("page-sources")
        precondition(UsagePanelState(defaults: defaults).modelDetail == nil)
        try await select("models-" + day + "/cursor")
        try await select("2026-11-11")
        try await select("models-" + day + "/cursor")
        precondition(UsagePanelState(defaults: defaults).modelDetail == nil)
        try await select(day)
        try await select("models-" + day + "/devin")
        try await select("page-sessions")
        try await select("models-" + day + "/anti")
        let sessions = UsagePanelState(defaults: defaults)
        precondition(sessions.page == .sessions && sessions.modelDetail == nil)
        try await select("page-sources")
        try await select("models-" + day + "/codex")
        try await select("lifetime")
        let totals = UsagePanelState(defaults: defaults)
        precondition(totals.page == .parts && totals.modelDetail == nil)
        try await select("page-sources")
        try await select("models-" + day + "/anti")
        try await select("today")
        precondition(UsagePanelState(defaults: defaults).modelDetail == nil)

        // WidgetKit may retain a detail from a previous day's timeline.
        defaults.set("2026-11-11", forKey: "selectedDay")
        defaults.set(day + "/codex", forKey: "usageModelDetail")
        try await select(day)
        precondition(UsagePanelState(defaults: defaults).modelDetail == nil)

        // Opening the interactive window retains the date behind a cumulative
        // ranking as well as the current provider and session.
        var route = UsagePanelState()
        route.select(.sessions)
        route.setCumulative(true)
        route.session = "example/with & punctuation"
        let url = route.interactiveURL(day: Calendar8.iso.date(from: day)!, agent: .anti)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        let values = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value!) })
        precondition(url.host == "insights" && values["page"] == "sessions" && values["day"] == "all")
        precondition(values["date"] == day && values["agent"] == "anti" && values["session"] == route.session)

        guard lost == 0 else { throw Failure.lostSelection(inBatches: lost) }
        print("Passed 320 concurrent batches, 500 ordered selections, dated model details, paging, back and refresh.")
    }

    enum Failure: Error { case lostSelection(inBatches: Int) }
}
