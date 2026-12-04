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
    let snapshot: Snapshot, now: Date, selected: Date, weeks: Int
    var pick: ((Date) -> Void)?
    #if !USAGE_WIDGET
    @StateObject private var hover=HeatHover()
    #endif

    var body: some View {
        let first=Calendar8.day(Calendar8.weekStart(now),-(weeks-1)*7)
        let dates=(0..<(weeks*7)).map { Calendar8.day(first,$0) }
        let values=dates.map(snapshot.total)
        let nonzero=values.filter{$0>0}.sorted()
        let cuts=[0.25,0.5,0.75].map { nonzero.isEmpty ? Int64.max : nonzero[Int(Double(nonzero.count-1)*$0)] }
        #if USAGE_WIDGET
        let hovered:Int?=nil
        #else
        let hovered=hover.index
        #endif
        VStack(alignment:.leading,spacing:3) {
            HStack(spacing:6) {
                Text("每日用量").font(.system(size:11,weight:.semibold))
                if let i=hovered, dates.indices.contains(i) {
                    Text(Calendar8.md.string(from:dates[i])+" · "+compact(values[i])+" Token")
                        .lineLimit(1).foregroundStyle(Ink.text).accessibilityHidden(true)
                } else { Text("近"+String(weeks)+"周").foregroundStyle(Ink.mute) }
                Spacer(minLength:2)
                HStack(spacing:2.5) {
                    Text("少")
                    ForEach(Ink.levels.indices,id:\.self){i in
                        RoundedRectangle(cornerRadius:1.5).fill(Ink.levels[i]).frame(width:8,height:5)
                    }
                    Text("多")
                }.foregroundStyle(Ink.mute)
            }.font(.system(size:9,weight:.medium,design:.monospaced))
            GeometryReader { geo in
                let grid=HeatGrid(width:geo.size.width,height:geo.size.height,weeks:weeks)
                let plot=Canvas { g,_ in
                    var lastMonth = -4
                    for (i,date) in dates.enumerated() {
                        let week=i/7, weekday=i%7, rect=grid.tile(i)
                        if weekday==0 && (week==0 || Calendar8.clock.component(.day,from:date)<=7) && week-lastMonth>=3 && week<weeks-1 {
                            let month=Calendar8.clock.component(.month,from:date)
                            g.draw(Text(String(month)+"月").font(.system(size:9)).foregroundStyle(Ink.mute),
                                   at:CGPoint(x:rect.minX,y:5),anchor:.leading)
                            lastMonth=week
                        }
                        if week==0, let label=[0:"一",3:"四",6:"日"][weekday] {
                            g.draw(Text(label).font(.system(size:9)).foregroundStyle(Ink.mute),at:CGPoint(x:5,y:rect.midY))
                        }
                        guard date<=now else{continue}
                        let n=values[i], level=n==0 ? 0 : 1+cuts.filter{n>$0}.count
                        let radius=min(2.8,rect.height*0.23)
                        let shape=Path(roundedRect:rect,cornerRadius:radius)
                        g.fill(shape,with:.color(Ink.levels[level]))
                        let selectedDay=Calendar8.clock.isDate(date,inSameDayAs:selected)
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
                                DayTarget(day:dates[week*7+day],now:now).frame(width:grid.column,height:grid.row)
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
    let snapshot: Snapshot, now: Date, selected: Date
    var pick: ((Date) -> Void)?
    var body: some View {
        let dates = (0..<14).map { Calendar8.day(now,$0-13) }
        let peak = max(1,dates.map { snapshot.total($0) }.max() ?? 0)
        GeometryReader { geo in
            let dx=geo.size.width/14, h=max(8,geo.size.height-15)
            let plot = Canvas { g,_ in
                for j in 0...2 {
                    let y=1+(h-2)*CGFloat(j)/2
                    var p=Path(); p.move(to: CGPoint(x:0,y:y)); p.addLine(to:CGPoint(x:geo.size.width,y:y))
                    g.stroke(p,with:.color(Color.white.opacity(0.12)),style:StrokeStyle(lineWidth:0.65,dash:j==2 ? [] : [2,3]))
                }
                for (i,d) in dates.enumerated() {
                    let v=snapshot.total(d), x=dx*(CGFloat(i)+0.5), w=min(24,dx*0.6)
                    let height=max(1.7,(h-2)*CGFloat(v)/CGFloat(peak))
                    let highlight=Calendar8.clock.isDate(selected,inSameDayAs:d)
                    let r=CGRect(x:x-w/2,y:h-height,width:w,height:height)
                    let bar=Path(roundedRect:r,cornerRadius:min(3,height/2))
                    g.drawLayer { layer in
                        layer.clip(to:bar)
                        layer.fill(bar,with:.color(Ink.levels[0]))
                        if v>0 {
                            var bottom=r.maxY
                            for source in PlatformID.allCases {
                                let used=snapshot.amount(source,on:d)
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
                    if i==0 || i==6 || i==13 {
                        let label=i==13 ? "今天" : Calendar8.md.string(from:d)
                        g.draw(Text(label).font(.system(size:9,design:.monospaced)).foregroundStyle(i==13 ? Ink.warm : Ink.mute),at:CGPoint(x:x,y:h+8))
                    }
                }
            }
            if let pick {
                plot.contentShape(Rectangle()).gesture(SpatialTapGesture().onEnded { tap in
                    pick(dates[min(13,max(0,Int(tap.location.x/dx)))])
                })
            } else {
                #if USAGE_WIDGET
                plot.overlay { HStack(spacing:0) { ForEach(dates,id:\.self) { d in DayTarget(day:d,now:now).frame(maxWidth:.infinity,maxHeight:.infinity) } } }
                #else
                plot
                #endif
            }
        }.accessibilityLabel("近十四天每日合计，最高\(compact(peak)) Token")
    }
}
struct Dashboard: View {
    let snapshot: Snapshot, now: Date, selected: Date, wide: Bool
    var pick: ((Date) -> Void)? = nil
    var agent:PlatformID?=nil
    var focus:((PlatformID?)->Void)?=nil
    var quotaPage=0
    var quotaStyle:QuotaStyle = .sectors
    private var today:Bool {Calendar8.clock.isDate(now,inSameDayAs:selected)}

    private var lifetime:some View {
        VStack(spacing:1) {
            Text("累计消耗 · Token").font(.system(size:10,weight:.medium)).foregroundStyle(Ink.mute)
            Text(compact(snapshot.lifetime)).font(.system(size:wide ? 29 : 22,weight:.bold,design:.rounded))
                .lineLimit(1).minimumScaleFactor(0.8).monospacedDigit().foregroundStyle(Ink.text)
                .help(snapshot.lifetime.formatted()+" Token").accessibilityLabel("累计消耗 "+snapshot.lifetime.formatted()+" Token")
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
                    if let pick {Button("今天"){pick(now)}.buttonStyle(.plain).foregroundStyle(Ink.levels[3])}
                    #endif
                }
            }.font(.system(size:10,weight:.medium)).foregroundStyle(Ink.mute)
            Text(compact(total)).font(.system(size:wide ? 22 : 16,weight:.semibold,design:.rounded))
                .monospacedDigit().lineLimit(1).accessibilityLabel(title+" "+total.formatted()+" Token")
        }
    }
    private var sources:some View {
        let active=snapshot.sources(on:selected).sorted{snapshot.amount($0,on:selected)>snapshot.amount($1,on:selected)}
        return VStack(alignment:.trailing,spacing:3) {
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
        VStack(spacing:wide ? 7 : 4) {
            if wide {
                HStack(spacing:6) {
                    daySummary.frame(maxWidth:.infinity,alignment:.leading)
                    lifetime
                    sources.frame(maxWidth:.infinity,alignment:.trailing)
                }
            } else {
                lifetime
                HStack {daySummary;Spacer(minLength:3);sources}
            }
            Divider().overlay(.white.opacity(0.07))
            HStack(spacing:wide ? 12 : 6) {
                let meters=(snapshot.balances ?? []).compactMap{$0.current(at:now)}
                if !meters.isEmpty {BalanceRail(items:meters,page:quotaPage,style:quotaStyle);Divider().overlay(.white.opacity(0.08))}
                GeometryReader { geo in
                    let weeks=wide ? 26 : 13
                    VStack(alignment:.leading,spacing:wide ? 7 : 4) {
                        Heatmap(snapshot:snapshot,now:now,selected:selected,weeks:weeks,pick:pick)
                            .frame(height:min(wide ? 179 : 144,max(82,geo.size.height*(wide ? 0.57 : 0.52))))
                        Divider().overlay(.white.opacity(0.08))
                        HStack(alignment:.top,spacing:wide ? 14 : 6) {
                            VStack(alignment:.leading,spacing:4) {
                                HStack {
                                    Text("近 14 天").font(.system(size:11,weight:.semibold))
                                    Spacer(minLength:2)
                                    Text("峰值 "+compact((0..<14).map{snapshot.total(Calendar8.day(now,-$0))}.max() ?? 0))
                                        .font(.system(size:9,design:.monospaced)).foregroundStyle(Ink.mute).lineLimit(1)
                                }
                                Bars(snapshot:snapshot,now:now,selected:selected,pick:pick)
                            }
                            Divider().overlay(.white.opacity(0.08))
                            ShareView(snapshot:snapshot,day:selected,agent:agent,wide:wide,focus:focus)
                                .frame(width:wide ? min(235,geo.size.width*0.34) : 57)
                        }.frame(maxHeight:.infinity)
                        HStack(spacing:4) {
                            Circle().fill(snapshot.partial(selected) ? Ink.orange : Ink.levels[3]).frame(width:4,height:4)
                            Text(snapshot.remaining>0 ? "正在补齐历史 · 剩余 \(snapshot.remaining) 份" : !snapshot.issues.isEmpty ? snapshot.issues.joined(separator:" · ") : "本机用量 · UTC+8").lineLimit(1)
                            Spacer(minLength:3)
                            if let rank=snapshot.leaderboardRank,snapshot.leaderboardDay==Calendar8.key(now) {
                                Link("今日榜 #"+String(rank),destination:URL(string:"tokenatlas://leaderboard")!).foregroundStyle(Ink.warm)
                            }
                            let last=Date(timeIntervalSince1970:snapshot.updated)
                            Text((Calendar8.clock.isDate(now,inSameDayAs:last) ? "" : Calendar8.md.string(from:last)+" ")+Calendar8.hm.string(from:last)+" 更新")
                        }.font(.system(size:9,design:.monospaced)).foregroundStyle(Ink.mute)
                    }
                }
            }
        }.foregroundStyle(Ink.text)
        #if !USAGE_WIDGET
        .overlayPreferenceValue(QuotaTipKey.self){ tip in
            if let tip {
                GeometryReader { geo in
                    let a=geo[tip.anchor]
                    QuotaDetails(item:tip.item).fixedSize(horizontal:false,vertical:true)
                        .offset(x:min(a.maxX+7,max(0,geo.size.width-250)),
                                y:max(0,min(a.minY,geo.size.height-CGFloat(52+42*(tip.item.accounts?.count ?? 1)))))
                        .allowsHitTesting(false)
                }
            }
        }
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
