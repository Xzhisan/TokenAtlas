import SwiftUI
#if !USAGE_WIDGET
import AppKit
#endif

struct SliceShape: Shape {
    let start: Double, end: Double
    static let hole = 0.55

    func path(in rect: CGRect) -> Path {
        let r = min(rect.width, rect.height) / 2
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let a = Angle.degrees(start * 360 - 90), b = Angle.degrees(end * 360 - 90)
        var p = Path()
        p.addArc(center: center, radius: r, startAngle: a, endAngle: b, clockwise: false)
        p.addArc(center: center, radius: r * Self.hole, startAngle: b, endAngle: a, clockwise: true)
        p.closeSubpath()
        return p
    }
}

struct SourceShare: Identifiable {
    let id: PlatformID
    let amount: Int64
    let dayTotal: Int64
    let start: Double, end: Double
    let models: [ModelAmount]

    var dayShare: String { percent(amount, dayTotal) }

    func countLabel(_ count: Int64) -> String {
        count.formatted() + " Token (" + percent(count, dayTotal) + ")"
    }

    var help: String {
        ([id.name + " · " + countLabel(amount)] + models.map { $0.id + "　" + countLabel($0.value) })
            .joined(separator: "\n")
    }
}

struct ShareData {
    let dayKey: String
    let sources: [SourceShare]

    init(snapshot: Snapshot, day: Date) {
        dayKey = Calendar8.key(day)
        let amounts = snapshot.sources(on: day).map { ($0, snapshot.amount($0, on: day)) }
        let total = snapshot.total(on: dayKey)
        guard total > 0 else { sources = []; return }
        var used: Int64 = 0
        sources = amounts.map { source, amount in
            let models = snapshot.breakdown(source, on: day)
            let start = Double(used) / Double(total)
            used += amount
            return SourceShare(id: source, amount: amount, dayTotal: total,
                               start: start, end: Double(used) / Double(total), models: models)
        }
    }

    func source(at point: CGPoint, edge: CGFloat) -> PlatformID? {
        let r = edge / 2, x = point.x - r, y = point.y - r
        let distance = hypot(x, y)
        guard r > 0, distance <= r, distance >= r * SliceShape.hole else { return nil }
        let angle = (atan2(y, x) / (2 * .pi) + 1.25).truncatingRemainder(dividingBy: 1)
        return sources.first { angle < $0.end }?.id
    }
}

struct ShareView: View {
    let data: ShareData
    @Binding var page: Int
    var detailSource: PlatformID? = nil
    var modelPage = 0

    #if !USAGE_WIDGET
    @State private var inspection = ShareInspectionState()

    private func highlight(_ id: PlatformID?, from hit: ShareHit) {
        var next = inspection
        next.hover(id, from: hit)
        if next != inspection { inspection = next }
    }
    #endif

    var body: some View {
        Group {
            if data.sources.isEmpty {
                Text("当日暂无记录").font(.caption).foregroundStyle(Ink.mute)
            } else {
                #if USAGE_WIDGET
                if let source = data.sources.first(where: { $0.id == detailSource }) {
                    widgetDetails(source)
                } else {
                    overview
                }
                #else
                overview
                #endif
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var overview: some View {
        GeometryReader { geo in
            let edge = max(1, min(64, geo.size.height, geo.size.width * 0.26))
            let columns = data.sources.count > 3 && geo.size.width - edge > 325 ? 2 : 1
            let rows = max(1, Int(geo.size.height / 16))
            let capacity = rows * columns
            let pages = max(1, (data.sources.count + capacity - 1) / capacity)
            let current = min(max(0, page), pages - 1)
            let visible = data.sources.dropFirst(current * capacity).prefix(capacity)
            HStack(spacing: 8) {
                ZStack {
                    ring(edge: edge)
                    if pages > 1 {
                        let next = (current + 1) % pages
                        UsageControl(option: "share-page-" + String(next), action: { page = next }) {
                            Text("\(current + 1)/\(pages)").font(.system(size: 8)).monospacedDigit()
                                .frame(width: edge * 0.5, height: edge * 0.5).contentShape(Circle())
                        }
                        .accessibilityLabel("来源第 \(current + 1) 页，共 \(pages) 页，下一页")
                        .accessibilityIdentifier("share-source-next")
                    }
                }
                VStack(spacing: 2) {
                    ForEach(Array(stride(from: visible.startIndex, to: visible.endIndex, by: columns)), id: \.self) { i in
                        HStack(spacing: 8) {
                            ForEach(i..<min(i + columns, visible.endIndex), id: \.self) { j in
                                legend(visible[j])
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func ring(edge: CGFloat) -> some View {
        ZStack {
            ForEach(data.sources) { source in
                let wedge = SliceShape(start: source.start, end: source.end)
                #if USAGE_WIDGET
                modelButton(source, id: "share-sector-") {
                    wedge.fill(source.id.tint).contentShape(wedge)
                }
                .contentShape(wedge)
                #else
                wedge.fill(source.id.tint)
                    .accessibilityHidden(true)
                if inspection.shown == source.id {
                    wedge.stroke(Ink.text, lineWidth: 1).allowsHitTesting(false)
                }
                #endif
            }
        }
        .frame(width: edge, height: edge)
        #if !USAGE_WIDGET
        .overlay {
            SectorPointer(sourceAt: { data.source(at: $0, edge: edge) },
                          highlight: { highlight($0, from: .ring) }, activate: { inspection.togglePin($0) })
                .accessibilityHidden(true)
        }
        .anchorPreference(key: ShareInspectionKey.self, value: .bounds) { anchor in
            guard let source = data.sources.first(where: { $0.id == inspection.shown }) else { return nil }
            return ShareInspection(source: source, anchor: anchor, pinned: inspection.pinned != nil, close: { inspection.clear() })
        }
        #endif
    }

    private func legend(_ source: SourceShare) -> some View {
        let row = HStack(spacing: 4) {
            Circle().fill(source.id.tint).frame(width: 6, height: 6)
            Text(verbatim: source.id.name).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 2)
            Text(verbatim: compact(source.amount)).monospacedDigit().fixedSize()
            Text(verbatim: source.dayShare).monospacedDigit().foregroundStyle(Ink.mute)
                .frame(minWidth: 33, alignment: .trailing)
        }.font(.system(size: 11)).frame(maxWidth: .infinity).frame(height: 14).contentShape(Rectangle())
        #if USAGE_WIDGET
        return modelButton(source, id: "share-source-") { row }
        #else
        return Button { inspection.togglePin(source.id) } label: { row }
            .buttonStyle(.plain)
            .onHover { inside in
                highlight(inside ? source.id : nil, from: .legend(source.id))
            }
            .accessibilityLabel(Text(verbatim: source.id.name + " " + source.countLabel(source.amount)))
            .accessibilityHint("查看各模型用量及其占当日总量的比例")
            .accessibilityIdentifier("share-source-" + source.id.rawValue)
        #endif
    }

    #if USAGE_WIDGET
    private func modelButton<Label: View>(_ source: SourceShare, id: String,
                                           @ViewBuilder label: @escaping () -> Label) -> some View {
        UsageControl(option: "models-" + data.dayKey + "/" + source.id.rawValue, action: {}, label: label)
            .help(Text(verbatim: source.help))
            .accessibilityLabel(Text(verbatim: source.id.name + " " + source.countLabel(source.amount)))
            .accessibilityHint(Text(verbatim: source.help))
            .accessibilityIdentifier(id + source.id.rawValue)
    }

    private func widgetDetails(_ source: SourceShare) -> some View {
        GeometryReader { geo in
            let stacked = geo.size.width < 235
            let capacity = stacked ? min(5, max(1, Int((geo.size.height - 30) / 34))) : 5
            let pages = max(1, (source.models.count + capacity - 1) / capacity)
            let current = min(max(0, modelPage), pages - 1)
            let rows = source.models.dropFirst(current * capacity).prefix(capacity)
            let rowHeight = (geo.size.height - (stacked ? 30 : 18)) / CGFloat(max(1, rows.count))
            let fontSize = min(10, max(7, rowHeight / (stacked ? 3.4 : 1.4)))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 3) {
                    Button(intent: SelectUsage(value: "models-back")) {
                        if stacked {
                            Image(systemName: "chevron.left").frame(minWidth: 16, minHeight: 14)
                        } else {
                            Label("来源", systemImage: "chevron.left").frame(minWidth: 36, minHeight: 14)
                        }
                    }.buttonStyle(.plain).foregroundStyle(Ink.mute).accessibilityIdentifier("share-model-back")
                        .accessibilityLabel("返回来源")
                    Text(source.id.name).fontWeight(.semibold).lineLimit(1)
                        .accessibilityIdentifier("share-model-title-" + source.id.rawValue)
                    Spacer(minLength: 2)
                    if !stacked {
                        Text(verbatim: source.countLabel(source.amount)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1)
                    }
                    if pages > 1 {
                        Button(intent: SelectUsage(value: "models-page-" + String((current + 1) % pages))) {
                            Text("\(current + 1)/\(pages) ›").frame(minWidth: 30, minHeight: 14)
                        }.buttonStyle(.plain).accessibilityLabel("下一页模型").accessibilityIdentifier("share-model-next")
                    }
                }.font(.system(size: 10))
                if stacked {
                    Text(verbatim: source.countLabel(source.amount)).font(.system(size: 10, weight: .semibold))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                }
                let rowLayout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                                        : AnyLayout(HStackLayout(spacing: 5))
                ForEach(rows) { model in
                    rowLayout {
                        Text(verbatim: model.id).allowsTightening(true).minimumScaleFactor(stacked ? 0.8 : 0.65)
                            .lineLimit(stacked ? 2 : 1).frame(maxWidth: .infinity, alignment: .leading)
                        Text(verbatim: source.countLabel(model.value)).monospacedDigit()
                            .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.8).layoutPriority(1)
                    }
                    .font(.system(size: fontSize))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(Text(verbatim: model.id + " " + source.countLabel(model.value)))
                    .accessibilityIdentifier("usage-model-" + source.id.rawValue + "-" + model.id)
                }
            }
        }
    }
    #endif
}

#if !USAGE_WIDGET
enum ShareHit: Equatable {
    case ring, legend(PlatformID)
}

struct ShareInspectionState: Equatable {
    private var hovered: PlatformID?
    private var origin: ShareHit?
    private(set) var pinned: PlatformID?
    var shown: PlatformID? { pinned ?? hovered }

    mutating func hover(_ id: PlatformID?, from area: ShareHit) {
        if let id {
            hovered = id
            origin = area
        } else if origin == area {
            // AppKit may deliver the previous area's exit after the next area's entry.
            hovered = nil
            origin = nil
        }
    }

    mutating func togglePin(_ id: PlatformID) { pinned = pinned == id ? nil : id }
    mutating func clear() { self = Self() }
}

/// Tracks a passive (non-key) desktop window as well as the main app, with the same
/// top-left coordinate space used by SliceShape and ShareData.source(at:edge:).
private struct SectorPointer: NSViewRepresentable {
    let sourceAt: (CGPoint) -> PlatformID?
    let highlight: (PlatformID?) -> Void
    let activate: (PlatformID) -> Void

    func makeNSView(context: Context) -> TrackingView { TrackingView() }
    func updateNSView(_ view: TrackingView, context: Context) {
        view.handlers = self
    }

    final class TrackingView: NSView {
        var handlers: SectorPointer?
        private var area: NSTrackingArea?
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            if let area { removeTrackingArea(area) }
            super.updateTrackingAreas()
            let updated = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseMoved, .mouseEnteredAndExited],
                                         owner: self, userInfo: nil)
            addTrackingArea(updated)
            area = updated
        }

        override func mouseEntered(with event: NSEvent) { update(event) }
        override func mouseMoved(with event: NSEvent) { update(event) }
        override func mouseExited(with event: NSEvent) { handlers?.highlight(nil) }
        // Consume the press here so the matching release stays with the ring.
        override func mouseDown(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) {
            if let id = handlers?.sourceAt(convert(event.locationInWindow, from: nil)) { handlers?.activate(id) }
        }

        private func update(_ event: NSEvent) {
            guard let handlers else { return }
            handlers.highlight(handlers.sourceAt(convert(event.locationInWindow, from: nil)))
        }
    }
}

private struct ShareInspection {
    let source: SourceShare
    let anchor: Anchor<CGRect>
    let pinned: Bool
    let close: () -> Void
}

private struct ShareInspectionKey: PreferenceKey {
    static var defaultValue: ShareInspection? { nil }
    static func reduce(value: inout ShareInspection?, nextValue: () -> ShareInspection?) {
        if let next = nextValue() { value = next }
    }
}

extension View {
    func shareInspectionOverlay() -> some View {
        overlayPreferenceValue(ShareInspectionKey.self) { tip in
            if let tip {
                GeometryReader { geo in
                    let anchor = geo[tip.anchor]
                    let (frame, scrolls) = inspectionLayout(around: anchor, in: geo.size, source: tip.source)
                    ShareInspectorCard(tip: tip, scrolls: scrolls)
                        .frame(width: frame.width, height: frame.height)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Ink.bg))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Ink.mute.opacity(0.5)))
                        .shadow(radius: 5)
                        .offset(x: frame.minX, y: frame.minY)
                        .allowsHitTesting(tip.pinned)
                }
            }
        }
    }
}

/// Prefer the side of the donut on a wide panel. In a narrow window, place the
/// card above or below it so the user can still see and point at every sector.
private func inspectionLayout(around anchor: CGRect, in size: CGSize, source: SourceShare) -> (CGRect, Bool) {
    let margin: CGFloat = 4, gap: CGFloat = 6
    let width = max(1, min(330, size.width - 2 * margin))
    let font = NSFont.systemFont(ofSize: 11)
    let countFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    let rowsHeight = source.models.reduce(CGFloat.zero) { height, model in
        let countWidth = (source.countLabel(model.value) as NSString).size(withAttributes: [.font: countFont]).width
        let available = max(10, width - 26 - ceil(countWidth))
        let name = (model.id as NSString).boundingRect(with: CGSize(width: available, height: .greatestFiniteMagnitude),
                                                        options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                        attributes: [.font: font])
        return height + max(19, ceil(name.height) + 2)
    }
    let desired = max(54, 50 + rowsHeight)
    let maximum = max(1, size.height - 2 * margin)
    let left = anchor.minX - gap - width
    let right = anchor.maxX + gap
    if left >= margin || right + width <= size.width - margin {
        let height = min(desired, maximum)
        return (CGRect(x: left >= margin ? left : right,
                      y: max(margin, min(anchor.midY - height / 2, size.height - height - margin)),
                      width: width, height: height), desired > height)
    }
    let above = anchor.minY - gap - margin, below = size.height - anchor.maxY - gap - margin
    let height = min(desired, max(1, max(above, below)))
    return (CGRect(x: max(margin, min(anchor.midX - width / 2, size.width - width - margin)),
                  y: above >= below ? anchor.minY - gap - height : anchor.maxY + gap,
                  width: width, height: height), desired > height)
}

private struct ShareInspectorCard: View {
    let tip: ShareInspection
    let scrolls: Bool

    var body: some View {
        let source = tip.source
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Circle().fill(source.id.tint).frame(width: 7, height: 7)
                Text(source.id.name).fontWeight(.semibold)
                Spacer(minLength: 2)
                Text(verbatim: source.countLabel(source.amount)).fontWeight(.semibold).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1)
                if tip.pinned {
                    Button(action: tip.close) { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("关闭模型明细")
                }
            }
            Divider()
            if scrolls {
                ScrollView { modelRows }
                if !tip.pinned { Text("点按圆环可固定并滚动").font(.caption2).foregroundStyle(Ink.mute) }
            } else {
                modelRows
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 11)).foregroundStyle(Ink.text).padding(9)
        .accessibilityIdentifier("share-hover-" + source.id.rawValue)
    }

    private var modelRows: some View {
        VStack(spacing: 0) {
            ForEach(tip.source.models) { model in
                HStack(spacing: 6) {
                    Text(verbatim: model.id).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: tip.source.countLabel(model.value)).monospacedDigit().fixedSize()
                }
                .frame(minHeight: 19)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("share-model-" + model.id)
            }
        }
    }
}
#endif

func detailURL(_ date: Date, _ agent: PlatformID?) -> URL {
    URL(string: "tokenatlas://day/" + Calendar8.key(date) + (agent.map { "?agent=" + $0.rawValue } ?? ""))!
}
