import Foundation
import CoreGraphics
import CoreText
import CoreImage
import ImageIO
import UniformTypeIdentifiers

enum SharePosterRenderer {
    static let repository = "https://github.com/Xzhisan/TokenAtlas"

    static func image(report: PosterReport, kind: PosterKind) -> CGImage? {
        guard let page = PosterPage(report: report, kind: kind), let code = qr else { return nil }
        page.draw(code: code)
        return page.context.makeImage()
    }

    static func png(report: PosterReport, kind: PosterKind) -> Data? {
        guard let image = image(report: report, kind: kind) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private static let qr: CGImage? = {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(repository.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        return output.cgImage ?? CIContext(options: [.useSoftwareRenderer: true]).createCGImage(output, from: output.extent)
    }()
}

private struct PosterInk {
    let r: CGFloat, g: CGFloat, b: CGFloat
    init(_ hex: UInt32) {
        r = CGFloat((hex >> 16) & 255) / 255
        g = CGFloat((hex >> 8) & 255) / 255
        b = CGFloat(hex & 255) / 255
    }
    init(_ tier: UsageRarity) {
        let rgb = tier.rgb
        r = CGFloat(rgb.red); g = CGFloat(rgb.green); b = CGFloat(rgb.blue)
    }
    func cg(_ alpha: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: alpha) }
    static let base = PosterInk(0x10161D), panel = PosterInk(0x19212A)
    static let line = PosterInk(0x33414D), quiet = PosterInk(0xA3B1BF), light = PosterInk(0xE7EEF2)
    static let white = PosterInk(0xFFFFFF), cyan = PosterInk(0x7CD7C8), amber = PosterInk(0xE9B077)
    static let blue = PosterInk(0x91B8E5), lilac = PosterInk(0xC1A4DB)
    static let coral = PosterInk(0xE79A96), olive = PosterInk(0xBDD090)
}

private final class PosterPage {
    let context: CGContext
    let report: PosterReport
    let kind: PosterKind
    let accent: PosterInk
    let left: CGFloat = 72, right: CGFloat = 1008
    let width: CGFloat = 1080
    let height: CGFloat
    let palette: [PosterInk]
    private let exactFormatter: NumberFormatter = {
        let format = NumberFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.numberStyle = .decimal
        format.usesGroupingSeparator = true
        format.groupingSeparator = ","
        format.groupingSize = 3
        format.maximumFractionDigits = 0
        return format
    }()

    init?(report: PosterReport, kind: PosterKind) {
        let pixelsHigh = kind == .overview ? 4800 : 1440
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: 1080, height: pixelsHigh, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        height = CGFloat(pixelsHigh)
        self.report = report; self.kind = kind; context = ctx
        switch kind {
        case .overview: accent = .amber
        case .journey, .daily: accent = .cyan
        case .heatmap, .streak: accent = .olive
        case .models, .dailyModels: accent = .lilac
        case .sources, .weeks: accent = .blue
        case .peaks: accent = .amber
        case .composition: accent = .coral
        }
        let secondary: [PosterInk] = [.amber, .cyan, .lilac, .blue, .olive, .coral, .quiet]
        let primary = accent
        palette = [primary] + secondary.filter { $0.r != primary.r || $0.g != primary.g || $0.b != primary.b }
        ctx.translateBy(x: 0, y: height); ctx.scaleBy(x: 1, y: -1)
        ctx.setLineCap(.round); ctx.setLineJoin(.round)
    }

    private func fill(_ rect: CGRect, _ ink: PosterInk, radius: CGFloat = 0, alpha: CGFloat = 1) {
        context.setFillColor(ink.cg(alpha))
        context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.fillPath()
    }
    private func rule(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat,
                      _ ink: PosterInk = .line, weight: CGFloat = 2) {
        context.setStrokeColor(ink.cg()); context.setLineWidth(weight)
        context.beginPath(); context.move(to: CGPoint(x: x1, y: y1)); context.addLine(to: CGPoint(x: x2, y: y2))
        context.strokePath()
    }
    private func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ ink: PosterInk) {
        context.setFillColor(ink.cg()); context.fillEllipse(in: CGRect(x: x-r, y: y-r, width: 2*r, height: 2*r))
    }

    // The canvas uses top-left coordinates. Flip only the individual CoreText baseline.
    private func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat,
                       ink: PosterInk = .light, font: String = "PingFangSC-Medium", maxWidth: CGFloat? = nil,
                       align: CGFloat = 0, minScale: CGFloat = 0.82) {
        guard !text.isEmpty else { return }
        func line(_ value: String, _ pointSize: CGFloat) -> CTLine {
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(font as CFString, pointSize, nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink.cg()
            ]
            return CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attributes))
        }
        func measure(_ line: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) }
        let limit = maxWidth ?? right - x
        guard limit > 0 else { return }
        var pt = size, row = line(text, size)
        if measure(row) > limit {
            pt = max(size * minScale, size * limit / measure(row))
            row = line(text, pt)
            if measure(row) > limit {
                row = CTLineCreateTruncatedLine(row, Double(limit), .end, line("…", pt)) ?? row
            }
        }
        var ascent: CGFloat = 0
        _ = CTLineGetTypographicBounds(row, &ascent, nil, nil)
        context.saveGState()
        context.translateBy(x: x + align * (limit - measure(row)), y: y + ascent)
        context.scaleBy(x: 1, y: -1); context.textMatrix = .identity; context.textPosition = .zero
        CTLineDraw(row, context)
        context.restoreGState()
    }

    private func exact(_ value: Int64) -> String { exactFormatter.string(from: NSNumber(value: value)) ?? String(value) }
    private func compact(_ value: Int64) -> String {
        let v = Double(value)
        for (base, unit) in [(1e12, "万亿"), (1e8, "亿"), (1e4, "万")] where v >= base {
            let rounded = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), v / base)
            return rounded.replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression) + " " + unit
        }
        return exact(value)
    }
    private func percent(_ amount: Int64, _ total: Int64) -> String {
        guard total > 0 else { return "—" }
        let value = Double(amount) * 100 / Double(total)
        if value > 0 && value < 0.1 { return "<0.1%" }
        return String(format: "%.1f%%", locale: Locale(identifier: "en_US_POSIX"), value)
            .replacingOccurrences(of: ".0%", with: "%")
    }
    private func date(_ s: String) -> String { s.replacingOccurrences(of: "-", with: ".") }
    private func short(_ s: String) -> String { String(date(s).suffix(5)) }
    private var range: String {
        guard let first = report.days.first?.day else { return "截至 " + date(report.asOfDay) }
        return date(first) + " — " + date(report.asOfDay)
    }
    private var scope: String { report.historyComplete ? "全部记录" : "已同步区间" }
    private func hero(_ caption: String, _ value: String, _ detail: String) {
        label(caption, left, 345, 31, ink: accent)
        label(value, left-3, 396, 105, font: "AvenirNext-Bold", maxWidth: right-left, minScale: 0.58)
        label(detail, left, 553, 32, ink: .quiet)
    }
    private func chartTitle(_ title: String, _ annotation: String = "") {
        rule(left, 654, right, 654)
        label(title, left, 678, 34, font: "PingFangSC-Semibold", maxWidth: 470)
        if !annotation.isEmpty { label(annotation, 508, 686, 25, ink: .quiet, maxWidth: 500, align: 1) }
    }
    private func noData(_ message: String) {
        rule(left, 917, right, 917)
        label(message, left, 844, 36, ink: .quiet, maxWidth: right-left, align: 0.5)
    }

    func draw(code: CGImage) {
        fill(CGRect(x: 0, y: 0, width: width, height: height), .base)
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                 colors: [accent.cg(0.13), accent.cg(0)] as CFArray, locations: [0,1]) {
            context.drawRadialGradient(grad, startCenter: CGPoint(x: 1060, y: 50), startRadius: 0,
                                       endCenter: CGPoint(x: 1060, y: 50), endRadius: 790, options: [])
        }
        brand()
        let localDay = kind == .daily || kind == .dailyModels
        label(localDay ? date(report.selectedDay) : date(report.asOfDay), 630, 83, 32, ink: .quiet,
              font: "AvenirNext-DemiBold", maxWidth: 378, align: 1)
        rule(left, 153, right, 153)
        if kind != .overview { label(kind.title, left-2, 196, 81, font: "PingFangSC-Semibold") }
        switch kind {
        case .overview: overview(code: code); return
        case .journey: journey()
        case .heatmap: heatmap()
        case .models: models(selected: false)
        case .sources: sources()
        case .daily: daily()
        case .dailyModels: models(selected: true)
        case .peaks: peaks()
        case .weeks: weeks()
        case .streak: streak()
        case .composition: composition()
        }
        footer(code, partial: localDay ? report.selectedHasUnmeteredActivity : report.hasUnmeteredActivity)
    }

    private func brand() {
        // The amber dot matrix and five columns repeat the product's app icon.
        let shades = [0x49433F,0x9D5739,0xE18B49,0xEB9452,0xFAC986,
                      0xA55F37,0xF4944D,0x514B46,0xF1C487,0xD88242,
                      0x514B46,0xAF6C3D,0xEFC27F,0x514B46,0xAA6139].map { PosterInk(UInt32($0)) }
        for r in 0..<3 { for c in 0..<5 { dot(left+4+CGFloat(c*13), 70+CGFloat(r*11), 4, shades[r*5+c]) } }
        for (n, h) in [7,12,9,18,13].enumerated() {
            fill(CGRect(x: left+CGFloat(n*13), y: 118-CGFloat(h), width: 8, height: CGFloat(h)), .amber, radius: 2)
        }
        label("TokenAtlas", left+80, 69, 42, font: "AvenirNext-Bold", maxWidth: 420)
    }

    private func footer(_ code: CGImage, partial: Bool) {
        let marker = partial ? "仅含已计量用量 · UTC+8" : "本机已记录用量 · UTC+8"
        label(marker, left, 1150, 26, ink: .quiet)
        rule(left, 1210, right, 1210)
        label("TokenAtlas", left, 1255, 46, font: "AvenirNext-Bold", maxWidth: 600)
        label("扫码查看 GitHub 开源项目", left, 1324, 31, ink: .quiet, maxWidth: 650)
        drawQR(code, top: 1230, maxSide: 210)
    }

    private func drawQR(_ code: CGImage, top: CGFloat, maxSide: CGFloat) {
        let module = floor(maxSide / CGFloat(code.width + 8))
        let side = module * CGFloat(code.width)
        let outer = side + 8 * module
        let qrBox = CGRect(x: right-outer, y: top, width: outer, height: outer)
        fill(qrBox, .white)
        let dest = qrBox.insetBy(dx: 4*module, dy: 4*module)
        context.saveGState()
        context.interpolationQuality = .none
        context.translateBy(x: 0, y: dest.minY + dest.maxY); context.scaleBy(x: 1, y: -1)
        context.draw(code, in: dest)
        context.restoreGState()
    }

    private func trend(_ values: [Int64], start: String, end: String, axis: (Int64) -> String) {
        guard let highest = values.max(), highest > 0 else { noData("这个区间暂无可绘制的用量"); return }
        let x0: CGFloat = 80, x1: CGFloat = 824, y0: CGFloat = 772, y1: CGFloat = 1057
        for fraction: CGFloat in [0, 0.5, 1] {
            let y = y1-(y1-y0)*fraction
            rule(x0, y, x1, y, .line, weight: 1.5)
            let tick = fraction == 1 ? highest : fraction == 0 ? 0 : highest / 2
            label(axis(tick), x1+22, y-19, 24, ink: .quiet, maxWidth: right-x1-22)
        }
        let coords = values.enumerated().map { item -> CGPoint in
            let t = CGFloat(item.offset) / CGFloat(max(1, values.count-1))
            return CGPoint(x: x0+(x1-x0)*t, y: y1-(y1-y0)*CGFloat(Double(item.element)/Double(highest)))
        }
        let path = CGMutablePath()
        path.addLines(between: coords)
        let area = CGMutablePath()
        area.addPath(path); area.addLine(to: CGPoint(x: coords.last!.x, y: y1))
        area.addLine(to: CGPoint(x: coords[0].x, y: y1)); area.closeSubpath()
        context.saveGState()
        context.addPath(area); context.clip()
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                 colors: [accent.cg(0.46), accent.cg(0.035)] as CFArray, locations: [0,1]) {
            context.drawLinearGradient(grad, start: CGPoint(x: 0,y: y0), end: CGPoint(x: 0,y: y1), options: [])
        }
        context.restoreGState()
        context.setStrokeColor(accent.cg()); context.setLineWidth(6); context.addPath(path); context.strokePath()
        if let last = coords.last { dot(last.x,last.y,9,.base); dot(last.x,last.y,6,accent) }
        label(start, x0, y1+21, 26, ink: .quiet, maxWidth: 355)
        label(end, x1-350, y1+21, 26, ink: .quiet, maxWidth: 350, align: 1)
    }

    private func bars(_ rows: [PosterItem], total: Int64, empty: String) {
        let visible = Array(rows.filter { $0.tokens > 0 }.prefix(5))
        guard let highest = visible.map(\.tokens).max(), highest > 0 else { noData(empty); return }
        for (i, row) in visible.enumerated() {
            let y = 751 + CGFloat(i * 72)
            label(row.label, left, y, 31, maxWidth: 550)
            label(compact(row.tokens) + "  ·  " + percent(row.tokens, total),
                  608, y+2, 29, ink: i == 0 ? accent : .quiet, maxWidth: 400, align: 1)
            let track = CGRect(x: left, y: y+47, width: right-left, height: 9)
            fill(track, .panel, radius: 4.5)
            fill(CGRect(x: left, y: track.minY, width: max(2,track.width * CGFloat(Double(row.tokens)/Double(highest))),
                        height: track.height), palette[i % palette.count], radius: 4.5)
        }
    }

    private func donut(_ sourceRows: [PosterItem], total: Int64, center: String, empty: String) {
        let positive = sourceRows.filter { $0.tokens > 0 }
        guard !positive.isEmpty, total > 0 else { noData(empty); return }
        var slices = Array(positive.prefix(4))
        if positive.count > 4 {
            let rest = positive.dropFirst(4).reduce(Int64(0)) { $0 + $1.tokens }
            slices.append(PosterItem(label: "其他", tokens: rest))
        }
        let cx: CGFloat = 238, cy: CGFloat = 928, radius: CGFloat = 118
        let stroke: CGFloat = 51
        var angle = -CGFloat.pi / 2
        context.saveGState(); context.setLineWidth(stroke); context.setLineCap(.butt)
        for (i, item) in slices.enumerated() {
            let span = 2 * CGFloat.pi * CGFloat(Double(item.tokens) / Double(total))
            context.setStrokeColor(palette[i % palette.count].cg())
            context.beginPath()
            context.addArc(center: CGPoint(x: cx, y: cy), radius: radius, startAngle: angle,
                           endAngle: angle+span, clockwise: false)
            context.strokePath()
            angle += span
        }
        context.restoreGState()
        label(center, cx-radius+12, cy-23, 36, font: "PingFangSC-Semibold", maxWidth: (radius-12)*2, align: 0.5)
        let pitch: CGFloat = 63
        let top = cy - CGFloat(slices.count) * pitch / 2
        for (i, item) in slices.enumerated() {
            let y = top + CGFloat(i) * pitch
            dot(446, y+24, 8, palette[i % palette.count])
            label(item.label, 468, y+2, 30, maxWidth: 308)
            label(percent(item.tokens, total), 795, y, 33, font: "AvenirNext-DemiBold",
                  maxWidth: right-795, align: 1)
        }
    }

    private func journey() {
        let shown = report.coveredTotal
        hero(report.historyComplete ? "累计 Token" : "已同步区间 Token",
             compact(shown), "记录跨度 " + String(report.elapsedDays) + " 天  ·  " + exact(shown) + " Token")
        chartTitle(report.historyComplete ? "从 0 到今天" : "已同步区间的累计轨迹", range)
        guard let first = report.days.first, let last = report.days.last else {
            noData("还没有已计量的日期"); return
        }
        var sum: Int64 = 0
        let points = [Int64(0)] + report.days.map { sum += $0.tokens; return sum }
        trend(points, start: short(first.day) + " 起", end: short(last.day), axis: compact)
    }

    private func heatmap() {
        let displayed = Array(report.days.suffix(364))
        let active = displayed.filter { $0.tokens > 0 }.count
        let tiers = UsageRarity.positive
        let threshold = compact(UsageRarity.poor.minimumTokens)
        hero("图中有用量的日期", "\(active) 天", "每日一个色块，单日满 " + threshold + " Token 起评级")
        heatCell(CGRect(x: left, y: 612, width: 25, height: 20), tier: .none, radius: 3)
        label("0 Token", left+36, 605, 24, ink: .quiet, maxWidth: 138)
        heatCell(CGRect(x: left+186, y: 612, width: 25, height: 20), tier: .below, radius: 3)
        label("有用量但不足 " + threshold + "，未评级", left+222, 605, 24, ink: .quiet, maxWidth: 690)
        let bounds = displayed.first.map { short($0.day) + " — " + short(displayed.last!.day) } ?? ""
        chartTitle("每日用量", bounds)
        if displayed.isEmpty { noData("还没有已计量的日期") }
        else { drawHeat(displayed) }
        let pitch = (right-left)/CGFloat(tiers.count)
        for (i, tier) in tiers.enumerated() {
            let x = left+CGFloat(i)*pitch
            heatCell(CGRect(x: x, y: 1052, width: pitch-11, height: 13), tier: tier, radius: 3)
            label(tier.name, x, 1070, 26, maxWidth: pitch-8)
            label("≥" + compact(tier.minimumTokens), x, 1103, 24, ink: .quiet, maxWidth: pitch-8)
        }
    }
    private func heatCell(_ rect: CGRect, tier: UsageRarity, radius: CGFloat) {
        fill(rect, PosterInk(tier), radius: radius, alpha: CGFloat(tier.opacity))
    }
    private func drawHeat(_ days: [PosterDay]) {
        if days.count < 8 {
            let pitch = (right-left)/7
            for (i, day) in days.enumerated() {
                let x = left+CGFloat(i)*pitch
                heatCell(CGRect(x: x,y: 813,width: pitch-10,height: 106), tier: .forTokens(day.tokens), radius: 9)
                label(short(day.day), x, 938, 25, ink: .quiet, maxWidth: pitch-10, align: 0.5)
            }
            return
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8*3600)!
        let fields = days[0].day.split(separator: "-").compactMap { Int($0) }
        guard fields.count == 3,
              let first = cal.date(from: DateComponents(year: fields[0], month: fields[1], day: fields[2])) else { return }
        let offset = (cal.component(.weekday, from: first)+5)%7
        let cols = (offset + days.count + 6)/7
        let x0 = left+41, y0: CGFloat = 758
        let px = (right-x0)/CGFloat(cols), py: CGFloat = 40
        for (i, day) in days.enumerated() {
            let pos = i + offset
            let x = x0 + CGFloat(pos/7)*px, y = y0 + CGFloat(pos%7)*py
            let cell = CGRect(x: x,y: y,width: max(2,px-min(5,px*0.13)),height: 34)
            heatCell(cell, tier: .forTokens(day.tokens), radius: min(5,px/6))
        }
        for (n, char) in [(0,"一"),(3,"四"),(6,"日")] {
            label(char, left, y0+CGFloat(n)*py+4, 24, ink: .quiet, maxWidth: 32)
        }
    }

    private func models(selected: Bool) {
        let rows = selected ? report.selectedModels : report.models
        let total = selected ? report.selectedTotal : report.coveredTotal
        let measured = rows.filter { $0.tokens > 0 }
        let leader = measured.first { !$0.label.contains("未注明") && !$0.label.contains("未知")
            && !$0.label.contains("未标注") && !$0.label.contains("未分类") }
        let hasDate = !selected || report.selectedAvailable
        hero(selected ? "当日最常用的已知模型" : "最常用的已知模型",
             hasDate ? (leader?.label ?? "—") : "—",
             hasDate ? (leader.map { compact($0.tokens) + " Token  ·  占" + (selected ? "当日" : "区间") + "用量 " + percent($0.tokens,total) } ?? "暂无可归属的模型用量") : "所选日期尚无同步明细")
        chartTitle("模型用量排行", selected ? date(report.selectedDay) : scope + " · 前 5 项")
        bars(hasDate ? measured : [], total: total, empty: "暂无模型明细")
    }

    private func sources() {
        let rows = report.sources.filter { $0.tokens > 0 }
        hero("记录到的用量来源", "\(rows.count) 个",
             rows.first.map { $0.label + " 居首  ·  " + compact($0.tokens) + " Token" } ?? "尚无可归属的来源")
        chartTitle("来源占比", scope)
        donut(rows, total: report.coveredTotal, center: "来源", empty: "暂无来源用量")
    }
    private func daily() {
        let valid = report.selectedAvailable
        let total = report.selectedTotal
        hero("当日 Token", valid ? compact(total) : "—",
             valid ? exact(total) + " Token  ·  " + String(report.selectedSources.filter { $0.tokens > 0 }.count) + " 个来源" : "所选日期尚无同步明细")
        chartTitle("当日来源占比", date(report.selectedDay))
        donut(valid ? report.selectedSources : [], total: total, center: "当日", empty: valid ? "当天没有已计量的用量" : "暂无该日来源明细")
    }
    private func peaks() {
        let rows = report.peaks.filter { $0.tokens > 0 }
        hero("最高单日 Token", rows.first.map { compact($0.tokens) } ?? "—",
             rows.first.map { date($0.day) + "  ·  " + exact($0.tokens) + " Token" } ?? "暂无可比较的用量")
        chartTitle("单日峰值排行", scope + " · 前 5 天")
        bars(rows.map { PosterItem(label: date($0.day), tokens: $0.tokens) },
             total: report.coveredTotal, empty: "还没有已计量的日期")
    }

    private func weeks() {
        let recent = report.recentWeekTotal, last = report.previousWeekTotal
        var comparison = "上一周期数据不足"
        if report.weekComparisonAvailable {
            if last > 0 {
                let change = (Double(recent) - Double(last)) * 100 / Double(last)
                comparison = String(format: "比前 7 天 %+.1f%%", locale: Locale(identifier: "en_US_POSIX"), change)
            } else { comparison = "前 7 天已记录 0 Token" }
        }
        hero("近 7 天 Token", compact(recent), comparison)
        chartTitle("两周用量对比", report.weekComparisonAvailable ? "前 7 天 / 近 7 天" : "近 7 天")
        let new = report.recentWeek, old = report.weekComparisonAvailable ? report.previousWeek : []
        let ceiling = max(new.map(\.tokens).max() ?? 0, old.map(\.tokens).max() ?? 0)
        guard !new.isEmpty, ceiling > 0 else { noData("暂无可比较的周用量"); return }
        let pitch = (right-left)/CGFloat(max(7,new.count)), foot: CGFloat = 1018
        rule(left,foot,right,foot)
        for (i, point) in new.enumerated() {
            let x = left+CGFloat(i)*pitch+9
            let bw = (pitch-33)/2
            if i < old.count { barColumn(old[i].tokens, maxValue: ceiling, x: x, foot: foot, w: bw, h: 245, color: .quiet) }
            barColumn(point.tokens, maxValue: ceiling, x: x+bw+7, foot: foot, w: bw, h: 245, color: accent)
            label(short(point.day), x-4, foot+17, 24, ink: .quiet, maxWidth: pitch-17, align: 0.5)
        }
        if report.weekComparisonAvailable { dot(left+7, 1101, 7, .quiet); label("前 7 天",left+25,1084,25,ink:.quiet,maxWidth:200) }
        let key: CGFloat = report.weekComparisonAvailable ? 267 : left
        dot(key+7,1101,7,accent); label("近 7 天", key+25,1084,25,ink:accent,maxWidth:190)
    }
    private func barColumn(_ amount: Int64, maxValue: Int64, x: CGFloat, foot: CGFloat, w: CGFloat, h: CGFloat, color: PosterInk) {
        guard amount > 0 else { return }
        let value = max(2, h*CGFloat(Double(amount)/Double(maxValue)))
        fill(CGRect(x:x,y:foot-value,width:w,height:value),color,radius:min(6,value/2))
    }
    private func streak() {
        hero("最长连续使用", "\(report.longestStreak) 天",
             "当前连续 " + String(report.currentStreak) + " 天  ·  " + scope + "累计活跃 " + String(report.activeDays) + " 天")
        chartTitle("每日连续天数", "最近 28 天")
        var count: Int64 = 0
        let points = report.days.map { entry -> Int64 in count = entry.tokens > 0 ? count+1 : 0; return count }
        guard let start = report.days.suffix(28).first?.day, let end = report.days.last?.day else {
            noData("还没有活动记录"); return
        }
        trend(Array(points.suffix(28)), start: short(start), end: short(end), axis: { String($0)+" 天" })
    }
    private func composition() {
        let rows = report.tokenParts.filter { $0.tokens > 0 }
        let known = rows.filter { !$0.label.contains("未分类") }.reduce(Int64(0)) { $0 + $1.tokens }
        hero("可区分输入与输出的比例", percent(known, report.lifetime),
             compact(known) + " Token 有读写明细  ·  总计 " + compact(report.lifetime))
        chartTitle("Token 构成", "累计用量")
        donut(rows, total: report.lifetime, center: "构成", empty: "暂无 Token 构成明细")
    }
}

private extension PosterPage {
    // A continuous editorial layout. The historical plots and captions share
    // the same covered date range even when a phone only has part of the ledger.
    func overview(code: CGImage) {
        overviewOpening()
        overviewSources()
        overviewModels()
        overviewPeaks()
        overviewRhythm()
        overviewRecent()
        overviewFooter(code)
    }

    func section(_ title: String, at y: CGFloat, note: String) {
        rule(left,y,right,y)
        label(title,left,y+32,54,font:"PingFangSC-Semibold",maxWidth:545)
        label(note,620,y+58,29,ink:.quiet,maxWidth:right-620,align:1)
    }

    func percentFraction(_ fraction: Double?) -> String {
        guard let fraction, fraction.isFinite else { return "—" }
        if fraction > 0 && fraction < 0.001 { return "<0.1%" }
        return String(format:"%.1f%%",locale:Locale(identifier:"en_US_POSIX"),100*fraction)
            .replacingOccurrences(of:".0%",with:"%")
    }

    func overviewOpening() {
        label("我的 AI 使用报告",left-3,198,87,font:"PingFangSC-Semibold",minScale:0.75)
        let interval = report.firstDay == nil ? "截至 " + date(report.asOfDay) : range
        label(interval + "   ·   " + scope,left,320,31,ink:.quiet)
        label("累计消耗 · Token",left,418,36,ink:.amber)
        label(compact(report.lifetime),left-6,465,130,font:"AvenirNext-Bold",minScale:0.62)
        label(exact(report.lifetime) + " Token",left,645,34,ink:.quiet,font:"AvenirNext-DemiBold")

        let title = report.historyComplete ? "从零开始的累计曲线" : "已同步区间的累计曲线"
        label(title,left,731,36,font:"PingFangSC-Semibold",maxWidth:565)
        label(report.historyComplete ? "记录跨度 " + String(report.elapsedDays) + " 天" : "区间 " + compact(report.coveredTotal) + " Token",
              600,734,30,ink:.cyan,maxWidth:right-600,align:1)
        let graph = CGRect(x:left+4,y:804,width:right-left-8,height:128)
        if report.coveredTotal > 0, let first = report.firstDay {
            var counter: Int64 = 0
            let values = [Int64(0)] + report.days.map { counter += $0.tokens; return counter }
            overviewCurve(values, in: graph)
            label(date(first),left,951,28,ink:.quiet,maxWidth:330)
            label(date(report.asOfDay),right-325,951,28,ink:.quiet,maxWidth:325,align:1)
            if let last = report.overview.milestones.last {
                label(date(last.day) + "   累计首次达到 " + compact(last.tokens) + " Token",left,1013,30,ink:.amber)
            }
        } else {
            rule(graph.minX,graph.maxY,graph.maxX,graph.maxY)
            label("等待第一份逐日用量记录",left,851,34,ink:.quiet,maxWidth:right-left,align:0.5)
        }
    }

    func overviewCurve(_ values: [Int64], in rect: CGRect) {
        guard let high = values.last, high > 0, values.count > 1 else { return }
        for part: CGFloat in [0,0.5,1] {
            let y = rect.maxY-part*rect.height
            rule(rect.minX,y,rect.maxX,y,.line,weight:1)
        }
        let path = CGMutablePath()
        for (i,value) in values.enumerated() {
            let p = CGPoint(x:rect.minX+CGFloat(i)*rect.width/CGFloat(values.count-1),
                            y:rect.maxY-CGFloat(Double(value)/Double(high))*rect.height)
            if i == 0 { path.move(to:p) } else { path.addLine(to:p) }
        }
        let area = CGMutablePath()
        area.addPath(path); area.addLine(to:CGPoint(x:rect.maxX,y:rect.maxY)); area.closeSubpath()
        context.saveGState()
        context.addPath(area); context.clip()
        if let grad = CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),
                                 colors:[PosterInk.cyan.cg(0.34),PosterInk.cyan.cg(0.03)] as CFArray,locations:[0,1]) {
            context.drawLinearGradient(grad,start:CGPoint(x:rect.midX,y:rect.minY),
                                       end:CGPoint(x:rect.midX,y:rect.maxY),options:[])
        }
        context.restoreGState()
        context.setLineWidth(6); context.setStrokeColor(PosterInk.cyan.cg()); context.addPath(path); context.strokePath()
        dot(rect.maxX,rect.minY,10,.base); dot(rect.maxX,rect.minY,7,.cyan)
    }

    func overviewSources() {
        section("用量来自哪里",at:1090,note:"\(report.sources.count) 个来源")
        let codex = report.overview.codexTokens
        label(report.historyComplete ? "Codex 累计用量" : "Codex 已同步用量",left,1225,35,ink:.cyan)
        label(compact(codex),left-2,1270,76,font:"AvenirNext-DemiBold",maxWidth:560)
        label(report.historyComplete ? "占累计用量" : "占已同步用量",626,1225,31,ink:.quiet,maxWidth:382,align:1)
        label(percent(codex,report.coveredTotal),630,1275,65,ink:.cyan,font:"AvenirNext-DemiBold",maxWidth:378,align:1)

        var ordered = report.sources.filter { $0.label == "Codex" }
        ordered += report.sources.filter { $0.label != "Codex" }
        var visible = Array(ordered.prefix(4))
        if ordered.count > 4 {
            visible = Array(ordered.prefix(3))
            visible.append(PosterItem(label:"其他来源",tokens:ordered.dropFirst(3).reduce(0) { $0+$1.tokens }))
        }
        let colors: [PosterInk] = [.cyan,.amber,.blue,.quiet]
        strip(visible,total:report.coveredTotal,colors:colors,at:1410)
        if visible.isEmpty { label("尚未记录来源用量",left,1475,32,ink:.quiet); return }
        for (i,source) in visible.enumerated() {
            let x = left + CGFloat(i%2)*487, y: CGFloat = 1471 + CGFloat(i/2)*72
            dot(x+8,y+19,7,colors[i])
            label(source.label,x+28,y,31,maxWidth:244)
            label(compact(source.tokens),x+270,y,31,ink:.quiet,maxWidth:175,align:1)
        }
    }

    func strip(_ rows: [PosterItem], total: Int64, colors: [PosterInk], at y: CGFloat) {
        let track = CGRect(x:left,y:y,width:right-left,height:26)
        fill(track,.panel,radius:8)
        guard total > 0 else { return }
        var sum: Int64 = 0
        context.saveGState()
        context.addPath(CGPath(roundedRect:track,cornerWidth:8,cornerHeight:8,transform:nil)); context.clip()
        for (i,row) in rows.enumerated() where row.tokens > 0 {
            let start = CGFloat(Double(sum)/Double(total)); sum += row.tokens
            let end = CGFloat(Double(sum)/Double(total))
            context.setFillColor(colors[i % colors.count].cg())
            context.fill(CGRect(x:left+start*track.width,y:y,width:(end-start)*track.width,height:track.height))
        }
        context.restoreGState()
    }

    func overviewModels() {
        let data = report.overview
        section("模型偏好",at:1648,note:"\(data.identifiedModelCount) 个可识别模型")
        let a = data.volumeLeader, b = data.frequencyLeader
        let sharedLeader = a != nil && a?.model == b?.model
        if sharedLeader, let leader = a {
            label("用量和使用天数双双居首",left,1780,32,ink:.amber)
            label(leader.model,left,1831,76,font:"AvenirNext-DemiBold",minScale:0.60)
            label("累计 " + compact(leader.tokens) + " Token",left,1942,35,ink:.amber,maxWidth:480)
            label("活跃 " + String(leader.days) + " 天",572,1942,35,ink:.cyan,maxWidth:right-572)
        } else {
            overviewMetric(x:left,y:1780,w:442,caption:"累计 Token 最多",value:a?.model ?? "—",
                           detail:a.map { compact($0.tokens) + " Token" } ?? "暂无模型明细",ink:.amber)
            rule(535,1792,535,1999)
            overviewMetric(x:567,y:1780,w:441,caption:"使用天数最多",value:b?.model ?? "—",
                           detail:b.map { "\($0.days) 个活跃日" } ?? "暂无模型明细",ink:.cyan)
        }
        label("同一天跨来源使用同一模型，按一天计算。",left,2029,30,ink:.quiet)
        label(sharedLeader ? "其他已识别模型的用量" : "已识别模型用量排行",left,2111,34,font:"PingFangSC-Semibold",maxWidth:530)
        label("不含自动审核、路由及未注明模型",510,2117,26,ink:.quiet,maxWidth:right-510,align:1)
        let ranking = Array(data.modelRanking.dropFirst(sharedLeader ? 1 : 0).prefix(3))
        guard let first = ranking.first, first.tokens > 0 else {
            label(sharedLeader ? "已识别用量均来自上方模型" : "暂无可排行的模型",left,2210,32,ink:.quiet); return
        }
        for (i,row) in ranking.enumerated() {
            let y = 2177 + CGFloat(i)*80
            label(row.model,left,y,35,maxWidth:480)
            label(compact(row.tokens) + "   ·   " + String(row.days) + " 天",560,y+3,31,ink:.quiet,maxWidth:448,align:1)
            let w = (right-left)*CGFloat(Double(row.tokens)/Double(first.tokens))
            fill(CGRect(x:left,y:y+53,width:right-left,height:7),.panel,radius:3)
            fill(CGRect(x:left,y:y+53,width:max(2,w),height:7),.amber,radius:3,alpha:i==0 ? 1 : 0.70)
        }
    }

    func overviewMetric(x:CGFloat,y:CGFloat,w:CGFloat,caption:String,value:String,detail:String,ink:PosterInk) {
        label(caption,x,y,32,ink:ink,maxWidth:w)
        label(value,x,y+57,64,font:"AvenirNext-DemiBold",maxWidth:w,minScale:0.54)
        label(detail,x,y+151,32,ink:.quiet,maxWidth:w,minScale:0.80)
    }

    func overviewPeaks() {
        section("高峰时刻",at:2450,note:scope)
        let peak = report.peaks.first, model = report.overview.modelPeak
        overviewMetric(x:left,y:2577,w:442,caption:"单日总峰值 · Token",value:peak.map { compact($0.tokens) } ?? "—",
                       detail:peak.map { date($0.day) } ?? "暂无单日用量",ink:.amber)
        rule(535,2589,535,2794)
        overviewMetric(x:567,y:2577,w:441,caption:"单模型日峰值 · Token",value:model.map { compact($0.tokens) } ?? "—",
                       detail:model.map { $0.model } ?? "暂无可识别模型",ink:.cyan)
        if let model { label(date(model.day),567,2768,26,ink:.quiet,maxWidth:441) }
        let days = report.days
        label("每日用量的起伏",left,2844,35,font:"PingFangSC-Semibold",maxWidth:560)
        let count = min(days.count,78)
        let annotation = days.count > count ? "按时间分段，取段内最高日" : "每柱一天"
        label(annotation,600,2849,28,ink:.quiet,maxWidth:408,align:1)
        let foot: CGFloat = 3050
        rule(left,foot,right,foot)
        guard count > 0, let maximum = peak?.tokens, maximum > 0 else {
            label("暂无可绘制的高峰记录",left,2933,32,ink:.quiet); return
        }
        for i in 0..<count {
            let begin = i*days.count/count, end = (i+1)*days.count/count
            let maxDay = days[begin..<end].map(\.tokens).max() ?? 0
            let pitch = (right-left)/CGFloat(count)
            barColumn(maxDay,maxValue:maximum,x:left+CGFloat(i)*pitch,foot:foot,w:min(72,pitch*0.76),h:130,
                      color:maxDay == maximum ? .amber : .cyan)
        }
        label(short(days[0].day),left,3062,26,ink:.quiet,maxWidth:235)
        label(short(days[days.count-1].day),right-235,3062,26,ink:.quiet,maxWidth:235,align:1)
        if let concentration = report.overview.topFiveDayShare {
            let n = min(5,report.activeDays)
            label("用量最高的 " + String(n) + " 天，合计占区间用量 " + percentFraction(concentration),
                  left,3122,31,ink:.light)
        }
    }

    func overviewRhythm() {
        section("使用节奏",at:3220,note:"记录跨度 \(report.elapsedDays) 天")
        let data = report.overview
        label("最长连续使用",left,3363,35,ink:.amber,maxWidth:403)
        label(String(report.longestStreak) + " 天",left-2,3412,89,font:"AvenirNext-DemiBold",maxWidth:421)
        let period = data.longestRun.map { date($0.start) + " — " + date($0.end) } ?? "尚无连续使用记录"
        label(period,left,3536,31,ink:.quiet,maxWidth:right-left)
        rule(555,3371,555,3519)
        label("当前连续",599,3367,31,ink:.quiet,maxWidth:374)
        label(String(report.currentStreak) + " 天",599,3426,60,font:"AvenirNext-DemiBold",maxWidth:374)
        rule(left,3616,right,3616)
        let values = [(String(report.activeDays)+" 天","累计活跃"),
                      (percentFraction(data.activeRate),"活跃日占比"),
                      (data.medianActiveTokens.map(compact) ?? "—","活跃日用量中位数")]
        let column = (right-left)/3
        for (i,pair) in values.enumerated() {
            let x=left+CGFloat(i)*column
            label(pair.0,x,3659,47,ink:i==1 ? .cyan : .light,font:"AvenirNext-DemiBold",maxWidth:column-14)
            label(pair.1,x,3731,29,ink:.quiet,maxWidth:column-14)
        }
        if let mean = data.meanActiveTokens {
            label("活跃日平均使用 " + compact(mean) + " Token。",left,3820,31,ink:.quiet)
        }
    }

    func overviewRecent() {
        section("最近七天",at:3932,note:"截至 " + date(report.asOfDay))
        label(compact(report.recentWeekTotal),left,4053,70,font:"AvenirNext-DemiBold",maxWidth:460)
        label(report.historyComplete ? "近七天用量（含今天）" : "已同步的近七天用量",left,4146,29,ink:.quiet,maxWidth:420)
        let old = report.previousWeekTotal
        let comparison: String
        if !report.weekComparisonAvailable { comparison = "两段日期明细未齐" }
        else if old == 0 { comparison = "上个七天已记录 0 Token" }
        else {
            let delta = (Double(report.recentWeekTotal)/Double(old)-1)*100
            comparison = String(format:"较前七天 %+.1f%%",locale:Locale(identifier:"en_US_POSIX"),delta)
        }
        label(comparison,520,4084,36,ink:.cyan,maxWidth:right-520,align:1)
        label("今天的用量截至快照时刻",520,4146,27,ink:.quiet,maxWidth:right-520,align:1)
        label("累计 Token 构成",left,4229,33,font:"PingFangSC-Semibold",maxWidth:490)
        let palette: [PosterInk] = [.amber,.cyan,.blue,.quiet]
        strip(report.tokenParts,total:report.lifetime,colors:palette,at:4291)
        let slots = (right-left)/4
        for (i,part) in report.tokenParts.prefix(4).enumerated() {
            let x=left+CGFloat(i)*slots
            dot(x+6,4351,6,palette[i])
            label(part.label,x+23,4334,26,ink:.quiet,maxWidth:slots-23)
            label(percent(part.tokens,report.lifetime),x+23,4375,34,font:"AvenirNext-DemiBold",maxWidth:slots-23)
        }
    }

    func overviewFooter(_ code: CGImage) {
        rule(left,4464,right,4464)
        label("TokenAtlas",left,4527,54,font:"AvenirNext-Bold",maxWidth:610)
        label("github.com/Xzhisan/TokenAtlas",left,4620,35,ink:.cyan,font:"AvenirNext-DemiBold",maxWidth:605)
        let coverage = report.hasUnmeteredActivity ? "仅含已确认的 Token · UTC+8" : "本机已计量用量 · UTC+8"
        label(coverage,left,4692,27,ink:.quiet,maxWidth:590)
        drawQR(code,top:4490,maxSide:285)
    }
}
