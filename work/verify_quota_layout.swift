import Foundation

@main enum VerifyQuotaLayout {
    static func account(_ slot: Int, _ value: Double, until reset: Double = 200) -> QuotaAccount {
        QuotaAccount(slot: slot, value: value, observed: 10, reset: reset, note: "test")
    }

    static func check(_ actual: Double, _ expected: Double) {
        precondition(abs(actual - expected) < 1e-8, "Expected \(expected), got \(actual)")
    }

    static func main() {
        let empty = AccountArcLayout([])
        precondition(empty.sectors == 0)
        let single = AccountArcLayout([account(3, 90)])
        precondition(single.sectors == 1)
        for remaining in [0.0, 34, 90, 100] {
            let arc = single.angles(0, remaining)
            check(arc.start, -90)
            check(arc.end - arc.start, 360 * remaining / 100)
        }
        for count in 2...5 {
            let layout = AccountArcLayout((1...count).map { account($0 * 2, 100) })
            precondition(layout.sectors == count)
            for i in 0..<count {
                let full = layout.angles(i, 100)
                let half = layout.angles(i, 50)
                check((full.start + full.end) / 2, -90 + (Double(i) + 0.5) * 360 / Double(count))
                check(half.end - half.start, (full.end - full.start) / 2)
            }
        }
        let accounts = [account(7, 90), account(3, 50, until: 50), account(1, 0, until: 100)]
        let original = Balance(id: "q", provider: "codex", title: "Codex", value: 140, unit: "%",
                               observed: 10, limit: 300, reset: 200, note: "", accounts: accounts)
        for (time, slots, total) in [(10.0, [1, 3, 7], 140.0), (50, [1, 7], 90), (100, [7], 90)] {
            let current = original.current(at: Date(timeIntervalSince1970: time))!
            precondition(current.accounts!.map { $0.slot } == slots)
            precondition(AccountArcLayout(current.accounts!).sectors == slots.count)
            check(current.value, total)
            check(current.limit!, Double(slots.count) * 100)
        }
        precondition(original.current(at: Date(timeIntervalSince1970: 200)) == nil)
        print("Verified full single-account circle, proportional fills, 2–5 accounts, empty quota, zero balance and expiry.")
    }
}
