import SwiftUI
import Photos
import CoreTransferable
import UniformTypeIdentifiers

private struct PosterPNG: Transferable {
    let name: String
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { $0.data }
            .suggestedFileName { $0.name }
    }
}

private enum PosterExportError: LocalizedError {
    case photoAccess, render(String)

    var errorDescription: String? {
        switch self {
        case .photoAccess: return "请在系统设置中允许添加照片，或选择「存到文件」。"
        case .render(let title): return "「" + title + "」未能生成，请重试。"
        }
    }
}

private enum LocalPosterLibrary {
    static func requestAddAccess() async throws {
        var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }
        guard status == .authorized || status == .limited else { throw PosterExportError.photoAccess }
    }

    static func add(_ images: [PosterPNG]) async throws {
        // Photos commits the group atomically, so a retry after failure cannot duplicate a partial batch.
        try await PHPhotoLibrary.shared().performChanges {
            for image in images {
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = image.name
                options.uniformTypeIdentifier = UTType.png.identifier
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: image.data, options: options)
            }
        }
    }
}

enum PosterButtonLayout { case toolbar, card, phone }

@MainActor struct SharePosterControls: View {
    let layout: PosterButtonLayout
    let report: () -> PosterReport

    @AppStorage("sharePoster.preferredKind") private var preference = PosterKind.journey.rawValue
    @State private var busy = false
    @State private var progress = ""
    @State private var completion = ""
    @State private var error = ""
    @State private var showingError = false
    @State private var retryKinds = [PosterKind]()
    @State private var files = [PosterPNG]()
    @State private var showFiles = false
    @State private var clearStatus: Task<Void, Never>?

    private var preferred: PosterKind { PosterKind(rawValue: preference) ?? .journey }
    private var symbol: String {
        busy ? "ellipsis.circle" : completion.isEmpty ? "photo.badge.arrow.down" : "checkmark.circle.fill"
    }
    private var actionLabel: String {
        if busy { return progress }
        if !completion.isEmpty { return completion }
        switch layout {
        case .phone: return "保存分享海报"
        case .card: return "海报"
        case .toolbar: return "分享图"
        }
    }

    var body: some View {
        HStack(spacing: layout == .phone ? 8 : 2) {
            Button {
                start([preferred], toPhotos: true)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: symbol)
                    Text(actionLabel).lineLimit(1)
                    if layout == .phone { Spacer() }
                }
                .frame(minWidth: layout == .card ? 18 : nil, minHeight: layout == .phone ? 44 : nil)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(busy || !completion.isEmpty ? actionLabel : "保存「"+preferred.title+"」分享图到相册")
            .accessibilityIdentifier("poster.save")
            .help("将「"+preferred.title+"」保存到照片图库")

            Menu {
                Section("选择模板并保存到相册") {
                    ForEach(PosterKind.allCases, id: \.rawValue) { kind in
                        Button {
                            preference = kind.rawValue
                            start([kind], toPhotos: true)
                        } label: {
                            if kind == preferred { Label(kind.title, systemImage: "checkmark") }
                            else { Text(kind.title) }
                        }
                    }
                }
                Button("将全部 \(PosterKind.allCases.count) 张保存到相册") {
                    start(Array(PosterKind.allCases), toPhotos: true)
                }
                Divider()
                Button("将「"+preferred.title+"」存到文件…") { start([preferred], toPhotos: false) }
                Button("将全部海报存到文件…") { start(Array(PosterKind.allCases), toPhotos: false) }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: layout == .phone ? 13 : 9, weight: .semibold))
                    .frame(minWidth: layout == .phone ? 44 : 14, minHeight: layout == .phone ? 44 : 18)
                    .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .accessibilityLabel("选择分享图模板和保存方式")
            .accessibilityIdentifier("poster.options")
            .help("选择分享模板或保存整组")
        }
        .buttonStyle(.borderless)
        .disabled(busy)
        .fileExporter(isPresented: $showFiles, items: files, contentTypes: [.png]) { result in
            files.removeAll()
            busy = false
            switch result {
            case .success(let urls): showCompletion("已导出 \(urls.count) 张")
            case .failure(let failure): fail(failure)
            }
        } onCancellation: {
            files.removeAll()
            busy = false
        }
        .alert("海报保存失败", isPresented: $showingError) {
            if !retryKinds.isEmpty {
                Button("存到文件…") { start(retryKinds, toPhotos: false) }
            }
            Button("关闭", role: .cancel) { }
        } message: { Text(error) }
    }

    private func start(_ kinds: [PosterKind], toPhotos: Bool) {
        guard !busy, !kinds.isEmpty else { return }
        busy = true
        clearStatus?.cancel()
        completion = ""
        progress = toPhotos ? "准备保存" : "正在生成"
        retryKinds = toPhotos ? kinds : []
        let input = report()
        Task {
            do {
                if toPhotos { try await LocalPosterLibrary.requestAddAccess() }
                var rendered = [PosterPNG]()
                for (index, kind) in kinds.enumerated() {
                    progress = kinds.count > 1 ? "\(index + 1)/\(kinds.count)" : "生成中"
                    guard let data = await Task.detached(priority: .userInitiated, operation: {
                        autoreleasepool { SharePosterRenderer.png(report: input, kind: kind) }
                    }).value else { throw PosterExportError.render(kind.title) }
                    let day = kind == .daily || kind == .dailyModels ? input.selectedDay : input.asOfDay
                    let name = "TokenAtlas-" + day + "-" + kind.title + ".png"
                    rendered.append(PosterPNG(name: name, data: data))
                }
                if toPhotos {
                    progress = "正在存入"
                    try await LocalPosterLibrary.add(rendered)
                    busy = false
                    showCompletion(rendered.count == 1 ? "已存相册" : "已存 \(rendered.count) 张")
                } else {
                    files = rendered
                    showFiles = true
                    progress = "选取位置"
                }
            } catch {
                busy = false
                fail(error)
            }
        }
    }

    private func showCompletion(_ text: String) {
        completion = text
        clearStatus?.cancel()
        clearStatus = Task {
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            completion = ""
        }
    }

    private func fail(_ failure: Error) {
        error = failure.localizedDescription
        showingError = true
    }
}
