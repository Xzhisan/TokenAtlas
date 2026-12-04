import SwiftUI
#if !USAGE_WIDGET
import Combine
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
    func current(at date:Date)->Balance? {
        if let accounts {
            let live=accounts.filter{$0.reset>date.timeIntervalSince1970}.sorted{$0.slot<$1.slot}
            guard !live.isEmpty else{return nil}
            return Balance(id:id,provider:provider,title:title,value:live.reduce(0){$0+$1.value},unit:unit,
                           observed:live.map(\.observed).max() ?? observed,limit:Double(live.count)*100,
                           reset:live.map(\.reset).max(),note:note,accounts:live)
        }
        return (reset ?? observed+7*86400)>date.timeIntervalSince1970 ? self : nil
    }
    var amount:String {
        let val=value.formatted(.number.precision(.fractionLength(0...2)))
        if unit=="%" { return value.formatted(.number.precision(.fractionLength(0...1)))+"%" }
        if unit=="CNY" {return "¥"+val};if unit=="USD" {return "$"+val}
        return val+" "+unit
    }
    func helpText(tiers: [Int: AccountTier])->String {
        if let accounts {
            let fmt=Calendar8.formatter("MM-dd HH:mm")
            return ([title+" · 合计剩余 "+amount,note]+accounts.map { a in
                "账号 "+String(a.slot)+" · "+(tiers[a.slot] ?? .standard).name+" · "+a.amount+"  "+a.note+"  记录 "+fmt.string(from:Date(timeIntervalSince1970:a.observed))+"  重置 "+fmt.string(from:Date(timeIntervalSince1970:a.reset))
            }).joined(separator:"\n")
        }
        return [title+" · "+amount,note,"记录于 "+Calendar8.formatter("MM-dd HH:mm").string(from:Date(timeIntervalSince1970:observed)),
         reset.map{"重置 "+Calendar8.formatter("MM-dd HH:mm").string(from:Date(timeIntervalSince1970:$0))} ?? ""].filter{!$0.isEmpty}.joined(separator:"\n")
    }
}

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
                Text("采样 "+Calendar8.formatter("MM-dd HH:mm").string(from:Date(timeIntervalSince1970:account.observed))+"  ·  重置 "+Calendar8.formatter("MM-dd HH:mm").string(from:Date(timeIntervalSince1970:account.reset)))
                    .font(.system(size:9)).foregroundStyle(Ink.mute)
            }
        }.font(.system(size:11)).padding(10).frame(width:250).background(RoundedRectangle(cornerRadius:9).fill(Ink.bg))
            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(.white.opacity(0.22))).shadow(radius:5)
    }
}
#endif

struct Meter:View {
    let item:Balance
    var style:QuotaStyle = .sectors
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
        let labels = tiers
        let hint = item.helpText(tiers: labels)
        VStack(spacing:3) {
            ZStack {
                if let accounts=item.accounts {AccountGauge(accounts:accounts,style:style,tiers:labels)}
                else {
                    Circle().strokeBorder(tint.opacity(0.16),lineWidth:3.5)
                    if let max=item.limit,max>0 {
                    Circle().inset(by:1.75).trim(from:0,to:min(1,Swift.max(0,item.value/max)))
                        .stroke(tint,style:StrokeStyle(lineWidth:3.5,lineCap:.round)).rotationEffect(.degrees(-90))
                } else { Circle().inset(by:1.7).stroke(tint.opacity(0.75),style:StrokeStyle(lineWidth:2,dash:[2,3])) }
                Image("mark-"+item.provider).resizable().interpolation(.high).scaledToFit().frame(width:26,height:26)
                }
                Text(item.amount).font(.system(size:10,weight:.bold,design:.rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.64).padding(.horizontal,3).background(Ink.bg).foregroundStyle(Ink.text)
                    .offset(y:item.accounts != nil ? -32 : -24)
            }.frame(width:48,height:48).padding(.top,item.accounts != nil ? 15 : 5)
            Text(item.title).font(.system(size:9,weight:.medium)).foregroundStyle(Ink.mute).lineLimit(1).minimumScaleFactor(0.72)
        }.frame(maxWidth:.infinity).contentShape(Rectangle()).accessibilityElement(children:.ignore).accessibilityLabel(hint)
        #if !USAGE_WIDGET
        .onHover { hover.inside=$0 }
        .anchorPreference(key:QuotaTipKey.self,value:.bounds){hover.inside && item.accounts != nil ? QuotaTip(item:item,anchor:$0) : nil}
        .help(item.accounts==nil ? hint : "")
        #endif
    }
}

struct BalanceRail:View {
    let items:[Balance]
    var page:Int=0
    var style:QuotaStyle = .sectors
    var body:some View {
        VStack(spacing:6) {
            Text("剩余额度").font(.system(size:10,weight:.semibold)).foregroundStyle(Ink.mute)
            #if USAGE_WIDGET
            GeometryReader { g in
                let capacity=max(1,Int((g.size.height-18)/70))
                let pages=max(1,(items.count+capacity-1)/capacity)
                let shown=page%pages
                VStack(spacing:4) {
                    ForEach(Array(items.dropFirst(shown*capacity).prefix(capacity))) { Meter(item:$0,style:style) }
                    if pages>1 {Button(intent:SelectUsage(value:"quota-page-"+String((shown+1)%pages))) {
                        Text("\(shown+1)/\(pages)  ↓").font(.caption2)
                    }.buttonStyle(.plain).accessibilityLabel("下一页额度")}
                    Spacer(minLength:0)
                }
            }
            #else
            ScrollView(.vertical) {
                VStack(spacing:10) {ForEach(items){Meter(item:$0,style:style)}}.frame(maxWidth:.infinity)
            }.scrollIndicators(.automatic)
            #endif
        }.frame(width:65)
    }
}
