import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
final class ShareViewController: UIViewController {
    private let model = ShareExtensionModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        model.complete = { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) }
        model.cancelRequest = { [weak self] in
            self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
        }
        let host = UIHostingController(rootView: ShareExtensionView(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        model.load(extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? [])
    }
}

@MainActor
private final class ShareExtensionModel: ObservableObject {
    enum Status: Equatable { case loading, preview, unavailable, empty, failed, saved }

    @Published private(set) var status = Status.loading
    @Published private(set) var text = ""
    @Published private(set) var files: [LegacyShareInbox.Attachment] = []
    @Published private(set) var omitted = 0
    var complete: () -> Void = {}
    var cancelRequest: () -> Void = {}

    private var folder: URL?
    private var loading: Task<Void, Never>?
    private var dismissed = false

    func load(_ items: [NSExtensionItem]) {
        guard let inbox = LegacyShareInbox.shared else { status = .unavailable; return }
        let fallbackText = items.compactMap { $0.attributedContentText?.string }
        let providers = items.flatMap { $0.attachments ?? [] }
        loading = Task {
            guard let folder = try? LegacyShareInbox.create(in: inbox) else { status = .unavailable; return }
            var parts: [String] = []
            var attachments: [LegacyShareInbox.Attachment] = []
            var textBytes = 0
            var skipped = 0
            func append(_ string: String) {
                let text = string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, !parts.contains(text) else { return }
                let bytes = text.utf8.count + (parts.isEmpty ? 0 : 2)
                guard textBytes + bytes <= LegacyShareInbox.maxTextBytes else { skipped += 1; return }
                textBytes += bytes
                parts.append(text)
            }
            for provider in providers.prefix(LegacyShareInbox.maxFiles) {
                if Task.isCancelled { break }
                switch await Self.read(provider, in: folder, after: attachments) {
                case .text(let content): append(content)
                case .file(let attachment): attachments.append(attachment)
                case nil: skipped += 1
                }
            }
            if Task.isCancelled {
                LegacyShareInbox.discard(folder)
                return
            }
            skipped += max(0, providers.count - LegacyShareInbox.maxFiles)
            if parts.isEmpty && attachments.isEmpty { fallbackText.forEach(append) }
            if parts.isEmpty && attachments.isEmpty {
                LegacyShareInbox.discard(folder)
                status = .empty
            } else {
                self.folder = folder
                text = parts.joined(separator: "\n\n")
                files = attachments
                omitted = skipped
                status = .preview
            }
        }
    }

    func save() {
        guard !dismissed, status == .preview || status == .failed, let folder else { return }
        do {
            _ = try LegacyShareInbox.publish(folder: folder, text: text, files: files, omitted: omitted)
            self.folder = nil
            status = .saved
        } catch {
            status = .failed
        }
    }

    func dismiss() {
        guard !dismissed else { return }
        dismissed = true
        loading?.cancel()
        if let folder { LegacyShareInbox.discard(folder) }
        if status == .saved { complete() } else { cancelRequest() }
    }

    private enum Piece { case text(String), file(LegacyShareInbox.Attachment) }

    private nonisolated static func read(_ provider: NSItemProvider, in folder: URL,
                                         after files: [LegacyShareInbox.Attachment]) async -> Piece? {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        // Files can advertise both file-url and plain text (for example, a .txt file).
        if let fileType = types.first(where: { $0.conforms(to: .fileURL) }),
           let item = try? await provider.loadItem(forTypeIdentifier: fileType.identifier),
           let url = itemURL(item), url.isFileURL,
           let attachment = try? LegacyShareInbox.stageFile(url, in: folder, after: files) {
            return .file(attachment)
        }
        if let urlType = types.first(where: { $0.conforms(to: .url) && !$0.conforms(to: .fileURL) }),
           let item = try? await provider.loadItem(forTypeIdentifier: urlType.identifier),
           let url = itemURL(item), !url.isFileURL {
            return .text(url.absoluteString)
        }
        if !types.contains(where: { $0.conforms(to: .fileURL) }),
           types.allSatisfy({ $0.conforms(to: .text) }),
           provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
           let item = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier),
           let text = (item as? String) ?? (item as? NSAttributedString)?.string
               ?? (item as? Data).flatMap({ String(data: $0, encoding: .utf8) }) {
            return .text(text)
        }
        for type in types where type.conforms(to: .data) && !type.conforms(to: .url) {
            let result: LegacyShareInbox.Attachment? = await withCheckedContinuation { continuation in
                _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { source, _ in
                    // The provider deletes this temporary URL when its callback returns.
                    guard let source else { return continuation.resume(returning: nil) }
                    var name = provider.suggestedName ?? source.lastPathComponent
                    let ext = source.pathExtension.isEmpty ? type.preferredFilenameExtension : source.pathExtension
                    if let ext, !ext.isEmpty, (name as NSString).pathExtension.lowercased() != ext.lowercased() {
                        name += ".\(ext)"
                    }
                    continuation.resume(returning: try? LegacyShareInbox.stageFile(
                        source, named: name, type: type, in: folder, after: files
                    ))
                }
            }
            if let result { return .file(result) }
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
           let item = try? await provider.loadItem(forTypeIdentifier: UTType.image.identifier),
           let image = item as? UIImage, let png = image.pngData(),
           let file = try? LegacyShareInbox.stageData(png, named: "\(provider.suggestedName ?? "图片").png",
                                                       type: .png, in: folder, after: files) {
            return .file(file)
        }
        return nil
    }

    private nonisolated static func itemURL(_ item: NSSecureCoding) -> URL? {
        if let url = item as? URL { return url }
        if let string = item as? String, let url = URL(string: string), url.scheme != nil { return url }
        return (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
    }
}

private struct ShareExtensionView: View {
    @ObservedObject var model: ShareExtensionModel

    var body: some View {
        NavigationView {
            List {
                switch model.status {
                case .loading:
                    ProgressView("正在读取分享内容…")
                case .preview:
                    if !model.text.isEmpty { Text(model.text).textSelection(.enabled) }
                    ForEach(model.files, id: \.name) { file in
                        Label(file.name, systemImage: file.mediaType.hasPrefix("image/") ? "photo" : "doc")
                    }
                    if model.omitted > 0 { Text("有 \(model.omitted) 项无法导入。").foregroundStyle(.secondary) }
                    Button("保存到导入列表", action: model.save)
                        .accessibilityIdentifier("fish-pocket-share-save")
                    Text("内容会先保存在这台设备上，打开 Fish Pocket 后可放入对话草稿。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                case .saved:
                    Section {
                        Label("已保存到导入列表", systemImage: "checkmark.circle.fill")
                            .accessibilityIdentifier("fish-pocket-share-saved")
                        Text("点“完成”关闭分享窗口，再打开 Fish Pocket。进入要使用的对话后，点顶部的“导入”，选中内容并点“放入当前对话”。")
                        if model.omitted > 0 {
                            Text("有 \(model.omitted) 项未保存。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                case .unavailable:
                    Text("此安装无法使用分享收件箱。可将文件存到“文件”，再在 Fish Pocket 点“导入”。文字和链接可直接复制。")
                case .empty:
                    Text("没有可导入的分享内容。")
                case .failed:
                    Text("无法保存分享内容。请检查设备存储空间后重试。")
                    Button("重试保存", action: model.save)
                }
            }
            .navigationTitle("Fish Pocket")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.status == .saved ? "完成" : "关闭", action: model.dismiss)
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
