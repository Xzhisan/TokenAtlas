import Foundation

enum AccountTier: String, Codable, CaseIterable, Identifiable {
    case standard, gold, doubleGold
    var id: Self { self }
    var name: String {
        switch self {
        case .standard: return "普通"
        case .gold: return "$200+ · 单金"
        case .doubleGold: return "$500 及以上 · 双金"
        }
    }
    var goldCount: Int {
        switch self {
        case .standard: return 0
        case .gold: return 1
        case .doubleGold: return 2
        }
    }
}

enum AccountTiers {
    static let changed = Notification.Name(TokenAtlasIdentity.base + ".accountTiersChanged")
    static var directory: URL { Snapshot.base.appendingPathComponent("codex-account-tiers", isDirectory: true) }

    static func read(from directory: URL = directory) -> [Int: AccountTier] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                                   options: .skipsHiddenFiles)) ?? []
        var tiers = [Int: AccountTier]()
        for file in files {
            guard let slot = Int(file.lastPathComponent), slot > 0,
                  let value = try? String(contentsOf: file, encoding: .utf8),
                  let tier = AccountTier(rawValue: value) else { continue }
            tiers[slot] = tier
        }
        return tiers
    }

    static func set(_ tier: AccountTier, for slot: Int, in directory: URL = directory) throws {
        guard slot > 0 else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // The collector keeps each account's slot across log rotation and quota resets.
        // Independent atomic writes let settings windows edit different accounts concurrently.
        try Data(tier.rawValue.utf8).write(to: directory.appendingPathComponent(String(slot)), options: .atomic)
    }
}
