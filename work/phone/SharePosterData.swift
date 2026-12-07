import Foundation

enum PosterKind: String, CaseIterable, Identifiable, Sendable {
    case overview, journey, heatmap, models, sources, daily, dailyModels, peaks, weeks, streak, composition
    static var singles: [Self] { allCases.filter { $0 != .overview } }
    var id: Self { self }
    var title: String {
        switch self {
        case .overview: return "AI 使用长报"
        case .journey: return "累计里程"
        case .heatmap: return "用量年历"
        case .models: return "模型用量排行"
        case .sources: return "来源占比"
        case .daily: return "单日战报"
        case .dailyModels: return "当日模型"
        case .peaks: return "用量高峰"
        case .weeks: return "双周对比"
        case .streak: return "连续使用"
        case .composition: return "Token 构成"
        }
    }
}

struct PosterItem: Identifiable, Equatable, Sendable {
    let label: String
    let tokens: Int64
    var id: String { label }
}

struct PosterDay: Identifiable, Equatable, Sendable {
    let day: String
    let tokens: Int64
    var id: String { day }
}

struct PosterModelRecord: Equatable, Sendable {
    let model: String
    let tokens: Int64
    let days: Int
}

struct PosterModelPeak: Equatable, Sendable {
    let model, day: String
    let tokens: Int64
}

struct PosterStreakRange: Equatable, Sendable {
    let start, end: String
    let days: Int
}

struct PosterMilestone: Equatable, Sendable {
    let day: String
    let tokens: Int64
}

struct PosterOverview: Equatable, Sendable {
    let identifiedModelCount: Int
    let volumeLeader, frequencyLeader: PosterModelRecord?
    let modelRanking: [PosterModelRecord]
    let modelPeak: PosterModelPeak?
    let longestRun: PosterStreakRange?
    let activeRate, topFiveDayShare: Double?
    let meanActiveTokens, medianActiveTokens: Int64?
    let milestones: [PosterMilestone]
    var latestMilestone: PosterMilestone? { milestones.last }

    fileprivate init(dates: [PosterDay], peaks: [PosterDay], covered: Int64,
                     knownModels: [String:[String:Int64]], longestRun: PosterStreakRange?, complete: Bool) {
        self.longestRun = longestRun
        var amount = [String:Int64](), usageDates = [String:Int]()
        var maxModelDay: PosterModelPeak?
        var running: Int64 = 0
        var milestones = [PosterMilestone]()
        var thresholds = [Int64]()
        if complete && covered > 0 {
            var power: Int64 = 1
            while power <= covered / 10 {
                power *= 10
                if power >= 1_000_000 { thresholds.append(power) }
            }
            let latest = covered / power * power
            if thresholds.last != latest { thresholds.append(latest) }
        }
        var nextThreshold = thresholds.startIndex
        for date in dates {
            for (model, count) in knownModels[date.day] ?? [:] {
                amount[model, default:0] += count
                usageDates[model, default:0] += 1
                // Dates are chronological. Prefer the earliest date, then the name on ties.
                if let best = maxModelDay,
                   count < best.tokens || (count == best.tokens && (date.day != best.day || model >= best.model)) {
                    continue
                }
                maxModelDay = PosterModelPeak(model:model, day:date.day, tokens:count)
            }
            if complete {
                running += date.tokens
                while nextThreshold < thresholds.count && running >= thresholds[nextThreshold] {
                    milestones.append(PosterMilestone(day:date.day, tokens:thresholds[nextThreshold]))
                    nextThreshold += 1
                }
            }
        }
        self.milestones = milestones
        modelPeak = maxModelDay
        identifiedModelCount = amount.count
        let leaders = amount.map { PosterModelRecord(model:$0.key, tokens:$0.value, days:usageDates[$0.key] ?? 0) }
        modelRanking = leaders.sorted {
            $0.tokens == $1.tokens ? $0.model < $1.model : $0.tokens > $1.tokens
        }
        volumeLeader = modelRanking.first
        frequencyLeader = leaders.sorted {
            if $0.days != $1.days { return $0.days > $1.days }
            if $0.tokens != $1.tokens { return $0.tokens > $1.tokens }
            return $0.model < $1.model
        }.first
        activeRate = dates.isEmpty ? nil : Double(peaks.count) / Double(dates.count)
        topFiveDayShare = covered > 0 ? Double(peaks.prefix(5).reduce(0) { $0 + $1.tokens }) / Double(covered) : nil
        if !peaks.isEmpty {
            let count = Int64(peaks.count)
            meanActiveTokens = covered / count + (covered % count * 2 >= count ? 1 : 0)
            let low = peaks[peaks.count / 2].tokens, high = peaks[(peaks.count - 1) / 2].tokens
            medianActiveTokens = low + (high - low)/2 + (high - low)%2
        } else {
            meanActiveTokens = nil
            medianActiveTokens = nil
        }
    }
}

struct PosterSourceInput {
    let provider: String
    let total: Int64
    let models: [PosterItem]
    let parts: [Int64]?
}

private enum PosterCalendar {
    static let clock: Calendar = {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return result
    }()

    static func key(_ date: Date) -> String {
        let c = clock.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    static func date(_ key: String) -> Date? {
        let fields = key.split(separator: "-")
        guard key.utf8.count == 10, fields.count == 3, let y = Int(fields[0]),
              let m = Int(fields[1]), let d = Int(fields[2]),
              let date = clock.date(from: DateComponents(year: y, month: m, day: d)),
              self.key(date) == key else { return nil }
        return date
    }

    static func shifted(_ date: Date, _ days: Int) -> Date {
        date.addingTimeInterval(Double(days) * 86400)
    }
}

/// Counts exported by the poster. Session titles, account identifiers, paths, quotas
/// and raw event payloads never enter this value.
struct PosterReport: Sendable {
    let asOfDay, selectedDay: String
    let firstDay: String?
    let historyComplete, selectedAvailable, weekComparisonAvailable: Bool
    let hasUnmeteredActivity, selectedHasUnmeteredActivity: Bool
    let lifetime, coveredTotal, selectedTotal, recentWeekTotal, previousWeekTotal: Int64
    let elapsedDays, activeDays, currentStreak, longestStreak: Int
    let days, peaks, recentWeek, previousWeek: [PosterDay]
    let models, sources, selectedModels, selectedSources, tokenParts: [PosterItem]
    let overview: PosterOverview

    private static let providerNames = ["codex":"Codex", "anti":"Anti-Gravity", "devin":"Devin",
        "cursor":"Cursor", "deepseek":"DeepSeek", "claude":"Claude", "gemini":"Gemini",
        "openai":"OpenAI API", "grok":"Grok", "kimi":"Kimi", "qwen":"Qwen"]
    private static let publicFamilies: Set<String> = [
        "gpt", "gemini", "claude", "codex", "deepseek", "llama", "grok", "qwen", "kimi",
        "cursor", "devin", "o1", "o3", "o4", "sonnet", "opus", "haiku", "astra", "sol",
        "luna", "terra", "neon", "hydrogen", "carbon", "glm", "minimax", "mistral", "gpt4o"
    ]
    private static let publicWords: Set<String> = [
        "astra", "sol", "luna", "terra", "neon", "hydrogen", "carbon", "haiku", "sonnet", "opus", "codex",
        "auto", "review", "thinking", "reasoning", "high", "xhigh", "medium", "low", "fast", "pro",
        "flash", "lite", "mini", "nano", "preview", "exp", "turbo", "max", "tiered", "latest",
        "chat", "coder", "instruct", "plus", "vision", "realtime", "base", "instant", "research", "deep",
        "reasoner", "image", "embedding", "s", "t"
    ]

    private static func publicModel(_ label: String) -> String {
        // Imported adapters may supply a custom deployment or a fine-tuning ID.
        // Share recognized public model names. Aggregate unrecognized aliases.
        guard label.utf8.count <= 80 else { return "未注明模型" }
        let words = label.lowercased().split(whereSeparator: { $0 == " " || $0 == "-" })
        guard let family = words.first, publicFamilies.contains(String(family)) else { return "未注明模型" }
        for (index, word) in words.dropFirst().enumerated() {
            let w = String(word)
            if publicWords.contains(w) { continue }
            // Claude publishes pinned model versions with a terminal release date.
            if family == "claude", index == words.count - 2, w.utf8.count == 8, w.hasPrefix("20"),
               w.utf8.allSatisfy({ (48...57).contains($0) }),
               PosterCalendar.date("\(w.prefix(4))-\(w.dropFirst(4).prefix(2))-\(w.suffix(2))") != nil { continue }
            let pattern = "^[vorkma]?[0-9]{1,4}(?:\\.[0-9]{1,3})*[abkmort]?$"
            guard w.range(of: pattern, options: .regularExpression) != nil else { return "未注明模型" }
        }
        let capitalization = ["gpt":"GPT", "gpt4o":"GPT4o", "glm":"GLM", "xhigh":"XHigh",
                              "deepseek":"DeepSeek", "minimax":"MiniMax"]
        return words.map { capitalization[String($0)] ?? $0.capitalized }.joined(separator: " ")
    }

    private static func ranking(_ values: [String:Int64]) -> [PosterItem] {
        values.filter { $0.value > 0 }.map { PosterItem(label: $0.key, tokens: $0.value) }
            .sorted { $0.tokens == $1.tokens ? $0.label < $1.label : $0.tokens > $1.tokens }
    }

    static func isSpecificModel(_ name: String) -> Bool {
        guard name != "未注明模型" && !providerNames.values.contains(name) else { return false }
        return !name.lowercased().split(separator:" ").contains("auto")
    }

    init(updated: Double, lifetime reported: Int64, records: [String:[PosterSourceInput]],
         fullHistory: Bool, unmeteredDays: Set<String>, selectedDay selection: String? = nil) {
        let end = PosterCalendar.clock.startOfDay(for: Date(timeIntervalSince1970: updated))
        let today = PosterCalendar.key(end)
        self.asOfDay = today
        let selected = selection.flatMap { PosterCalendar.date($0).map(PosterCalendar.key) } ?? today
        self.selectedDay = selected
        let keys = records.keys.filter { $0 <= today && PosterCalendar.date($0) != nil }.sorted()
        var totals = [String:Int64](), allModels = [String:Int64](), allSources = [String:Int64]()
        var dayModels = [String:Int64](), daySources = [String:Int64]()
        var knownModels = [String:[String:Int64]](), displayNames = [String:String]()
        var parts = [Int64](repeating: 0, count: 4)
        for key in keys {
            var sum: Int64 = 0
            for src in records[key] ?? [] where src.total > 0 {
                let provider = Self.providerNames[src.provider] ?? "其他来源"
                sum += src.total
                allSources[provider, default: 0] += src.total
                if key == selected { daySources[provider, default: 0] += src.total }
                var counts = [String:Int64](), remainder = src.total
                for item in src.models where item.tokens > 0 {
                    guard item.tokens <= remainder else { counts = [:]; remainder = src.total; break }
                    let name: String
                    if let existing = displayNames[item.label] { name = existing }
                    else { name = Self.publicModel(item.label); displayNames[item.label] = name }
                    counts[name, default: 0] += item.tokens
                    remainder -= item.tokens
                }
                if remainder > 0 { counts["未注明模型", default: 0] += remainder }
                for (name, amount) in counts {
                    allModels[name, default: 0] += amount
                    if Self.isSpecificModel(name) { knownModels[key, default:[:]][name, default:0] += amount }
                    if key == selected { dayModels[name, default: 0] += amount }
                }
                var unclassified = src.total
                if let split = src.parts, split.count == 3, split.allSatisfy({ part in
                    guard part >= 0 && part <= unclassified else { return false }
                    unclassified -= part
                    return true
                }) {
                    for i in split.indices { parts[i] += split[i] }
                } else { unclassified = src.total }
                parts[3] += unclassified
            }
            totals[key] = sum
        }
        let covered = totals.values.reduce(0, +)
        coveredTotal = covered
        lifetime = max(covered, reported)
        historyComplete = fullHistory && reported == covered
        parts[3] += lifetime - covered
        tokenParts = zip(["普通输入", "缓存读取", "输出", "未分类"], parts).map { PosterItem(label:$0, tokens:$1) }
        models = Self.ranking(allModels); sources = Self.ranking(allSources)
        selectedModels = Self.ranking(dayModels); selectedSources = Self.ranking(daySources)
        selectedTotal = totals[selected] ?? 0
        selectedAvailable = selected <= today && (historyComplete || keys.contains(selected))
        selectedHasUnmeteredActivity = unmeteredDays.contains(selected)
        hasUnmeteredActivity = unmeteredDays.contains { $0 <= today }
        firstDay = keys.first { (totals[$0] ?? 0) > 0 }
        let start = firstDay.flatMap(PosterCalendar.date)
        let span = start.map { Int(end.timeIntervalSince($0)/86400) + 1 } ?? 0
        elapsedDays = span
        func makeDay(_ date: Date) -> PosterDay {
            let day = PosterCalendar.key(date)
            return PosterDay(day:day, tokens:totals[day] ?? 0)
        }
        days = start.map { first in (0..<span).map { makeDay(PosterCalendar.shifted(first, $0)) } } ?? []
        activeDays = days.filter { $0.tokens > 0 }.count
        peaks = days.filter { $0.tokens > 0 }.sorted { $0.tokens == $1.tokens ? $0.day < $1.day : $0.tokens > $1.tokens }
        var streak = 0, runStart = "", longest: PosterStreakRange?
        for day in days {
            guard day.tokens > 0 else { streak = 0; continue }
            if streak == 0 { runStart = day.day }
            streak += 1
            if streak > (longest?.days ?? 0) {
                longest = PosterStreakRange(start:runStart, end:day.day, days:streak)
            }
        }
        currentStreak = streak; longestStreak = longest?.days ?? 0
        overview = PosterOverview(dates:days, peaks:peaks, covered:covered,
                                  knownModels:knownModels, longestRun:longest, complete:historyComplete)
        recentWeek = (-6...0).map { makeDay(PosterCalendar.shifted(end, $0)) }
        previousWeek = (-13 ... -7).map { makeDay(PosterCalendar.shifted(end, $0)) }
        weekComparisonAvailable = historyComplete || (recentWeek + previousWeek).allSatisfy { keys.contains($0.day) }
        recentWeekTotal = recentWeek.reduce(0) { $0 + $1.tokens }
        previousWeekTotal = previousWeek.reduce(0) { $0 + $1.tokens }
    }
}

#if os(macOS) && !POSTER_MATH_TEST
extension PosterReport {
    init(snapshot: Snapshot, selectedDay: String? = nil) {
        var records = [String:[PosterSourceInput]]()
        for key in snapshot.recordedDays {
            guard let date = PosterCalendar.date(key) else { continue }
            records[key] = snapshot.sources(on:date).map { platform in
                PosterSourceInput(provider:platform.rawValue, total:snapshot.amount(platform, on:key),
                    models:snapshot.breakdown(platform, on:date).map { PosterItem(label:$0.id, tokens:$0.value) },
                    parts:snapshot.tokenParts?[key]?[platform.rawValue])
            }
            let missing = snapshot.total(on:key) - (records[key] ?? []).reduce(0) { $0 + $1.total }
            if missing > 0 {
                records[key, default:[]].append(PosterSourceInput(provider:"unknown", total:missing, models:[], parts:nil))
            }
        }
        let gaps = Set((snapshot.codexUnmeteredActivity ?? [:]).keys).union((snapshot.workActivityWithoutTokens ?? [:]).keys)
        self.init(updated:snapshot.updated, lifetime:snapshot.lifetime, records:records,
                  fullHistory:snapshot.remaining == 0, unmeteredDays:gaps, selectedDay:selectedDay)
    }
}
#endif

#if os(iOS) || POSTER_PHONE_FIXTURES
extension PosterReport {
    init(snapshot: PhoneSnapshot, selectedDay: String? = nil) {
        var records = [String:[PosterSourceInput]]()
        for day in snapshot.days {
            records[day.day] = day.sources.map { src in
                PosterSourceInput(provider:src.provider, total:src.tokens,
                    models:src.models.map { PosterItem(label:$0.name, tokens:$0.tokens) }, parts:src.parts)
            }
        }
        self.init(updated:snapshot.updated, lifetime:snapshot.lifetime, records:records,
                  fullHistory:snapshot.fullHistory == true, unmeteredDays:Set(snapshot.unmeteredDays ?? []),
                  selectedDay:selectedDay)
    }
}
#endif
