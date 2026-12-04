import SwiftUI

enum PhoneInk {
    static let background = Color(red: 0.055, green: 0.076, blue: 0.105)
    static let text = Color(red: 0.94, green: 0.97, blue: 1)
    static let secondary = Color(red: 0.69, green: 0.75, blue: 0.81)
    static let track = Color(red: 0.17, green: 0.21, blue: 0.26)
    static let mint = Color(red: 0.39, green: 0.87, blue: 0.72)
    static let gold = Color(red: 1, green: 0.68, blue: 0.12)
    static let glint = Color(red: 1, green: 0.97, blue: 0.78)
    static let colors: [Color] = [.cyan, .purple, mint, .orange, .pink, .yellow, .blue, .teal]
    static let heat = [track, Color(red: 0.16, green: 0.38, blue: 0.43),
                       Color(red: 0.20, green: 0.56, blue: 0.56), mint,
                       Color(red: 0.94, green: 0.85, blue: 0.51)]
    static func provider(_ id: String) -> Color {
        let providers = ["codex", "anti", "devin", "claude", "gemini", "kimi", "deepseek", "openai", "qwen", "grok", "cursor"]
        return colors[(providers.firstIndex(of: id) ?? 0) % colors.count]
    }
    static func account(_ slot: Int) -> Color {
        let palette: [Color] = [Color(red: 1, green: 0.45, blue: 0.45), mint, .yellow, .cyan, .purple]
        return palette[max(0, slot - 1) % palette.count]
    }
}

enum PhoneFormat {
    static func tokens(_ count: Int64) -> String {
        if count >= 100_000_000 { return String(format: "%.2f 亿", Double(count) / 100_000_000) }
        if count >= 10_000 { return String(format: "%.1f 万", Double(count) / 10_000) }
        return count.formatted()
    }

    static func amount(_ value: Double, unit: String) -> String {
        let number = value.formatted(.number.precision(.fractionLength(0...(unit == "%" ? 1 : 2))))
        switch unit {
        case "%": return number + "%"
        case "USD": return "$" + number
        case "CNY": return "¥" + number
        default: return number + " " + unit
        }
    }

    static func share(_ value: Int64, of total: Int64) -> String {
        guard total > 0 else { return "—" }
        let p = Double(value) * 100 / Double(total)
        return p > 0 && p < 0.1 ? "<0.1%" : p.formatted(.number.precision(.fractionLength(0...1))) + "%"
    }

    static func stamp(_ timestamp: Double, relativeTo now: Date) -> String {
        let date = Date(timeIntervalSince1970: timestamp)
        if Calendar.current.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        return date.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute())
    }

    static func dayKey(_ now: Date) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let parts = c.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
}

struct PhoneShareRow: Identifiable {
    let id: String
    var name: String
    var tokens: Int64
    var models: [String: Int64]

    static func recent(_ snapshot: PhoneSnapshot, day selectedDay: String? = nil) -> [Self] {
        var totals: [String: Self] = [:]
        let days = selectedDay.map { key in snapshot.days.filter { $0.day == key } } ?? Array(snapshot.days.suffix(7))
        for day in days {
            for source in day.sources where source.tokens > 0 {
                var row = totals[source.provider] ?? Self(id: source.provider, name: source.name, tokens: 0, models: [:])
                row.tokens += source.tokens
                for model in source.models where model.tokens > 0 {
                    row.models[model.name, default: 0] += model.tokens
                }
                totals[source.provider] = row
            }
        }
        return totals.values.sorted { $0.tokens == $1.tokens ? $0.name < $1.name : $0.tokens > $1.tokens }
    }
}

enum PhoneLink {
    static let home = URL(string: "tokenatlas-phone://home")!
    static let connect = URL(string: "tokenatlas-phone://connect")!
    static let quotas = URL(string: "tokenatlas-phone://quotas")!
    static let models = URL(string: "tokenatlas-phone://models")!
    static func day(_ key: String) -> URL {
        var parts = URLComponents(url: models, resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "day", value: key)]
        return parts.url!
    }
    static func provider(_ key: String) -> URL {
        var parts = URLComponents(url: models, resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "provider", value: key)]
        return parts.url!
    }
}

struct PhoneActivity: View {
    let days: [PhoneDay]
    var body: some View {
        let recent = days.suffix(14)
        HStack(spacing: 3) {
            ForEach(recent, id: \.day) { day in
                RoundedRectangle(cornerRadius: 2)
                    .fill(PhoneInk.heat[max(0, min(4, day.level))])
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 7)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("近十四天有 \(recent.filter { $0.level > 0 }.count) 天有记录")
    }
}

struct PhoneWeeklyBars: View {
    let days: [PhoneDay]
    var body: some View {
        let recent = Array(days.suffix(28))
        let totals = stride(from: 0, to: recent.count, by: 7).map { start in
            recent[start..<min(start + 7, recent.count)].reduce(Int64(0)) { sum, day in
                sum + day.sources.reduce(Int64(0)) { $0 + $1.tokens }
            }
        }
        let peak = max(1, totals.max() ?? 0)
        HStack(alignment: .bottom, spacing: 6) {
            ForEach(totals.indices, id: \.self) { i in
                GeometryReader { box in
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        RoundedRectangle(cornerRadius: 2).fill(PhoneInk.mint.opacity(i == totals.count - 1 ? 1 : 0.55))
                            .frame(height: max(1, box.size.height * CGFloat(totals[i]) / CGFloat(peak)))
                    }
                }
                .accessibilityLabel("第 \(i + 1) 周，\(totals[i]) Token")
            }
        }
    }
}

struct PhoneShareRing: View {
    let rows: [PhoneShareRow]
    var body: some View {
        Canvas { context, size in
            let diameter = min(size.width, size.height)
            let weight = diameter * 0.16
            let bounds = CGRect(x: (size.width - diameter + weight) / 2, y: (size.height - diameter + weight) / 2,
                                width: diameter - weight, height: diameter - weight)
            let circle = Path(ellipseIn: bounds)
            context.stroke(circle, with: .color(PhoneInk.track), lineWidth: weight)
            let total = rows.reduce(Int64(0)) { $0 + $1.tokens }
            guard total > 0 else { return }
            var seen: Int64 = 0
            for row in rows {
                let start = -90 + Double(seen) / Double(total) * 360
                seen += row.tokens
                let end = -90 + Double(seen) / Double(total) * 360
                var arc = Path()
                if rows.count == 1 { arc = circle }
                else {
                    arc.addArc(center: CGPoint(x: size.width / 2, y: size.height / 2), radius: bounds.width / 2,
                               startAngle: .degrees(start), endAngle: .degrees(end), clockwise: false)
                }
                context.stroke(arc, with: .color(PhoneInk.provider(row.id)), lineWidth: weight)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

struct PhoneQuotaGlyph: View {
    let quota: PhoneQuota
    let style: String

    // Each band is measured within the filled portion of one account's track.
    // A narrow remaining balance reduces the band width as well as its spacing.
    private func bands(_ count: Int, length: CGFloat, thickness: CGFloat) -> [Range<CGFloat>] {
        guard count > 0, length > 0 else { return [] }
        let width = min(thickness * 2.4, length / (3 * CGFloat(count)))
        return (1...count).map { index in
            let center = length * CGFloat(index) / CGFloat(count + 1)
            return (center - width / 2)..<(center + width / 2)
        }
    }

    var body: some View {
        let isBars = !quota.accounts.isEmpty && style == "bars"
        let isMultiRing = quota.accounts.count > 1 && style == "rings"
        GeometryReader { geo in
            let edge = min(geo.size.width, geo.size.height)
            ZStack {
                Canvas { ctx, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    func arc(radius: CGFloat, width: CGFloat, start: Double, span: Double, color: Color) {
                        guard span > 0 && radius > 0 else { return }
                        var path = Path()
                        if span >= 360 {
                            path.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
                        } else {
                            path.addArc(center: center, radius: radius, startAngle: .degrees(start),
                                        endAngle: .degrees(start + span), clockwise: false)
                        }
                        ctx.stroke(path, with: .color(color), lineWidth: width)
                    }
                    let width = edge * 0.085
                    let radius = (edge - width) / 2
                    if quota.accounts.isEmpty {
                        let tint = PhoneInk.provider(quota.provider)
                        if let limit = quota.limit, limit > 0 {
                            arc(radius: radius, width: width, start: -90, span: 360, color: tint.opacity(0.23))
                            arc(radius: radius, width: width, start: -90, span: 360 * min(1, max(0, quota.value / limit)), color: tint)
                        } else {
                            let path = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius))
                            ctx.stroke(path, with: .color(tint), style: StrokeStyle(lineWidth: width * 0.6, dash: [1.5, 2]))
                        }
                        return
                    }
                    let n = CGFloat(quota.accounts.count)
                    let sweep = 360 / Double(n)
                    for (index, account) in quota.accounts.enumerated() {
                        let color = PhoneInk.account(account.slot)
                        let fraction = min(1, max(0, account.value / 100))
                        if isBars {
                            let pitch = edge * min(0.16, 0.48 / n)
                            let height = pitch * 0.69
                            let y = edge * 0.73 + (CGFloat(index) - (n - 1) / 2) * pitch - height / 2
                            let rect = CGRect(x: 1, y: y, width: edge - 2, height: height)
                            let path = Path(roundedRect: rect, cornerRadius: height / 2)
                            ctx.fill(path, with: .color(color.opacity(0.23)))
                            ctx.drawLayer { layer in
                                layer.clip(to: path)
                                let filled = CGRect(x: rect.minX, y: y, width: rect.width * fraction, height: height)
                                layer.fill(Path(filled), with: .color(color))
                                for band in bands(account.goldCount, length: filled.width, thickness: height) {
                                    let mark = CGRect(x: rect.minX + band.lowerBound, y: y,
                                                      width: band.upperBound - band.lowerBound, height: height)
                                    layer.fill(Path(mark), with: .color(PhoneInk.gold))
                                    layer.fill(Path(mark.insetBy(dx: mark.width * 0.3, dy: 0)), with: .color(PhoneInk.glint))
                                }
                            }
                        } else {
                            let rings = style == "rings"
                            let pitch = edge * min(0.14, 0.34 / n)
                            let r = radius - (rings ? pitch * CGFloat(index) : 0)
                            let weight = rings ? min(width, pitch * 0.77) : width
                            let gap = n == 1 || rings ? 0 : min(7, sweep * 0.08)
                            let start = rings ? -90 : -90 + Double(index) * sweep + gap / 2
                            let span = rings ? 360 : sweep - gap
                            arc(radius: r, width: weight, start: start, span: span, color: color.opacity(0.23))
                            let filledAngle = span * fraction
                            arc(radius: r, width: weight, start: start, span: filledAngle, color: color)
                            let length = CGFloat(filledAngle) * .pi / 180 * r
                            for band in bands(account.goldCount, length: length, thickness: weight) {
                                let markStart = start + filledAngle * Double(band.lowerBound / length)
                                let markAngle = filledAngle * Double((band.upperBound - band.lowerBound) / length)
                                arc(radius: r, width: weight, start: markStart, span: markAngle, color: PhoneInk.gold)
                                arc(radius: r, width: weight, start: markStart + markAngle * 0.3,
                                    span: markAngle * 0.4, color: PhoneInk.glint)
                            }
                        }
                    }
                }
                let size = edge * (isMultiRing || isBars ? 0.32 : 0.48)
                if ["anti","codex","claude","cursor","deepseek","devin","gemini","grok","kimi","openai","qwen"].contains(quota.provider) {
                    Image("mark-" + quota.provider).resizable().scaledToFit().frame(width: size, height: size)
                        .offset(y: isBars ? -edge * 0.24 : 0).accessibilityHidden(true)
                } else {
                    Text(String(quota.title.prefix(1))).font(.system(size: size, weight: .semibold))
                }
            }.frame(width: edge, height: edge)
        }.aspectRatio(1, contentMode: .fit)
    }
}
