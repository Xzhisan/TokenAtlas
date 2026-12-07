import Foundation
import CryptoKit
import Darwin

struct PhoneAccount: Codable, Sendable {
    let slot: Int, value: Double, observed: Double, reset: Double
    var tier: String? = nil

    var goldCount: Int {
        switch tier {
        case "doubleGold": return 2
        case "gold": return 1
        default: return 0
        }
    }
    var tierLabel: String {
        switch goldCount {
        case 2: return "500 美元起 · 双金光"
        case 1: return "200 美元起 · 单金光"
        default: return "普通"
        }
    }
}
struct PhoneQuota: Codable, Sendable {
    let id: String, provider: String, title: String, value: Double, unit: String
    let limit: Double?, observed: Double, reset: Double?, accounts: [PhoneAccount]
    var primaryWindow: String? = nil
    var tracks: [QuotaTrack]? = nil
    func caption(at now: Date) -> String {
        let expired = (reset ?? observed + 7 * 86400) <= now.timeIntervalSince1970
        return QuotaClock.caption(tracks: tracks ?? [], primary: primaryWindow, slots: accounts.map(\.slot),
                                 observed: accounts.map(\.observed).min() ?? observed, expired: expired, now: now)
    }
}
struct PhoneModel: Codable, Sendable {
    let name: String, tokens: Int64
}
struct PhoneSource: Codable, Sendable {
    let provider: String, name: String, tokens: Int64, models: [PhoneModel]
    var parts: [Int64]? = nil
}
struct PhoneDay: Codable, Sendable {
    let day: String, level: Int, sources: [PhoneSource]

    // Older Mac snapshots stored a relative level. Reclassify their measured counts too.
    var rarity: UsageRarity {
        UsageRarity.forTokens(sources.reduce(Int64(0)) { $0 + $1.tokens })
    }
}
struct PhoneSnapshot: Codable, Sendable {
    let updated: Double, lifetime: Int64, quotaStyle: String
    let quotas: [PhoneQuota], days: [PhoneDay]
    let leaderboardRank: Int?, leaderboardDay: String?
    var sessionRanks: SessionRanks? = nil
    var historicalQuotas: [PhoneQuota]? = nil
    var fullHistory: Bool? = nil
    var unmeteredDays: [String]? = nil
    func mix(scope: String, provider: String?) -> TokenMix {
        let selected = scope == "all" ? days : scope.isEmpty ? Array(days.suffix(7)) : days.filter { $0.day == scope }
        var result = TokenMix()
        for day in selected {
            for source in day.sources where provider == nil || source.provider == provider {
                result.add(total: source.tokens, parts: source.parts)
            }
        }
        if scope == "all" && provider == nil && lifetime > result.total { result.add(total: lifetime - result.total, parts:nil) }
        return result
    }

    func liveQuotas(at date: Date) -> [PhoneQuota] {
        let now = date.timeIntervalSince1970
        return quotas.compactMap { quota in
            if quota.accounts.isEmpty {
                return (quota.reset ?? quota.observed + 7 * 86400) > now ? quota : nil
            }
            let accounts = quota.accounts.filter { $0.reset > now }
            guard !accounts.isEmpty else { return nil }
            return PhoneQuota(id: quota.id, provider: quota.provider, title: quota.title,
                             value: accounts.reduce(0) { $0 + $1.value }, unit: quota.unit,
                             limit: Double(accounts.count * 100), observed: accounts.map(\.observed).max()!,
                             reset: accounts.map(\.reset).max(), accounts: accounts, primaryWindow:quota.primaryWindow, tracks:quota.tracks)
        }
    }
}

enum PhoneSyncError: LocalizedError {
    case noCloud, noGroup, notPublished, notDownloaded, invalidArchive, newerFormat, access, timedOut, containerUnavailable
    var errorDescription: String? {
        switch self {
        case .noCloud:
            #if os(macOS)
            return "请在 Mac 系统设置中启用 iCloud 云盘。"
            #else
            return "请在“文件”中选择 iCloud 云盘里的「Agent用量」文件夹。"
            #endif
        case .noGroup: return "手机 App 与小组件的共享储存不可用。"
        case .containerUnavailable: return "专属 iCloud 云盘暂时不可用。请确认已登录 iCloud 并启用云盘，再点手动更新。"
        case .notPublished: return "这个文件夹还没有 Mac 发布的用量数据。"
        case .notDownloaded: return "iCloud 正在下载快照，稍后可再次刷新。"
        case .invalidArchive: return "同步文件损坏，已保留上次可读的快照。"
        case .newerFormat: return "同步文件来自更新的版本，请更新 App。"
        case .timedOut: return "iCloud 本次响应超时。请确认网络可用后再次更新。"
        case .access: return "无法访问同步目录，请重新选择 iCloud 云盘里的「Agent用量」文件夹。"
        }
    }
}

// Each line is independently checksummed and decodable. Atomic replacement commits both
// generations together, while a torn or damaged generation cannot invalidate its neighbor.
struct PhoneArchive {
    private static let maxBytes = 32 * 1024 * 1024
    private(set) var versions: [PhoneSnapshot] = []
    var current: PhoneSnapshot? { versions.first }

    mutating func merge(_ candidates: [PhoneSnapshot]) {
        for snapshot in candidates where !versions.contains(where: { $0.updated == snapshot.updated }) {
            versions.append(snapshot)
        }
        versions.sort { $0.updated > $1.updated }
        versions = Array(versions.prefix(2))
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maxBytes else { throw PhoneSyncError.invalidArchive }
        var versions = [PhoneSnapshot]()
        for line in data.split(separator: 10) {
            let parts = line.split(separator: 32, maxSplits: 2)
            if let marker = parts.first, marker.starts(with: "TA".utf8), !marker.elementsEqual("TA1".utf8) {
                throw PhoneSyncError.newerFormat
            }
            guard parts.count == 3, parts[0].elementsEqual("TA1".utf8),
                  let body = Data(base64Encoded: Data(parts[2])),
                  let digest = Data(base64Encoded: Data(parts[1])),
                  SHA256.hash(data: body).elementsEqual(digest),
                  let snapshot = try? JSONDecoder().decode(PhoneSnapshot.self, from: body),
                  snapshot.updated.isFinite, snapshot.updated > 0 else { continue }
            versions.append(snapshot)
        }
        guard !versions.isEmpty else { throw PhoneSyncError.invalidArchive }
        var result = Self()
        result.merge(versions)
        return result
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var output = Data()
        for snapshot in versions {
            let body = try encoder.encode(snapshot)
            output.append(contentsOf: "TA1 ".utf8)
            output.append(Data(SHA256.hash(data: body)).base64EncodedData())
            output.append(32)
            output.append(body.base64EncodedData())
            output.append(10)
            guard output.count <= Self.maxBytes else { throw PhoneSyncError.invalidArchive }
        }
        return output
    }
}

// File-provider calls may remain inside Foundation after cancellation. Complete callers on
// a separate timer and bound the number of workers. No abandoned call can block app launch.
protocol PhoneIOContext: AnyObject, Sendable {
    func check() throws
    func hold(_ coordinator: NSFileCoordinator?) throws
    func pause(_ seconds: TimeInterval) throws
}

enum PhoneBoundedIO {
    static func queue(_ name: String, workers: Int) -> OperationQueue {
        let queue = OperationQueue()
        queue.name = name
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = workers
        return queue
    }

    static func run<Value: Sendable>(on queue: OperationQueue, timeout: TimeInterval,
                                     _ work: @escaping @Sendable (PhoneIOContext) throws -> Value) async throws -> Value {
        let request = Request<Value>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                request.start(continuation, on: queue, timeout: timeout, work: work)
            }
        } onCancel: {
            request.finish(.failure(CancellationError()), abort: true)
        }
    }

    private final class Request<Value: Sendable>: PhoneIOContext, @unchecked Sendable {
        private let condition = NSCondition()
        private var outcome: Result<Value, Error>?
        private var continuation: CheckedContinuation<Value, Error>?
        private var deadline: DispatchWorkItem?
        private var worker: BlockOperation?
        private var coordinator: NSFileCoordinator?

        func start(_ continuation: CheckedContinuation<Value, Error>, on queue: OperationQueue,
                   timeout: TimeInterval, work: @escaping @Sendable (PhoneIOContext) throws -> Value) {
            let timer = DispatchWorkItem { [weak self] in self?.finish(.failure(PhoneSyncError.timedOut), abort: true) }
            let operation = BlockOperation { [self] in
                finish(Result { try check(); return try work(self) }, abort: false)
            }
            condition.lock()
            if let outcome {
                condition.unlock()
                continuation.resume(with: outcome)
                return
            }
            self.continuation = continuation
            deadline = timer
            worker = operation
            condition.unlock()
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout, execute: timer)
            queue.addOperation(operation)
        }

        func finish(_ result: Result<Value, Error>, abort: Bool) {
            condition.lock()
            guard outcome == nil else { condition.unlock(); return }
            outcome = result
            let continuation = self.continuation, deadline = self.deadline
            let worker = self.worker, coordinator = self.coordinator
            self.continuation = nil
            self.deadline = nil
            self.worker = nil
            self.coordinator = nil
            condition.broadcast()
            condition.unlock()
            deadline?.cancel()
            continuation?.resume(with: result)
            if abort {
                worker?.cancel()
                if let coordinator {
                    // cancel() is the cross-thread interruption API for an in-flight coordination.
                    nonisolated(unsafe) let cancellable = coordinator
                    DispatchQueue.global(qos: .utility).async { cancellable.cancel() }
                }
            }
        }

        func check() throws {
            condition.lock(); defer { condition.unlock() }
            if outcome != nil { throw CancellationError() }
        }

        func hold(_ coordinator: NSFileCoordinator?) throws {
            condition.lock(); defer { condition.unlock() }
            if outcome != nil { throw CancellationError() }
            self.coordinator = coordinator
        }

        func pause(_ seconds: TimeInterval) throws {
            let end = Date().addingTimeInterval(seconds)
            condition.lock(); defer { condition.unlock() }
            while outcome == nil && condition.wait(until: end) && Date() < end {}
            if outcome != nil { throw CancellationError() }
        }
    }
}

private final class PhoneMemoryCache: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: PhoneSnapshot?
    func get() -> PhoneSnapshot? {
        lock.lock(); defer { lock.unlock() }
        return snapshot
    }
    func remember(_ next: PhoneSnapshot) {
        lock.lock(); defer { lock.unlock() }
        if snapshot == nil || next.updated >= snapshot!.updated { snapshot = next }
    }
}

enum PhoneSync {
    static let cloudContainerIdentifier: String = {
        if let configured = Bundle.main.object(forInfoDictionaryKey: "TokenAtlasCloudContainer") as? String {
            return configured
        }
        let environment = ProcessInfo.processInfo.environment
        return environment["TOKENATLAS_ICLOUD_CONTAINER"] ?? "iCloud." + (environment["TOKENATLAS_BUNDLE_PREFIX"] ?? "org.example.TokenAtlas")
    }()
    static let firstScreenDomain = (Bundle.main.bundleIdentifier ?? "TokenAtlas") + ".FirstScreen"
    static let filename = "AgentUsage.snapshots"
    #if os(iOS) && PHONE_ICLOUD_CONTAINER
    static let supportsAutomaticCloud = true
    private static let receiptQueue = PhoneBoundedIO.queue("AgentUsage.receipts", workers: 1)
    #else
    static let supportsAutomaticCloud = false
    #endif
    private static var fm: FileManager { .default }
    private static let memory = PhoneMemoryCache()
    private static let cloudQueue = PhoneBoundedIO.queue("AgentUsage.cloud", workers: 2)
    private static let cacheQueue = PhoneBoundedIO.queue("AgentUsage.cache", workers: 1)
    private static let pickerQueue = PhoneBoundedIO.queue("AgentUsage.folder", workers: 2)
    private static var localRoot: URL? {
        #if os(macOS)
        return Snapshot.base
        #else
        guard let group = Bundle.main.object(forInfoDictionaryKey: "TokenAtlasAppGroup") as? String else { return nil }
        return fm.containerURL(forSecurityApplicationGroupIdentifier: group)
        #endif
    }

    private static func bookmarkFile() throws -> URL {
        guard let root = localRoot else { throw PhoneSyncError.noGroup }
        return root.appendingPathComponent("phone-sync-folder.bookmark")
    }

    static var hasSelectedFolder: Bool {
        guard let file = try? bookmarkFile() else { return false }
        return fm.fileExists(atPath: file.path)
    }

    private static func bookmarkData(_ url: URL) throws -> Data {
        #if os(macOS)
        let options: URL.BookmarkCreationOptions = [.withSecurityScope]
        #else
        let options: URL.BookmarkCreationOptions = [.minimalBookmark]
        #endif
        return try url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    static func selectFolder(_ url: URL) async throws {
        try await PhoneBoundedIO.run(on: pickerQueue, timeout: 10) { context in
            try saveFolder(url, context: context)
        }
    }

    static func chooseFolder(_ url: URL) throws {
        try saveFolder(url, context: nil)
    }

    private static func saveFolder(_ url: URL, context: PhoneIOContext?) throws {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        #if os(iOS)
        guard granted else { throw PhoneSyncError.access }
        #endif
        guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw PhoneSyncError.access }
        let bookmark = try bookmarkData(url)
        let file = try bookmarkFile()
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try withLocalLock(on: file, context: context) { try bookmark.write(to: file, options: .atomic) }
    }

    private static func withCloudFolder<T>(context: PhoneIOContext? = nil, _ action: (URL, Data?) throws -> T) throws -> T {
        try context?.check()
        let bookmark = try bookmarkFile()
        if fm.fileExists(atPath: bookmark.path) {
            var stale = false
            #if os(macOS)
            let options: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI]
            #else
            let options: URL.BookmarkResolutionOptions = [.withoutUI]
            #endif
            let url: URL, original: Data
            do {
                original = try Data(contentsOf: bookmark)
                url = try URL(resolvingBookmarkData: original, options: options, relativeTo: nil, bookmarkDataIsStale: &stale)
            } catch { throw PhoneSyncError.access }
            let granted = url.startAccessingSecurityScopedResource()
            defer { if granted { url.stopAccessingSecurityScopedResource() } }
            #if os(iOS)
            guard granted else { throw PhoneSyncError.access }
            #endif
            try context?.check()
            var selection = original
            if stale, let refreshed = try? bookmarkData(url) {
                // Do not overwrite a folder that was reselected while the old provider was resolving.
                try withLocalLock(on: bookmark, context: context) {
                    guard (try? Data(contentsOf: bookmark)) == original else { throw CancellationError() }
                    try refreshed.write(to: bookmark, options: .atomic)
                    selection = refreshed
                }
            }
            do { return try action(url, selection) }
            catch let error as CocoaError where error.code == .fileReadNoPermission || error.code == .fileWriteNoPermission {
                throw PhoneSyncError.access
            }
        }
        #if PHONE_ICLOUD_CONTAINER
        if let container = fm.url(forUbiquityContainerIdentifier: cloudContainerIdentifier) {
            let documents = container.appendingPathComponent("Documents", isDirectory: true)
            #if os(macOS)
            try fm.createDirectory(at: documents, withIntermediateDirectories: true)
            #endif
            return try action(documents, nil)
        }
        #endif
        #if os(macOS)
        let drive = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        var directory: ObjCBool = false
        guard fm.fileExists(atPath: drive.path, isDirectory: &directory), directory.boolValue else { throw PhoneSyncError.noCloud }
        let folder = drive.appendingPathComponent("Agent用量", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return try action(folder, nil)
        #else
        throw PhoneSyncError.noCloud
        #endif
    }

    // Do not treat an evicted iCloud document as a new/empty archive on either writer or reader.
    private static func ensureHydrated(_ url: URL) throws {
        let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        let placeholder = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
        let status = values?.ubiquitousItemDownloadingStatus
        if status == .notDownloaded || status == .downloaded || fm.fileExists(atPath: placeholder.path) {
            try fm.startDownloadingUbiquitousItem(at: url)
            throw PhoneSyncError.notDownloaded
        }
    }

    private struct CloudFile {
        let archive: PhoneArchive
        let hash: String
    }

    private static func read(_ file: URL, context: PhoneIOContext) throws -> CloudFile {
        let coordinator = NSFileCoordinator()
        try context.hold(coordinator)
        defer { try? context.hold(nil) }
        var error: NSError?
        var result: Result<CloudFile, Error>?
        coordinator.coordinate(readingItemAt: file, options: [], error: &error) { url in
            result = Result {
                try context.check()
                let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
                return CloudFile(archive: try PhoneArchive.decode(bytes),
                                 hash: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
            }
        }
        if let error { throw error }
        guard let result else { throw PhoneSyncError.access }
        return try result.get()
    }

    // An app-group directory is local. Lock the directory inode so an atomic rename of
    // the archive cannot invalidate a lock shared between the app and its widget.
    static func merge(_ incoming: [PhoneSnapshot], into file: URL, interval: Double = 0,
                      repairLocalCache: Bool = false) throws -> PhoneSnapshot {
        try withLocalLock(on: file, context: nil) {
            try mergeContents(incoming, into: file, interval: interval, repairLocalCache: repairLocalCache)
        }
    }

    private static func withLocalLock<T>(on file: URL, context: PhoneIOContext?, _ action: () throws -> T) throws -> T {
        let fd = open(file.deletingLastPathComponent().path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        let operation = context == nil ? LOCK_EX : LOCK_EX | LOCK_NB
        while flock(fd, operation) != 0 {
            if errno == EINTR { continue }
            if errno == EWOULDBLOCK, let context { try context.pause(0.05); continue }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { flock(fd, LOCK_UN) }
        try context?.check()
        return try action()
    }

    private static func mergeContents(_ incoming: [PhoneSnapshot], into url: URL, interval: Double,
                                      repairLocalCache: Bool = false, context: PhoneIOContext? = nil) throws -> PhoneSnapshot {
        var archive = PhoneArchive()
        if fm.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            do { archive = try PhoneArchive.decode(data) }
            catch PhoneSyncError.invalidArchive where repairLocalCache {
                // A valid cloud copy can repair a damaged local cache.
            }
        }
        if let current = archive.current, let newest = incoming.map(\.updated).max(),
           interval > 0, newest < current.updated + interval { return current }
        let before = archive.versions.map(\.updated)
        archive.merge(incoming)
        guard let newest = archive.current else { throw PhoneSyncError.invalidArchive }
        if archive.versions.map(\.updated) != before {
            let bytes = try archive.encoded()
            try context?.check()
            try bytes.write(to: url, options: .atomic)
        }
        return newest
    }

    // Synchronous callers (including SwiftUI StateObject initializers) never touch disk.
    static func cached() -> PhoneSnapshot? { memory.get() }

    // Only personalized installations carry this read-only archive inside the signed bundle.
    private static let bundledSeed: PhoneArchive? = {
        #if os(iOS)
        guard let file = Bundle.main.url(forResource: "InitialAgentUsage", withExtension: "snapshots"),
              let bytes = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return try? PhoneArchive.decode(bytes)
        #else
        return nil
        #endif
    }()

    static func cachedSnapshot(at file: URL?, seed: PhoneArchive?) throws -> PhoneSnapshot {
        let local = file.flatMap { url in
            (try? Data(contentsOf: url, options: .mappedIfSafe)).flatMap { try? PhoneArchive.decode($0) }
        }
        var visible = local ?? PhoneArchive()
        if let seed { visible.merge(seed.versions) }
        guard let current = visible.current else { throw PhoneSyncError.notPublished }
        return current
    }

    static func cachedAsync() async -> PhoneSnapshot? {
        let latest = try? await PhoneBoundedIO.run(on: cacheQueue, timeout: 2) { context -> PhoneSnapshot in
            let current = try cachedSnapshot(at: localRoot?.appendingPathComponent(filename), seed: bundledSeed)
            try context.check()
            memory.remember(current)
            return current
        }
        return memory.get() ?? latest
    }

    private static func download(from folder: URL, context: PhoneIOContext) throws -> CloudFile {
        let file = folder.appendingPathComponent(filename)
        for attempt in 0...5 {
            try context.check()
            do {
                try ensureHydrated(file)
                return try read(file, context: context)
            } catch PhoneSyncError.notDownloaded {
                guard attempt < 5 else { throw PhoneSyncError.notDownloaded }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                guard attempt < 3 else { throw PhoneSyncError.notPublished }
                _ = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            }
            try context.pause(0.5)
        }
        throw PhoneSyncError.notDownloaded
    }

    private enum Origin {
        case container(URL), folder(Data?)
        var label: String {
            switch self { case .container: return "CloudDocuments"; case .folder: return "selectedFolder" }
        }
    }

    struct DeliveryReceipt: Codable, Sendable {
        let source: String
        let snapshotUpdated: Double
        let lifetime: Int64
        let archiveSHA256: String
        let readAt: Double
        let appVersion: String?
        let appBuild: String?
        let firstScreenAt: Double?
        var firstScreenVisible: Bool? = nil

        func shouldReplace(_ previous: Self) -> Bool {
            // A delayed read from an older app must not overwrite proof of the upgrade.
            let order = [(appVersion, previous.appVersion), (appBuild, previous.appBuild)]
            for (current, old) in order where current != old {
                guard let current else { return false }
                guard let old else { return true }
                let result = current.compare(old, options: .numeric)
                if result != .orderedSame { return result == .orderedDescending }
            }
            if archiveSHA256 == previous.archiveSHA256 {
                return previous.firstScreenAt == nil && firstScreenAt != nil
            }
            return snapshotUpdated == previous.snapshotUpdated ? readAt > previous.readAt : snapshotUpdated > previous.snapshotUpdated
        }
    }

    #if os(iOS) && PHONE_ICLOUD_CONTAINER
    private static func containerDocuments() throws -> URL {
        guard let container = fm.url(forUbiquityContainerIdentifier: cloudContainerIdentifier) else {
            throw PhoneSyncError.containerUnavailable
        }
        let documents = container.appendingPathComponent("Documents", isDirectory: true)
        try fm.createDirectory(at: documents, withIntermediateDirectories: true)
        let marker = documents.appendingPathComponent("AgentUsage.ready")
        if !fm.fileExists(atPath: marker.path) {
            try? Data("AgentUsage/1\n".utf8).write(to: marker, options: .withoutOverwriting)
        }
        return documents
    }

    private static func acknowledge(_ archive: CloudFile, from folder: URL) {
        #if !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        guard !ProcessInfo.processInfo.isiOSAppOnMac,
              Bundle.main.bundleURL.pathExtension == "app",
              Bundle.main.object(forInfoDictionaryKey: "NSExtension") == nil,
              let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String, !version.isEmpty,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String, !build.isEmpty,
              let delivered = archive.archive.current else { return }
        let visible = UserDefaults.standard.volatileDomain(forName: PhoneSync.firstScreenDomain)
        let sameLaunch = visible["appVersion"] as? String == version && visible["appBuild"] as? String == build
            && (visible["pid"] as? NSNumber)?.int32Value == ProcessInfo.processInfo.processIdentifier
        let readAt = Date().timeIntervalSince1970
        let firstScreenAt = (visible["firstScreenAt"] as? Double).flatMap { time in
            sameLaunch && time.isFinite && time > 0 && time <= readAt ? time : nil
        }
        let value = DeliveryReceipt(source: "CloudDocuments", snapshotUpdated: delivered.updated, lifetime: delivered.lifetime,
                                    archiveSHA256: archive.hash, readAt: readAt, appVersion: version, appBuild: build,
                                    firstScreenAt: firstScreenAt, firstScreenVisible: firstScreenAt == nil ? nil : true)
        Task {
            do {
                try await PhoneBoundedIO.run(on: receiptQueue, timeout: 6) { context in
                    let destination = folder.appendingPathComponent("AgentUsage.receipt.json")
                    let coordinator = NSFileCoordinator()
                    try context.hold(coordinator)
                    defer { try? context.hold(nil) }
                    var coordinationError: NSError?
                    var result: Result<Void, Error>?
                    coordinator.coordinate(writingItemAt: destination, options: .forMerging, error: &coordinationError) { url in
                        result = Result {
                            if let bytes = try? Data(contentsOf: url),
                               let old = try? JSONDecoder().decode(DeliveryReceipt.self, from: bytes),
                               !value.shouldReplace(old) { return }
                            try context.check()
                            try JSONEncoder().encode(value).write(to: url, options: .atomic)
                        }
                    }
                    if let coordinationError { throw coordinationError }
                    guard let result else { throw PhoneSyncError.access }
                    try result.get()
                }
                #if DEBUG
                print("[AgentUsage] receipt source=CloudDocuments updated=\(Int(value.snapshotUpdated)) total=\(value.lifetime) sha256=\(value.archiveSHA256)")
                #endif
            } catch {
                #if DEBUG
                print("[AgentUsage] receipt unavailable: \(error.localizedDescription)")
                #endif
            }
        }
        #endif
    }
    #endif

    private static func receive(context: PhoneIOContext) throws -> (CloudFile, Origin) {
        #if os(iOS) && PHONE_ICLOUD_CONTAINER
        do {
            let folder = try containerDocuments()
            return (try download(from: folder, context: context), .container(folder))
        } catch {
            try context.check()
            guard hasSelectedFolder else { throw error }
            #if DEBUG
            print("[AgentUsage] CloudDocuments pending; trying previously selected folder: \(error.localizedDescription)")
            #endif
        }
        #endif
        return try withCloudFolder(context: context) { folder, bookmark in
            (try download(from: folder, context: context), .folder(bookmark))
        }
    }

    static func refresh() async throws -> PhoneSnapshot {
        try await PhoneBoundedIO.run(on: cloudQueue, timeout: 12) { context in
            guard let root = localRoot else { throw PhoneSyncError.noGroup }
            let (received, origin) = try receive(context: context)
            let file = root.appendingPathComponent(filename)
            let next = try withLocalLock(on: file, context: context) {
                if case let .folder(selection) = origin {
                    let active = try bookmarkFile()
                    guard (try? Data(contentsOf: active)) == selection else { throw CancellationError() }
                }
                let candidates = received.archive.versions + (bundledSeed?.versions ?? [])
                let next = try mergeContents(candidates, into: file, interval: 0, repairLocalCache: true, context: context)
                try context.check()
                memory.remember(next)
                return next
            }
            #if DEBUG
            if let seen = received.archive.current {
                print("[AgentUsage] received source=\(origin.label) remoteUpdated=\(Int(seen.updated)) remoteTotal=\(seen.lifetime) displayedUpdated=\(Int(next.updated)) displayedTotal=\(next.lifetime) sha256=\(received.hash)")
            }
            #endif
            #if os(iOS) && PHONE_ICLOUD_CONTAINER
            if case let .container(folder) = origin { acknowledge(received, from: folder) }
            #endif
            return next
        }
    }
}

#if os(macOS)
extension PhoneSnapshot {
    init(source: Snapshot, style: QuotaStyle, tiers: [Int: AccountTier] = AccountTiers.read(),
         order: QuotaOrder = QuotaOrder.read()) {
        let date = Date(timeIntervalSince1970: source.updated)
        let recent = (-27...0).map { Calendar8.key(Calendar8.day(date, $0)) }
        let dates = Set(recent).union(source.recordedDays).sorted().compactMap { Calendar8.iso.date(from:$0) }
        let totals = dates.map(source.total)
        var days = [PhoneDay]()
        for (day, total) in zip(dates, totals) {
            var sources = [PhoneSource]()
            for platform in source.sources(on: day) {
                let breakdown: [ModelAmount] = source.breakdown(platform, on: day)
                let models: [PhoneModel] = breakdown.map { model in
                    PhoneModel(name: model.id, tokens: model.value)
                }
                sources.append(PhoneSource(provider: platform.rawValue, name: platform.name,
                                           tokens: source.amount(platform, on: day), models: models,
                                           parts:source.tokenParts?[Calendar8.key(day)]?[platform.rawValue]))
            }
            let missing = total - sources.reduce(0) { $0 + $1.tokens }
            if missing > 0 {
                sources.append(PhoneSource(provider: "unknown", name: "其他来源", tokens: missing, models: []))
            }
            sources.sort { a, b in a.tokens == b.tokens ? a.provider < b.provider : a.tokens > b.tokens }
            let level = UsageRarity.forTokens(total).legacyLevel
            days.append(PhoneDay(day: Calendar8.key(day), level: level, sources: sources))
        }
        func export(_ live: Balance) -> PhoneQuota {
            let accounts = (live.accounts ?? []).map {
                PhoneAccount(slot: $0.slot, value: $0.value, observed: $0.observed, reset: $0.reset,
                             tier: live.provider == "codex" ? (tiers[$0.slot] ?? .standard).rawValue : nil)
            }
            // Raw import keys and collector notes may contain local account identifiers.
            let key = SHA256.hash(data: Data(live.id.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
            return PhoneQuota(id: live.provider + "-" + key, provider: live.provider, title: live.displayTitle,
                             value: live.value, unit: live.unit, limit: live.limit, observed: live.observed,
                             reset: live.reset, accounts: accounts, primaryWindow:live.primaryWindow,
                             tracks:source.quotaTracks?[live.id])
        }
        let active = (source.balances ?? []).compactMap { $0.current(at:date) }
        let quotas = order.arranged(source.balancesByUsage(active)).map(export)
        let gaps = Set((source.codexUnmeteredActivity ?? [:]).keys).union((source.workActivityWithoutTokens ?? [:]).keys)
        self.init(updated: source.updated, lifetime: source.lifetime, quotaStyle: style.rawValue, quotas: quotas,
                  days: days, leaderboardRank: source.leaderboardRank, leaderboardDay: source.leaderboardDay,
                  sessionRanks:source.sessionRanks,historicalQuotas:(source.expiredBalances ?? []).map(export),
                  fullHistory:source.remaining == 0,unmeteredDays:gaps.isEmpty ? nil : gaps.sorted())
    }
}

struct PhonePublication {
    var native: Date?
    var folder: Date?
    var issues = [String]()
    var mostRecent: Date? { [native, folder].compactMap { $0 }.max() }
}

extension PhoneSync {
    // The signed iPhone app registers the container. Its Mac mount belongs to iCloud.
    static func nativeDocuments(in mobileDocuments: URL) throws -> URL? {
        let container = mobileDocuments.appendingPathComponent(cloudContainerIdentifier.replacingOccurrences(of: ".", with: "~"), isDirectory: true)
        var directory: ObjCBool = false
        guard fm.fileExists(atPath: container.path, isDirectory: &directory), directory.boolValue else { return nil }
        let documents = container.appendingPathComponent("Documents", isDirectory: true)
        if !fm.fileExists(atPath: documents.path, isDirectory: &directory) {
            do { try fm.createDirectory(at: documents, withIntermediateDirectories: false) }
            catch CocoaError.fileWriteFileExists {
                guard fm.fileExists(atPath: documents.path, isDirectory: &directory), directory.boolValue else {
                    throw PhoneSyncError.access
                }
            }
        } else if !directory.boolValue { throw PhoneSyncError.access }
        return documents
    }

    static func mergePublishedArchive(_ incoming: [PhoneSnapshot], into file: URL, interval: TimeInterval) throws -> PhoneArchive {
        _ = try mergeContents(incoming, into: file, interval: interval)
        return try PhoneArchive.decode(Data(contentsOf: file, options: .mappedIfSafe))
    }

    private static func publishArchive(_ incoming: [PhoneSnapshot], to folder: URL, interval: TimeInterval) throws -> PhoneArchive {
        let file = folder.appendingPathComponent(filename)
        try ensureHydrated(file)
        var error: NSError?
        var result: Result<PhoneArchive, Error>?
        NSFileCoordinator().coordinate(writingItemAt: file, options: .forMerging, error: &error) { url in
            result = Result { try mergePublishedArchive(incoming, into: url, interval: interval) }
        }
        if let error { throw error }
        guard let result else { throw PhoneSyncError.access }
        return try result.get()
    }

    static func publishChannels(_ snapshot: Snapshot, style: QuotaStyle, force: Bool = false) -> PhonePublication {
        let incoming = PhoneSnapshot(source: snapshot, style: style)
        let interval: TimeInterval = force ? 0 : 3600
        var delivery = PhonePublication()
        var legacyArchive: PhoneArchive?
        do {
            let archive = try withCloudFolder { folder, _ in
                try publishArchive([incoming], to: folder, interval: interval)
            }
            legacyArchive = archive
            delivery.folder = archive.current.map { Date(timeIntervalSince1970: $0.updated) }
        } catch { delivery.issues.append("普通云盘：" + error.localizedDescription) }

        do {
            let mobileDocuments = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents")
            guard let folder = try nativeDocuments(in: mobileDocuments) else {
                delivery.issues.append("等待 macOS 挂载专属 iCloud 容器")
                return delivery
            }
            // The Mac's newest reading can be fresher than the hourly Drive copy.
            // Each route has its own clock; an older fallback must never rewind the native route.
            let candidates = (legacyArchive?.versions ?? []) + [incoming]
            let archive = try publishArchive(candidates, to: folder, interval: interval)
            delivery.native = archive.current.map { Date(timeIntervalSince1970: $0.updated) }
        } catch { delivery.issues.append("专属 iCloud：" + error.localizedDescription) }
        return delivery
    }

    @discardableResult static func publish(_ snapshot: Snapshot, style: QuotaStyle, force: Bool = false) throws -> Date {
        let delivery = publishChannels(snapshot, style: style, force: force)
        guard let date = delivery.mostRecent else { throw PhoneSyncError.access }
        return date
    }
}
#endif
