import SwiftUI

enum UsagePage: String {
    // Older widgets saved "parts" for the removed tab. They reopen on Sources.
    case sources, parts = "token-types", sessions

    var title: String {
        switch self {
        case .sources: return "来源"
        case .parts: return "Token 构成"
        case .sessions: return "会话排行"
        }
    }
}

struct UsageModelSelection: Equatable {
    let day: String
    let source: PlatformID
    var page: Int
    var key: String { day + "/" + source.rawValue }

    init?(key: String, on day: String, page: Int = 0) {
        let prefix = day + "/"
        guard key.hasPrefix(prefix), let source = PlatformID(rawValue: String(key.dropFirst(prefix.count))) else {
            return nil
        }
        self.day = day
        self.source = source
        self.page = max(0, page)
    }
}

struct UsagePanelState: Equatable {
    var page: UsagePage = .sources
    var cumulative = false
    var session: String?
    var sharePage = 0
    var modelDetail: UsageModelSelection?

    mutating func select(_ page: UsagePage) {
        self.page = page
        sharePage = 0
        session = nil
        modelDetail = nil
        if page == .sources { cumulative = false }
    }

    mutating func selectTab(_ tab: UsagePage) {
        if tab != page { select(tab) }
        else if tab == .sources { modelDetail = nil }
    }

    mutating func setCumulative(_ value: Bool) {
        cumulative = value
        sharePage = 0
        session = nil
        modelDetail = nil
    }
}

#if USAGE_WIDGET
private struct PagePreviewKey: EnvironmentKey {
    static let defaultValue = false
}
extension EnvironmentValues {
    var pagePreview: Bool {
        get { self[PagePreviewKey.self] }
        set { self[PagePreviewKey.self] = newValue }
    }
}

/// WidgetKit can show the destination while an inactive tab's intent is in flight.
private struct PageTabStyle<Preview: View>: ToggleStyle {
    let size: CGSize
    let leading: CGFloat
    @ViewBuilder var preview: () -> Preview

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .overlay(alignment: .topLeading) {
                if configuration.isOn {
                    preview()
                        .frame(width: size.width, height: size.height, alignment: .topLeading)
                        .background(Ink.bg)
                        .transition(.identity)
                        .offset(x: -leading)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}
#endif
struct UsageControl<Label: View>: View {
    #if USAGE_WIDGET
    @Environment(\.pagePreview) private var preview
    #endif
    let option: String
    let action: () -> Void
    @ViewBuilder var label: () -> Label

    var body: some View {
        #if USAGE_WIDGET
        if preview { label() }
        else { Button(intent: SelectUsage(value: option), label: label).buttonStyle(.plain) }
        #else
        Button(action: action, label: label).buttonStyle(.plain)
        #endif
    }
}

struct UsagePanel: View {
    let snapshot: Snapshot, day: Date
    let agent: PlatformID?
    let focus: ((PlatformID?) -> Void)?
    @Binding var state: UsagePanelState

    private var datesKey: String { state.cumulative ? "all" : Calendar8.key(day) }
    private var providers: [PlatformID] {
        state.cumulative ? snapshot.lifetimeSources : snapshot.sources(on: day)
    }

    private func tabWidth(_ page: UsagePage) -> CGFloat { page == .sources ? 34 : 58 }

    private func tabLabel(_ page: UsagePage, active: Bool) -> some View {
        Text(page.title)
            .foregroundStyle(active ? Ink.text : Ink.mute)
            .padding(.vertical, 2)
            .overlay(alignment: .bottom) {
                if active { Capsule().fill(Ink.text).frame(height: 1) }
            }
            .frame(width: tabWidth(page), height: 20)
            .font(.system(size: 11, weight: .semibold))
            .contentShape(Rectangle())
    }

    var body: some View {
        #if USAGE_WIDGET
        GeometryReader { geometry in
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 2) {
                    ForEach([UsagePage.sources, .sessions], id: \.self) { page in
                        let active = page == state.page
                        widgetTab(page, active: active, size: geometry.size)
                            .accessibilityLabel(page.title)
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .accessibilityIdentifier("usage-tab-" + page.rawValue)
                            .zIndex(active ? 0 : 1)
                    }
                    if state.page == .parts { Text("输入 / 缓存 / 输出").font(.caption2) }
                }.fixedSize().zIndex(1)
                content().transition(.identity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .animation(nil, value: state.page)
            .animation(nil, value: state.modelDetail)
            .animation(nil, value: snapshot.updated)
        }
        #else
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 2) {
                ForEach([UsagePage.sources, .sessions], id: \.self) { page in
                    let active = state.page == page
                    Button { state.selectTab(page) } label: {
                        tabLabel(page, active: active)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityIdentifier("usage-tab-" + page.rawValue)
                }
                if state.page == .parts { Text("输入 / 缓存 / 输出").foregroundStyle(Ink.text) }
            }
            .font(.system(size: 11, weight: .semibold))
            .fixedSize()
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: agent) { _, _ in
            if state.session != nil { state.session = nil }
        }
        #endif
    }

    #if USAGE_WIDGET
    @ViewBuilder
    private func widgetTab(_ page: UsagePage, active: Bool, size: CGSize) -> some View {
        let option = "page-" + page.rawValue
        let label = tabLabel(page, active: active)
            .background(Rectangle().fill(.white.opacity(0.01)))
        if active {
            // A second tap can return from model detail and is valid while another
            // intent is pending. It does not need another archived copy of the page.
            Button(intent: SelectUsage(value: option)) { label }
                .buttonStyle(.plain)
        } else {
            Toggle(isOn: false, intent: SelectUsage(value: option)) { label }
            .toggleStyle(PageTabStyle(size: size, leading: page == .sources ? 0 : tabWidth(.sources) + 2) {
                preview(of: page)
            })
        }
    }

    private func preview(of page: UsagePage) -> some View {
        var next = state
        next.selectTab(page)
        let panel = UsagePanel(snapshot: snapshot, day: day, agent: agent, focus: nil, state: .constant(next))
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 2) {
                tabLabel(.sources, active: page == .sources)
                tabLabel(.sessions, active: page == .sessions)
            }
            panel.content(previewOnly: true).transition(.identity)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
         .environment(\.pagePreview, true)
    }
    #endif

    @ViewBuilder private func content(previewOnly: Bool = false) -> some View {
        switch state.page {
        case .sources:
            let data = snapshot.shareData(on: day)
            #if USAGE_WIDGET
            let detail = state.modelDetail.flatMap { $0.day == data.dayKey ? $0 : nil }
            ShareView(data: data, page: $state.sharePage, detailSource: detail?.source, modelPage: detail?.page ?? 0)
                .id(data.dayKey)
            #else
            ShareView(data: data, page: $state.sharePage).id(data.dayKey)
            #endif
        case .parts:
            scope
            TokenMixView(mix: snapshot.tokenMix(day: state.cumulative ? nil : day, provider: agent),
                         format: compact, compact: true)
        case .sessions:
            let rows = UsageSession.top(snapshot.sessionRanks?[datesKey], provider: agent?.rawValue)
            if let selected = rows.first(where: { $0.identity == state.session }) {
                sessionDetail(selected)
            } else {
                scope
                if rows.isEmpty {
                    Text("所选范围暂无可归属的会话").font(.caption).foregroundStyle(Ink.mute)
                } else {
                    ForEach(Array(rows.enumerated()), id: \.element.identity) { index, row in
                        rankedRow(row, position: index + 1, widest: rows[0].tokens, previewOnly: previewOnly)
                    }
                }
            }
        }
    }

    private var scope: some View {
        HStack(spacing: 5) {
            #if USAGE_WIDGET
            let options: [PlatformID?] = [nil] + providers.map(Optional.some)
            let next = options[((options.firstIndex(of: agent) ?? 0) + 1) % options.count]
            UsageControl(option: next?.rawValue ?? "all", action: {}) {
                Text((agent?.name ?? "全部来源") + " ⌄")
            }.accessibilityLabel("来源，\(agent?.name ?? "全部来源")，点按切换")
            #else
            Menu(agent?.name ?? "全部来源") {
                Button("全部来源") { focus?(nil) }
                ForEach(providers, id: \.self) { p in Button(p.name) { focus?(p) } }
            }.menuStyle(.borderlessButton).controlSize(.mini).fixedSize()
            #endif
            Spacer(minLength: 2)
            UsageControl(option: "scope-day", action: { state.setCumulative(false) }) {
                Text(Calendar8.md.string(from: day)).foregroundStyle(state.cumulative ? Ink.mute : Ink.text)
            }.accessibilityLabel("所选日期").accessibilityAddTraits(state.cumulative ? [] : .isSelected)
            Text("·")
            UsageControl(option: "scope-all", action: { state.setCumulative(true) }) {
                Text("累计").foregroundStyle(state.cumulative ? Ink.text : Ink.mute)
            }.accessibilityLabel("历史累计").accessibilityAddTraits(state.cumulative ? .isSelected : [])
            if state.page == .sessions { Text("Token").padding(.leading, 2) }
        }
        .font(.system(size: 10)).foregroundStyle(Ink.mute)
    }

    private func rankedRow(_ row: UsageSession, position: Int, widest: Int64, previewOnly: Bool) -> some View {
        let display = HStack(spacing: 4) {
            Text(String(position)).monospacedDigit().foregroundStyle(Ink.mute)
            Circle().fill(PlatformID(rawValue: row.provider)?.tint ?? Ink.mute).frame(width: 5, height: 5)
            Text(row.title ?? "未命名会话").frame(maxWidth: .infinity, alignment: .leading)
            Text(String(row.id.prefix(8))).font(.system(size: 9, design: .monospaced)).foregroundStyle(Ink.mute)
            ZStack(alignment: .trailing) {
                Text(widest.formatted()).hidden().accessibilityHidden(true)
                Text(row.tokens.formatted())
            }.monospacedDigit().fixedSize()
        }
        .lineLimit(1).font(.system(size: 11)).contentShape(Rectangle())

        #if USAGE_WIDGET
        // WidgetKit uses the archived label shape as the button's hit area.
        return ZStack {
            display.accessibilityHidden(true)
            if !previewOnly {
                sessionButton(row, position: position) {
                    Rectangle().fill(.white.opacity(0.01)).contentShape(Rectangle())
                }
            }
        }.frame(maxWidth: .infinity).frame(height: 14)
        #else
        return sessionButton(row, position: position) { display }
        #endif
    }

    private func sessionButton<Label: View>(_ row: UsageSession, position: Int,
                                            @ViewBuilder label: @escaping () -> Label) -> some View {
        UsageControl(option: "session-" + row.identity, action: { state.session = row.identity }, label: label)
            .accessibilityLabel("第 \(position) 名，\(row.title ?? "未命名会话")，\(row.source)，\(row.id)，\(row.tokens) Token")
            .accessibilityHint("在组件内查看会话")
            .accessibilityIdentifier("session-rank-\(position)")
    }

    private func sessionDetail(_ row: UsageSession) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                UsageControl(option: "session-", action: { state.session = nil }) {
                    Label("前五", systemImage: "chevron.left")
                }.accessibilityLabel("返回会话前五").accessibilityIdentifier("session-rank-back")
                Spacer(minLength: 3)
                Text(row.source + " · " + row.tokens.formatted() + " Token").monospacedDigit()
            }.font(.system(size: 10)).foregroundStyle(Ink.mute).lineLimit(1)
            Text(row.id).font(.system(size: 9, design: .monospaced)).foregroundStyle(Ink.mute)
                .lineLimit(1).minimumScaleFactor(0.8)
            #if USAGE_WIDGET
            Text(row.title ?? "未命名会话").font(.system(size: 11)).lineLimit(4)
            #else
            ScrollView {
                Text(row.title ?? "未命名会话").font(.system(size: 12)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            #endif
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
