import SwiftUI
import AppKit
import Combine
import WidgetKit

@MainActor final class SourceState:ObservableObject {
    @Published var message=""
    @Published var showCodex=false
    @Published var style=QuotaStyle.read()
    func select(_ mode:QuotaStyle) {
        do {
            try FileManager.default.createDirectory(at:Snapshot.base,withIntermediateDirectories:true)
            try JSONEncoder().encode(mode).write(to:QuotaStyle.file,options:.atomic)
            style=mode
            DistributedNotificationCenter.default().postNotificationName(QuotaStyle.changed,object:nil,userInfo:nil,deliverImmediately:true)
            WidgetCenter.shared.reloadTimelines(ofKind:TokenAtlasIdentity.widgetKind)
        }catch {message="额度样式未保存。"}
    }
    @Published var homes=[String]()
    @Published var liveAccounts = [QuotaAccount]()
    @Published var tiers = AccountTiers.read()
    @Published var demoCount=1
    @Published var demoValues=[100.0,100.0,100.0]
    @Published var demoSlots = [1,2,3]
    func reloadAccounts() {
        let now=Date()
        let balances = Snapshot.read()?.balances ?? []
        let accounts = balances.filter { $0.provider == "codex" }.flatMap { $0.current(at: now)?.accounts ?? [] }
        liveAccounts = Dictionary(accounts.map { ($0.slot, $0) }, uniquingKeysWith: {
            $0.observed >= $1.observed ? $0 : $1
        }).values.sorted { $0.slot < $1.slot }
        tiers = AccountTiers.read()
    }
    func setTier(_ tier: AccountTier, for slot: Int) {
        guard tier != (tiers[slot] ?? .standard) else { return }
        do {
            try AccountTiers.set(tier, for: slot)
            tiers = AccountTiers.read()
            DistributedNotificationCenter.default().postNotificationName(AccountTiers.changed, object:nil, userInfo:nil, deliverImmediately:true)
            WidgetCenter.shared.reloadTimelines(ofKind:TokenAtlasIdentity.widgetKind)
            Task.detached(priority:.utility) { _ = Service.collect(forcePhone:true) }
        } catch { message = "账号套餐标记未保存。" }
    }
    func preparePreview() {
        reloadAccounts()
        let sample = liveAccounts.prefix(demoValues.count)
        demoCount=max(1,sample.count)
        demoValues=[100.0,100.0,100.0]
        demoSlots = sample.map(\.slot)
        for slot in 1...3 where demoSlots.count < 3 && !demoSlots.contains(slot) { demoSlots.append(slot) }
        for (index,account) in sample.enumerated() {demoValues[index]=account.value}
    }
    func updateHomes(_ paths:[String],refresh:@escaping ()->Void) {
        do {
            let file=Snapshot.base.appendingPathComponent("codex-homes.json")
            try JSONEncoder().encode(paths).write(to:file,options:.atomic)
            homes=paths;refresh()
        }catch {message="Codex 目录设置未保存。"}
    }
    func chooseHome(_ refresh:@escaping ()->Void) {
        let panel=NSOpenPanel();panel.canChooseDirectories=true;panel.canChooseFiles=false
        panel.showsHiddenFiles=true
        guard panel.runModal() == .OK,let url=panel.url?.resolvingSymlinksInPath() else{return}
        let fm=FileManager.default
        if !["sessions","archived_sessions"].contains(where:{ name in
            var folder:ObjCBool=false
            return fm.fileExists(atPath:url.appendingPathComponent(name).path,isDirectory:&folder) && folder.boolValue
        }) {message="请选择含 sessions 或 archived_sessions 的 Codex 数据目录。";return}
        guard !homes.contains(url.path),url.path != fm.homeDirectoryForCurrentUser.appendingPathComponent(".codex").resolvingSymlinksInPath().path else{return}
        updateHomes(homes+[url.path],refresh:refresh)
    }
    @Published var autoCursor = !FileManager.default.fileExists(atPath:Snapshot.base.appendingPathComponent("cursor-auto-off").path)
    func setAuto(_ on:Bool,_ refresh:@escaping ()->Void) {
        let file=Snapshot.base.appendingPathComponent("cursor-auto-off")
        do {
            if on {
                if FileManager.default.fileExists(atPath:file.path) {try FileManager.default.removeItem(at:file)}
            } else {try Data().write(to:file,options:.atomic)}
            autoCursor=on;refresh()
        }catch {message="设置未保存。"}
    }
    @Published var observations=[String:[String:Balance]]()
    @Published var csvDays=[String]()
    @Published var cursorCost=[String:Double]()
    func reload() {
        let saved=QuotaStyle.read();if saved != style {style=saved}
        if let d=try? Data(contentsOf:Snapshot.base.appendingPathComponent("codex-homes.json")),let paths=try? JSONDecoder().decode([String].self,from:d){homes=paths}
        let file=Snapshot.base.appendingPathComponent("quota-observations.json")
        if let d=try? Data(contentsOf:file),let j=try? JSONDecoder().decode([String:[String:Balance]].self,from:d) {observations=j}
        if let d=try? Data(contentsOf:Snapshot.base.appendingPathComponent("summary.json")),
           let j=try? JSONSerialization.jsonObject(with:d) as? [String:Any],
           let m=j["sourceMetrics"] as? [String:Any]{csvDays=m["cursorActiveDates"] as? [String] ?? [];cursorCost=m["cursorCostUSD"] as? [String:Double] ?? [:]}
    }
    func pick(_ refresh:@escaping ()->Void) {
        let panel=NSOpenPanel()
        panel.allowedContentTypes=[.commaSeparatedText,.json];panel.canChooseDirectories=false
        guard panel.runModal() == .OK,let file=panel.url,let script=Bundle.main.url(forResource:"providers",withExtension:"py") else{return}
        do {
            let status=try Service.run(URL(fileURLWithPath:"/usr/bin/python3"),[script.path,file.path,Snapshot.base.path])
            message=status==0 ? "已导入，正在刷新统计。" : "未导入。请核对接口格式，或使用 Cursor 官方用量 CSV。"
            if status==0 {refresh()}
        } catch {message="导入失败。"}
    }
}
struct SourceSettings:View {
    @StateObject private var state=SourceState()
    let snap:Snapshot?, refresh:()->Void
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {Text("数据来源").font(.title2.bold());Spacer();Button("完成"){dismiss()}}
            Text("本机已记录的 Token 计入累计及当日汇总。额度观察保留最近 400 个有记录的日期。").foregroundStyle(.secondary)
            if let issues = snap?.adapterIssues, !issues.isEmpty {
                Text(issues.joined(separator: " · ")).font(.caption).foregroundStyle(Ink.warm)
            }
            ScrollView {
                VStack(alignment:.leading,spacing:7) {
                    ForEach(PlatformID.allCases,id:\.self){p in
                        HStack {
                            Image("mark-"+p.rawValue).resizable().scaledToFit().frame(width:19,height:19)
                            Text(p.name)
                            if p == .codex {
                                Button("多账号…"){state.showCodex=true}.controlSize(.small)
                                Link("核对 Work 与 Codex 账户用量 ↗", destination: URL(string:"https://chatgpt.com/profile")!)
                                    .font(.caption)
                                    .help("查看当前工作区的官方 Token 活动。账户统计可能包含其他设备的用量。")
                            }
                            Spacer()
                            let valid=(snap?.balances ?? []).compactMap{$0.current(at:Date())}.filter{$0.provider==p.rawValue}
                            if !valid.isEmpty {Text(valid.map{$0.amount}.joined(separator:" / ")).monospacedDigit()}
                            else {Text(p == .gemini ? "独立 App · 尚无额度读数，可导入" : "暂无额度数据").foregroundStyle(.secondary)}
                        }
                    }
                    Divider()
                    Text("额度历史").font(.headline)
                    ForEach(state.observations.keys.sorted(by:>).prefix(30),id:\.self){day in
                        let rows=(state.observations[day] ?? [:]).values.sorted{$0.id<$1.id}
                        Text(day+"   "+rows.map{$0.title+" 剩余 "+$0.amount}.joined(separator:"  ·  ")).font(.caption).textSelection(.enabled)
                    }
                    if !state.cursorCost.isEmpty {
                        Text("Cursor · 已导入账单费用").font(.headline)
                        ForEach(state.cursorCost.keys.sorted(by:>).prefix(90),id:\.self){ day in
                            Text(day+"   "+(state.cursorCost[day] ?? 0).formatted(.currency(code:"USD").precision(.fractionLength(2...4)))).font(.caption)
                        }
                    }
                    if let a=state.csvDays.first, let b=state.csvDays.last {
                        Text("Cursor 本机会话活动：\(a) 至 \(b)，共 \(state.csvDays.count) 个有记录的日期。").font(.caption)
                    }
                }.padding(5)
            }
            Toggle("自动导入「下载」中可识别的 Cursor 官方用量 CSV",isOn:Binding(get:{state.autoCursor},set:{state.setAuto($0,refresh)}))
                .font(.caption).help("账户导出也可能含其他设备的用量。")
            HStack {
                Link("打开 Cursor 用量网页 ↗", destination:URL(string:"https://cursor.com/dashboard/usage")!)
                Button("导入用量或额度…"){state.pick(refresh)}
                Button("打开接口目录"){
                    let folder=Snapshot.base.appendingPathComponent("providers")
                    try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                    NSWorkspace.shared.open(folder)
                }
                if let f=Bundle.main.url(forResource:"Provider-API",withExtension:"md"){
                    Button("接口说明"){NSWorkspace.shared.open(f)}
                }
            }
            if !state.message.isEmpty {Text(state.message).font(.caption)}
        }.padding(20).frame(width:520,height:535).sheet(isPresented:$state.showCodex){CodexAccountSettings(state:state,refresh:refresh)}.onAppear{state.reload()}.onChange(of:snap?.updated){_,_ in state.reload()}
    }
}

private struct CodexAccountSettings:View {
    @ObservedObject var state:SourceState
    let refresh:()->Void
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {Text("Codex 额度样式").font(.title2.bold());Spacer();Button("完成"){dismiss()}}
            Picker("显示方式",selection:Binding(get:{state.style},set:{state.select($0)})) {
                ForEach(QuotaStyle.allCases){mode in Text(mode.name).tag(mode)}
            }.pickerStyle(.segmented)
            Text("每个账号满额为 100%。副屏显示合计剩余，悬停可查看各账号读数。").font(.callout)
            Divider()
            Text("账号套餐标记").font(.headline)
            if state.liveAccounts.isEmpty {
                Text("检测到 Codex 账号后，可在这里选择套餐。").font(.caption).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(state.liveAccounts) { account in
                            HStack(spacing:7) {
                                Circle().fill(account.color).frame(width:8,height:8)
                                Text("账号 "+String(account.slot))
                                Text(account.amount).monospacedDigit().font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Picker("账号 "+String(account.slot)+" 套餐",selection:Binding(
                                    get:{state.tiers[account.slot] ?? .standard},
                                    set:{state.setTier($0,for:account.slot)}
                                )) {
                                    ForEach(AccountTier.allCases) { tier in Text(tier.name).tag(tier) }
                                }.labelsHidden().pickerStyle(.menu).fixedSize()
                            }
                        }
                    }.padding(.horizontal,2)
                }.frame(height:min(CGFloat(state.liveAccounts.count)*29,108))
                Text("200 美元档显示一道金光，500 美元档显示两道。").font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            Text("试算预览").font(.headline)
            Picker("账号数量",selection:$state.demoCount){
                Text("一个账号").tag(1)
                Text("两个账号").tag(2)
                Text("三个账号").tag(3)
            }.pickerStyle(.segmented)
            let instant=Date().timeIntervalSince1970
            let sample=(0..<state.demoCount).map{ i in QuotaAccount(slot:state.demoSlots[i],value:state.demoValues[i],observed:instant,reset:instant+86400,note:"示例")}
            HStack(spacing:16) {
                Meter(item:Balance(id:"demo",provider:"codex",title:"Codex",value:sample.reduce(0){$0+$1.value},unit:"%",
                                   observed:instant,limit:Double(state.demoCount)*100,reset:nil,note:"试算",accounts:sample),style:state.style)
                    .frame(width:68).allowsHitTesting(false)
                VStack(spacing:8) {
                    ForEach(0..<state.demoCount,id:\.self){i in
                        HStack {
                            Circle().fill(sample[i].color).frame(width:8,height:8)
                            Text("账号 "+String(sample[i].slot))
                            Slider(value:Binding(get:{state.demoValues[i]},set:{state.demoValues[i]=$0}),in:0...100,step:1)
                            Text(sample[i].amount).monospacedDigit().frame(width:40,alignment:.trailing)
                        }
                    }
                }.font(.caption)
            }
            Text("拖动剩余额度试算。预览独立于副屏的实际统计。").font(.caption).foregroundStyle(.secondary)
            Divider()
            HStack {Text("本机 Codex 数据目录").font(.headline);Spacer();Button("添加目录…"){state.chooseHome(refresh)}}
            Text("默认读取 ~/.codex。另一个账号使用独立 CODEX_HOME 时，可在这里添加。").font(.caption).foregroundStyle(.secondary)
            if !state.homes.isEmpty {
                ScrollView {VStack(alignment:.leading) {
                    ForEach(state.homes,id:\.self){path in HStack {
                        Text(path).font(.caption).lineLimit(1).truncationMode(.middle);Spacer()
                        Button("移除"){state.updateHomes(state.homes.filter{$0 != path},refresh:refresh)}.controlSize(.small)
                    }}
                }}.frame(maxHeight:65)
            }
            if !state.message.isEmpty{Text(state.message).font(.caption)}
        }.padding(20).frame(width:475).onAppear{state.reload();state.preparePreview()}
            .onReceive(Timer.publish(every:30,on:.main,in:.common).autoconnect()) { _ in state.reloadAccounts() }
    }
}

struct QuotaSettingsWindow:View {
    @StateObject private var state=SourceState()
    var body:some View {
        CodexAccountSettings(state:state,refresh:{Task.detached(priority:.utility){_ = Service.collect()}})
            .preferredColorScheme(.dark)
    }
}
