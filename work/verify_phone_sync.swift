import Foundation

@main enum VerifyPhoneSync {
    static func sample(_ stamp: Int) -> PhoneSnapshot {
        PhoneSnapshot(updated: Double(stamp), lifetime: Int64(stamp), quotaStyle: "sectors", quotas: [],
                      days: [], leaderboardRank: nil, leaderboardDay: nil)
    }

    static func testDeadlines() async throws {
        let queue = PhoneBoundedIO.queue("test.deadline", workers: 1)
        let release = DispatchSemaphore(value: 0)
        let start = ProcessInfo.processInfo.systemUptime
        do {
            _ = try await PhoneBoundedIO.run(on: queue, timeout: 0.12) { _ in
                release.wait() // an uncooperative file provider
                return 1
            }
            preconditionFailure("A blocked provider should time out")
        } catch PhoneSyncError.timedOut {}
        precondition(ProcessInfo.processInfo.systemUptime - start < 2)
        release.signal()

        let waiting = DispatchSemaphore(value: 0), stopped = DispatchSemaphore(value: 0)
        let task = Task {
            try await PhoneBoundedIO.run(on: queue, timeout: 30) { context in
                waiting.signal()
                defer { stopped.signal() }
                try context.pause(25)
            }
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { waiting.wait(); continuation.resume() }
        }
        task.cancel()
        do { try await task.value; preconditionFailure("Cancellation must reach the waiter") }
        catch is CancellationError {}
        precondition(stopped.wait(timeout: .now()+1) == .success)

        // A request cancelled before its Operation starts must never enter its accessor.
        queue.isSuspended = true
        let never = Task<Void, Error> {
            try await PhoneBoundedIO.run(on: queue, timeout: 30) { _ -> Void in
                preconditionFailure("Cancelled queued request ran")
            }
        }
        never.cancel()
        do { try await never.value; preconditionFailure("Caller should see cancellation") }
        catch is CancellationError {}
        queue.isSuspended = false
        let result = try await PhoneBoundedIO.run(on: queue, timeout: 2) { _ in 7 }
        precondition(result == 7)
    }

    static func testReceipts() throws {
        typealias Receipt = PhoneSync.DeliveryReceipt
        let legacy = try JSONDecoder().decode(Receipt.self, from: Data(#"{"source":"CloudDocuments","snapshotUpdated":10,"lifetime":20,"archiveSHA256":"A","readAt":18}"#.utf8))
        func receipt(_ version: String = "1.5", _ build: String = "6", _ hash: String = "A",
                     _ updated: Double = 10, screen: Double? = nil) -> Receipt {
            Receipt(source: "CloudDocuments", snapshotUpdated: updated, lifetime: 20, archiveSHA256: hash,
                    readAt: 19, appVersion: version, appBuild: build, firstScreenAt: screen,
                    firstScreenVisible: screen == nil ? nil : true)
        }
        let upgraded = receipt(), visible = receipt(screen: 16)
        precondition(upgraded.shouldReplace(legacy) && !legacy.shouldReplace(upgraded))
        precondition(visible.shouldReplace(upgraded) && !upgraded.shouldReplace(visible))
        precondition(!visible.shouldReplace(visible))
        precondition(receipt("1.10", "1").shouldReplace(visible))
        precondition(receipt("1.5", "10").shouldReplace(visible))
        precondition(!receipt("1.4", "99", "B", 11).shouldReplace(visible))
        precondition(receipt("1.5", "6", "B", 11).shouldReplace(visible))
        precondition(!receipt("1.5", "6", "B", 9).shouldReplace(visible))
        let reread = try JSONDecoder().decode(Receipt.self, from: JSONEncoder().encode(visible))
        precondition(reread.appVersion == "1.5" && reread.appBuild == "6" && reread.firstScreenVisible == true && reread.firstScreenAt == 16)
    }

    static func main() async throws {
        try testReceipts()
        try await testDeadlines()
        let legacyAccount = Data(#"{"slot":2,"value":90,"observed":1,"reset":1100}"#.utf8)
        let decoded = try JSONDecoder().decode(PhoneAccount.self, from: legacyAccount)
        precondition(decoded.goldCount == 0 && decoded.value == 90)
        for (tag, expected) in [("standard", 0), ("gold", 1), ("doubleGold", 2), ("futureTier", 0)] {
            var account = decoded
            account.tier = tag
            let data = try JSONEncoder().encode(account)
            let roundTrip = try JSONDecoder().decode(PhoneAccount.self, from: data)
            precondition(roundTrip.goldCount == expected && roundTrip.value == 90)
        }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let unmounted = try PhoneSync.nativeDocuments(in: folder)
        precondition(unmounted == nil)
        let mount = folder.appendingPathComponent(PhoneSync.cloudContainerIdentifier.replacingOccurrences(of: ".", with: "~"))
        precondition(!fm.fileExists(atPath: mount.path))
        try fm.createDirectory(at: mount, withIntermediateDirectories: false)
        let native = try PhoneSync.nativeDocuments(in: folder)!
        let same = try PhoneSync.nativeDocuments(in: folder)
        precondition(native == same)
        let nativeFile = native.appendingPathComponent(PhoneSync.filename)
        let oldDrive = [sample(1010), sample(1000)]
        var mirrored = try PhoneSync.mergePublishedArchive(oldDrive + [sample(1040)], into: nativeFile, interval: 3600)
        precondition(mirrored.versions.map(\.updated) == [1040, 1010])
        mirrored = try PhoneSync.mergePublishedArchive(oldDrive + [sample(1100)], into: nativeFile, interval: 3600)
        precondition(mirrored.versions.map(\.updated) == [1040, 1010])
        mirrored = try PhoneSync.mergePublishedArchive([sample(1100)], into: nativeFile, interval: 0)
        precondition(mirrored.versions.map(\.updated) == [1100, 1040])
        mirrored = try PhoneSync.mergePublishedArchive([sample(1010), sample(1000)], into: nativeFile, interval: 0)
        precondition(mirrored.versions.map(\.updated) == [1100, 1040])
        mirrored = try PhoneSync.mergePublishedArchive(oldDrive + [sample(4700)], into: nativeFile, interval: 3600)
        precondition(mirrored.versions.map(\.updated) == [4700, 1100])
        let file = folder.appendingPathComponent("test.snapshots")
        func check(_ stamps: [Int]) throws {
            let archive = try PhoneArchive.decode(Data(contentsOf: file))
            precondition(archive.versions.map(\.updated) == stamps.map(Double.init))
            precondition(archive.versions.map(\.lifetime) == stamps.map(Int64.init))
        }

        let now = 10_000
        _ = try PhoneSync.merge([sample(now)], into: file)
        _ = try PhoneSync.merge([sample(now + 3599)], into: file, interval: 3600)
        try check([now])
        _ = try PhoneSync.merge([sample(now + 3600)], into: file, interval: 3600)
        try check([now + 3600, now])
        _ = try PhoneSync.merge([sample(now + 3601)], into: file)
        _ = try PhoneSync.merge([sample(now + 3601), sample(now)], into: file)
        try check([now + 3601, now + 3600])
        let records = try Data(contentsOf: file).split(separator: 10).map(Data.init(_:))
        var broken = Data("corrupt\n".utf8)
        broken.append(records[1])
        try broken.write(to: file, options: .atomic)
        try check([now + 3600])
        _ = try PhoneSync.merge([sample(now + 3602)], into: file)
        try check([now + 3602, now + 3600])
        try Data("corrupt".utf8).write(to: file, options: .atomic)
        do {
            _ = try PhoneSync.merge([sample(now + 4_000)], into: file)
            preconditionFailure("Damaged cloud archive must be preserved")
        } catch PhoneSyncError.invalidArchive {}
        _ = try PhoneSync.merge([sample(now + 4_000)], into: file, repairLocalCache: true)
        try check([now + 4_000])

        // Exercise the same independently opened directory locks used by the app and its extension.
        DispatchQueue.concurrentPerform(iterations: 8) { index in
            _ = try! PhoneSync.merge([sample(now + 5_000 + index)], into: file)
        }
        try check([now + 5_007, now + 5_006])
        let date = Date(timeIntervalSince1970: 1_000)
        let quota = PhoneQuota(id: "test", provider: "codex", title: "Codex", value: 110, unit: "%",
                              limit: 200, observed: 1, reset: 1_010,
                              accounts: [.init(slot: 1, value: 20, observed: 1, reset: 999),
                                         .init(slot: 3, value: 90, observed: 1, reset: 1_010)])
        let snapshot = PhoneSnapshot(updated: 990, lifetime: 0, quotaStyle: "sectors", quotas: [quota],
                                     days: [], leaderboardRank: nil, leaderboardDay: nil)
        precondition(snapshot.liveQuotas(at: date).first?.value == 90)
        precondition(snapshot.liveQuotas(at: date).first?.accounts.map(\.slot) == [3])
        precondition(snapshot.liveQuotas(at: Date(timeIntervalSince1970: 1_010)).isEmpty)
        let day = Calendar8.key(date)
        let macAccount = QuotaAccount(slot: 2, value: 90, observed: 1, reset: 1_100, note: "private-credit-note")
        let balance = Balance(id: "private-quota-id", provider: "codex", title: "Codex", value: 90,
                              unit: "%", observed: 1, limit: 100, reset: 1_100, note: "private-provider-note", accounts: [macAccount])
        let source = Snapshot(updated: 1_000, reportAt: nil, remaining: 0, issues: ["private-path"],
                              codexAvailable: true, antiLive: true, antiAvailable: true,
                              leaderboardRank: 7, leaderboardDay: day, balances: [balance],
                              extraDays: ["deepseek": [day: ["deepseek-reasoner": 9]]],
                              models: [day: [["gpt-6.2": 6], ["gemini-4": 4]]], days: [day: [8, 4]])
        let projection = PhoneSnapshot(source: source, style: .bars, tiers: [1: .gold, 2: .doubleGold])
        let legacy = PhoneDay(day: day, level: 1, sources: [
            PhoneSource(provider: "codex", name: "Codex", tokens: 750_000, models: []),
            PhoneSource(provider: "anti", name: "Anti-Gravity", tokens: 250_000, models: [])
        ])
        precondition(legacy.rarity == .poor)
        precondition(UsageRarity.none.legacyLevel == 0 && UsageRarity.below.legacyLevel == 1)
        precondition(projection.days.last?.level == projection.days.last?.rarity.legacyLevel)
        let projectedAccount = projection.quotas.first?.accounts.first
        precondition(projectedAccount?.goldCount == 2 && projectedAccount?.slot == 2 && projectedAccount?.value == 90)
        precondition(projection.lifetime == 21 && projection.days.count == 28)
        precondition(projection.days.last?.sources.map(\.provider) == ["deepseek", "codex", "anti"])
        precondition(projection.days.last?.sources[1].models.reduce(0) { $0 + $1.tokens } == 8)
        precondition(projection.days.last?.sources[1].models.map(\.name).contains("未标注") == true)
        precondition(projection.leaderboardRank == 7 && projection.quotaStyle == "bars")
        func meter(_ provider: String) -> Balance {
            Balance(id:provider + "/quota", provider:provider, title:provider.capitalized, value:50,
                    unit:"%", observed:995, limit:100, reset:1_400, note:"", accounts:nil)
        }
        let independent = Snapshot(updated:1_000, reportAt:nil, remaining:0, issues:[],
                                   codexAvailable:false, antiLive:false, antiAvailable:false,
                                   leaderboardRank:nil, leaderboardDay:nil, balances:[meter("gemini"),meter("claude")],
                                   extraDays:["claude":[day:["claude-sonnet-4-20250514":80]],
                                              "gemini":[day:["gemini-2.5-flash":25]]], models:nil, days:[:])
        let fresh = PhoneSnapshot(source:independent, style:.bars, tiers:[:], order:QuotaOrder())
        precondition(fresh.fullHistory == true && fresh.lifetime == 105)
        precondition(fresh.days.last?.sources.map(\.name) == ["Claude","Gemini"])
        precondition(fresh.mix(scope:"all",provider:"claude").total == 80)
        precondition(fresh.liveQuotas(at:date).map(\.provider) == ["claude","gemini"])
        #if POSTER_PHONE_FIXTURES
        let macReport = PosterReport(snapshot:independent)
        let phoneReport = PosterReport(snapshot:fresh)
        precondition(macReport.overview == phoneReport.overview && macReport.sources == phoneReport.sources)
        precondition(phoneReport.overview.volumeLeader?.model == "Claude Sonnet 4 20250514")
        #endif
        let reordered = PhoneSnapshot(source:independent, style:.bars, tiers:[:], order:QuotaOrder(ids:["gemini/quota","claude/quota"]))
        precondition(reordered.liveQuotas(at:date).map(\.provider) == ["gemini","claude"])
        let sessions = [UsageSession(id:"same-id",origin:"import",provider:"gemini",title:nil,tokens:25),
                        UsageSession(id:"same-id",origin:"import",provider:"claude",title:nil,tokens:80)]
        precondition(sessions.map(\.source) == ["Gemini","Claude"] && Set(sessions.map(\.identity)).count == 2)
        precondition(UsageSession(id:"native-id",origin:"cli",provider:"anti",title:nil,tokens:25).source == "Anti-Gravity CLI")
        let payload = try String(decoding: JSONEncoder().encode(projection), as: UTF8.self)
        precondition(!payload.contains("private-"))
        print("Verified bounded deadlines, cancellations, retention, duplicate/stale deliveries, hourly & manual publication, corruption recovery, concurrent writes, account expiry, projection totals and privacy.")
    }
}
