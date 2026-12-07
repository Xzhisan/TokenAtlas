import SwiftUI
#if !USAGE_WIDGET
import Combine
import UniformTypeIdentifiers
import WidgetKit
#endif

struct QuotaAccount:Codable,Identifiable {
    let slot:Int, value:Double, observed:Double, reset:Double, note:String
    var id:Int {slot}
    var amount:String {value.formatted(.number.precision(.fractionLength(0...1)))+"%"}
    var color:Color {
        let colors=[Color(red:1,green:0.45,blue:0.45),Color(red:0.38,green:0.87,blue:0.62),
                    Color(red:0.99,green:0.77,blue:0.32),Color(red:0.49,green:0.74,blue:1),Color(red:0.8,green:0.62,blue:0.98)]
        return colors[max(0,slot-1)%colors.count]
    }
}

struct AccountArcLayout {
    let sectors:Int
    init(_ accounts:[QuotaAccount]) {sectors=accounts.count}
    func angles(_ index:Int,_ remaining:Double)->(start:Double,end:Double) {
        guard sectors>0 else{return (-90,-90)}
        let sweep=360/Double(sectors)
        let gap=sectors==1 ? 0 : min(7,sweep*0.08)
        let start = -90+Double(index)*sweep+gap/2
        return (start,start+(sweep-gap)*min(100,max(0,remaining))/100)
    }
}

enum QuotaStyle:String,Codable,CaseIterable,Identifiable {
    case sectors,rings,bars
    var id:Self {self}
    var name:String {switch self {case .sectors:return "分段圆弧";case .rings:return "活动圆环";case .bars:return "横向血条"}}
    static let changed=Notification.Name(TokenAtlasIdentity.base + ".quotaStyleChanged")
    static var file:URL {Snapshot.base.appendingPathComponent("quota-appearance.json")}
    static func read()->Self {
        guard let data=try? Data(contentsOf:file),let mode=try? JSONDecoder().decode(Self.self,from:data) else{return .sectors}
        return mode
    }
}

#if !USAGE_WIDGET
@MainActor private final class GaugeTiers: ObservableObject {
    static let shared = GaugeTiers()
    @Published private(set) var values = AccountTiers.read()
    private var subscription: AnyCancellable?

    private init() {
        subscription = DistributedNotificationCenter.default().publisher(for: AccountTiers.changed)
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.values = AccountTiers.read() }
    }
}
#endif

struct AccountGauge: View {
    let accounts: [QuotaAccount], style: QuotaStyle, tiers: [Int: AccountTier]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let edge = min(geo.size.width, geo.size.height)
            ZStack {
                #if USAGE_WIDGET
                drawing(edge: edge, phase: 0.48)
                #else
                let animates = accounts.contains { $0.value > 0 && (tiers[$0.slot]?.goldCount ?? 0) > 0 }
                if animates && !reduceMotion {
                    TimelineView(.animation(minimumInterval: 1.0 / 12)) { tick in
                        let cycle = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3.2) / 3.2
                        drawing(edge: edge, phase: (1 - cos(cycle * 2 * Double.pi)) / 2)
                    }
                } else {
                    drawing(edge: edge, phase: 0.48)
                }
                #endif
                let ringMark = max(0.30, 0.51 - 0.105 * CGFloat(max(0, accounts.count - 1)))
                let mark = edge * (style == .sectors ? 0.51 : style == .rings ? ringMark : 0.35)
                Image("mark-codex").resizable().scaledToFit().frame(width: mark, height: mark)
                    .offset(y: style == .bars ? -edge * 0.24 : 0)
            }.frame(width: edge, height: edge)
        }.accessibilityHidden(true)
    }

    private func drawing(edge: CGFloat, phase: Double) -> some View {
        Canvas { context, size in
            let layout = AccountArcLayout(accounts)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let count = CGFloat(accounts.count)
            for (index, account) in accounts.enumerated() {
                let remaining = min(1, max(0, account.value / 100))

                // Positions are fractions of this account's track, including for sparse account slots.
                func paint(_ lower: Double, _ upper: Double, _ tint: Color, band: Bool = false) {
                    guard upper > lower else { return }
                    if style == .bars {
                        let pitch = min(edge * 0.17, edge * 0.50 / count)
                        let height = pitch * 0.67
                        let row = edge * 0.72 + (CGFloat(index) - (count - 1) / 2) * pitch
                        let track = CGRect(x: 1, y: row - height / 2, width: edge - 2, height: height)
                        var layer = context
                        layer.clip(to: Path(roundedRect: track, cornerRadius: height / 2))
                        let rect = CGRect(x: track.minX + track.width * lower, y: track.minY,
                                          width: track.width * (upper - lower), height: height)
                        layer.fill(Path(rect), with: .color(tint))
                    } else {
                        let rings = style == .rings
                        let pitch = min(edge * 0.14, edge * 0.34 / count)
                        let weight = rings ? min(edge * 0.088, pitch * 0.77) : edge * 0.083
                        let radius = (edge - weight) / 2 - (rings ? pitch * CGFloat(index) : 0)
                        let sector = layout.angles(index, 100)
                        let start = rings ? -90.0 : sector.start
                        let span = rings ? 360.0 : sector.end - sector.start
                        var path = Path()
                        if span * (upper - lower) >= 360 {
                            path.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius,
                                                       width: 2 * radius, height: 2 * radius))
                        } else {
                            path.addArc(center: center, radius: radius, startAngle: .degrees(start + span * lower),
                                        endAngle: .degrees(start + span * upper), clockwise: false)
                        }
                        context.stroke(path, with: .color(tint),
                                       style: StrokeStyle(lineWidth: weight, lineCap: rings && !band ? .round : .butt))
                    }
                }
                paint(0, 1, Ink.levels[0])
                paint(0, 1, account.color.opacity(0.18))
                paint(0, remaining, account.color)
                let bands = tiers[account.slot]?.goldCount ?? 0
                guard remaining > 0, bands > 0 else { continue }
                let lane = remaining / Double(bands)
                for band in 0..<bands {
                    let start = (Double(band) + 0.04 + phase * 0.57) * lane
                    paint(start, start + 0.34 * lane, Color(red: 0.76, green: 0.42, blue: 0.04), band: true)
                    paint(start + 0.03 * lane, start + 0.31 * lane, Color(red: 1, green: 0.79, blue: 0.18), band: true)
                    paint(start + 0.13 * lane, start + 0.20 * lane, Color(red: 1, green: 0.99, blue: 0.84), band: true)
                }
            }
        }
    }
}

struct Balance:Codable,Identifiable {
    let id:String,provider:String,title:String,value:Double,unit:String,observed:Double
    let limit:Double?,reset:Double?,note:String
    var accounts:[QuotaAccount]? = nil
    var primaryWindow:String? = nil
    var displayTitle: String {
        if provider == "anti" && (title == "Gemini" || title == "第三方模型") { return "AG · " + title }
        return provider == "gemini" && title == "Gemini" ? "Gemini App" : title
    }
    func current(at date:Date)->Balance? {
        if let accounts {
            let live=accounts.filter{$0.reset>date.timeIntervalSince1970}.sorted{$0.slot<$1.slot}
            guard !live.isEmpty else{return nil}
            return Balance(id:id,provider:provider,title:title,value:live.reduce(0){$0+$1.value},unit:unit,
                           observed:live.map(\.observed).max() ?? observed,limit:Double(live.count)*100,
                           reset:live.map(\.reset).max(),note:note,accounts:live,primaryWindow:primaryWindow)
        }
        return (reset ?? observed+7*86400)>date.timeIntervalSince1970 ? self : nil
    }
    var amount:String {
        let val=value.formatted(.number.precision(.fractionLength(0...2)))
        if unit=="%" { return value.formatted(.number.precision(.fractionLength(0...1)))+"%" }
        if unit=="CNY" {return "¥"+val};if unit=="USD" {return "$"+val}
        return val+" "+unit
    }
    func confirmedReset(slot: Int, tracks: [QuotaTrack]) -> Double? {
        tracks.first { $0.slot == slot && (primaryWindow == nil || $0.label == primaryWindow) }?.points.last?.reset
    }
    func helpText(tiers: [Int: AccountTier], tracks:[QuotaTrack] = [])->String {
        if let accounts {
            let fmt=Calendar8.formatter("MM-dd HH:mm")
            return ([title+" · 合计剩余 "+amount,note]+accounts.map { a in
                "账号 "+String(a.slot)+" · "+(tiers[a.slot] ?? .standard).name+" · "+a.amount+"  "+a.note+"  记录 "+fmt.string(from:Date(timeIntervalSince1970:a.observed))+(confirmedReset(slot:a.slot,tracks:tracks).map { "  重置 "+fmt.string(from:Date(timeIntervalSince1970:$0)) } ?? "")
            }).joined(separator:"\n")
        }
        return [title+" · "+amount,note,"记录于 "+Calendar8.formatter("MM-dd HH:mm").string(from:Date(timeIntervalSince1970:observed)),
         (provider == "codex" ? confirmedReset(slot:0,tracks:tracks) : reset).map{"重置 "+Calendar8.formatter("MM-dd HH:mm").string(from:Date(timeIntervalSince1970:$0))} ?? ""].filter{!$0.isEmpty}.joined(separator:"\n")
    }
}

// Persist the stable quota ID (one provider may expose several separate meters).
struct QuotaOrder: Equatable {
    let ids: [String]
    static var file: URL { Snapshot.base.appendingPathComponent("quota-order.json") }

    init(ids: [String] = []) {
        var seen = Set<String>()
        self.ids = ids.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    static func read(from file: URL = file) -> Self {
        guard let data = try? Data(contentsOf: file),
              let ids = try? JSONDecoder().decode([String].self, from: data) else { return Self() }
        return Self(ids: ids)
    }

    func write(to file: URL = Self.file) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(ids).write(to: file, options: .atomic)
    }

    private func allIDs(in items: [Balance]) -> [String] {
        var seen = Set(ids)
        let new = items.filter { seen.insert($0.id).inserted }
        // New meters go ahead of a trailing Devin group. Explicitly moved meters keep their positions.
        let devin = Set(items.filter { $0.provider == "devin" }.map(\.id))
        let boundary = ids.lastIndex { !devin.contains($0) && !$0.hasPrefix("devin/") }
            .map { $0 + 1 } ?? 0
        var result = ids
        result.insert(contentsOf: new.filter { $0.provider != "devin" }.map(\.id), at: boundary)
        result.append(contentsOf: new.filter { $0.provider == "devin" }.map(\.id))
        return result
    }

    func arranged(_ items: [Balance]) -> [Balance] {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return allIDs(in: items).compactMap { byID[$0] }
    }

    func moving(_ source: String, to target: String, in items: [Balance]) -> Self {
        var fullOrder = allIDs(in: items)
        let visible = Set(items.map(\.id))
        let slots = fullOrder.indices.filter { visible.contains(fullOrder[$0]) }
        var rows = slots.map { fullOrder[$0] }
        guard source != target, let from = rows.firstIndex(of: source),
              let to = rows.firstIndex(of: target) else { return self }
        let moved = rows.remove(at: from)
        rows.insert(moved, at: to)
        // Expired or temporarily unavailable meters retain their saved slots when they return.
        for (slot, row) in zip(slots, rows) { fullOrder[slot] = row }
        return Self(ids: fullOrder)
    }
}

#if !USAGE_WIDGET
private final class RailInteraction: ObservableObject {
    @Published var dropTarget: String?
    @Published var saveFailed = false
}

private struct QuotaDrag: Codable, Transferable {
    let id: String
    // A private pasteboard tag resolves in both app bundles without a globally registered document type.
    static let type = UTType(tag: "org.tokenatlas.quota-row", tagClass: UTTagClass(rawValue: "com.apple.nspboard-type"),
                             conformingTo: .data)!
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: type).visibility(.ownProcess)
    }
}

@MainActor private final class RailOrderStore: ObservableObject {
    static let shared = RailOrderStore()
    @Published private(set) var order = QuotaOrder.read()
    private let changed = Notification.Name(Snapshot.base.lastPathComponent + ".quotaOrderChanged")
    private var subscription: AnyCancellable?

    private init() {
        subscription = DistributedNotificationCenter.default().publisher(for: changed)
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.order = QuotaOrder.read() }
    }

    func save(_ new: QuotaOrder) throws {
        try new.write()
        order = new
        DistributedNotificationCenter.default().postNotificationName(changed, object: nil, userInfo: nil, deliverImmediately: true)
        WidgetCenter.shared.reloadTimelines(ofKind: TokenAtlasIdentity.widgetKind)
    }
}
#endif

#if !USAGE_WIDGET
private final class QuotaHover:ObservableObject { @Published var inside=false }
struct QuotaTip {
    let item:Balance, anchor:Anchor<CGRect>
}
struct QuotaTipKey:PreferenceKey {
    static let defaultValue:QuotaTip?=nil
    static func reduce(value:inout QuotaTip?,nextValue:()->QuotaTip?) {if let next=nextValue(){value=next}}
}
struct QuotaDetails:View {
    let item:Balance
    var tracks: [QuotaTrack] = []
    @ObservedObject private var tiers = GaugeTiers.shared
    var body:some View {
        VStack(alignment:.leading,spacing:5) {
            HStack {Text(item.title+" · 总剩余").bold();Spacer();Text(item.amount).bold().monospacedDigit()}
            Text(item.note).font(.system(size:9)).foregroundStyle(Ink.mute)
            ForEach(item.accounts ?? []){account in
                HStack(spacing:5) {
                    Circle().fill(account.color).frame(width:7,height:7)
                    Text("账号 "+String(account.slot))
                    let tier = tiers.values[account.slot] ?? .standard
                    Text(tier.name).font(.system(size:9)).foregroundStyle(tier.goldCount > 0 ? Color.yellow : Ink.mute)
                    Spacer();Text(account.amount).monospacedDigit()
                }
                Text(account.note).lineLimit(2).font(.system(size:9)).foregroundStyle(Ink.mute)
                Text("采样 "+Calendar8.formatter("MM-dd HH:mm").string(from:Date(timeIntervalSince1970:account.observed))+(item.confirmedReset(slot:account.slot,tracks:tracks).map { "  ·  重置 "+Calendar8.formatter("MM-dd HH:mm").string(from:Date(timeIntervalSince1970:$0)) } ?? ""))
                    .font(.system(size:9)).foregroundStyle(Ink.mute)
            }
        }.font(.system(size:11)).padding(10).frame(width:250).background(RoundedRectangle(cornerRadius:9).fill(Ink.bg))
            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(.white.opacity(0.22))).shadow(radius:5)
    }
}
#endif

struct Meter:View {
    let item:Balance
    var asOf = Date()
    var style:QuotaStyle = .sectors
    var tracks: [QuotaTrack] = []
    var compactDial = false
    #if !USAGE_WIDGET
    @StateObject private var hover=QuotaHover()
    @ObservedObject private var tierStore = GaugeTiers.shared
    private var tiers: [Int: AccountTier] { tierStore.values }
    #else
    private var tiers: [Int: AccountTier] { item.accounts == nil ? [:] : AccountTiers.read() }
    #endif
    private var tint:Color {
        PlatformID(rawValue:item.provider)?.tint ?? Ink.warm
    }
    var body:some View {
        let diameter: CGFloat = compactDial ? 34 : 43
        let mark: CGFloat = compactDial ? 21 : 26
        let amountOffset: CGFloat = item.accounts == nil ? diameter / 2 + 0.5 : diameter / 2 + (compactDial ? 2 : 5.5)
        let topInset: CGFloat = item.accounts == nil ? (compactDial ? 4 : 7) : (compactDial ? 6 : 12)
        let labels = tiers
        let hint = item.current(at:asOf) == nil ? item.displayTitle + " · 等待新读数" : item.helpText(tiers: labels,tracks:tracks)
        VStack(spacing:1) {
            ZStack {
                if let accounts=item.accounts {AccountGauge(accounts:accounts,style:style,tiers:labels)}
                else {
                    Circle().strokeBorder(tint.opacity(0.16),lineWidth:3.5)
                    if let max=item.limit,max>0 {
                    Circle().inset(by:1.75).trim(from:0,to:min(1,Swift.max(0,item.value/max)))
                        .stroke(tint,style:StrokeStyle(lineWidth:3.5,lineCap:.round)).rotationEffect(.degrees(-90))
                } else { Circle().inset(by:1.7).stroke(tint.opacity(0.75),style:StrokeStyle(lineWidth:2,dash:[2,3])) }
                Image("mark-"+item.provider).resizable().interpolation(.high).scaledToFit().frame(width:mark,height:mark)
                }
                Text(item.current(at: asOf) == nil ? "—" : item.amount).font(.system(size:10,weight:.bold,design:.rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.64).padding(.horizontal,3).background(Ink.bg).foregroundStyle(Ink.text)
                    .offset(y: -amountOffset)
            }.frame(width:diameter,height:diameter).padding(.top,topInset)
                .opacity(item.current(at:asOf) == nil ? 0.45 : 1)
            Text(item.displayTitle + (["周","本周"].contains(item.primaryWindow ?? "") ? " · 周" : "")).font(.system(size:9,weight:.medium)).foregroundStyle(Ink.mute).lineLimit(1).minimumScaleFactor(0.72)
            if item.unit == "%" {
                let stamp = item.accounts?.map(\.observed).min() ?? item.observed
                let aged = asOf.timeIntervalSince1970 - stamp > 180
                Text(QuotaClock.caption(tracks:tracks,primary:item.primaryWindow,slots:item.accounts?.map(\.slot) ?? [],observed:stamp,expired:item.current(at:asOf) == nil,now:asOf))
                    .font(.system(size:8,weight:.medium,design:.monospaced)).foregroundStyle(aged ? Ink.orange : Ink.mute)
                    .lineLimit(1).minimumScaleFactor(0.8).fixedSize(horizontal:false,vertical:true)
            }
        }.padding(.bottom,compactDial ? 1 : 3).frame(maxWidth:.infinity).contentShape(Rectangle()).accessibilityElement(children:.ignore).accessibilityLabel(hint)
        #if !USAGE_WIDGET
        .onHover { hover.inside=$0 }
        .anchorPreference(key:QuotaTipKey.self,value:.bounds){hover.inside && item.accounts != nil ? QuotaTip(item:item,anchor:$0) : nil}
        .help(item.accounts==nil ? hint : "")
        #endif
    }
}

struct WidgetQuotaPage {
    static let spacing: CGFloat = 2
    static let pagerHeight: CGFloat = 14
    private static let minimumRowHeight: CGFloat = 64
    let rowHeight: CGFloat
    let pageCount: Int
    let index: Int
    let visible: Range<Int>

    init(height: CGFloat, count: Int, page: Int) {
        let spacing = Self.spacing
        let stride = Self.minimumRowHeight + spacing
        let room = max(0, height)
        let allFit = CGFloat(count) * stride - spacing <= room
        let available = allFit ? room : max(0, room - Self.pagerHeight - spacing)
        let capacity = max(1, min(count, Int((available + spacing) / stride)))
        rowHeight = min(84, max(0, available - CGFloat(capacity - 1) * spacing) / CGFloat(capacity))
        pageCount = max(1, (count + capacity - 1) / capacity)
        index = max(0, page) % pageCount
        // Keep the final page filled while preserving the saved order.
        let start = min(index * capacity, max(0, count - capacity))
        visible = start..<min(count, start + capacity)
    }
}

struct BalanceRail:View {
    let items:[Balance]
    var asOf = Date()
    var refreshQuotas: (() -> Void)? = nil
    var checkingQuotas = false
    var page:Int=0
    var style:QuotaStyle = .sectors
    var tracks: [String:[QuotaTrack]] = [:]
    #if USAGE_WIDGET
    private let order = QuotaOrder.read()
    #else
    @ObservedObject private var orderStore = RailOrderStore.shared
    @StateObject private var interaction = RailInteraction()
    @State private var opened: String?
    private var order: QuotaOrder { orderStore.order }

    private func save(_ order: QuotaOrder) -> Bool {
        do { try orderStore.save(order); return true }
        catch { interaction.saveFailed = true; return false }
    }

    @discardableResult private func move(_ source: String, to target: String) -> Bool {
        let latest = QuotaOrder.read()
        let changed = latest.moving(source, to: target, in: items)
        guard changed != latest else { return false }
        return save(changed)
    }

    private func reorderable(_ item: Balance, at index: Int, in rows: [Balance]) -> some View {
        interactive(item)
            .padding(.vertical, 1)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .overlay {
                if interaction.dropTarget == item.id {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Ink.text, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                        .allowsHitTesting(false)
                }
            }
            .draggable(QuotaDrag(id: item.id))
            .dropDestination(for: QuotaDrag.self) { payload, _ in
                guard let row = payload.first else { return false }
                return move(row.id, to: item.id)
            } isTargeted: { over in
                if over { interaction.dropTarget = item.id }
                else if interaction.dropTarget == item.id { interaction.dropTarget = nil }
            }
            .contextMenu {
                Button("上移一位") { move(item.id, to: rows[index - 1].id) }.disabled(index == 0)
                Button("下移一位") { move(item.id, to: rows[index + 1].id) }.disabled(index + 1 == rows.count)
                Button("移到最上面") { if let first = rows.first { move(item.id, to: first.id) } }.disabled(index == 0)
                Button("移到最下面") { if let last = rows.last { move(item.id, to: last.id) } }.disabled(index + 1 == rows.count)
                Divider()
                Button("恢复默认顺序") { _ = save(QuotaOrder()) }.disabled(order.ids.isEmpty)
            }
    }
    private func interactive(_ item: Balance) -> some View {
        Button { opened = item.id } label: {
            Meter(item:item,asOf:asOf,style:style,tracks:tracks[item.id] ?? [])
        }.buttonStyle(.plain)
            .popover(isPresented:Binding(get:{ opened == item.id },set:{ if !$0 { opened = nil } }), arrowEdge:.trailing) {
                if item.unit == "%" {
                    QuotaHistoryView(title:item.displayTitle,tracks:tracks[item.id] ?? [],primary:item.primaryWindow,now:asOf)
                        .padding(14).frame(width:320)
                } else {
                    VStack(alignment:.leading) { Text(item.displayTitle).bold(); Text(item.amount); Text(item.note).font(.caption) }.padding()
                }
            }
    }
    #endif

    var body:some View {
        let rows = order.arranged(items)
        VStack(spacing:6) {
            HStack(spacing: 3) {
                Text("剩余额度")
                    .lineLimit(1).minimumScaleFactor(0.7)
                    #if !USAGE_WIDGET
                    .help(rows.count > 1 ? "上下拖动或右键调整额度顺序。" : "当前剩余额度")
                    #endif
                #if USAGE_WIDGET
                Link(destination: URL(string: "tokenatlas://quota-refresh")!) { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("立即刷新额度")
                #else
                if rows.count > 1 { Image(systemName: "arrow.up.arrow.down").font(.system(size: 7)) }
                if checkingQuotas {
                    ProgressView().controlSize(.mini).frame(width: 11, height: 11)
                        .accessibilityLabel("正在查询额度")
                } else if let refreshQuotas {
                    Button(action: refreshQuotas) { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.plain).accessibilityLabel("立即刷新额度").help("向官方来源查询剩余额度")
                }
                #endif
            }
            .font(.system(size:10,weight:.semibold)).foregroundStyle(Ink.mute)
            #if USAGE_WIDGET
            GeometryReader { g in
                let layout = WidgetQuotaPage(height: g.size.height, count: rows.count, page: page)
                VStack(spacing: WidgetQuotaPage.spacing) {
                    ForEach(rows[layout.visible]) { item in
                        Link(destination: quotaURL(item.id)) {
                            Meter(item:item,asOf:asOf,style:style,tracks:tracks[item.id] ?? [],compactDial:layout.rowHeight < 81)
                                .frame(height: layout.rowHeight)
                        }
                    }
                    if layout.pageCount > 1 {
                        Button(intent: SelectUsage(value: "quota-page-" + String((layout.index + 1) % layout.pageCount))) {
                            Text("\(layout.index + 1)/\(layout.pageCount)  ↓")
                                .font(.caption2).frame(maxWidth: .infinity).frame(height: WidgetQuotaPage.pagerHeight)
                        }.buttonStyle(.plain).accessibilityLabel("下一页额度")
                    }
                }
            }
            #else
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    if rows.count == 1, let only = rows.first {
                        interactive(only)
                    } else {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                            reorderable(item, at: index, in: rows)
                        }
                    }
                }.frame(maxWidth: .infinity)
            }.scrollIndicators(.hidden)
            .alert("额度顺序未保存", isPresented: $interaction.saveFailed) { Button("好", role: .cancel) {} }
            #endif
        }.frame(width:65)
    }
}
