import Foundation

@main enum VerifyAccountTiers {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        precondition(AccountTiers.read(from: directory).isEmpty)
        precondition(AccountTier.allCases.map(\.goldCount) == [0, 1, 2])
        DispatchQueue.concurrentPerform(iterations: 24) { index in
            let tier: AccountTier = index.isMultiple(of: 2) ? .gold : .doubleGold
            try! AccountTiers.set(tier, for: index + 1, in: directory)
        }
        let first = AccountTiers.read(from: directory)
        precondition(first.count == 24 && first[1] == .gold && first[2] == .doubleGold)
        try AccountTiers.set(.standard, for: 1, in: directory)
        try Data("unknown-future-tier".utf8).write(to: directory.appendingPathComponent("3"))
        let restored = AccountTiers.read(from: directory)
        precondition(restored[1] == .standard && restored[2] == .doubleGold && restored[3] == nil)
        do {
            try AccountTiers.set(.gold, for: 0, in: directory)
            preconditionFailure("invalid slot accepted")
        } catch {}
        print("Verified 0/1/2 marks, independent concurrent edits, round-trip, downgrade, and unknown values.")
    }
}
