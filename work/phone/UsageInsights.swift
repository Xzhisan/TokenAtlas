import SwiftUI
import Charts

struct UsageSession: Codable, Sendable, Identifiable {
    let id: String, origin: String, provider: String, title: String?, tokens: Int64
    var identity: String {
        let legacyAnti = provider == "anti" && (origin == "cli" || origin == "app")
        return origin == provider || legacyAnti ? origin + "/" + id : provider + "/" + origin + "/" + id
    }
    var source: String {
        switch provider {
        case "anti":
            if origin == "cli" { return "Anti-Gravity CLI" }
            return origin == "app" ? "Anti-Gravity App" : "Anti-Gravity"
        case "claude": return origin == "claude" || origin == "claude-code" ? "Claude Code" : "Claude"
        case "gemini": return origin == "gemini" || origin == "gemini-cli" ? "Gemini CLI" : "Gemini"
        case "deepseek": return "DeepSeek"
        case "openai": return "OpenAI API"
        case "codex", "cursor", "devin", "grok", "kimi", "qwen": return provider.capitalized
        default: return "其他来源"
        }
    }
    static func top(_ groups: [String:[Self]]?, provider: String?) -> [Self] {
        let rows = provider.map { groups?[$0] ?? [] } ?? groups?.values.flatMap { $0 } ?? []
        return Array(rows.sorted { $0.tokens == $1.tokens ? $0.identity < $1.identity : $0.tokens > $1.tokens }.prefix(5))
    }
}

typealias SessionRanks = [String:[String:[UsageSession]]]

struct SessionRankingView: View {
    let rows: [UsageSession]
    let format: (Int64) -> String
    @State private var expanded: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if rows.isEmpty { Text("所选范围暂无可归属的会话").foregroundStyle(.secondary) }
            ForEach(Array(rows.enumerated()), id: \.element.identity) { position, row in
                let isOpen = expanded == row.identity
                Button {
                    expanded = isOpen ? nil : row.identity
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(position + 1)").monospacedDigit().foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.title ?? "未命名会话").lineLimit(isOpen ? nil : 2)
                            Text(row.source + " · " + (isOpen ? row.id : String(row.id.prefix(8))))
                                .font(.caption2).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        Text(format(row.tokens)).monospacedDigit().fixedSize()
                    }
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("session-rank-\(position + 1)")
                    .accessibilityValue(isOpen ? "已展开" : "已收起")
                    .accessibilityHint(isOpen ? "收起会话详情" : "在此行展开完整标题和会话 ID")
            }
        }.onChange(of: rows.map(\.identity)) { _, _ in expanded = nil }
    }
}

struct TokenMix: Equatable {
    var counts = [Int64](repeating: 0, count: 4)
    var total: Int64 { counts.reduce(0, +) }

    mutating func add(total: Int64, parts: [Int64]?) {
        guard total > 0 else { return }
        var left = total
        if let parts, parts.count == 3 {
            for value in parts {
                guard value >= 0, value <= left else { counts[3] += total; return }
                left -= value
            }
            for i in parts.indices { counts[i] += parts[i] }
        }
        counts[3] += left
    }
}

struct TokenMixView: View {
    let mix: TokenMix
    let format: (Int64) -> String
    var compact = false
    private let labels = ["普通输入", "缓存读取", "输出", "未拆分"]
    private let colors: [Color] = [.blue, .mint, .orange, .gray]

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 2 : 7) {
            if mix.total == 0 {
                Text("所选范围暂无用量").foregroundStyle(.secondary)
            } else {
                GeometryReader { g in
                    HStack(spacing: 0) {
                        ForEach(mix.counts.indices, id: \.self) { i in
                            Rectangle().fill(colors[i]).frame(width: g.size.width * CGFloat(mix.counts[i]) / CGFloat(mix.total))
                        }
                    }
                }.frame(height: compact ? 4 : 8).clipShape(Capsule()).accessibilityHidden(true)
                ForEach(mix.counts.indices, id: \.self) { i in
                    if i == 3 ? mix.counts[i] > 0 : mix.counts[3] < mix.total {
                        HStack(spacing: 4) {
                            Circle().fill(colors[i]).frame(width: 5, height: 5)
                            Text(labels[i]); Spacer(minLength: 1); Text(format(mix.counts[i])).monospacedDigit()
                        }.accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(labels[i]) \(mix.counts[i]) Token")
                            .help("\(labels[i]) \(mix.counts[i].formatted()) Token")
                    }
                }
            }
        }.font(compact ? .system(size: 9) : .callout)
    }
}

struct QuotaPoint: Codable, Sendable, Identifiable {
    let at: Double, value: Double
    var reset: Double? = nil
    var daily: Bool? = nil
    var id: Double { at }
}

struct QuotaTrack: Codable, Sendable, Identifiable {
    let slot: Int, label: String, points: [QuotaPoint]
    var id: String { "\(slot)-\(label)" }
}

enum QuotaClock {
    private static let stampFormat: DateFormatter = {
        let format=DateFormatter()
        format.locale=Locale(identifier:"en_US_POSIX")
        format.timeZone=TimeZone(secondsFromGMT:8*3600)
        format.dateFormat="HH:mm"
        return format
    }()
    static func freshnessTicks(from now: Date, until end: Date, observations: [Double]) -> [Date] {
        let start = now.timeIntervalSince1970
        let boundaries = observations.map { $0 + 181 }.filter { $0 > start && $0 < end.timeIntervalSince1970 }
        let last = min(end.timeIntervalSince1970, (observations.max() ?? 0) + 181)
        var times = Set(boundaries)
        var next = floor(start / 60) * 60 + 60
        while next <= last { times.insert(next); next += 60 }
        return times.sorted().map(Date.init(timeIntervalSince1970:))
    }
    static func countdown(_ reset: Double?, now: Date) -> String? {
        guard let reset else { return nil }
        let minutes = Int(ceil((reset - now.timeIntervalSince1970) / 60))
        guard minutes > 0 else { return "等待新读数" }
        let d = minutes / 1440, h = minutes % 1440 / 60, m = minutes % 60
        if d > 0 { return "\(d)天\(h)时" }
        return h > 0 ? "\(h)时\(m)分" : "\(m)分"
    }

    static func caption(tracks: [QuotaTrack], primary: String?, slots: [Int], observed: Double,
                        expired: Bool, now: Date) -> String {
        if expired { return "等待新读数" }
        let last = Date(timeIntervalSince1970: observed)
        if now.timeIntervalSince(last) > 180 { return "上次 " + stampFormat.string(from:last) }
        let selected = tracks.filter { track in
            (primary == nil || track.label == primary) && (slots.isEmpty ? track.slot == 0 : slots.contains(track.slot))
        }
        let resets = selected.compactMap { $0.points.last?.reset }
        if slots.count > 1 && (Set(resets).count != 1 || resets.count != slots.count) { return "分账号重置" }
        guard let first = resets.first, let text = countdown(first, now: now) else { return "采样 " + stampFormat.string(from:last) }
        return first > now.timeIntervalSince1970 ? "重置 " + text : text
    }
}

struct QuotaHistoryView: View {
    let title: String, tracks: [QuotaTrack]
    var primary: String? = nil
    var now = Date()
    @State private var slot: Int?
    @State private var window: String?
    @State private var days = 7

    private func segments(_ track: QuotaTrack, start: Double) -> [(point: QuotaPoint, group: Int)] {
        var result = [(point: QuotaPoint, group: Int)]()
        var group = 0
        for p in track.points where p.at >= start && p.at <= now.timeIntervalSince1970 {
            if let last = result.last?.point,
               p.daily == true || last.daily == true || p.at - last.at > 5400 || p.reset != last.reset ||
               (last.reset.map { $0 <= p.at } ?? false) || p.value > last.value { group += 1 }
            result.append((p, group))
        }
        return result
    }

    var body: some View {
        let slots = Set(tracks.map(\.slot)).sorted()
        let currentSlot = slot.flatMap { slots.contains($0) ? $0 : nil } ?? slots.first ?? 0
        let windows = tracks.filter { $0.slot == currentSlot }.sorted { a,b in
            if a.label == primary && b.label != primary { return true }
            if b.label == primary && a.label != primary { return false }
            return a.label < b.label
        }
        let track = windows.first { $0.label == (window ?? primary) } ?? windows.first
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.headline)
            HStack {
                if slots.count > 1 {
                    Picker("账号", selection: Binding(get: {currentSlot}, set: {slot = $0; window = nil})) {
                        ForEach(slots, id: \.self) { Text($0 == 0 ? "未区分" : "账号 \($0)").tag($0) }
                    }.labelsHidden().pickerStyle(.menu)
                } else if currentSlot > 0 { Text("账号 \(currentSlot)").font(.caption) }
                if windows.count > 1 {
                    Picker("额度周期", selection: Binding(get: {track?.label ?? ""}, set: {window = $0})) {
                        ForEach(windows) { Text($0.label).tag($0.label) }
                    }.pickerStyle(.segmented)
                } else if let track { Text(track.label).font(.caption).foregroundStyle(.secondary) }
            }
            if let track, let last = track.points.last {
                let maxTime = now.timeIntervalSince1970
                let start = days == 0 ? min(track.points.first?.at ?? maxTime, maxTime - 3600) : maxTime - Double(days) * 86400
                let samples = segments(track, start: start)
                HStack {
                    Text("末次读数 \(last.value.formatted(.number.precision(.fractionLength(0...1))))%").monospacedDigit()
                    Spacer()
                    if let left = QuotaClock.countdown(last.reset, now: now) {
                        Text(last.reset! > maxTime ? left + "后重置" : left).monospacedDigit()
                    }
                }.font(.subheadline)
                Picker("历史范围", selection: $days) {
                    Text("24 小时").tag(1); Text("7 天").tag(7); Text("全部").tag(0)
                }.pickerStyle(.segmented)
                if samples.isEmpty { Text("此时段暂无采样").font(.caption).foregroundStyle(.secondary) }
                else {
                    Chart {
                        ForEach(samples, id: \.point.at) { sample in
                            let date = Date(timeIntervalSince1970: sample.point.at)
                            LineMark(x: .value("时间", date), y: .value("剩余 %", sample.point.value), series: .value("连续采样", sample.group))
                            PointMark(x: .value("时间", date), y: .value("剩余 %", sample.point.value))
                                .symbolSize(sample.point.daily == true ? 20 : 9)
                        }
                    }.foregroundStyle(Color.accentColor).chartYScale(domain: 0...100)
                        .chartXScale(domain: Date(timeIntervalSince1970: start)...now)
                        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 3)) }
                        .chartYAxis { AxisMarks(values: [0,50,100]) { AxisGridLine(); AxisValueLabel() } }
                        .frame(height: 95).accessibilityLabel("剩余额度百分比，\(samples.count) 个实际采样点")
                    if samples.count == 1 { Text("目前仅有一个采样点").font(.caption2) }
                }
                Text("采样 " + Date(timeIntervalSince1970: last.at).formatted(date: .abbreviated, time: .shortened))
                Text(last.reset.map { "重置 " + Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .shortened) } ?? "来源未提供重置时间")
            } else { Text("等待首个额度样本") }
        }.font(.caption).frame(maxWidth: .infinity, alignment: .leading)
    }
}
