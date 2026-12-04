import SwiftUI
#if !USAGE_WIDGET
import Combine
private final class ShareHover:ObservableObject { @Published var text:String?; var size=CGSize.zero }
#endif
struct SliceShape: Shape {
    let start:Double,end:Double
    func path(in rect:CGRect)->Path {
        let r=min(rect.width,rect.height)/2, center=CGPoint(x:rect.midX,y:rect.midY)
        let a=Angle.degrees(start*360-90), b=Angle.degrees(end*360-90)
        var p=Path()
        p.addArc(center:center,radius:r,startAngle:a,endAngle:b,clockwise:false)
        p.addArc(center:center,radius:r*0.55,startAngle:b,endAngle:a,clockwise:true)
        p.closeSubpath(); return p
    }
}
private struct Slice: Identifiable {
    let id:String,value:Int64,color:Color,agent:PlatformID?,tip:String
}
struct ShareView:View {
    let snapshot:Snapshot, day:Date, agent:PlatformID?, wide:Bool
    var focus:((PlatformID?)->Void)?
    #if !USAGE_WIDGET
    @StateObject private var hover=ShareHover()
    #endif
    private let palette=[PlatformID.codex.tint,PlatformID.anti.tint,Ink.levels[3],Ink.warm,Ink.orange,PlatformID.gemini.tint]
    private var items:[Slice] {
        if let agent {
            return snapshot.breakdown(agent,on:day).enumerated().map { i,m in
                Slice(id:m.id,value:m.value,color:palette[i%palette.count],agent:nil,tip:m.id+" · "+m.value.formatted()+" Token\n"+m.variants.joined(separator:", "))
            }
        }
        return snapshot.sources(on:day).map { p in
            let n=snapshot.amount(p,on:day)
            let modelLines=snapshot.breakdown(p,on:day).map { $0.id+"  "+percent($0.value,n)+"  ·  "+compact($0.value) }
            return Slice(id:p.name,value:n,color:p.tint,agent:p,
                         tip:([p.name+"　"+n.formatted()+" Token"]+modelLines).joined(separator:"\n"))
        }
    }
    var body:some View {
        let list=items, sum=list.reduce(Int64(0)){$0+$1.value}
        VStack(alignment:.leading,spacing:4) {
            HStack(spacing:4) {
                Text(agent?.name ?? "用量占比").font(.system(size:11,weight:.semibold)).lineLimit(1)
                if agent != nil {
                    action(nil) { Image(systemName:"arrow.uturn.backward").font(.system(size:9)).foregroundStyle(Ink.mute) }.accessibilityLabel("返回 Agent 占比")
                }
                Spacer(minLength:0)
            }
            HStack(alignment:.center,spacing:wide ? 8 : 3) {
                ZStack {
                    Circle().strokeBorder(Ink.levels[0],lineWidth:8)
                    ForEach(Array(list.enumerated()),id:\.element.id){ i,s in
                        let before=list.prefix(i).reduce(Int64(0)){$0+$1.value}
                        if s.value>0 && sum>0 {
                            let wedge=SliceShape(start:Double(before)/Double(sum),end:Double(before+s.value)/Double(sum))
                            if agent==nil {
                                action(s.agent) { wedge.fill(s.color).contentShape(wedge) }.help(s.tip).accessibilityLabel(s.tip)
                            } else {wedge.fill(s.color).contentShape(wedge).help(s.tip).accessibilityLabel(s.tip)}
                        }
                    }
                }.aspectRatio(1,contentMode:.fit).frame(maxWidth:wide ? 59 : 34,maxHeight:wide ? 59 : 34)
                #if !USAGE_WIDGET
                .onGeometryChange(for:CGSize.self,of:{$0.size}) { hover.size=$0 }
                .onContinuousHover { phase in
                    guard case let .active(point)=phase else {hover.text=nil;return}
                    let x=point.x-hover.size.width/2,y=point.y-hover.size.height/2
                    let radius=min(hover.size.width,hover.size.height)/2,dist=hypot(x,y)
                    guard sum>0,dist<=radius,dist>=radius*0.55 else {hover.text=nil;return}
                    let f=(atan2(y,x)/(2*Double.pi)+1.25).truncatingRemainder(dividingBy:1)
                    var accumulated:Int64=0
                    for s in list {
                        accumulated+=s.value
                        if f<Double(accumulated)/Double(sum) {hover.text=s.tip;break}
                    }
                }
                #endif
                if wide {
                    VStack(alignment:.leading,spacing:4) {
                        ForEach(list.prefix(2)) { s in
                            if agent == nil { action(s.agent){legend(s,sum)}.help(s.tip) }
                            else { legend(s,sum).help(s.tip) }
                        }
                        if let agent, list.count>2 {
                            Link("全部 \(list.count) 个模型 ›",destination:detailURL(day,agent))
                                .font(.system(size:9)).foregroundStyle(Ink.mute)
                        } else if agent==nil && list.count>2 { Link("全部 \(list.count) 个来源 ›", destination:detailURL(day,nil)).font(.system(size:9)).foregroundStyle(Ink.mute) } else if sum==0 { Text("当日暂无记录").font(.caption2).foregroundStyle(Ink.mute) }
                    }
                }
            }.frame(maxHeight:.infinity)
        }
        #if !USAGE_WIDGET
        .overlay(alignment:.topTrailing) {
            if let text=hover.text {
                Text(verbatim:text).font(.system(size:10,design:.monospaced)).fixedSize().padding(9)
                    .background(RoundedRectangle(cornerRadius:8).fill(Color(white:0.17)))
                    .overlay(RoundedRectangle(cornerRadius:8).stroke(Color.white.opacity(0.15)))
                    .alignmentGuide(.top){$0[.bottom]+4}.allowsHitTesting(false)
            }
        }
        #endif
    }
    private func legend(_ s:Slice,_ sum:Int64)->some View {
        HStack(spacing:3) {
            Circle().fill(s.color).frame(width:5,height:5)
            Text(s.id).lineLimit(1).truncationMode(.middle)
            Spacer(minLength:1)
            Text(percent(s.value,sum)).monospacedDigit().foregroundStyle(Ink.mute)
        }.font(.system(size:10))
    }
    @ViewBuilder private func action<L:View>(_ value:PlatformID?,@ViewBuilder label:()->L)->some View {
        #if USAGE_WIDGET
        Button(intent:SelectUsage(value:value?.rawValue ?? "all")){label()}.buttonStyle(.plain)
        #else
        Button {hover.text=nil;focus?(value)} label:{label()}.buttonStyle(.plain)
        #endif
    }
}
func detailURL(_ date:Date,_ agent:PlatformID?)->URL {
    URL(string:"tokenatlas://day/"+Calendar8.key(date)+(agent.map{"?agent="+$0.rawValue} ?? ""))!
}
