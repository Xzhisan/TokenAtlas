import AppIntents
import WidgetKit
import SwiftUI

struct RefreshPhoneUsage: AppIntent {
    static var title: LocalizedStringResource = "更新 Agent 用量"
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult {
        _ = try await PhoneSync.refresh()
        WidgetCenter.shared.reloadTimelines(ofKind: "TokenAtlasPhoneWidget")
        return .result()
    }
}

private struct UsageEntry: TimelineEntry {
    let date: Date
    let data: PhoneSnapshot?
}

private struct UsageFeed: TimelineProvider {
    func placeholder(in context: Context) -> UsageEntry { UsageEntry(date: Date(), data: nil) }
    func getSnapshot(in context: Context, completion: @escaping (UsageEntry) -> Void) {
        Task {
            let data = await PhoneSync.cachedAsync()
            completion(UsageEntry(date: Date(), data: data))
        }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<UsageEntry>) -> Void) {
        Task {
            let data: PhoneSnapshot?
            if PhoneSync.supportsAutomaticCloud || PhoneSync.hasSelectedFolder, let fresh = try? await PhoneSync.refresh() {
                data = fresh
            } else {
                data = await PhoneSync.cachedAsync()
            }
            let now = Date()
            let next = now.addingTimeInterval(3600)
            let quotas = data?.liveQuotas(at: now) ?? []
            let expiries = quotas.flatMap { quota in
                quota.accounts.isEmpty ? [quota.reset ?? quota.observed + 7 * 86400] : quota.accounts.map(\.reset)
            }.map(Date.init(timeIntervalSince1970:)).filter { $0 > now && $0 < next }
            let samples = quotas.map { $0.accounts.map(\.observed).min() ?? $0.observed }
            let deadlines = expiries + QuotaClock.freshnessTicks(from:now,until:next,observations:samples)
            let entries = ([now] + Set(deadlines).sorted()).map { UsageEntry(date: $0, data: data) }
            completion(Timeline(entries: entries, policy: .after(next)))
        }
    }
}

private struct PhoneWidgetFace: View {
    @Environment(\.widgetFamily) private var family
    let entry: UsageEntry
    private var small: Bool { family == .systemSmall }
    private var syncButton: some View {
        Button(intent: RefreshPhoneUsage()) {
            Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .semibold))
                .frame(width: 27, height: 27).background(PhoneInk.track, in: Circle())
        }.buttonStyle(.plain).accessibilityLabel("从 iCloud 更新")
    }

    var body: some View {
        Group {
            if let data = entry.data {
                if small { compactCard(data) } else { largeCard(data) }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "icloud.and.arrow.down").font(.title2).foregroundStyle(PhoneInk.mint)
                    Label("连接 Mac 用量", systemImage: "chevron.right").font(.headline)
                    Text(PhoneSync.supportsAutomaticCloud ? "轻点检查 iCloud 的最新快照" : "轻点选择 iCloud 同步文件夹").font(.caption).foregroundStyle(PhoneInk.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .foregroundStyle(PhoneInk.text)
        .containerBackground(PhoneInk.background, for: .widget)
        .widgetURL(entry.data == nil ? PhoneLink.connect : PhoneLink.home)
    }

    private func header(_ data: PhoneSnapshot) -> some View {
        HStack(alignment: .top, spacing: 3) {
            Link(destination:PhoneLink.composition) { VStack(alignment: .leading, spacing: 1) {
                Text("累计 Token").font(.system(size: small ? 11 : 13, weight: .medium))
                    .foregroundStyle(PhoneInk.secondary)
                Text(PhoneFormat.tokens(data.lifetime))
                    .font(.system(size: small ? 26 : 33, weight: .bold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.66)
                    .accessibilityLabel("累计 \(data.lifetime) Token")
            } }
            Spacer(minLength: 0)
            syncButton
        }
    }

    private func compactCard(_ data: PhoneSnapshot) -> some View {
        let quotas = data.liveQuotas(at: entry.date)
        return VStack(alignment: .leading, spacing: 4) {
            header(data)
            Spacer(minLength: 1)
            if let q = quotas.first(where: { $0.provider == "codex" }) ?? quotas.first {
                HStack(spacing: 7) {
                    PhoneQuotaGlyph(quota: q, style: data.quotaStyle).frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(q.title + " 剩余").font(.system(size: 10)).foregroundStyle(PhoneInk.secondary).lineLimit(1)
                        Text(PhoneFormat.amount(q.value, unit: q.unit)).font(.system(size: 15, weight: .semibold, design: .rounded))
                        if q.unit=="%" { Text(q.caption(at:entry.date)).font(.system(size:9)).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                    if quotas.count > 1 { Text("+\(quotas.count - 1)").font(.caption2).foregroundStyle(PhoneInk.secondary) }
                }
            } else {
                Text("暂无额度读数").font(.caption2).foregroundStyle(PhoneInk.secondary)
            }
            Spacer(minLength: 1)
            PhoneActivity(days: data.days)
            footer(data)
        }
    }

    private func footer(_ data: PhoneSnapshot) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "icloud").accessibilityHidden(true)
            Text(PhoneFormat.stamp(data.updated, relativeTo: entry.date)).lineLimit(1)
                .accessibilityLabel("Mac 更新于 \(Date(timeIntervalSince1970: data.updated).formatted())")
            Spacer(minLength: 0)
            if data.leaderboardDay == PhoneFormat.dayKey(entry.date), let rank = data.leaderboardRank {
                Text("榜 #\(rank)").foregroundStyle(Color(red: 0.94, green: 0.85, blue: 0.51))
            }
        }.font(.system(size: 10, weight: .medium)).foregroundStyle(PhoneInk.secondary)
    }

    private func largeCard(_ data: PhoneSnapshot) -> some View {
        let quotas = data.liveQuotas(at: entry.date)
        let sources = PhoneShareRow.recent(data)
        let sum = sources.reduce(Int64(0)) { $0 + $1.tokens }
        return VStack(alignment: .leading, spacing: 7) {
            header(data)
            HStack(spacing: 8) {
                Text("近 14 日\n活跃").font(.caption2).foregroundStyle(PhoneInk.secondary)
                let days = Array(data.days.suffix(14))
                Grid(horizontalSpacing: 3, verticalSpacing: 3) {
                    ForEach(Array(stride(from: 0, to: days.count, by: 7)), id: \.self) { start in
                        GridRow {
                            ForEach(days[start..<min(start + 7, days.count)], id: \.day) { day in
                                Link(destination: PhoneLink.day(day.day)) {
                                    let rarity = day.rarity
                                    Text(String(day.day.suffix(2))).monospacedDigit()
                                        .font(.system(size: 9, weight: .semibold))
                                        .frame(maxWidth: .infinity, minHeight: 15)
                                        .foregroundStyle(rarity.rawValue >= UsageRarity.common.rawValue ? Color.black : PhoneInk.text)
                                        .background(rarity.color, in: RoundedRectangle(cornerRadius: 3))
                                }
                                .accessibilityLabel(day.day + "，" + day.rarity.name + "，查看用量占比")
                            }
                        }
                    }
                }
            }
            Divider().overlay(PhoneInk.track)
            Link(destination: PhoneLink.quotas) {
                HStack {
                    Text("剩余额度").font(.caption.bold())
                    Spacer()
                    if quotas.count > 4 { Text("全部 \(quotas.count) 项 ›").font(.caption2).foregroundStyle(PhoneInk.secondary) }
                }
                .contentShape(Rectangle())
            }
            if quotas.isEmpty { Text("暂无有效额度读数").font(.caption).foregroundStyle(PhoneInk.secondary) }
            else {
                Link(destination: PhoneLink.quotas) {
                    HStack(alignment: .top, spacing: 6) {
                        ForEach(quotas.prefix(4), id: \.id) { q in
                            VStack(spacing: 2) {
                                Text(PhoneFormat.amount(q.value, unit: q.unit)).font(.caption.bold()).monospacedDigit()
                                PhoneQuotaGlyph(quota: q, style: data.quotaStyle).frame(width: 34, height: 34)
                                Text(q.title).font(.system(size: 10)).foregroundStyle(PhoneInk.secondary).lineLimit(1)
                                if q.unit=="%" { Text(q.caption(at:entry.date)).font(.system(size:9)).foregroundStyle(PhoneInk.secondary).lineLimit(1) }
                            }
                            .frame(maxWidth: .infinity)
                            .accessibilityElement(children: .combine)
                        }
                    }.contentShape(Rectangle())
                }
            }
            Divider().overlay(PhoneInk.track)
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("近四周趋势").font(.caption.bold())
                    PhoneWeeklyBars(days: data.days).frame(height: 36)
                    HStack {
                        Text("四周前"); Spacer(); Text("近 7 日")
                    }.font(.system(size: 9)).foregroundStyle(PhoneInk.secondary)
                }.frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 4) {
                    Link(destination: PhoneLink.models) { Text("近 7 日用量占比 ›").font(.caption.bold()) }
                    HStack(spacing: 5) {
                        Link(destination: PhoneLink.models) { PhoneShareRing(rows: sources).frame(width: 36, height: 36) }
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(sources.prefix(3)) { item in
                                Link(destination: PhoneLink.provider(item.id)) {
                                    HStack(spacing: 2) {
                                        Circle().fill(PhoneInk.provider(item.id)).frame(width: 4, height: 4)
                                        Text(item.name).lineLimit(1).minimumScaleFactor(0.65)
                                        Spacer(minLength: 0)
                                        Text(PhoneFormat.share(item.tokens, of: sum)).monospacedDigit()
                                    }.font(.system(size: 9))
                                }
                            }
                            if sources.isEmpty { Text("暂无用量").font(.caption2).foregroundStyle(PhoneInk.secondary) }
                        }
                    }
                }.frame(maxWidth: .infinity)
            }
            Spacer(minLength: 0)
            footer(data)
        }.buttonStyle(.plain)
    }
}

@main struct TokenAtlasPhoneWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TokenAtlasPhoneWidget", provider: UsageFeed()) { entry in
            PhoneWidgetFace(entry: entry)
        }
        .configurationDisplayName("Agent 用量")
        .description("查看 Mac 的累计 Token、剩余额度和模型占比。")
        .supportedFamilies([.systemSmall, .systemLarge])
    }
}
