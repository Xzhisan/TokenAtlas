import SwiftUI

/// The same number of tokens has the same rarity on every date and device.
enum UsageRarity: Int, CaseIterable, Identifiable, Sendable {
    case none, poor, common, uncommon, rare, epic, legendary, mythic

    var id: Int { rawValue }

    private var definition: (name: String, lower: Int64, hex: Int) {
        switch self {
        case .none:      return ("无用量", 0,             0x252D38)
        case .poor:      return ("粗糙",   1,             0x566170)
        case .common:    return ("普通",   10_000,        0xACB2B7)
        case .uncommon:  return ("优秀",   100_000,       0x598D69)
        case .rare:      return ("精良",   1_000_000,     0x4E86AC)
        case .epic:      return ("史诗",   10_000_000,    0x8E72AA)
        case .legendary: return ("传说",   100_000_000,   0xB88655)
        case .mythic:    return ("神话",   1_000_000_000, 0xAF666D)
        }
    }

    static let positive = Array(allCases.dropFirst())
    var minimumTokens: Int64 { definition.lower }
    var name: String { definition.name }

    static func forTokens(_ tokens: Int64) -> UsageRarity {
        positive.last { tokens >= $0.minimumTokens } ?? .none
    }

    var rgb: (red: Double, green: Double, blue: Double) {
        let hex = definition.hex
        return (Double((hex >> 16) & 255) / 255, Double((hex >> 8) & 255) / 255, Double(hex & 255) / 255)
    }

    var color: Color {
        let v = rgb
        return Color(.sRGB, red: v.red, green: v.green, blue: v.blue, opacity: 1)
    }

    var rangeText: String {
        func quantity(_ n: Int64) -> String {
            if n >= 100_000_000 { return "\(n / 100_000_000)亿" }
            if n >= 10_000 { return "\(n / 10_000)万" }
            return String(n)
        }
        if self == .none { return "0" }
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
