import Combine
import Foundation

#if os(iOS)
import BackgroundTasks
import OSLog
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WidgetKit

private enum PhoneBackground {
    static let identifier = (Bundle.main.bundleIdentifier ?? "TokenAtlas") + ".refresh"
    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date().addingTimeInterval(3600)
        try? BGTaskScheduler.shared.submit(request)
    }
}
#endif

enum PhoneSection: String, Identifiable {
    case folder, quotas, models
    var id: String { rawValue }
}

struct CompanionActions {
    var hasFolder: () -> Bool
    var cached: () async -> PhoneSnapshot?
    var selectFolder: (URL) async throws -> Void
    var read: () async throws -> PhoneSnapshot
    var reloadWidgets: () -> Void
    var automatic = false
    var probeFolder: (() async -> Bool)?
    #if os(iOS)
    static let live = Self(hasFolder: { false }, cached: { await PhoneSync.cachedAsync() },
                           selectFolder: { try await PhoneSync.selectFolder($0) }, read: { try await PhoneSync.refresh() },
                           reloadWidgets: { WidgetCenter.shared.reloadTimelines(ofKind: "TokenAtlasPhoneWidget") },
                           automatic: PhoneSync.supportsAutomaticCloud,
                           probeFolder: { await Task.detached(priority: .utility) { PhoneSync.hasSelectedFolder }.value })
    #endif
}

@MainActor final class CompanionState: ObservableObject {
    enum Operation { case selectingFolder, reading }

    @Published private(set) var data: PhoneSnapshot?
    @Published private(set) var configured = false
    @Published private(set) var cloudRead = false
    var automatic: Bool { actions.automatic }
    var canRefresh: Bool { automatic || configured }
    private var changeDuringRead = false
    private var foreground = false
    private var retry: Task<Void, Never>?
    private var retryIndex = 0
    @Published private(set) var operation: Operation?
    @Published private(set) var message: String?
    @Published var section: PhoneSection?
    @Published var provider: String?
    @Published var day = ""
    @Published var detailTab = "sources"

    private let actions: CompanionActions
    private var job: Task<Void, Never>?
    private var requestID: UUID?
    private var attemptedAt: Date?
    private var loadingCache = false
    private var dismissing = false
    private var nextSheet: PhoneSection?

    init(actions: CompanionActions) {
        self.actions = actions
        configured = actions.hasFolder()
    }

    private func checkFolder(_ completion: @escaping @MainActor () -> Void) {
        if let probe = actions.probeFolder {
            Task { configured = await probe(); completion() }
        } else {
            configured = actions.hasFolder()
            completion()
        }
    }

    func activate() {
        let resumed = !foreground
        foreground = true
        if resumed { retryIndex = 0 }
        loadCachedSnapshot()
        if automatic {
            checkFolder {}
            refreshIfDue(resumed: resumed)
        } else {
            checkFolder { self.refreshIfDue(resumed: resumed) }
        }
    }

    func loadCachedSnapshot() {
        if !loadingCache {
            loadingCache = true
            Task {
                if let cached = await actions.cached(), cached.updated > (data?.updated ?? 0) {
                    data = cached
                    #if DEBUG
                    print("[AgentUsage] displayed source=local-or-seed updated=\(Int(cached.updated)) total=\(cached.lifetime)")
                    #endif
                }
                loadingCache = false
            }
        }
    }

    private func refreshIfDue(resumed: Bool) {
        guard foreground, canRefresh, section == nil, !dismissing, operation == nil,
              (automatic && resumed) || Date().timeIntervalSince(attemptedAt ?? .distantPast) >= 3600 else { return }
        startRead(manual: false)
    }

    func deactivate() {
        foreground = false
        retry?.cancel()
        retry = nil
    }

    private func retryFirstRead(after error: Error) {
        guard automatic, foreground, !cloudRead, let error = error as? PhoneSyncError else { return }
        switch error {
        case .containerUnavailable, .notPublished, .notDownloaded, .timedOut: break
        default: return
        }
        let delays = [10, 20, 40, 60, 60]
        guard retryIndex < delays.count else { return }
        let delay = delays[retryIndex]
        retryIndex += 1
        retry?.cancel()
        retry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, self.foreground, self.operation == nil else { return }
            self.startRead(manual: false)
        }
    }

    func cloudDocumentChanged() {
        guard automatic, foreground else { return }
        if operation != nil { changeDuringRead = true }
        else { startRead(manual: false) }
    }

    private func readPendingChange() {
        guard changeDuringRead, operation == nil else { return }
        changeDuringRead = false
        startRead(manual: false)
    }

    func manualTap() {
        if operation != nil { cancel(message: "已取消，可重新更新。"); return }
        if automatic { startRead(manual: true); return }
        checkFolder {
            if self.configured { self.startRead(manual: true) }
            else { self.showFolder() }
        }
    }

    func showFolder() {
        cancel(message: nil)
        present(.folder)
    }

    func present(_ new: PhoneSection) {
        guard section != new else { return }
        if section != nil || dismissing {
            nextSheet = new
            dismiss()
        } else { section = new }
    }

    func dismiss() {
        if section != nil { dismissing = true; section = nil }
    }

    func didDismiss() {
        dismissing = false
        if let next = nextSheet { nextSheet = nil; section = next }
    }

    func picked(_ url: URL) {
        dismiss()
        cancel(message: nil)
        let id = UUID()
        requestID = id
        operation = .selectingFolder
        job = Task {
            do {
                try await actions.selectFolder(url)
                guard requestID == id else { return }
                configured = true
                finish()
                startRead(manual: true)
            } catch { failed(error, id: id) }
        }
    }

    func pickerCancelled() { dismiss() }

    func open(_ url: URL) {
        guard url.scheme == "tokenatlas-phone" else { return }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        provider = query.first { $0.name == "provider" }?.value
        day = query.first { $0.name == "day" }?.value ?? ""
        detailTab = query.first { $0.name == "tab" }?.value.flatMap { ["parts","sessions"].contains($0) ? $0 : nil } ?? "sources"
        if url.host == "connect" {
            if automatic {
                dismiss()
                if operation == nil { startRead(manual: true) }
            } else {
                checkFolder {
                    if self.configured {
                        self.dismiss()
                        if self.operation == nil { self.startRead(manual: true) }
                    } else { self.showFolder() }
                }
            }
        } else if let selected = url.host.flatMap(PhoneSection.init(rawValue:)) {
            present(selected)
        } else {
            nextSheet = nil
            dismiss()
        }
    }

    private func startRead(manual: Bool) {
        guard operation == nil else { return }
        retry?.cancel()
        retry = nil
        let id = UUID()
        requestID = id
        attemptedAt = Date()
        operation = .reading
        message = nil
        job = Task {
            do {
                let snapshot = try await actions.read()
                guard requestID == id else { return }
                cloudRead = true
                let unchanged = data.map { $0.updated >= snapshot.updated } ?? false
                if !unchanged { data = snapshot }
                if manual { message = unchanged ? "已检查，快照时间没有变化。" : "已更新小组件数据。" }
                finish()
                actions.reloadWidgets()
                readPendingChange()
            } catch {
                guard requestID == id else { return }
                failed(error, id: id)
                retryFirstRead(after: error)
                readPendingChange()
            }
        }
    }

    private func failed(_ error: Error, id: UUID) {
        guard requestID == id else { return }
        checkFolder {}
        message = error.localizedDescription
        finish()
    }

    private func cancel(message: String?) {
        retry?.cancel()
        retry = nil
        changeDuringRead = false
        requestID = nil
        job?.cancel()
        finish()
        self.message = message
    }

    private func finish() {
        job = nil
        requestID = nil
        operation = nil
    }
}

#if os(iOS)
private struct PhoneFolderPicker: UIViewControllerRepresentable {
    let picked: (URL) -> Void
    let cancelled: () -> Void

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let picker: PhoneFolderPicker
        init(_ picker: PhoneFolderPicker) { self.picker = picker }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let folder = urls.first { picker.picked(folder) }
            else { picker.cancelled() }
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { picker.cancelled() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}

private final class PhoneCloudWatcher: @unchecked Sendable {
    private let queue = PhoneBoundedIO.queue("AgentUsage.metadata", workers: 1)
    private var query: NSMetadataQuery?
    private var observers = [NSObjectProtocol]()
    private var signature = ""

    func start(onChange: @escaping @MainActor @Sendable () -> Void) {
        guard PhoneSync.supportsAutomaticCloud else { return }
        queue.addOperation { [self] in
            guard query == nil else { return }
            let q = NSMetadataQuery()
            q.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
            q.predicate = NSPredicate(format: "%K == %@", NSMetadataItemFSNameKey, PhoneSync.filename)
            q.operationQueue = queue
            query = q
            for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: q, queue: nil) { [weak self] note in
                    guard let self, let current = self.query, note.object as? NSMetadataQuery === current else { return }
                    current.disableUpdates()
                    let latest = (current.results as? [NSMetadataItem] ?? []).compactMap { item -> String? in
                        guard let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL else { return nil }
                        let date = item.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date
                        let status = item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String ?? ""
                        return url.absoluteString + "|" + String(date?.timeIntervalSince1970 ?? 0) + "|" + status
                    }.sorted().joined(separator: ";")
                    current.enableUpdates()
                    guard !latest.isEmpty, latest != self.signature else { return }
                    self.signature = latest
                    Task { @MainActor in onChange() }
                })
            }
            if !q.start() { stopOnQueue() }
        }
    }

    func stop() { queue.addOperation { [self] in stopOnQueue() } }
    private func stopOnQueue() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        query?.stop()
        query = nil
        signature = ""
    }
}

private struct PhoneCompanionView: View {
    @ObservedObject var state: CompanionState

    private var statusTitle: String {
        if state.automatic { return state.cloudRead ? "已读取 iCloud 快照" : "iCloud 自动同步" }
        if !state.configured { return "连接 iCloud 同步文件夹" }
        return state.cloudRead ? "已读取 iCloud 快照" : "已选择同步文件夹"
    }

    private var refreshTitle: String {
        switch state.operation {
        case .selectingFolder: return "取消连接"
        case .reading: return "取消更新"
        case nil: return !state.canRefresh && state.data != nil ? "连接后更新" : "手动更新"
        }
    }

    private func row(_ title: String, systemImage: String) -> some View {
        HStack {
            Label(title, systemImage: systemImage)
            Spacer()
            Image(systemName: "chevron.right").accessibilityHidden(true)
                .font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
    }

    var body: some View {
        NavigationStack {
            List {
                if let data = state.data {
                    Section {
                        Button { state.day="all"; state.provider=nil; state.detailTab="parts"; state.present(.models) } label: {
                            LabeledContent("累计 Token", value: PhoneFormat.tokens(data.lifetime))
                        }.accessibilityLabel("累计 \(data.lifetime) Token")
                        SharePosterControls(layout: .phone) { PosterReport(snapshot: data) }
                        LabeledContent("Mac 快照时间") {
                            Text(Date(timeIntervalSince1970: data.updated), format: .dateTime.year().month().day().hour().minute())
                                .monospacedDigit().foregroundStyle(.secondary)
                        }.accessibilityIdentifier("snapshot.timestamp")
                        Button { state.present(.quotas) } label: { row("各账号剩余额度", systemImage: "gauge.with.dots.needle.50percent") }
                        DisclosureGroup("每日用量分级") { UsageRarityLegend() }
                        Button { state.provider = nil; state.day = ""; state.detailTab="sources"; state.present(.models) } label: { row("来源与模型占比", systemImage: "chart.pie") }
                        Button { state.provider=nil; state.day=PhoneFormat.dayKey(Date()); state.detailTab="parts"; state.present(.models) } label: { row("Token 构成与会话排行",systemImage:"chart.bar") }
                    } header: { Text("最新 Mac 快照") }
                }
                Section {
                    Button(action: state.automatic ? state.manualTap : state.showFolder) {
                        HStack(spacing: 12) {
                            Image(systemName: state.cloudRead ? "checkmark.icloud" : "icloud.and.arrow.down")
                                .font(.title2).foregroundStyle(PhoneInk.mint)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(statusTitle).font(.headline)
                                Text(state.automatic ? "轻点检查 Mac 的最新快照" : (state.configured ? "会自动读取 Mac 发布的用量" : "连接后接收 Mac 的后续更新"))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }.padding(.vertical, 4).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("sync.status")
                    .accessibilityHint(state.automatic ? "检查 iCloud 更新" : "打开文件夹选择器")
                    Button(action: state.manualTap) {
                        HStack {
                            Label(refreshTitle, systemImage: state.operation == nil ? "arrow.clockwise" : "xmark.circle")
                            Spacer()
                            if state.operation != nil { ProgressView().accessibilityHidden(true) }
                        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }.accessibilityIdentifier("sync.refresh")
                    if let message = state.message {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                            .accessibilityIdentifier("sync.feedback")
                    }
                } header: { Text("iCloud Drive") } footer: {
                    Text("小组件每小时请求更新，实际时间由 iOS 安排。")
                }

                Section {
                    Text("长按主屏幕空白处，从小组件图库搜索「Agent 用量」，选择小号或大号。")
                        .font(.subheadline)
                } header: { Text("添加到主屏幕") }
            }
            .buttonStyle(.plain)
            .navigationTitle("Agent 用量")
        }
        .sheet(item: $state.section, onDismiss: state.didDismiss) { selected in
            if selected == .folder {
                PhoneFolderPicker(picked: state.picked, cancelled: state.pickerCancelled)
            } else {
                NavigationStack {
                    Group {
                        if let data = state.data {
                            if selected == .quotas { quotaList(data) }
                            else { modelList(data) }
                        } else {
                            ContentUnavailableView {
                                Label("等待首份快照", systemImage: "icloud.and.arrow.down")
                            } description: {
                                Text(state.automatic ? "正在等待 Mac 发布的 iCloud 快照。" : "先连接 Mac 的同步文件夹。")
                            } actions: {
                                Button(state.automatic ? "检查更新" : "选择同步文件夹", action: state.automatic ? state.manualTap : state.showFolder)
                                    .buttonStyle(.borderedProminent).accessibilityIdentifier("sync.connectFromDetails")
                            }
                        }
                    }
                    .navigationTitle(selected == .quotas ? "剩余额度" : "用量明细")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成", action: state.dismiss) } }
                }
            }
        }
        .tint(PhoneInk.mint).preferredColorScheme(.dark)
    }

    @ViewBuilder private func quotaList(_ data: PhoneSnapshot) -> some View {
        TimelineView(.periodic(from:.now,by:60)) { clock in
            let active = data.liveQuotas(at:clock.date)
            let ids = Set(active.map(\.id))
            let history = (data.quotas + (data.historicalQuotas ?? [])).filter { !ids.contains($0.id) }
            List {
                ForEach(active + history, id: \.id) { quota in
                    Section {
                        if quota.unit == "%" {
                            NavigationLink {
                                ScrollView { TimelineView(.periodic(from:.now,by:60)) { tick in
                                    QuotaHistoryView(title:quota.title,tracks:quota.tracks ?? [],primary:quota.primaryWindow,now:tick.date).padding()
                                } }.navigationTitle("额度变化")
                            } label: {
                                HStack(spacing:10) {
                                    PhoneQuotaGlyph(quota:quota,style:data.quotaStyle).frame(width:36,height:36).opacity(ids.contains(quota.id) ? 1 : 0.35)
                                    VStack(alignment:.leading) { Text(quota.title).font(.headline); Text(ids.contains(quota.id) ? quota.caption(at:clock.date) : "历史采样").font(.caption).foregroundStyle(.secondary) }
                                    Spacer(); Text(ids.contains(quota.id) ? PhoneFormat.amount(quota.value,unit:quota.unit) : "—").monospacedDigit()
                                }
                            }
                        } else { LabeledContent(quota.title,value:PhoneFormat.amount(quota.value,unit:quota.unit)) }
                        ForEach(quota.accounts, id: \.slot) { account in
                            HStack {
                                Circle().fill(PhoneInk.account(account.slot)).frame(width: 8, height: 8)
                                VStack(alignment: .leading) {
                                    HStack(spacing: 6) {
                                        Text("账号 \(account.slot)")
                                        Text(account.tierLabel).font(.caption.bold())
                                            .foregroundStyle(account.goldCount > 0 ? PhoneInk.gold : .secondary)
                                    }
                                    Text("采样 " + Date(timeIntervalSince1970: account.observed).formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(); Text(account.reset > clock.date.timeIntervalSince1970 ? PhoneFormat.amount(account.value, unit: "%") : "等待新读数").monospacedDigit()
                            }
                        }
                    }
                }
                if !(active + history).contains(where: { $0.provider == "gemini" }) {
                    LabeledContent("Gemini App", value:"独立额度尚无读数").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func modelList(_ data: PhoneSnapshot) -> some View {
        let rows = PhoneShareRow.recent(data, day: state.day.isEmpty ? nil : state.day)
        let sum = rows.reduce(Int64(0)) { $0 + $1.tokens }
        let selected = rows.first { $0.id == state.provider }
        return List {
            Picker("用量视图",selection:$state.detailTab) {
                Text("来源").tag("sources"); Text("Token 构成").tag("parts"); Text("会话排行").tag("sessions")
            }.pickerStyle(.segmented)
            Picker("统计范围", selection: $state.day) {
                Text("历史累计").tag("all")
                Text("近 7 日").tag("")
                ForEach(data.days.reversed(), id: \.day) { item in Text(item.day).tag(item.day) }
            }
            if state.detailTab != "sources" {
                Picker("来源",selection:Binding(get:{state.provider ?? "all"},set:{state.provider = $0 == "all" ? nil : $0})) {
                    Text("全部来源").tag("all")
                    ForEach(rows) { item in Text(item.name).tag(item.id) }
                    if let id=state.provider, !rows.contains(where:{$0.id==id}) { Text(id).tag(id) }
                }
                if state.detailTab == "parts" {
                    let mix=data.mix(scope:state.day,provider:state.provider)
                    Section("合计 \(mix.total.formatted()) Token") {
                        TokenMixView(mix:mix,format:{$0.formatted()}).padding(.vertical,4)
                    }
                } else {
                    let key=state.day.isEmpty ? "recent7" : state.day
                    Section("前 5 个会话 · Token") {
                        SessionRankingView(rows:UsageSession.top(data.sessionRanks?[key],provider:state.provider),format:{$0.formatted()}).padding(.vertical,4)
                    }
                }
            } else {
            if let _ = selected {
                Button { state.provider = nil } label: { Label("所有 Agent", systemImage: "chevron.backward") }
            }
            if rows.isEmpty {
                Text("所选时段暂无记录").foregroundStyle(.secondary)
            }
            ForEach(selected.map { [$0] } ?? rows) { source in
                Section {
                    ForEach(source.models.keys.sorted(by: {
                        let a = source.models[$0]!, b = source.models[$1]!
                        return a == b ? $0 < $1 : a > b
                    }), id: \.self) { model in
                        let value = source.models[model] ?? 0
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model)
                                if state.day.isEmpty {
                                    Text(PhoneFormat.tokens(value) + " Token").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(); Text(PhoneFormat.share(value, of: source.tokens)).monospacedDigit()
                        }
                    }
                } header: {
                    HStack { Text(source.name); Spacer(); Text("总用量的 " + PhoneFormat.share(source.tokens, of: sum)) }
                }
            }
            }
        }
    }
}

private let launchLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TokenAtlas", category: "Launch")

private struct FirstScreenReceipt: Codable, Sendable {
    let appVersion: String
    let appBuild: String
    let pid: Int32
    let firstScreenAt: Double
    let windowWidth: Double
    let windowHeight: Double
    let firstScreenVisible: Bool

    @MainActor static func recordIfVisible(window: UIWindow) -> Bool {
        guard window.windowScene?.activationState == .foregroundActive, window.isKeyWindow, !window.isHidden,
              window.alpha > 0, let root = window.rootViewController, root.isViewLoaded,
              root.view.window === window, !root.view.isHidden, root.view.alpha > 0,
              window.bounds.width > 0, window.bounds.height > 0 else { return false }
        let defaults = UserDefaults.standard
        let domain = PhoneSync.firstScreenDomain
        if defaults.volatileDomain(forName: domain)["firstScreenAt"] != nil { return true }
        let value = Self(appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
                         appBuild: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
                         pid: ProcessInfo.processInfo.processIdentifier, firstScreenAt: Date().timeIntervalSince1970,
                         windowWidth: window.bounds.width, windowHeight: window.bounds.height, firstScreenVisible: true)
        defaults.setVolatileDomain(["firstScreenAt": value.firstScreenAt, "appVersion": value.appVersion,
                                    "appBuild": value.appBuild, "pid": value.pid, "windowWidth": value.windowWidth,
                                    "windowHeight": value.windowHeight], forName: domain)
        launchLog.notice("Visible dashboard: build \(value.appBuild, privacy: .public), pid \(value.pid, privacy: .public)")
        Task.detached(priority: .utility) {
            do {
                let docs = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                       appropriateFor: nil, create: true)
                try JSONEncoder().encode(value).write(to: docs.appendingPathComponent("AgentUsage.firstScreen.json"), options: .atomic)
            } catch {
                launchLog.error("Failed to save local first-screen receipt: \(error.localizedDescription, privacy: .public)")
            }
        }
        return true
    }
}

// Observe the WindowGroup's existing view hierarchy. SwiftUI remains the only owner of the app and scene graph.
@MainActor private struct DashboardAppearanceProbe: UIViewControllerRepresentable {
    let appearedIn: (UIWindow) -> Void

    final class Controller: UIViewController {
        var report: ((UIWindow) -> Void)?
        private var didAppear = false
        private var observers = [NSObjectProtocol]()

        override func loadView() {
            let probe = UIView()
            probe.backgroundColor = .clear
            probe.isUserInteractionEnabled = false
            probe.accessibilityElementsHidden = true
            view = probe
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            didAppear = true
            for name in [UIWindow.didBecomeKeyNotification, UIScene.didActivateNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.enqueueReport() }
                })
            }
            enqueueReport()
        }

        func enqueueReport() {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.didAppear, let window = self.viewIfLoaded?.window else { return }
                self.report?(window)
            }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            didAppear = false
            removeObservers()
        }

        func removeObservers() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
        }
    }

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.report = appearedIn
        return controller
    }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.report = appearedIn
    }
    static func dismantleUIViewController(_ controller: Controller, coordinator: Void) {
        controller.report = nil
        controller.removeObservers()
    }
}

@MainActor private final class PhoneDashboardSession: ObservableObject {
    let model = CompanionState(actions: .live)
    private let watcher = PhoneCloudWatcher()
    private weak var appearedWindow: UIWindow?
    private var started = false
    private var active = false
    private var pendingURL: URL?

    func appeared(in window: UIWindow) {
        appearedWindow = window
        activateIfVisible()
    }

    func changePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            active = true
            activateIfVisible()
        case .background:
            active = false
            started = false
            model.deactivate()
            watcher.stop()
            Task.detached(priority: .utility) { PhoneBackground.schedule() }
        default: active = false
        }
    }

    func open(_ url: URL) {
        pendingURL = url
        activateIfVisible()
    }

    private func activateIfVisible() {
        guard active, let window = appearedWindow,
              FirstScreenReceipt.recordIfVisible(window: window) else { return }
        if !started {
            started = true
            model.activate()
            watcher.start { [weak model] in model?.cloudDocumentChanged() }
        }
        if let url = pendingURL { pendingURL = nil; model.open(url) }
    }
}

private struct PhoneDashboardScene: View {
    @Environment(\.scenePhase) private var phase
    @StateObject private var session = PhoneDashboardSession()

    var body: some View {
        PhoneCompanionView(state: session.model)
            .background {
                DashboardAppearanceProbe(appearedIn: session.appeared)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .task { session.model.loadCachedSnapshot() }
            .onChange(of: phase, initial: true) { _, new in session.changePhase(new) }
            .onOpenURL(perform: session.open)
    }
}

@MainActor final class PhoneAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: PhoneBackground.identifier, using: .main) { task in
            let worker = Task {
                PhoneBackground.schedule()
                do {
                    _ = try await PhoneSync.refresh()
                    try Task.checkCancellation()
                    WidgetCenter.shared.reloadTimelines(ofKind: "TokenAtlasPhoneWidget")
                    task.setTaskCompleted(success: true)
                } catch {
                    task.setTaskCompleted(success: false)
                }
            }
            task.expirationHandler = { worker.cancel() }
        }
        launchLog.notice("Finished launching; background refresh registered: \(registered, privacy: .public)")
        return true
    }

}

@main struct TokenAtlasPhoneApp: App {
    @UIApplicationDelegateAdaptor(PhoneAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup { PhoneDashboardScene() }
    }
}
#endif
