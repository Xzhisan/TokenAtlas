import CryptoKit
import Darwin
import Foundation

/// Coalesce requests from the Mac app and its two background jobs.
enum WidgetDelivery {
    private struct Receipt: Codable {
        let digest: String
        let requestedAt: TimeInterval
    }

    static func requestIfChanged(in directory: URL, now: Date = Date(), force: Bool = false, notify: () -> Void) {
        let file = directory.appendingPathComponent("widget-reload.json")
        let fd = open(file.path, O_RDWR | O_CREAT | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { return }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        guard flock(fd, LOCK_EX) == 0 else { return }
        defer { flock(fd, LOCK_UN) }

        let summary = directory.appendingPathComponent("summary.json")
        guard let data = try? Data(contentsOf: summary),
              var content = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              content.removeValue(forKey: "updated") is NSNumber, content["days"] != nil,
              let canonical = try? JSONSerialization.data(withJSONObject: content, options: .sortedKeys) else { return }
        let digest = Data(SHA256.hash(data: canonical)).base64EncodedString()
        let time = now.timeIntervalSince1970
        if !force, let bytes = try? handle.readToEnd(), let last = try? JSONDecoder().decode(Receipt.self, from: bytes) {
            let elapsed = time - last.requestedAt
            if last.digest == digest || (0..<55).contains(elapsed) { return }
        }
        notify()
        let receipt = Receipt(digest: digest, requestedAt: time)
        if let bytes = try? JSONEncoder().encode(receipt) {
            try? handle.seek(toOffset: 0)
            try? handle.write(contentsOf: bytes)
            try? handle.truncate(atOffset: UInt64(bytes.count))
        }
    }
}
