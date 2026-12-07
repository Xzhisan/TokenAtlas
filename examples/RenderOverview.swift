import Foundation

// A reproducible example with fictional usage for 175 days.
@main
enum RenderOverview {
    static func main() {
        let arguments = CommandLine.arguments
        guard arguments.count == 2,
              URL(fileURLWithPath: arguments[1]).pathExtension.lowercased() == "png" else {
            fail("Usage: render-overview /path/to/overview.png", code: 64)
        }
        let output = URL(fileURLWithPath: arguments[1])
        let report = exampleReport()
        guard let png = SharePosterRenderer.png(report: report, kind: .overview) else {
            fail("Could not render the overview.")
        }
        do {
            try png.write(to: output, options: .atomic)
            print("Saved \(output.path) (1080 × 4800)")
        } catch {
            fail("Could not write \(output.path): \(error.localizedDescription)")
        }
    }

    private static func exampleReport() -> PosterReport {
        let endDate = ISO8601DateFormatter().date(from: "2026-10-24T09:00:00Z")!
        let dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        dayFormatter.dateFormat = "yyyy-MM-dd"

        let dayCount = 175
        let volumes: [Int64] = [
            700, 12_000, 180_000, 1_000_000, 3_000_000, 12_000_000,
            50_000_000, 120_000_000, 540_000_000
        ]
        var seed: UInt64 = 0x243f6a8885a308d3
        func draw(below limit: Int64) -> Int64 {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int64((seed >> 24) % UInt64(limit))
        }

        var records: [String: [PosterSourceInput]] = [:]
        var lifetime: Int64 = 0
        for dayIndex in 0..<dayCount {
            let daysBeforeEnd = dayCount - 1 - dayIndex
            let date = endDate.addingTimeInterval(-Double(daysBeforeEnd) * 86_400)
            let isQuiet = daysBeforeEnd > 0 && draw(below: 9) == 0
            let growthStage = dayIndex > 120 ? 2 : (dayIndex > 35 ? 1 : 0)
            let volumeIndex = Int(draw(below: Int64(volumes.count - 2))) + growthStage
            let base = volumes[volumeIndex]
            let codex = isQuiet ? 0 : base + draw(below: 2 * base)
            let antiGravity = isQuiet ? 0 : codex / (2 + draw(below: 5)) + draw(below: max(1, codex / 9))
            let deepSeek = antiGravity / 5
            let codexModel = dayIndex.isMultiple(of: 3) ? "GPT-6.2 Astra" : "GPT-6.2 Sol"

            records[dayFormatter.string(from: date)] = [
                source("codex", model: codexModel, tokens: codex),
                source("anti", model: "Gemini 4 Neon", tokens: antiGravity),
                source("deepseek", model: "DeepSeek V4", tokens: deepSeek)
            ]
            lifetime += codex + antiGravity + deepSeek
        }
        return PosterReport(updated: endDate.timeIntervalSince1970, lifetime: lifetime,
                            records: records, fullHistory: true, unmeteredDays: [])
    }

    private static func source(_ provider: String, model: String, tokens: Int64) -> PosterSourceInput {
        let input = tokens / 8
        let output = tokens / 7
        let cached = tokens - input - output
        return PosterSourceInput(provider: provider, total: tokens,
                                 models: [PosterItem(label: model, tokens: tokens)],
                                 parts: [input, cached, output])
    }

    private static func fail(_ message: String, code: Int32 = 1) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(code)
    }
}
