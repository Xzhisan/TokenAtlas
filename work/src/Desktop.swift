import AppKit
import SwiftUI
import Combine

private extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
    var displayKey: String {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else { return String(displayID) }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

@MainActor private final class DesktopModel: ObservableObject {
    @Published var snapshot = Snapshot.read()
    @Published var quotaStyle=QuotaStyle.read()
    @Published var day: Date?
    @Published var agent: PlatformID?
    @Published var now = Date()
    @Published var floating = UserDefaults.standard.bool(forKey: "alwaysOnTop")
    func update() {
        let style=QuotaStyle.read();if style != quotaStyle {quotaStyle=style}
        now = Date()
        if let new = Snapshot.read(), new.updated != snapshot?.updated { snapshot = new }
    }
}

private struct DesktopFace: View {
    @ObservedObject var model: DesktopModel
    let changeLayer: () -> Void
    let openDetails: () -> Void
    var body: some View {
        Group {
            if let s = model.snapshot {
                Dashboard(snapshot: s, now: model.now, selected: model.day ?? model.now, wide: true,
                          pick: { model.day = Calendar8.clock.isDate($0,inSameDayAs:model.now) ? nil : $0 }, agent: model.agent, focus: { model.agent = $0 },quotaStyle:model.quotaStyle)
            } else { Waiting() }
        }
        .padding(18)
        .background(Ink.bg)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .preferredColorScheme(.dark)
        .onReceive(DistributedNotificationCenter.default().publisher(for:QuotaStyle.changed).receive(on:RunLoop.main)){_ in model.update()}
        .contextMenu {
            Button("回到今天") { model.day = nil; model.agent = nil }
            Button("打开用量明细", action: openDetails)
            Button("设置…") { if let u=URL(string:"tokenatlas://settings"){NSWorkspace.shared.open(u)} }
            Button("排行榜") { if let u=URL(string:"tokenatlas://leaderboard"){NSWorkspace.shared.open(u)} }
            Divider()
            Button(action: changeLayer) {
                if model.floating { Label("始终置顶", systemImage: "checkmark") } else { Text("始终置顶") }
            }
        }
    }
}

@MainActor private final class DesktopDelegate: NSObject, NSApplicationDelegate {
    private let model = DesktopModel()
    private let settings = UserDefaults.standard
    private var panel: NSPanel?
    private var timer: Timer?
    private var refreshInFlight=false
    private var lastAttempt=Date.distantPast

    private func refreshIfDue() {
        let now=Date()
        guard panel?.isVisible == true, !refreshInFlight, now.timeIntervalSince(lastAttempt)>=60,
              now.timeIntervalSince1970-(model.snapshot?.updated ?? 0)>=58 else{return}
        let host=Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("MacOS/TokenAtlas")
        guard FileManager.default.isExecutableFile(atPath:host.path) else{return}
        lastAttempt=now; refreshInFlight=true
        Task {
            _ = await Task.detached(priority:.utility) {
                let p=Process();p.executableURL=host;p.arguments=["--hourly-refresh"]
                do {try p.run();p.waitUntilExit()}catch {}
            }.value
            refreshInFlight=false;model.update()
        }
    }
    private var placementCheck: DispatchWorkItem?
    private var targetDisplay = ""
    private var expectedSize = NSSize.zero
    private let stateFile = Snapshot.base.appendingPathComponent("placement.json")

    func applicationDidFinishLaunching(_ note: Notification) {
        NotificationCenter.default.addObserver(self, selector: #selector(layout),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(layout),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(layout),
            name: NSWorkspace.didWakeNotification, object: nil)
        layout()
        if panel?.isVisible == true { retireEarlierCards() }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.model.update(); self?.refreshIfDue() }
        }
    }

    // An atomic app update can move a running desktop helper into the backup bundle.
    // Ask only earlier copies of this card to close after the replacement is on screen.
    private func retireEarlierCards() {
        let current=NSRunningApplication.current
        guard let id=current.bundleIdentifier,let start=current.launchDate else{return}
        let container=Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for other in NSRunningApplication.runningApplications(withBundleIdentifier:id) {
            guard other.processIdentifier != current.processIdentifier,
                  let launched=other.launchDate,launched<start,
                  let url=other.bundleURL,url.lastPathComponent=="UsageDesktop.app" else{continue}
            let host=url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            if host.standardizedFileURL==container.standardizedFileURL || host.lastPathComponent=="previous-bundle" {
                other.terminate()
            }
        }
    }

    @objc private func layout() {
        let displays = NSScreen.screens
        let secondary = displays.filter { $0.displayID != CGMainDisplayID() && CGDisplayMirrorsDisplay($0.displayID) == kCGNullDirectDisplay }
        let saved = settings.string(forKey: "targetDisplay")
        let screen = saved.flatMap { key in secondary.first { $0.displayKey == key } } ?? (saved == nil ? secondary.first : nil)
        guard let screen else {
            panel?.orderOut(nil)
            targetDisplay = ""
            record()
            return
        }
        if saved == nil { settings.set(screen.displayKey, forKey: "targetDisplay") }
        let visible = screen.visibleFrame
        let width = min(715, max(1, visible.width - 32))
        let height = min(338, max(1, visible.height - 32))
        let size = CGSize(width: width, height: height)
        let window: NSPanel
        if let panel { window = panel }
        else {
            window = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false, screen: screen)
            window.title = "Agent 用量 · 副屏桌面"
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.hidesOnDeactivate = false
            window.isReleasedWhenClosed = false
            window.isMovable = false
            window.animationBehavior = .none
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
            window.contentView = NSHostingView(rootView: DesktopFace(model: model,
                changeLayer: { [weak self] in self?.toggleLayer() },
                openDetails: { [weak self] in self?.openDetails() }))
            panel = window
        }
        let awayFromScreen = !visible.contains(window.frame)
        if targetDisplay != screen.displayKey || expectedSize != size || awayFromScreen {
            window.setFrame(preferredFrame(on: screen, size: size), display: true)
        }
        targetDisplay = screen.displayKey
        expectedSize = size
        applyLayer()
        window.orderFrontRegardless()
        placementCheck?.cancel()
        let check = DispatchWorkItem { [weak self] in self?.record() }
        placementCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now()+0.4, execute: check)
    }

    private func preferredFrame(on screen: NSScreen, size: CGSize) -> NSRect {
        let v = screen.visibleFrame, margin: CGFloat = 22
        let xs = [v.minX+margin, v.maxX-size.width-margin]
        let ys = [v.maxY-size.height-margin, v.minY+margin]
        let choices = ys.flatMap { y in xs.map { NSRect(origin: CGPoint(x:$0,y:y),size:size) } }
        let widgets = NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.notificationcenterui")
        let owners = Set(widgets.map(\.processIdentifier))
        let screenBounds = CGDisplayBounds(screen.displayID)
        let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String:Any]] ?? []
        let occupied = infos.compactMap { row -> CGRect? in
            guard let pid=(row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, owners.contains(pid),
                  let dict=row[kCGWindowBounds as String] as? NSDictionary,
                  let bounds=CGRect(dictionaryRepresentation:dict),
                  bounds.width>=100 && bounds.height>=75 && bounds.width<screenBounds.width*0.95 else {return nil}
            return CGRect(x:screen.frame.minX+bounds.minX-screenBounds.minX,
                          y:screen.frame.maxY-(bounds.maxY-screenBounds.minY),width:bounds.width,height:bounds.height)
        }
        func overlap(_ frame:NSRect)->CGFloat {
            occupied.reduce(0) { area,other in
                let r=frame.insetBy(dx:-6,dy:-6).intersection(other)
                return area+(r.isNull ? 0 : r.width*r.height)
            }
        }
        return choices.reduce(choices[0]) { best,candidate in overlap(candidate)<overlap(best) ? candidate : best }
    }

    private func applyLayer() {
        panel?.level = model.floating ? .floating : NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.desktopIconWindow))+1)
    }
    private func toggleLayer() {
        model.floating.toggle()
        settings.set(model.floating, forKey:"alwaysOnTop")
        applyLayer(); panel?.orderFrontRegardless(); record()
    }
    private func openDetails() {
        NSWorkspace.shared.open(detailURL(model.day ?? Date(),model.agent))
    }
    private func record() {
        func rect(_ r:NSRect)->[Int] { [r.minX,r.minY,r.width,r.height].map { Int($0.rounded()) } }
        let screens = NSScreen.screens
        var d:[String:Any]=["version":Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "", "time":Date().timeIntervalSince1970,"pid":ProcessInfo.processInfo.processIdentifier,
            "screens":screens.map { ["name":$0.localizedName,"id":$0.displayID,"frame":rect($0.frame),"primary":$0.displayID==CGMainDisplayID()] as [String:Any] }]
        if let p=panel, let s=p.screen, p.isVisible {
            let rows=CGWindowListCopyWindowInfo(.optionIncludingWindow,CGWindowID(p.windowNumber)) as? [[String:Any]]
            d["placement"]=["screen":s.localizedName,"secondary":s.displayID != CGMainDisplayID(),"window":p.windowNumber,
                            "frame":rect(p.frame),"onScreen":rows?.first?[kCGWindowIsOnscreen as String] as? Bool ?? false,
                            "inside":s.visibleFrame.contains(p.frame),"layer":p.level.rawValue,
                            "mode":model.floating ? "floating" : "desktop","hasData":model.snapshot != nil] as [String:Any]
        }
        if let data=try? JSONSerialization.data(withJSONObject:d) {
            try? FileManager.default.createDirectory(at:Snapshot.base,withIntermediateDirectories:true)
            try? data.write(to:stateFile,options:.atomic)
        }
    }
}
@main private enum DesktopApp {
    @MainActor static func main() {
        let app=NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate=DesktopDelegate()
        app.delegate=delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
