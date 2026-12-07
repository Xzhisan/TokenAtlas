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

    @State private var busy = false
    @State private var progress = ""
    @State private var completion = ""
    @State private var error = ""
    @State private var showingError = false
    @State private var retryKinds = [PosterKind]()
    @State private var files = [PosterPNG]()
    @State private var showFiles = false
    @State private var clearStatus: Task<Void, Never>?

    private var symbol: String {
        busy ? "ellipsis.circle" : completion.isEmpty ? "photo.badge.arrow.down" : "checkmark.circle.fill"
    }
    private var actionLabel: String {
        if busy { return progress }
        if !completion.isEmpty { return completion }
        switch layout {
        case .phone: return "保存 AI 使用长报"
        case .card, .toolbar: return "保存长报"
        }
    }

    var body: some View {
        HStack(spacing: layout == .phone ? 8 : 2) {
            Button {
                start([.overview], toPhotos: true)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: symbol)
                    Text(actionLabel).lineLimit(1)
                    if layout == .phone { Spacer() }
                }
                .frame(minWidth: layout == .card ? 18 : nil, minHeight: layout == .phone ? 44 : nil)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(busy || !completion.isEmpty ? actionLabel : "将完整 AI 使用长报保存到相册")
            .accessibilityIdentifier("poster.save")
            .help("将当前统计生成为一张完整长图，保存到照片图库")

            Menu {
                Button("将完整长报存到文件…") { start([.overview], toPhotos: false) }
                Divider()
                Menu("单项图存入相册") { singleActions(toPhotos: true) }
                Menu("单项图存到文件…") { singleActions(toPhotos: false) }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: layout == .phone ? 13 : 9, weight: .semibold))
                    .frame(minWidth: layout == .phone ? 44 : 14, minHeight: layout == .phone ? 44 : 18)
                    .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .accessibilityLabel("其他导出方式和单项图")
            .accessibilityIdentifier("poster.options")
            .help("将长报存到文件，或单独导出某项统计")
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

    @ViewBuilder private func singleActions(toPhotos: Bool) -> some View {
        ForEach(PosterKind.singles) { kind in
            Button(kind.title) { start([kind], toPhotos: toPhotos) }
        }
        Divider()
        Button("保存全部 \(PosterKind.singles.count) 张单项图") {
            start(PosterKind.singles, toPhotos: toPhotos)
        }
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
