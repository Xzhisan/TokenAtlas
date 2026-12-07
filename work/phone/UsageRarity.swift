import SwiftUI

/// The same number of tokens has the same rarity on every date and device.
enum UsageRarity: Int, CaseIterable, Identifiable, Sendable {
    case none = 0, below = -1, poor = 1, common, uncommon, rare, epic, legendary, mythic

    var id: Int { rawValue }
    static let positive = allCases.filter { $0.rawValue > 0 }

    // Preserve the previous rainbow's source hues, saturations and 96% brightness
    // for chromatic tiers. Gray and white use value alone to indicate intensity.
    private var definition: (name: String, lower: Int64, hue: Double, sourceSaturation: Double, value: Double) {
        switch self {
        case .none:      return ("无用量", 0,             0,   0,    0.18)
        case .below:     return ("未达级", 1,             0,   0,    0.31)
        case .poor:      return ("粗糙",   1_000_000,     0,   0,    0.58)
        case .common:    return ("普通",   5_000_000,     0,   0,    0.96)
        case .uncommon:  return ("优秀",   10_000_000,    120, 0.67, 0.96)
        case .rare:      return ("精良",   50_000_000,    240, 0.75, 0.96)
        case .epic:      return ("史诗",   100_000_000,   280, 0.57, 0.96)
        case .legendary: return ("传说",   500_000_000,   30,  0.88, 0.96)
        case .mythic:    return ("神话",   1_000_000_000, 0,   0.87, 0.96)
        }
    }

    var minimumTokens: Int64 { definition.lower }
    var name: String { definition.name }
    var opacity: Double { 0.70 }
    // Old phone clients use zero for no activity and positive integers for active days.
    var legacyLevel: Int { self == .below ? 1 : rawValue }

    static func forTokens(_ tokens: Int64) -> UsageRarity {
        guard tokens > 0 else { return .none }
        return positive.last { tokens >= $0.minimumTokens } ?? .below
    }

    var rgb: (red: Double, green: Double, blue: Double) {
        let entry = definition
        let saturation = entry.sourceSaturation * 0.75
        // HSV to sRGB. At zero saturation every channel equals the value.
        func channel(_ offset: Double) -> Double {
            let k = (offset + entry.hue / 60).truncatingRemainder(dividingBy: 6)
            return entry.value * (1 - saturation * max(0, min(k, 4 - k, 1)))
        }
        return (channel(5), channel(3), channel(1))
    }

    var color: Color {
        let v = rgb
        return Color(.sRGB, red: v.red, green: v.green, blue: v.blue, opacity: opacity)
    }

    var dateInk: Color {
        switch self {
        case .common, .uncommon, .epic, .legendary: return .black
        default: return .white
        }
    }

    var rangeText: String {
        func quantity(_ n: Int64) -> String {
            if n >= 100_000_000 { return "\(n / 100_000_000)亿" }
            if n >= 10_000 { return "\(n / 10_000)万" }
            return String(n)
        }
        if self == .none { return "0" }
        if self == .below { return "1 至不足" + quantity(Self.poor.minimumTokens) }
        guard let next = Self(rawValue: rawValue + 1) else { return quantity(minimumTokens) + "及以上" }
        return quantity(minimumTokens) + " 至不足" + quantity(next.minimumTokens)
    }

    static let legendText = allCases.map { $0.name + " · " + $0.rangeText + " Token" }.joined(separator: "\n")
}

struct UsageRarityLegend: View {
    var body: some View {
        ForEach(UsageRarity.allCases) { tier in
            HStack {
                RoundedRectangle(cornerRadius: 2)
                    .fill(tier.color).frame(width: 14, height: 8).accessibilityHidden(true)
                Text(tier.name)
                Spacer()
                Text(tier.rangeText + " Token").monospacedDigit()
            }
            .accessibilityElement(children: .combine)
        }
    }
}
