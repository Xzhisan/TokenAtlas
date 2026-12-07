import SwiftUI
#if !USAGE_WIDGET
import Combine
private final class HeatHover: ObservableObject { @Published var index: Int? }
#endif

private struct HeatGrid {
    static let left: CGFloat = 16, top: CGFloat = 13
    let width: CGFloat, height: CGFloat, weeks: Int
    var column: CGFloat { max(1,(width-Self.left)/CGFloat(weeks)) }
    var row: CGFloat { max(1,(height-Self.top)/7) }

    func slot(_ index: Int) -> CGRect {
        CGRect(x:Self.left+CGFloat(index/7)*column,y:Self.top+CGFloat(index%7)*row,width:column,height:row)
    }
    func tile(_ index: Int) -> CGRect {
        let rect=slot(index)
        let w=max(1,column-min(2.6,column*0.14))
        let h=max(1,min(row-min(2.3,row*0.16),w*0.78))
        return CGRect(x:rect.midX-w/2,y:rect.midY-h/2,width:w,height:h)
    }
    func index(at p:CGPoint) -> Int? {
        guard p.x>=Self.left,p.x<width,p.y>=Self.top,p.y<height else{return nil}
        let week=Int((p.x-Self.left)/column), weekday=Int((p.y-Self.top)/row)
        return week<weeks && weekday<7 ? week*7+weekday : nil
    }
}

private struct Heatmap: View {
    let chart: UsageChart, now: Date, selected: Date, weeks: Int
    var pick: ((Date) -> Void)?
    #if !USAGE_WIDGET
    @StateObject private var hover=HeatHover()
    #endif

    var body: some View {
        let dates = chart.dates, values = chart.heatTotals
        let selectedIndex = chart.index(of: selected)
        #if USAGE_WIDGET
        let hovered:Int?=nil
        #else
        let hovered=hover.index
        #endif
        VStack(alignment:.leading,spacing:3) {
            HStack(spacing:6) {
                Text("每日用量").font(.system(size:11,weight:.semibold))
                if let i=hovered, dates.indices.contains(i) {
                    Text(Calendar8.md.string(from:dates[i])+" · "+compact(values[i])+" Token · "+chart.rarities[i].name)
                        .lineLimit(1).foregroundStyle(Ink.text).accessibilityHidden(true)
                } else { Text("近"+String(weeks)+"周").foregroundStyle(Ink.mute) }
                Spacer(minLength:2)
                HStack(spacing:2.5) {
                    Text("无")
                    RoundedRectangle(cornerRadius:1.5).fill(UsageRarity.none.color).frame(width:8,height:5)
                    Text("未达").padding(.leading,2)
                    RoundedRectangle(cornerRadius:1.5).fill(UsageRarity.below.color).frame(width:8,height:5)
                    Text("少").padding(.leading,2)
                    ForEach(UsageRarity.positive) { tier in
                        RoundedRectangle(cornerRadius:1.5).fill(tier.color).frame(width:8,height:5)
                    }
                    Text("多")
                }.fixedSize().foregroundStyle(Ink.mute)
                    .accessibilityElement(children:.ignore)
                    .help(UsageRarity.legendText)
                    .accessibilityLabel("每日用量等级。"+UsageRarity.legendText)
            }.font(.system(size:9,weight:.medium,design:.monospaced))
            GeometryReader { geo in
                let grid=HeatGrid(width:geo.size.width,height:geo.size.height,weeks:weeks)
                let plot=Canvas { g,_ in
                    for i in dates.indices {
                        let week=i/7, weekday=i%7, rect=grid.tile(i)
                        if weekday == 0, let label = chart.monthLabels[week] {
                            g.draw(Text(label).font(.system(size:9)).foregroundStyle(Ink.mute),
                                   at:CGPoint(x:rect.minX,y:5),anchor:.leading)
                        }
                        if week==0, let label=[0:"一",3:"四",6:"日"][weekday] {
                            g.draw(Text(label).font(.system(size:9)).foregroundStyle(Ink.mute),at:CGPoint(x:5,y:rect.midY))
                        }
                        guard i <= chart.todayIndex else { continue }
                        let radius=min(2.8,rect.height*0.23)
                        let shape=Path(roundedRect:rect,cornerRadius:radius)
                        g.fill(shape,with:.color(chart.rarities[i].color))
                        let selectedDay = i == selectedIndex
                        if selectedDay || hovered==i {
                            let inner=rect.insetBy(dx:1,dy:1)
                            if selectedDay { g.stroke(shape,with:.color(Ink.bg),lineWidth:1.8) }
                            g.stroke(Path(roundedRect:inner,cornerRadius:max(1,radius-0.6)),
                                     with:.color(.white.opacity(selectedDay ? 1 : 0.75)),lineWidth:selectedDay ? 1.8 : 1)
                        }
                    }
                }
                #if USAGE_WIDGET
                plot.overlay(alignment:.topLeading) {
                    HStack(spacing:0) {
                        ForEach(0..<weeks,id:\.self){week in
                            VStack(spacing:0){ ForEach(0..<7,id:\.self){day in
                                let i = week * 7 + day
                                DayTarget(day: dates[i], now: now, formattedKey: chart.keys[i])
                                    .frame(width: grid.column, height: grid.row)
                            }}
                        }
                    }.padding(.top,HeatGrid.top).padding(.leading,HeatGrid.left)
                }
                #else
                plot.contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { tap in
                        if let i=grid.index(at:tap.location),dates[i]<=now {pick?(dates[i])}
                    })
                    .onContinuousHover { phase in
                        var target:Int?
                        if case let .active(point)=phase,let i=grid.index(at:point),dates[i]<=now {target=i}
                        if hover.index != target {hover.index=target}
                    }
                #endif
            }
        }.accessibilityLabel("每日用量矩形热力图，共"+String(weeks)+"周")
    }
}

private struct Bars: View {
    let chart: UsageChart, now: Date, selected: Date
    var pick: ((Date) -> Void)?
    var body: some View {
        let bars = chart.bars, peak = max(1, chart.peak)
        let selectedDay = Calendar8.clock.startOfDay(for: selected)
        GeometryReader { geo in
            let dx=geo.size.width/14, h=max(8,geo.size.height-15)
            let plot = Canvas { g,_ in
                for j in 0...2 {
                    let y=1+(h-2)*CGFloat(j)/2
                    var p=Path(); p.move(to: CGPoint(x:0,y:y)); p.addLine(to:CGPoint(x:geo.size.width,y:y))
                    g.stroke(p,with:.color(Color.white.opacity(0.12)),style:StrokeStyle(lineWidth:0.65,dash:j==2 ? [] : [2,3]))
                }
                for (i, barDay) in bars.enumerated() {
                    let v=barDay.total, x=dx*(CGFloat(i)+0.5), w=min(24,dx*0.6)
                    let height=max(1.7,(h-2)*CGFloat(v)/CGFloat(peak))
                    let highlight = selectedDay == barDay.day
                    let r=CGRect(x:x-w/2,y:h-height,width:w,height:height)
                    let bar=Path(roundedRect:r,cornerRadius:min(3,height/2))
                    g.drawLayer { layer in
                        layer.clip(to:bar)
                        layer.fill(bar,with:.color(Ink.levels[0]))
                        if v>0 {
                            var bottom=r.maxY
                            for (source, used) in zip(PlatformID.allCases, barDay.amounts) {
                                guard used>0 else{continue}
                                let segment=height*CGFloat(used)/CGFloat(v)
                                bottom-=segment
                                layer.fill(Path(CGRect(x:r.minX,y:bottom,width:w,height:segment)),with:.color(source.tint))
                            }
                        }
                    }
                    if highlight {
                        g.stroke(bar,with:.color(Ink.text),lineWidth:1.2)
                    }
                    if let label = barDay.label {
                        g.draw(Text(label).font(.system(size:9,design:.monospaced)).foregroundStyle(i==13 ? Ink.warm : Ink.mute),at:CGPoint(x:i == 0 ? 0 : i == 13 ? geo.size.width : x,y:h+8),
                                   anchor:i == 0 ? .leading : i == 13 ? .trailing : .center)
                    }
                }
            }
            if let pick {
                plot.contentShape(Rectangle()).gesture(SpatialTapGesture().onEnded { tap in
                    pick(bars[min(13,max(0,Int(tap.location.x/dx)))].day)
                })
            } else {
                #if USAGE_WIDGET
                plot.overlay {
                    HStack(spacing: 0) {
                        ForEach(bars.indices, id: \.self) { i in
                            DayTarget(day: bars[i].day, now: now, formattedKey: bars[i].key)
                                .frame(width: dx, height: geo.size.height)
                        }
                    }
                }
                #else
                plot
                #endif
            }
        }.accessibilityLabel("近十四天每日合计，最高\(compact(peak)) Token")
    }
}
func quotaURL(_ id: String) -> URL {
    var link = URLComponents()
    link.scheme = "tokenatlas"; link.host = "quota-history"
    link.queryItems = [URLQueryItem(name:"id",value:id)]
    return link.url!
}

struct Dashboard: View {
    let snapshot: Snapshot, now: Date, selected: Date, wide: Bool
    var pick: ((Date) -> Void)? = nil
    var agent:PlatformID?=nil
    var focus:((PlatformID?)->Void)?=nil
    var quotaPage=0
    var quotaStyle:QuotaStyle = .sectors
    var refreshQuotas: (() -> Void)? = nil
    var checkingQuotas = false
    var footerAccessory: (() -> AnyView)? = nil
    @Binding var usage: UsagePanelState
    private var dayPick: ((Date) -> Void)? {
        guard let pick else { return nil }
        return { date in usage.setCumulative(false); pick(date) }
    }
    private var today:Bool {Calendar8.clock.isDate(now,inSameDayAs:selected)}

    private var coverageNotice: (title: String, detail: String)? {
        let work = snapshot.unmeteredWorkTime(on: selected)
        let codex = snapshot.unmeteredCodexTime(on: selected)
        guard work != nil || codex != nil else { return nil }
        var detail = [String]()
        if let work {
            detail.append(Calendar8.hm.string(from: work) + " 观察到 GPT Work 会话活动，本机没有对应的云端 Token 明细。")
        }
        if let codex {
            detail.append(Calendar8.hm.string(from: codex) + " 的本地 Codex 调用缺少精确 Token 数。")
        }
        detail.append("时间为 UTC+8。当日和累计只合计可核实的用量。")
        let title = work != nil ? "GPT Work 用量未计入" : "Codex 有活动 · Token 明细缺失"
        return (title, detail.joined(separator: "\n"))
    }

    private func noticeLabel(_ notice: (title: String, detail: String)) -> some View {
        Text(notice.title)
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(Ink.warm)
            .lineLimit(1)
            .help(notice.detail)
            .accessibilityHint(notice.detail)
    }

    private var lifetimeValue:some View {
        let total = snapshot.lifetime
        return VStack(spacing:1) {
            Text("累计消耗 · Token").font(.system(size:10,weight:.medium)).foregroundStyle(Ink.mute)
            Text(compact(total)).font(.system(size:wide ? 29 : 22,weight:.bold,design:.rounded))
                .lineLimit(1).minimumScaleFactor(0.8).monospacedDigit().foregroundStyle(Ink.text)
                .help(total.formatted()+" Token · 点按查看输入、缓存和输出").accessibilityLabel("累计消耗 "+total.formatted()+" Token")
        }
    }
    private var lifetime: some View {
        UsageControl(option: "lifetime", action: {
            usage.select(.parts)
            usage.setCumulative(true)
            focus?(nil)
        }) { lifetimeValue }
        .accessibilityHint("查看普通输入、缓存读取和输出，可切换当日或累计")
    }

    private func recentBars(_ chart: UsageChart) -> some View {
        let peak = chart.peak
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("近 14 天").font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 2)
                Text("峰值 " + compact(peak))
                    .font(.system(size: 9, design: .monospaced)).foregroundStyle(Ink.mute).lineLimit(1)
            }
            Bars(chart: chart, now: now, selected: selected, pick: dayPick)
        }
    }

    private var daySummary:some View {
        let title=today ? "当日汇总" : Calendar8.md.string(from:selected)+" 汇总"
        let total=snapshot.total(selected)
        return VStack(alignment:.leading,spacing:2) {
            HStack(spacing:4) {
                Text(title+(snapshot.partial(selected) ? " · 已统计" : ""))
                if !today {
                    #if USAGE_WIDGET
                    Button(intent:SelectUsage(value:"today")){Text("今天")}.buttonStyle(.plain).foregroundStyle(Ink.levels[3])
                    #else
                    if let dayPick {Button("今天"){dayPick(now)}.buttonStyle(.plain).foregroundStyle(Ink.levels[3])}
                    #endif
                }
            }.font(.system(size:10,weight:.medium)).foregroundStyle(Ink.mute)
            Text(compact(total)).font(.system(size:wide ? 22 : 16,weight:.semibold,design:.rounded))
                .monospacedDigit().lineLimit(1).accessibilityLabel(title+" "+total.formatted()+" Token")
        }
    }
    private var sources:some View {
        let active = snapshot.sources(on: selected)
        let layout = wide ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 3))
                          : AnyLayout(HStackLayout(spacing: 9))
        return layout {
            ForEach(active.prefix(2),id:\.self){p in
                HStack(spacing:5) {
                    RoundedRectangle(cornerRadius:1.5).fill(p.tint).frame(width:6,height:6)
                    Text(p.name).foregroundStyle(Ink.mute)
                    Text(compact(snapshot.amount(p,on:selected))).monospacedDigit()
                }
            }
            if active.count>2 {Text("另有 "+String(active.count-2)+" 个来源").font(.caption2).foregroundStyle(Ink.mute)}
        }.font(.system(size:wide ? 11 : 9,weight:.medium)).lineLimit(1)
    }

    var body:some View {
        if snapshot.remaining == 0 && snapshot.detectedSources.isEmpty && snapshot.lifetime == 0 {
            VStack(spacing: 8) {
                Image(systemName: "folder.badge.questionmark").foregroundStyle(Ink.mute)
                Text("尚未发现用量来源").font(.headline)
                Text(snapshot.coverageIssues.first ?? snapshot.relevantAdapterIssues.first ?? "添加本机 Agent 的数据位置，或导入已有用量。")
                    .font(.caption).foregroundStyle(Ink.mute)
                Link("设置数据来源", destination: URL(string: "tokenatlas://settings")!)
                    .font(.callout).foregroundStyle(Ink.warm)
            }.frame(maxWidth: .infinity, maxHeight: .infinity).foregroundStyle(Ink.text)
        } else {
            populated
        }
    }

    private var populated: some View {
        VStack(spacing:wide ? 7 : 4) {
            HStack(spacing:6) {
                daySummary.frame(maxWidth:.infinity,alignment:.leading)
                lifetime
                if wide { sources.frame(maxWidth:.infinity,alignment:.trailing) }
            }
            if !wide { sources.frame(maxWidth:.infinity,alignment:.trailing) }
            Divider().overlay(.white.opacity(0.07))
            HStack(spacing:wide ? 12 : 6) {
                let recentExpired = (snapshot.expiredBalances ?? []).filter { item in
                    guard let end=item.reset else {return false}
                    return end <= now.timeIntervalSince1970 && now.timeIntervalSince1970-end < 86400
                }
                let meters=((snapshot.balances ?? []) + recentExpired).compactMap { item in
                    item.current(at:now) ?? (item.unit == "%" && now.timeIntervalSince1970 - (item.reset ?? item.observed) < 86400 ? item : nil)
                }
                if !meters.isEmpty {BalanceRail(items:snapshot.balancesByUsage(meters),asOf:now,refreshQuotas:refreshQuotas,checkingQuotas:checkingQuotas,page:quotaPage,style:quotaStyle,tracks:snapshot.quotaTracks ?? [:]);Divider().overlay(.white.opacity(0.08))}
                GeometryReader { geo in
                    let weeks=wide ? 26 : 13
                    let chart = snapshot.chart(ending: now, weeks: weeks)
                    let columns = geo.size.width >= 400
                    let reserve: CGFloat = 138
                    let minimumHeatHeight: CGFloat = 64
                    let panelWidth = min(365, floor(geo.size.width * 0.53))
                    let heatHeight = columns ? min(179, max(minimumHeatHeight, geo.size.height - reserve))
                                             : min(110, max(52, geo.size.height - 201))
                    let panel = UsagePanel(snapshot: snapshot, day: selected, agent: agent, focus: focus, state: $usage)
                    VStack(alignment: .leading, spacing: columns ? 5 : 3) {
                        Heatmap(chart: chart, now: now, selected: selected, weeks: weeks, pick: dayPick)
                            .frame(height: heatHeight)
                        Divider().overlay(.white.opacity(0.08))
                        if columns {
                            HStack(alignment: .top, spacing: 9) {
                                recentBars(chart)
                                Divider().overlay(.white.opacity(0.08))
                                panel.frame(width: panelWidth)
                            }.frame(maxHeight: .infinity)
                        } else {
                            recentBars(chart).frame(height: 36)
                            Divider().overlay(.white.opacity(0.08))
                            panel
                        }
                        let notice = coverageNotice
                        let quotaIssues = snapshot.relevantAdapterIssues.filter { $0.contains(" 额度 · ") }
                        let showRank = snapshot.leaderboardRank != nil && snapshot.leaderboardDay == Calendar8.key(now)
                        let ownLine = geo.size.width < 320 || snapshot.remaining > 0 || !snapshot.coverageIssues.isEmpty || !quotaIssues.isEmpty || showRank
                        if let notice, ownLine { noticeLabel(notice) }
                        HStack(spacing:4) {
                            Circle().fill(snapshot.partial(selected) ? Ink.orange : Ink.levels[3]).frame(width:4,height:4)
                            if let notice, !ownLine {
                                noticeLabel(notice)
                            } else {
                                Text(snapshot.remaining>0 ? "正在补齐历史 · 剩余 \(snapshot.remaining) 份" : !snapshot.coverageIssues.isEmpty ? snapshot.coverageIssues.joined(separator:" · ") : "本机用量 · UTC+8").lineLimit(1)
                            }
                            Spacer(minLength:3)
                            if let rank = snapshot.leaderboardRank, showRank {
                                Link("今日榜 #"+String(rank),destination:URL(string:"tokenatlas://leaderboard")!).foregroundStyle(Ink.warm)
                            }
                            if let first = quotaIssues.first {
                                Text(first).foregroundStyle(Ink.orange).lineLimit(1)
                                    .help(quotaIssues.joined(separator: "\n"))
                            }
                            let last=Date(timeIntervalSince1970:snapshot.updated)
                            let stamp = "用量 " + (Calendar8.clock.isDate(now,inSameDayAs:last) ? "" : Calendar8.md.string(from:last)+" ") + Calendar8.hm.string(from:last)
                            #if USAGE_WIDGET
                            Link("交互看板", destination: usage.interactiveURL(day: selected, agent: agent))
                                .foregroundStyle(Ink.warm).fixedSize()
                                .help("在 Mac 看板中悬停扇区查看模型和 Token")
                            Button(intent: RefreshUsageWidget()) {
                                HStack(spacing: 3) { Text(stamp); Image(systemName: "arrow.clockwise") }
                            }.buttonStyle(.plain).accessibilityLabel("刷新看板，" + stamp)
                             .help("读取本机最近一次采集的用量")
                            #else
                            if let footerAccessory { footerAccessory().fixedSize() }
                            Text(stamp)
                            #endif
                        }.font(.system(size:9,design:.monospaced)).foregroundStyle(Ink.mute).lineLimit(1)
                    }
                }
            }
        }.foregroundStyle(Ink.text)
        #if USAGE_WIDGET
        .contentTransition(.identity)
        .animation(nil, value: Calendar8.key(selected))
        #else
        .overlayPreferenceValue(QuotaTipKey.self){ tip in
            if let tip {
                GeometryReader { geo in
                    let a=geo[tip.anchor]
                    QuotaDetails(item:tip.item,tracks:snapshot.quotaTracks?[tip.item.id] ?? []).fixedSize(horizontal:false,vertical:true)
                        .offset(x:min(a.maxX+7,max(0,geo.size.width-250)),
                                y:max(0,min(a.minY,geo.size.height-CGFloat(52+42*(tip.item.accounts?.count ?? 1)))))
                        .allowsHitTesting(false)
                }
            }
        }
        .shareInspectionOverlay()
        #endif
    }
}
struct Waiting: View {
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Image(systemName:"chart.dots.scatter").font(.title).foregroundStyle(Ink.warm)
            Text("Agent 用量").font(.title2.bold())
            Text("打开 App，读取本机的首次统计。").font(.callout).foregroundStyle(Ink.mute)
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.center).foregroundStyle(Ink.text)
    }
}
