import Foundation

@main enum VerifyWidgetDelivery {
    static func main() throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }
        let summary = directory.appendingPathComponent("summary.json")
        func publish(_ json: String) throws { try Data(json.utf8).write(to: summary, options: .atomic) }
        var count = 0
        func tick(_ seconds: Double, force: Bool = false) {
            WidgetDelivery.requestIfChanged(in: directory, now: Date(timeIntervalSince1970: seconds), force: force) { count += 1 }
        }
        tick(0)
        try publish(#"{"updated":1,"days":{"a":[12,0]},"balances":[25]}"#)
        tick(100)
        try publish(#"{"balances":[25],"days":{"a":[12,0]},"updated":2}"#)
        tick(200)
        precondition(count == 1, "Only the sample time or JSON key order changed")
        try publish(#"{"updated":3,"days":{"a":[14,0]},"balances":[25]}"#)
        tick(210)
        try publish(#"{"updated":4,"days":{"a":[14,0]},"balances":[24]}"#)
        tick(220)
        precondition(count == 2, "Coalesce a burst without losing the pending quota change")
        tick(271)
        precondition(count == 3)
        tick(272, force: true)
        precondition(count == 4)
        try publish(#"{"updated":5,"days":{}}"#)
        let requests = directory.appendingPathComponent("requests")
        try fm.createDirectory(at: requests, withIntermediateDirectories: true)
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            WidgetDelivery.requestIfChanged(in: directory, now: Date(timeIntervalSince1970: 400)) {
                try! Data().write(to: requests.appendingPathComponent(UUID().uuidString))
            }
        }
        let concurrentRequests = try fm.contentsOfDirectory(atPath: requests.path)
        precondition(concurrentRequests.count == 1, "Concurrent agents should request one reload")
        try publish("{}")
        tick(500)
        precondition(count == 4)
        print("Passed changed tokens, changed quotas, idle, retry, forced refresh, malformed data and concurrent delivery.")
    }
}
