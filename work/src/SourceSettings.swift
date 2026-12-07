import SwiftUI
import AppKit
import Combine
import WidgetKit

@MainActor final class SourceState:ObservableObject {
    @Published var message=""
    @Published var editingProvider: PlatformID?
    @Published var paths: [String:[String]] = [:]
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
            try FileManager.default.createDirectory(at: Snapshot.base, withIntermediateDirectories: true)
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
    private var pathsFile: URL { Snapshot.base.appendingPathComponent("source-paths.json") }
    func editPath(_ path: String, for provider: PlatformID, add: Bool, refresh: () -> Void) {
        do {
            let file = pathsFile
            try FileManager.default.createDirectory(at: Snapshot.base, withIntermediateDirectories: true)
            var all = FileManager.default.fileExists(atPath: file.path)
                ? try JSONDecoder().decode([String:[String]].self, from: Data(contentsOf: file)) : [:]
            var entries = all[provider.rawValue] ?? []
            if add {
                guard !entries.contains(path) else { return }
                entries.append(path)
            } else {
                entries.removeAll { $0 == path }
            }
            all[provider.rawValue] = entries.isEmpty ? nil : entries
            try JSONEncoder().encode(all).write(to: file, options: .atomic)
            paths = all
            message = ""
            refresh()
        } catch { message = "未能保存数据位置，请检查原配置和目录权限。" }
    }
    func choosePath(for provider: PlatformID, refresh: () -> Void) {
        let panel = NSOpenPanel()
        panel.title = "选择" + provider.name + "的数据位置"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        editPath(url.standardizedFileURL.resolvingSymlinksInPath().path, for: provider, add: true, refresh: refresh)
    }
    @Published var autoCursor = !FileManager.default.fileExists(atPath:Snapshot.base.appendingPathComponent("cursor-auto-off").path)
    func setAuto(_ on:Bool,_ refresh:@escaping ()->Void) {
        let file=Snapshot.base.appendingPathComponent("cursor-auto-off")
        do {
            try FileManager.default.createDirectory(at: Snapshot.base, withIntermediateDirectories: true)
            if on {
                if FileManager.default.fileExists(atPath:file.path) {try FileManager.default.removeItem(at:file)}
            } else {try Data().write(to:file,options:.atomic)}
            autoCursor=on;refresh()
        }catch {message="设置未保存。"}
    }
    @Published var observations=[String:[String:Balance]]()
    func reload() {
        paths = (try? JSONDecoder().decode([String:[String]].self, from: Data(contentsOf: pathsFile))) ?? [:]
        let saved=QuotaStyle.read();if saved != style {style=saved}
        if let d=try? Data(contentsOf:Snapshot.base.appendingPathComponent("codex-homes.json")),let paths=try? JSONDecoder().decode([String].self,from:d){homes=paths}
        let file=Snapshot.base.appendingPathComponent("quota-observations.json")
        if let d=try? Data(contentsOf:file),let j=try? JSONDecoder().decode([String:[String:Balance]].self,from:d) {observations=j}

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
    @State private var showCatalog = false
    @State private var running = RunningAgentApps.current()

    private func providerRow(_ provider: PlatformID, activity: SourceActivity? = nil) -> some View {
        HStack(spacing: 8) {
            Image("mark-" + provider.rawValue).resizable().scaledToFit().frame(width: 19, height: 19)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(provider.name)
                    if running.contains(provider) { Text("客户端已打开").font(.caption).foregroundStyle(.secondary) }
                }
                if let day = activity?.lastUsedDay {
                    Text("最后使用 " + day).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let activity {
                let recent = activity.group == .recent
                let amount = recent ? activity.recentTokens : activity.totalTokens
                let balances = (snap?.balances ?? []).compactMap { $0.current(at: Date()) }.filter { $0.provider == provider.rawValue }
                if amount > 0 {
                    Text((recent ? "近30天 " : "累计 ") + compact(amount) + " Token").monospacedDigit().font(.caption)
                }
                if !balances.isEmpty { Text(balances.map(\.amount).joined(separator: " / ")).monospacedDigit().font(.caption) }
            }
            Button(provider == .codex ? "多账号…" : "数据位置…") {
                state.message = ""
                state.editingProvider = provider
            }.controlSize(.small)
        }
    }

    var body: some View {
        TimelineView(.periodic(from: Calendar8.day(Date()), by: 86400)) { clock in
            settings(asOf: clock.date)
        }
        .onAppear { running = RunningAgentApps.current() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            running = RunningAgentApps.current()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            running = RunningAgentApps.current()
        }
    }

    private func settings(asOf date: Date) -> some View {
        let activity = snap?.sourceActivity(asOf: date) ?? []
        let known = Set(activity.map(\.provider))
        let openOnly = running.subtracting(known).map { SourceActivity(provider: $0) }
        let rows = (activity + openOnly).sorted(by: SourceActivity.precedes)
        let allDetected = known.union(running)
        let catalog = PlatformID.allCases.filter { !allDetected.contains($0) }.sorted { $0.name < $1.name }
        let today = Calendar8.key(date)
        let cursorDates = Set(snap?.sourceMetrics?.cursorActiveDates ?? [])
            .filter { Calendar8.validDay($0, through: today) }.sorted()
        return VStack(alignment:.leading,spacing:12) {
            HStack {Text("数据来源").font(.title2.bold());Spacer();Button("完成"){dismiss()}}
            if let issues = snap?.relevantAdapterIssues, !issues.isEmpty {
                Text(issues.joined(separator: " · ")).font(.caption).foregroundStyle(Ink.warm)
            }
            ScrollView {
                VStack(alignment:.leading,spacing:9) {
                    if snap == nil {
                        Text("正在读取本机来源…").font(.callout).foregroundStyle(.secondary)
                    } else if rows.isEmpty {
                        Text("尚未发现本机记录。可以添加数据位置，或导入已有用量。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(SourceActivity.Group.allCases, id: \.self) { group in
                        let members = rows.filter { $0.group == group }
                        if !members.isEmpty {
                            Text(group.title).font(.headline)
                            ForEach(members) { member in providerRow(member.provider, activity: member) }
                        }
                    }
                    if !catalog.isEmpty {
                        Divider()
                        DisclosureGroup("可接入的来源（" + String(catalog.count) + "）", isExpanded: $showCatalog) {
                            VStack(alignment: .leading, spacing: 7) {
                                ForEach(catalog, id: \.self) { provider in providerRow(provider) }
                            }.padding(.vertical, 4)
                        }
                    }
                    if !state.observations.isEmpty {
                        Divider()
                        Text("额度历史").font(.headline)
                        ForEach(state.observations.keys.sorted(by:>).prefix(30),id:\.self){day in
                            let rows=(state.observations[day] ?? [:]).values.sorted{$0.id<$1.id}
                            Text(day+"   "+rows.map{$0.title+" 剩余 "+$0.amount}.joined(separator:"  ·  ")).font(.caption).textSelection(.enabled)
                        }
                    }
                    if let costs = snap?.sourceMetrics?.cursorCostUSD, !costs.isEmpty {
                        Text("Cursor · 已导入账单费用").font(.headline)
                        ForEach(costs.keys.sorted(by:>).prefix(90),id:\.self){ day in
                            Text(day+"   "+(costs[day] ?? 0).formatted(.currency(code:"USD").precision(.fractionLength(2...4)))).font(.caption)
                        }
                    }
                    if let a = cursorDates.first, let b = cursorDates.last {
                        Text("Cursor 本机会话活动：\(a) 至 \(b)，共 \(cursorDates.count) 个有记录的日期。").font(.caption)
                    }
                }.padding(5)
            }
            HStack {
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
        }.padding(20).frame(width: 540, height: 535)
        .sheet(item: $state.editingProvider) { provider in
            if provider == .codex { CodexAccountSettings(state: state, paths: snap?.sourceDiscovery?["codex"]?.paths ?? [], refresh: refresh) }
            else { SourceLocations(provider: provider, discovery: snap?.sourceDiscovery?[provider.rawValue], state: state, refresh: refresh) }
        }.onAppear { state.reload(); if snap != nil { showCatalog = rows.isEmpty } }
        .onChange(of: snap?.updated) { previous, _ in
            state.reload()
            if previous == nil { showCatalog = rows.isEmpty }
        }
    }
}

private struct SourceLocations: View {
    let provider: PlatformID
    let discovery: SourceDiscovery?
    @ObservedObject var state: SourceState
    let refresh: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var hint: String {
        switch provider {
        case .claude: return "Claude Code 会话通常保存在 ~/.claude/projects。"
        case .gemini: return "Gemini CLI 会话通常保存在 ~/.gemini/tmp。独立 Gemini App 的额度可通过接口导入。"
        case .anti: return "可选择 Anti-Gravity 数据目录、brain 会话目录或统计报告。"
        case .cursor, .devin: return "可选择应用数据目录或本地 state.vscdb 文件。"
        default: return "可选择 " + provider.rawValue + ".json 或包含该接口文件的目录。"
        }
    }
    var body: some View {
        let configured = state.paths[provider.rawValue] ?? []
        let discovered = (discovery?.paths ?? []).filter { !configured.contains($0) }
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text(provider.name + " · 数据位置").font(.title2.bold()); Spacer(); Button("完成") { dismiss() } }
            Text(hint).font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    if !discovered.isEmpty {
                        Text("已检测的位置").font(.headline)
                        ForEach(discovered, id: \.self) { path in Text(path).font(.caption).textSelection(.enabled) }
                    }
                    HStack { Text("手动添加的位置").font(.headline); Spacer(); Button("添加位置…") { state.choosePath(for: provider, refresh: refresh) } }
                    ForEach(configured, id: \.self) { path in HStack {
                        Text(path).font(.caption).textSelection(.enabled); Spacer()
                        Button("移除") { state.editPath(path, for: provider, add: false, refresh: refresh) }.controlSize(.small)
                    } }
                }
            }
            if provider == .cursor {
                Toggle("自动导入下载目录中的 Cursor 官方用量 CSV", isOn: Binding(get: { state.autoCursor }, set: { state.setAuto($0, refresh) }))
                Link("Cursor 用量网页 ↗", destination: URL(string: "https://cursor.com/dashboard/usage")!)
            }
            if !state.message.isEmpty { Text(state.message).font(.caption) }
        }.padding(20).frame(width: 470, height: 340)
    }
}

private struct CodexAccountSettings:View {
    @ObservedObject var state:SourceState
    let paths: [String]
    let refresh:()->Void
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {Text("Codex 额度样式").font(.title2.bold());Spacer();Button("完成"){dismiss()}}
            Picker("显示方式",selection:Binding(get:{state.style},set:{state.select($0)})) {
                ForEach(QuotaStyle.allCases){mode in Text(mode.name).tag(mode)}
            }.pickerStyle(.segmented)
            Text("每个账号满额为 100%。副屏显示合计剩余，悬停可查看各账号读数。").font(.callout)
            Link("核对 Work 与 Codex 账户用量 ↗", destination: URL(string:"https://chatgpt.com/profile")!).font(.caption)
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
            if !paths.isEmpty {
                DisclosureGroup("已检测的位置") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(paths, id: \.self) { path in Text(path).font(.caption).textSelection(.enabled) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 70)
                }
            }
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

struct SourcesSettingsWindow: View {
    @StateObject private var store = Store()
    private let poll = Timer.publish(every: 4, on: .main, in: .common).autoconnect()
    var body: some View {
        SourceSettings(snap: store.data, refresh: { store.refresh() })
            .preferredColorScheme(.dark)
            .onAppear { store.read() }
            .onReceive(poll) { _ in store.read() }
    }
}
