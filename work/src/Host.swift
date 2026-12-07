import SwiftUI
import WidgetKit
import AppKit
import Combine

enum RunningAgentApps {
    // Inspect only the public bundle identifier. An open client can have no metered activity.
    private static let providers: [String: PlatformID] = [
        "com.openai.codex": .codex,
        "com.google.antigravity": .anti,
        "com.anthropic.claudefordesktop": .claude,
        "com.todesktop.230313mzl4w4u92": .cursor,
        "com.exafunction.windsurf": .devin,
        "com.google.geminimacos": .gemini,
        "com.moonshot.kimichat": .kimi
    ]

    static func current() -> Set<PlatformID> {
        Set(NSWorkspace.shared.runningApplications.compactMap { app in
            guard !app.isTerminated, let identifier = app.bundleIdentifier else { return nil }
            return providers[identifier.lowercased()]
        })
    }
}

private struct PhoneDeliveryStatus: Codable, Equatable {
    let published: Date?
    let issue: String?
    var nativePublished: Date?
    var folderPublished: Date?
    private static var file: URL { Snapshot.base.appendingPathComponent("phone-delivery.json") }
    static func read() -> Self? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
    static func publish(_ snapshot: Snapshot, force: Bool) {
        let before = read()
        let delivery = PhoneSync.publishChannels(snapshot, style: QuotaStyle.read(), force: force)
        let after = Self(published: delivery.mostRecent ?? before?.published,
                         issue: delivery.issues.isEmpty ? nil : delivery.issues.joined(separator: " · "),
                         nativePublished: delivery.native ?? before?.nativePublished,
                         folderPublished: delivery.folder ?? before?.folderPublished)
        if before != after {
            try? JSONEncoder().encode(after).write(to: file, options: .atomic)
        }
    }
}

enum Service {
    static let id=TokenAtlasIdentity.base + ".refresh"
    static func run(_ executable:URL,_ arguments:[String]) throws -> Int32 {
        let p=Process(); p.executableURL=executable; p.arguments=arguments
        try p.run(); p.waitUntilExit(); return p.terminationStatus
    }
    static func notifyWidget(force: Bool = false) {
        WidgetDelivery.requestIfChanged(in: Snapshot.base, force: force) {
            WidgetCenter.shared.reloadTimelines(ofKind: TokenAtlasIdentity.widgetKind)
        }
    }
    static func collect(forcePhone: Bool = false, forceQuotas: Bool = false, localOnly: Bool = false, wait: Bool = false) -> Bool {
        guard let script=Bundle.main.url(forResource:"collect",withExtension:"py") else { return false }
        var arguments = [script.path, "--state", Snapshot.base.path]
        if forceQuotas { arguments.append("--refresh-quotas") }
        if localOnly { arguments.append("--local-only") }
        if wait { arguments.append("--wait") }
        guard (try? run(URL(fileURLWithPath:"/usr/bin/python3"),arguments)) == 0 else { return false }
        notifyWidget(force: forceQuotas)
        if !localOnly, let snapshot = Snapshot.read() { PhoneDeliveryStatus.publish(snapshot, force: forcePhone) }
        return true
    }
    static func refreshWidget() -> Bool {
        // A concurrent foreground or hourly collection may already have published this minute.
        if let snapshot = Snapshot.read(), snapshot.remaining == 0,
           (0..<45).contains(Date().timeIntervalSince1970 - snapshot.updated) {
            notifyWidget()
            return true
        }
        return collect(localOnly: true)
    }
    static func launchctl(_ args:[String]) -> Int32 {
        let p=Process(); p.executableURL=URL(fileURLWithPath:"/bin/launchctl"); p.arguments=args
        p.standardOutput=FileHandle.nullDevice; p.standardError=FileHandle.nullDevice
        do { try p.run(); p.waitUntilExit(); return p.terminationStatus } catch { return -1 }
    }
    static let desktopID = TokenAtlasIdentity.base + ".desktop"
    static func installRefreshAgents() -> Bool {
        guard let binary=Bundle.main.executableURL else { return false }
        let hourly = installJob(id,arguments:[binary.path,"--hourly-refresh"],schedule:[
            "StartInterval":3600,"ProcessType":"Background","LowPriorityIO":true])
        let local = installJob(TokenAtlasIdentity.base + ".widget-refresh", arguments:[binary.path,"--widget-refresh"], schedule:[
            "StartInterval":60,"ProcessType":"Background","LowPriorityIO":true])
        return hourly && local
    }
    static func desktop(_ enable: Bool) -> Bool {
        let directory=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
        let file=directory.appendingPathComponent(desktopID+".plist")
        if !enable {
            let job="gui/\(getuid())/"+desktopID
            if launchctl(["print",job])==0 && launchctl(["bootout",job]) != 0 {return false}
            if FileManager.default.fileExists(atPath:file.path) {
                do {try FileManager.default.removeItem(at:file)} catch {return false}
            }
            return true
        }
        let binary=Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/UsageDesktop.app/Contents/MacOS/UsageDesktop")
        guard FileManager.default.isExecutableFile(atPath:binary.path) else {return false}
        return installJob(desktopID,arguments:[binary.path,Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "5"],schedule:["ProcessType":"Interactive","KeepAlive":["SuccessfulExit":false],"LimitLoadToSessionType":"Aqua"])
    }
    private static func installJob(_ id:String,arguments:[String],schedule:[String:Any]) -> Bool {
        let fd=FileManager.default, domain="gui/\(getuid())"
        let dir=fd.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
        let plist=dir.appendingPathComponent(id+".plist")
        var spec:[String:Any]=["Label":id,"ProgramArguments":arguments,"RunAtLoad":true,
            "AssociatedBundleIdentifiers":[TokenAtlasIdentity.base]]
        spec.merge(schedule){_,new in new}
        do {
            let data=try PropertyListSerialization.data(fromPropertyList:spec,format:.xml,options:0)
            try fd.createDirectory(at:dir,withIntermediateDirectories:true)
            let changed=(try? Data(contentsOf:plist)) != data
            if changed {
                try data.write(to:plist,options:.atomic)
                if launchctl(["print",domain+"/"+id])==0 { _=launchctl(["bootout",domain+"/"+id]) }
            } else if launchctl(["print",domain+"/"+id])==0 { return true }
            for attempt in 0..<5 {
                if attempt>0 {Thread.sleep(forTimeInterval:0.3)}
                if launchctl(["bootstrap",domain,plist.path])==0{return true}
            }
            return launchctl(["print",domain+"/"+id])==0
        } catch { return false }
    }
}
@MainActor final class Store: ObservableObject {
    @Published var data: Snapshot?
    @Published var quotaStyle = QuotaStyle.sectors
    @Published var busy=false
    @Published var hourly:Bool?
    @Published var error=false
    @Published var agent:PlatformID?
    @Published var chosen:Date?
    @Published var showInfo=false
    @Published var showPhone=false
    @Published var phonePublished:Date?
    @Published var nativePublished:Date?
    @Published var folderPublished:Date?
    @Published var phoneIssue:String?
    @Published var showBoard=false
    @Published var desktopEnabled = UserDefaults.standard.object(forKey:"showSecondaryCard") as? Bool ?? true
    @Published var desktopBusy = false
    @Published var desktopFailed = false
    func setDesktop(_ enabled:Bool) {
        guard !desktopBusy else { return }
        desktopBusy=true
        Task.detached(priority:.utility) {
            let ok=Service.desktop(enabled)
            await MainActor.run {
                self.desktopBusy=false; self.desktopFailed = !ok
                if ok {
                    self.desktopEnabled=enabled
                    UserDefaults.standard.set(enabled,forKey:"showSecondaryCard")
                }
            }
        }
    }
    private var started=false
    func start() {
        guard !started else { return }; started=true
        setDesktop(desktopEnabled)
        Task.detached(priority:.utility) {
            let ok=Service.installRefreshAgents()
            await MainActor.run { self.hourly=ok }
        }
        checkInitialAge = true
        read()
    }
    private var checkInitialAge = false
    private var reading = false
    private var readAgain = false
    func read() {
        if reading { readAgain = true; return }
        reading = true
        Task {
            repeat {
                readAgain = false
                let (new, style, phone) = await Task.detached(priority: .userInitiated) {
                    (Snapshot.read(), QuotaStyle.read(), PhoneDeliveryStatus.read())
                }.value
                if let new, new.updated != data?.updated { data = new }
                if style != quotaStyle { quotaStyle = style }
                if phonePublished != phone?.published { phonePublished = phone?.published }
                if nativePublished != phone?.nativePublished { nativePublished = phone?.nativePublished }
                if folderPublished != phone?.folderPublished { folderPublished = phone?.folderPublished }
                if phoneIssue != phone?.issue { phoneIssue = phone?.issue }
                if checkInitialAge {
                    checkInitialAge = false
                    // A freshly collected snapshot is ready to browse without launching another scan.
                    if new.map({ Date().timeIntervalSince1970 - $0.updated >= 60 }) ?? true { refresh() }
                }
            } while readAgain
            reading = false
        }
    }
    @Published private(set) var checkingQuotas = false
    private var pendingQuotaRefresh = false
    private var pendingPhoneRefresh = false
    func refresh(forcePhone: Bool = false, forceQuotas: Bool = false) {
        if forceQuotas { checkingQuotas = true }
        if busy {
            pendingQuotaRefresh = pendingQuotaRefresh || forceQuotas
            pendingPhoneRefresh = pendingPhoneRefresh || forcePhone
            return
        }
        busy=true
        Task.detached(priority:.utility) {
            let ok=Service.collect(forcePhone: forcePhone, forceQuotas: forceQuotas)
            await MainActor.run {
                self.busy=false; self.error = !ok; self.read()
                if self.pendingQuotaRefresh || self.pendingPhoneRefresh {
                    let quota = self.pendingQuotaRefresh, phone = self.pendingPhoneRefresh
                    self.pendingQuotaRefresh = false
                    self.pendingPhoneRefresh = false
                    self.refresh(forcePhone: phone, forceQuotas: quota)
                } else { self.checkingQuotas = false }
            }
        }
    }
    func retryService() {
        Task.detached(priority:.utility) {
            let ok=Service.installRefreshAgents()
            await MainActor.run { self.hourly=ok }
        }
    }
}
struct MainWindow: View {
    @State private var quotaLink: URL?
    @State private var usage = UsagePanelState()
    @StateObject private var store=Store()
    @Environment(\.openSettings) private var openSettings
    private let minute=Timer.publish(every:60,on:.main,in:.common).autoconnect()
    private let poll=Timer.publish(every:4,on:.main,in:.common).autoconnect()
    var body:some View {
        let now=Date(), selected=store.chosen ?? now
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("Agent 用量").font(.system(size:16,weight:.bold))
                Spacer()
                if let hourly=store.hourly, !hourly {
                    Button("启用后台更新"){store.retryService()}.help("请先将 App 移到应用程序，然后重试；在系统设置的登录项中允许后台运行。")
                }
                if let snapshot = store.data {
                    SharePosterControls(layout: .toolbar) {
                        PosterReport(snapshot: snapshot, selectedDay: Calendar8.key(selected))
                    }
                }
                SettingsLink { Label("数据来源", systemImage: "gearshape") }.help("查看已发现的 Agent，设置数据位置或导入用量")
                Button("排行榜"){store.showBoard=true}.sheet(isPresented:$store.showBoard){Leaderboard{store.refresh()}}
                Button {store.read();store.showPhone.toggle()} label:{Image(systemName:"iphone")}
                    .accessibilityLabel("iPhone 同步").help("iPhone 小组件同步").popover(isPresented:$store.showPhone) {
                        VStack(alignment:.leading,spacing:9) {
                            Text("iPhone 小组件").font(.headline)
                            Text("Mac 每小时发布汇总。iPhone 会自动读取专属 iCloud 容器，也可以从云盘中的「Agent用量」文件夹读取。")
                            if let date=store.nativePublished {
                                Text("专属 iCloud 最近写入 "+Calendar8.formatter("MM-dd HH:mm").string(from:date)).monospacedDigit()
                            }
                            if let date=store.folderPublished ?? (store.nativePublished == nil ? store.phonePublished : nil) {
                                Text("同步文件夹最近写入 "+Calendar8.formatter("MM-dd HH:mm").string(from:date)).monospacedDigit()
                            }
                            if let issue=store.phoneIssue {Text(issue).foregroundStyle(Ink.warm)}
                            Button("立即更新到 iCloud"){store.refresh(forcePhone:true)}.disabled(store.busy)
                        }.font(.callout).frame(width:265,alignment:.leading).padding()
                    }
                Toggle("副屏卡片",isOn:Binding(get:{store.desktopEnabled},set:{store.setDesktop($0)}))
                    .toggleStyle(.switch).controlSize(.small).disabled(store.desktopBusy)
                    .help("在副屏固定用量卡片。右键卡片可切换始终置顶。")
                if store.desktopFailed { Button("重试固定"){store.setDesktop(true)} }
                Button {store.showInfo.toggle()} label:{Image(systemName:"info.circle")}.buttonStyle(.plain)
                    .accessibilityLabel("统计与桌面小组件说明").popover(isPresented:$store.showInfo){
                        VStack(alignment:.leading,spacing:10) {
                            Text("桌面小组件").font(.headline)
                            Text("右键点桌面 → 编辑小组件 → 搜索「Agent 用量」→ 选特大号。")
                            DisclosureGroup("每日用量分级") { UsageRarityLegend() }
                            Text("本机按 UTC+8 归日，总量包含来源已记录的缓存用量。每个色块代表一天，每根柱代表各来源当天的合计。点色块或柱子可切换日期。环形图显示各工具的用量占比。在 App 里悬停，或在桌面小组件里点按扇区或工具名，即可查看对应模型的 Token 数。点累计消耗可查看输入、缓存和输出。未标注模型的用量也计入合计。")
                            if store.data?.detectedSources.contains(.codex) == true {
                                Text("Codex 用量来自本机会话和有精确计量的后台调用。GPT Work 云端会话只有活动记录时，卡片会提示「GPT Work 用量未计入」。")
                            }
                            Text("Mac 约每分钟采集本机用量，有变化时请求刷新桌面小组件。点小组件右下角的用量时间可读取最近采样。macOS 决定自动显示的时机。后台每小时查询官方额度并同步 iPhone，每 6 小时校验历史索引。")
                            if let ts=store.data?.reportAt { Text("Anti-Gravity 日报截至 "+Calendar8.formatter("MM-dd HH:mm").string(from:Date(timeIntervalSince1970:ts))+"，后续用量从 App 与 CLI 记录补入。") }
                        }.font(.callout).frame(width:310).padding()
                    }
                Button {store.refresh(forcePhone:true,forceQuotas:true)} label:{Image(systemName:"arrow.clockwise")}
                    .accessibilityLabel("立即刷新").keyboardShortcut("r")
            }
            if let s=store.data {
                Dashboard(snapshot:s,now:now,selected:selected,wide:true,pick:{store.chosen=Calendar8.clock.isDate($0,inSameDayAs:now) ? nil : $0},agent:store.agent,focus:{store.agent=$0},quotaStyle:store.quotaStyle,refreshQuotas:{store.refresh(forceQuotas:true)},checkingQuotas:store.checkingQuotas,usage:$usage)
                    .padding(19).background(Ink.bg,in:RoundedRectangle(cornerRadius:18))

                HStack {
                    Text(Calendar8.key(selected)).foregroundStyle(Ink.mute)
                    if usage.page != .sources {
                        ForEach(s.sources(on:selected),id:\.self){ platform in
                            Button(platform.name){store.agent=platform}.buttonStyle(.plain).help(s.amount(platform,on:selected).formatted()+" Token")
                        }
                    }
                    Spacer()
                    Text("合计 "+s.total(selected).formatted()).bold()
                    if store.chosen != nil {Button("今天"){store.chosen=nil}}
                }.font(.system(size:11,design:.monospaced)).textSelection(.enabled)
            } else {
                VStack(spacing:12) { ProgressView();Text("正在读取本机会话记录…");Text("首次建立历史索引需要几分钟。").foregroundStyle(.secondary) }.frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            if store.error { Text("本次采集失败，可点右上角刷新重试。").foregroundStyle(Ink.warm).font(.caption) }
        }.padding(18).frame(minWidth:690,minHeight:425).preferredColorScheme(.dark)
            .onAppear {store.start()}
            .onReceive(minute){_ in store.refresh()}
            .onReceive(DistributedNotificationCenter.default().publisher(for:QuotaStyle.changed).receive(on:RunLoop.main)){_ in store.read()}
            .onReceive(poll){_ in store.read()}
            .sheet(isPresented:Binding(get:{quotaLink != nil},set:{if !$0 {quotaLink=nil}})) {
                if let link=quotaLink, let snapshot=store.data {
                    let query=URLComponents(url:link,resolvingAgainstBaseURL:false)?.queryItems ?? []
                    VStack(alignment:.trailing) {
                        Button("完成"){quotaLink=nil}.keyboardShortcut(.cancelAction)
                        if link.host == "quota-history", let id=query.first(where:{$0.name=="id"})?.value,
                           let row=((snapshot.balances ?? [])+(snapshot.expiredBalances ?? [])).first(where:{$0.id==id}) {
                            QuotaHistoryView(title:row.displayTitle,tracks:snapshot.quotaTracks?[id] ?? [],primary:row.primaryWindow).frame(width:320)

                        }
                    }.padding()
                }
            }
            .onOpenURL{url in
                if url.host == "insights" {
                    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                    let day = items.first { $0.name == "day" }?.value
                    let page = items.first { $0.name == "page" }?.value.flatMap(UsagePage.init(rawValue:)) ?? .parts
                    let selectedDate = items.first { $0.name == "date" }?.value ?? day
                    store.chosen = selectedDate.flatMap(Calendar8.iso.date(from:))
                    store.agent = items.first { $0.name == "agent" }?.value.flatMap(PlatformID.init(rawValue:))
                    usage.select(page)
                    usage.setCumulative(page != .sources && day == "all")
                    if page == .sessions { usage.session = items.first { $0.name == "session" }?.value }
                    quotaLink = nil
                    store.read()
                    NSApp.activate(ignoringOtherApps: true)
                    return
                }
                if url.host=="quota-history" {store.read();quotaLink=url;NSApp.activate(ignoringOtherApps:true);return}
                if url.host=="quota-refresh" {store.refresh(forceQuotas:true);return}
                if url.host=="settings" {NSApp.activate(ignoringOtherApps:true);openSettings();return}
                if url.host=="leaderboard" {store.showBoard=true}
                usage.setCumulative(false)
                store.chosen = url.host=="day" ? Calendar8.iso.date(from:url.lastPathComponent) : nil
                store.agent = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{$0.name=="agent"})?.value.flatMap(PlatformID.init(rawValue:))
                store.read();NSApp.activate(ignoringOtherApps:true)
            }
    }
}
struct HostApp:App {
    var body:some Scene {
        Window("Agent 用量",id:"usage") { MainWindow() }.defaultSize(width:785,height:475)
        Settings {SourcesSettingsWindow()}
    }
}
@main enum Start {
    @MainActor static func main() {
        let quota = CommandLine.arguments.contains("--refresh-quotas")
        let sync = CommandLine.arguments.contains("--sync-phone")
        let hourly = CommandLine.arguments.contains("--hourly-refresh")
        if CommandLine.arguments.contains("--reload-widget") {
            WidgetCenter.shared.reloadTimelines(ofKind: TokenAtlasIdentity.widgetKind)
            RunLoop.current.run(until: Date().addingTimeInterval(0.8))
            return
        }
        if CommandLine.arguments.contains("--install-refresh-agents") {
            exit(Service.installRefreshAgents() ? 0 : 1)
        }
        if CommandLine.arguments.contains("--widget-refresh") {
            guard Service.refreshWidget() else { exit(1) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        } else if quota || sync || hourly {
            guard Service.collect(forcePhone:sync,forceQuotas:quota,wait:hourly) else {exit(1)}
            RunLoop.current.run(until:Date().addingTimeInterval(0.8))
        } else { HostApp.main() }
    }
}
