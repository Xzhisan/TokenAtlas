import SwiftUI
import WidgetKit
import AppKit
import Combine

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
    static func collect(forcePhone: Bool = false) -> Bool {
        guard let script=Bundle.main.url(forResource:"collect",withExtension:"py") else { return false }
        guard (try? run(URL(fileURLWithPath:"/usr/bin/python3"),[script.path,"--state",Snapshot.base.path])) == 0 else { return false }
        if let snapshot = Snapshot.read() { PhoneDeliveryStatus.publish(snapshot, force: forcePhone) }
        return true
    }
    static func launchctl(_ args:[String]) -> Int32 {
        let p=Process(); p.executableURL=URL(fileURLWithPath:"/bin/launchctl"); p.arguments=args
        p.standardOutput=FileHandle.nullDevice; p.standardError=FileHandle.nullDevice
        do { try p.run(); p.waitUntilExit(); return p.terminationStatus } catch { return -1 }
    }
    static let desktopID = TokenAtlasIdentity.base + ".desktop"
    static func installHourly() -> Bool {
        guard let binary=Bundle.main.executableURL else { return false }
        return installJob(id,arguments:[binary.path,"--hourly-refresh"],schedule:[
            "StartInterval":3600,"ProcessType":"Background","LowPriorityIO":true])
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
    @Published var data=Snapshot.read()
    @Published var quotaStyle=QuotaStyle.read()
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
    @Published var showSources=false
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
            let ok=Service.installHourly()
            await MainActor.run { self.hourly=ok }
        }
        refresh()
    }
    func read() {
        let style=QuotaStyle.read();if style != quotaStyle {quotaStyle=style}
        if let new=Snapshot.read(), new.updated != data?.updated {data=new}
        let phone=PhoneDeliveryStatus.read()
        if phonePublished != phone?.published {phonePublished=phone?.published}
        if nativePublished != phone?.nativePublished {nativePublished=phone?.nativePublished}
        if folderPublished != phone?.folderPublished {folderPublished=phone?.folderPublished}
        if phoneIssue != phone?.issue {phoneIssue=phone?.issue}
    }
    func refresh(forcePhone: Bool = false) {
        guard !busy else { return }; busy=true
        Task.detached(priority:.utility) {
            let ok=Service.collect(forcePhone: forcePhone)
            await MainActor.run {
                self.busy=false; self.error = !ok; self.read()
                if ok { WidgetCenter.shared.reloadTimelines(ofKind:TokenAtlasIdentity.widgetKind) }
            }
        }
    }
    func retryService() {
        Task.detached(priority:.utility) {
            let ok=Service.installHourly()
            await MainActor.run { self.hourly=ok }
        }
    }
}
struct MainWindow: View {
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
                    Button("启用每小时更新"){store.retryService()}.help("请先将 App 移到应用程序，然后重试；在系统设置的登录项中允许后台运行。")
                }
                SettingsLink {Image(systemName:"gearshape")}.accessibilityLabel("设置").help("Codex 额度样式")
                Button("排行榜"){store.showBoard=true}.sheet(isPresented:$store.showBoard){Leaderboard{store.refresh()}}
                Button("数据来源"){store.showSources=true}.sheet(isPresented:$store.showSources){SourceSettings(snap:store.data,refresh:{store.refresh()})}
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
                            Text("本机按 UTC+8 归日。Codex 和 Anti-Gravity 的总量包含已记录的缓存用量。每个色块代表一天，每根柱代表各来源当天的合计。点色块或柱子可切换日期。将鼠标放在环形图上看模型占比，点选扇区可查看完整模型明细。未标注模型的用量也计入合计。")
                            Text("副屏卡片可见或主窗口打开时约每分钟采集，均关闭后由后台任务按小时采集，每 6 小时校验历史索引。桌面显示时间由 macOS 调度。")
                            if let ts=store.data?.reportAt { Text("Anti-Gravity 日报截至 "+Calendar8.formatter("MM-dd HH:mm").string(from:Date(timeIntervalSince1970:ts))+"，后续用量从 App 与 CLI 记录补入。") }
                        }.font(.callout).frame(width:310).padding()
                    }
                Button {store.refresh(forcePhone:true)} label:{Image(systemName:"arrow.clockwise")}.disabled(store.busy)
                    .accessibilityLabel("立即刷新").keyboardShortcut("r")
            }
            if let s=store.data {
                Dashboard(snapshot:s,now:now,selected:selected,wide:true,pick:{store.chosen=Calendar8.clock.isDate($0,inSameDayAs:now) ? nil : $0},agent:store.agent,focus:{store.agent=$0},quotaStyle:store.quotaStyle)
                    .padding(19).background(Ink.bg,in:RoundedRectangle(cornerRadius:18))

                HStack {
                    Text(Calendar8.key(selected)).foregroundStyle(Ink.mute)
                    ForEach(s.sources(on:selected),id:\.self){ platform in
                        Button(platform.name){store.agent=platform}.buttonStyle(.plain).help(s.amount(platform,on:selected).formatted()+" Token")
                    }
                    Spacer()
                    Text("合计 "+s.total(selected).formatted()).bold()
                    if store.chosen != nil {Button("今天"){store.chosen=nil}}
                }.font(.system(size:11,design:.monospaced)).textSelection(.enabled)
                if let platform=store.agent {
                    let models=s.breakdown(platform,on:selected), total=s.amount(platform,on:selected)
                    VStack(alignment:.leading,spacing:5) {
                        HStack { Text(platform.name+" · 模型明细").font(.headline); Spacer(); Button("收起"){store.agent=nil}.buttonStyle(.plain) }
                        if models.isEmpty {Text("这一天没有该 Agent 的用量。").font(.caption).foregroundStyle(Ink.mute)}
                        ScrollView { VStack(spacing:4) { ForEach(models) { m in
                            HStack {Text(m.id); Spacer(); Text(m.value.formatted()+" Token"); Text(percent(m.value,total)).frame(width:58,alignment:.trailing)}
                                .font(.system(size:11,design:.monospaced)).help(m.variants.joined(separator:", "))
                        } } }.frame(height:min(110,CGFloat(models.count)*20))
                    }
                }
            } else {
                VStack(spacing:12) { ProgressView();Text("正在读取本机会话记录…");Text("首次建立历史索引需要几分钟。").foregroundStyle(.secondary) }.frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            if store.error { Text("本次采集失败，可点右上角刷新重试。").foregroundStyle(Ink.warm).font(.caption) }
        }.padding(18).frame(minWidth:690,minHeight:store.agent == nil ? 425 : 495).preferredColorScheme(.dark)
            .onAppear {store.start()}
            .onReceive(minute){_ in store.refresh()}
            .onReceive(DistributedNotificationCenter.default().publisher(for:QuotaStyle.changed).receive(on:RunLoop.main)){_ in store.read()}
            .onReceive(poll){_ in store.read()}
            .onOpenURL{url in
                if url.host=="settings" {NSApp.activate(ignoringOtherApps:true);openSettings();return}
                if url.host=="leaderboard" {store.showBoard=true}
                store.chosen = url.host=="day" ? Calendar8.iso.date(from:url.lastPathComponent) : nil
                store.agent = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{$0.name=="agent"})?.value.flatMap(PlatformID.init(rawValue:))
                store.refresh();NSApp.activate(ignoringOtherApps:true)
            }
    }
}
struct HostApp:App {
    var body:some Scene {
        Window("Agent 用量",id:"usage") { MainWindow() }.defaultSize(width:785,height:475)
        Settings {QuotaSettingsWindow()}
    }
}
@main enum Start {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--hourly-refresh") {
            guard Service.collect() else {exit(1)}
            WidgetCenter.shared.reloadTimelines(ofKind:TokenAtlasIdentity.widgetKind)
            RunLoop.current.run(until:Date().addingTimeInterval(0.8))
        } else { HostApp.main() }
    }
}
