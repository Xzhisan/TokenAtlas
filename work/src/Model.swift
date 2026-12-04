import SwiftUI
import Darwin

enum TokenAtlasIdentity {
    static let base = Bundle.main.object(forInfoDictionaryKey: "TokenAtlasBundlePrefix") as? String
        ?? ProcessInfo.processInfo.environment["TOKENATLAS_BUNDLE_PREFIX"]
        ?? "org.example.TokenAtlas"
    static let widgetKind = base + ".dailyUsage"
}

enum Calendar8 {
    static let zone = TimeZone(secondsFromGMT: 8*3600)!
    static let clock: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = zone; return c }()
    static func formatter(_ pattern: String) -> DateFormatter {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = pattern
        return f
    }
    static let iso = formatter("yyyy-MM-dd"), hm = formatter("HH:mm"), md = formatter("MM.dd")
    static func day(_ date: Date, _ offset: Int = 0) -> Date { clock.date(byAdding: .day, value: offset, to: clock.startOfDay(for: date))! }
    static func key(_ date: Date) -> String { iso.string(from: date) }
    static func weekStart(_ date: Date) -> Date { day(date, -((clock.component(.weekday, from: date)+5)%7)) }
}
struct Snapshot: Codable {
    let updated: Double, reportAt: Double?, remaining: Int, issues: [String]
    let codexAvailable: Bool, antiLive: Bool, antiAvailable: Bool
    let leaderboardRank:Int?
    let leaderboardDay:String?
    let balances:[Balance]?
    let extraDays:[String:[String:[String:Int64]]]?
    let models: [String:[[String:Int64]]]?
    let days: [String: [Int64]]
    static var base: URL {
        let home = String(cString: getpwuid(getuid()).pointee.pw_dir)
        return URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support").appendingPathComponent(TokenAtlasIdentity.base)
    }
    static func read(_ file: URL? = nil) -> Self? {
        guard let data = try? Data(contentsOf: file ?? base.appendingPathComponent("summary.json")) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
    func parts(_ d: Date) -> (Int64, Int64) {
        guard let p = days[Calendar8.key(d)], p.count == 2 else { return (0,0) }
        return (p[0],p[1])
    }
    func amount(_ source:PlatformID,on d:Date)->Int64 {
        let p=parts(d)
        switch source {case .codex:return p.0;case .anti:return p.1
        default:return extraDays?[source.rawValue]?[Calendar8.key(d)]?.values.reduce(0,+) ?? 0}
    }
    func sources(on d:Date)->[PlatformID] {
        PlatformID.allCases.filter { amount($0,on:d)>0 }
    }
    func total(_ d: Date) -> Int64 {
        let (c,a)=parts(d), key=Calendar8.key(d)
        return (extraDays ?? [:]).reduce(c+a){$0+($1.value[key]?.values.reduce(0,+) ?? 0)}
    }
    var lifetime:Int64 {
        let native=days.values.reduce(Int64(0)){$0+$1.reduce(0,+)}
        return (extraDays ?? [:]).values.reduce(native){ sum,rows in
            rows.values.reduce(sum){$0+$1.values.reduce(0,+)}
        }
    }
    func partial(_ d: Date) -> Bool {
        remaining > 0 || !issues.isEmpty || !codexAvailable || !antiAvailable || (!antiLive && Calendar8.key(d) >= Calendar8.key(Date(timeIntervalSince1970:reportAt ?? 0)))
    }
}
func compact(_ number: Int64) -> String {
    let v = Double(number)
    if number >= 100_000_000 { return String(format: "%.2f 亿",v/100_000_000) }
    if number >= 10_000 { return String(format: "%.1f 万",v/10_000) }
    return String(number)
}
enum Ink {
    static let bg = Color(red:0.065,green:0.085,blue:0.115)
    static let text = Color(red:0.945,green:0.961,blue:0.98)
    static let mute = Color(red:0.66,green:0.71,blue:0.77)
    static let levels = [
        Color(red:0.155,green:0.192,blue:0.24),
        Color(red:0.22,green:0.38,blue:0.56),
        Color(red:0.15,green:0.56,blue:0.63),
        Color(red:0.36,green:0.78,blue:0.68),
        Color(red:0.98,green:0.86,blue:0.57)
    ]
    static let orange = Color(red:1,green:0.6,blue:0.36)
    static let warm = levels[4]
}

enum PlatformID:String,Codable,CaseIterable { case codex,anti,devin,cursor,deepseek,claude,gemini,openai,grok,kimi,qwen
    var tint:Color {
        switch self {
        case .codex: return Color(red:0.43,green:0.70,blue:1)
        case .anti: return Color(red:0.78,green:0.62,blue:0.99)
        case .devin: return Ink.levels[3]
        case .cursor: return Color(white:0.84)
        case .deepseek: return Color(red:0.38,green:0.55,blue:1)
        case .claude: return Ink.orange
        case .gemini: return Color(red:0.91,green:0.58,blue:0.78)
        case .openai: return Color(red:0.38,green:0.8,blue:0.79)
        case .grok: return Color(red:0.80,green:0.82,blue:0.90)
        case .kimi: return Ink.warm
        case .qwen: return Color(red:0.63,green:0.58,blue:0.94)
        }
    }
    var name:String {switch self {case .codex:return "Codex";case .anti:return "Anti-Gravity";case .deepseek:return "DeepSeek";case .openai:return "OpenAI API";default:return rawValue.capitalized}}
    var index:Int {self == .codex ? 0 : 1}
}
struct ModelAmount: Identifiable {
    let id:String, value:Int64
    let variants:[String]
}
extension Snapshot {
    func breakdown(_ platform:PlatformID,on date:Date)->[ModelAmount] {
        let expected=amount(platform,on:date)
        let maps=models?[Calendar8.key(date)] ?? []
        var raw=(platform == .codex || platform == .anti) ? (maps.indices.contains(platform.index) ? maps[platform.index] : [:]) : (extraDays?[platform.rawValue]?[Calendar8.key(date)] ?? [:])
        let missing=expected-raw.values.reduce(0,+)
        if missing>0 { raw["unknown",default:0]+=missing }
        var amounts=[String:Int64](), variants=[String:[String]]()
        for (key,value) in raw where value>0 {
            let name=Self.modelName(key)
            amounts[name,default:0]+=value
            variants[name,default:[]].append(key)
        }
        return amounts.map {ModelAmount(id:$0.key,value:$0.value,variants:variants[$0.key]!.sorted())}
            .sorted { $0.value == $1.value ? $0.id<$1.id : $0.value>$1.value }
    }
    static func modelName(_ raw:String)->String {
        if raw == "unknown" { return "未标注" }
        if raw == "codex-auto-review" { return "Codex Auto Review" }
        var parts=raw.split(separator:"-").map(String.init)
        guard !parts.isEmpty else {return raw}
        if ["gemini","claude"].contains(parts[0]), let last=parts.last, ["xhigh","high","medium","low"].contains(last) { parts.removeLast() }
        if parts.first=="claude" && parts.count>=4 && Int(parts[2]) != nil && Int(parts[3]) != nil {
            parts[2]+="."+parts[3];parts.remove(at:3)
        }
        return parts.map { $0=="gpt" ? "GPT" : $0.capitalized }.joined(separator:" ")
    }
}
func percent(_ n:Int64,_ all:Int64)->String {
    guard all>0 else {return "—"}
    let p=Double(n)*100/Double(all)
    if p>0 && p<0.1 {return "<0.1%"}
    return String(format:"%.1f%%",p)
}
