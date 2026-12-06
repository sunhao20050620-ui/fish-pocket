import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

@MainActor
final class LegacyShareImport: NSObject, ObservableObject, UIDocumentPickerDelegate, QLPreviewControllerDataSource {
    private static var transferring = Set<String>()
    @Published private(set) var drafts: [LegacyShareInbox.Draft] = []
    @Published var selected: LegacyShareInbox.Draft?
    @Published private(set) var busy = false
    @Published private(set) var message: String?

    private weak var owner: UIViewController?
    private weak var webView: WKWebView?
    private weak var sheet: UIViewController?
    private var previewURL: URL?
    private let currentOrigin: () -> String?
    var countChanged: (Int) -> Void = { _ in }

    init(owner: UIViewController, webView: WKWebView, currentOrigin: @escaping () -> String?) {
        self.owner = owner
        self.webView = webView
        self.currentOrigin = currentOrigin
    }

    func refresh() {
        var drafts = LegacyShareInbox.drafts(in: LegacyShareInbox.local)
        if let shared = LegacyShareInbox.shared { drafts += LegacyShareInbox.drafts(in: shared) }
        self.drafts = drafts
        countChanged(drafts.count)
    }

    func open() -> Bool {
        guard let owner, owner.viewIfLoaded?.window != nil else { return false }
        if let presented = owner.presentedViewController {
            return presented === sheet && !presented.isBeingDismissed
        }
        refresh()
        selected = nil
        message = nil
        let sheet = UIHostingController(rootView: LegacyShareImportView(model: self))
        sheet.modalPresentationStyle = .formSheet
        self.sheet = sheet
        owner.present(sheet, animated: true)
        return true
    }

    func close() {
        guard !busy else { return }
        sheet?.dismiss(animated: true)
    }

    func showList() {
        selected = nil
        message = nil
    }

    func chooseFiles() {
        guard let sheet, sheet.presentedViewController == nil, !busy else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data, .content], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        sheet.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard !busy, !urls.isEmpty else { return }
        setBusy(true)
        message = nil
        Task {
            let draft = await Task.detached(priority: .userInitiated) { Self.stage(urls) }.value
            setBusy(false)
            refresh()
            if let draft { selected = draft }
            else { message = "无法导入所选文件。每个文件最多 32 MB。" }
        }
    }

    private nonisolated static func stage(_ urls: [URL]) -> LegacyShareInbox.Draft? {
        guard let folder = try? LegacyShareInbox.create(in: LegacyShareInbox.local) else { return nil }
        var files: [LegacyShareInbox.Attachment] = []
        for url in urls.prefix(LegacyShareInbox.maxFiles) {
            if let file = try? LegacyShareInbox.stageFile(url, in: folder, after: files) { files.append(file) }
        }
        guard !files.isEmpty, let draft = try? LegacyShareInbox.publish(
            folder: folder, text: "", files: files, omitted: urls.count - files.count
        ) else {
            LegacyShareInbox.discard(folder)
            return nil
        }
        return draft
    }

    func preview(_ file: LegacyShareInbox.Attachment, in draft: LegacyShareInbox.Draft) {
        guard let sheet, sheet.presentedViewController == nil, !busy else { return }
        let url = draft.url(for: file)
        guard QLPreviewController.canPreview(url as NSURL) else {
            message = "此文件类型无法预览，仍可尝试放入对话。"
            return
        }
        previewURL = url
        let preview = QLPreviewController()
        preview.dataSource = self
        sheet.present(preview, animated: true)
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { previewURL == nil ? 0 : 1 }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
        previewURL! as NSURL
    }

    func remove(_ draft: LegacyShareInbox.Draft) {
        guard !busy, checkCurrentDraft(draft) else { return }
        LegacyShareInbox.discard(draft.folder)
        showList()
        refresh()
    }

    func addToConversation(_ draft: LegacyShareInbox.Draft) {
        guard !busy, let webView, let origin = currentOrigin() else {
            message = "请先打开可编辑的对话，再回来导入。"
            return
        }
        guard checkCurrentDraft(draft) else { return }
        Self.transferring.insert(draft.id)
        setBusy(true)
        message = nil
        Task {
            defer {
                Self.transferring.remove(draft.id)
                setBusy(false)
                refresh()
            }
            switch await transfer(draft, to: webView, origin: origin) {
            case "ok":
                LegacyShareInbox.discard(draft.folder)
                sheet?.dismiss(animated: true)
            case "files":
                if let remaining = try? LegacyShareInbox.publish(folder: draft.folder, text: draft.text, files: [], omitted: draft.omitted) {
                    for file in draft.files { try? FileManager.default.removeItem(at: draft.url(for: file)) }
                    selected = remaining
                    message = "附件已放入对话。文字仍在导入列表中。"
                } else {
                    message = "附件已放入对话。文字仍在此处，可复制到对话。"
                }
            case "unavailable":
                message = "请先打开可编辑的对话，再回来导入。"
            default:
                message = "对话未接受这次导入。请检查附件格式或大小，或稍后重试。"
            }
        }
    }

    private func checkCurrentDraft(_ draft: LegacyShareInbox.Draft) -> Bool {
        guard !Self.transferring.contains(draft.id) else {
            message = "这个导入正在另一个窗口处理。"
            return false
        }
        refresh()
        let current = drafts.first { $0.id == draft.id }
        guard current?.revision == draft.revision else {
            selected = current
            message = "另一个窗口已更新这条导入，请检查剩余内容。"
            return false
        }
        return true
    }

    private func setBusy(_ value: Bool) {
        busy = value
        sheet?.isModalInPresentation = value
    }

    private func transfer(_ draft: LegacyShareInbox.Draft, to webView: WKWebView, origin: String) async -> String {
        guard let url = Bundle.main.url(forResource: "LegacyShareComposer", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return "unavailable" }
        let id = UUID().uuidString
        func call(_ step: String, with fields: [String: Any] = [:]) async throws -> String? {
            guard currentOrigin() == origin else { return "unavailable" }
            var input = fields
            input["id"] = id
            input["origin"] = origin
            let install = step == "start" ? "if (!window.__fishPocketShareImport) {\n\(source)\n}\n" : ""
            return try await webView.callAsyncJavaScript(
                install + "return window.__fishPocketShareImport(step, input);",
                arguments: ["step": step, "input": input], in: nil, contentWorld: .page
            ) as? String
        }

        do {
            guard try await call("start") == "ok" else { return "unavailable" }
            for file in draft.files {
                let url = draft.url(for: file)
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true, values.fileSize == file.bytes else {
                    throw LegacyShareInbox.ImportError.unsupportedFile
                }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                while let chunk = try handle.read(upToCount: 512 * 1024), !chunk.isEmpty {
                    guard try await call("chunk", with: ["data": chunk.base64EncodedString()]) == "ok" else {
                        throw LegacyShareInbox.ImportError.unsupportedFile
                    }
                }
                guard try await call("file", with: ["name": file.name, "mediaType": file.mediaType]) == "ok" else {
                    throw LegacyShareInbox.ImportError.unsupportedFile
                }
            }
            return try await call("finish", with: ["text": draft.text]) ?? "rejected"
        } catch {
            _ = try? await call("discard")
            return "rejected"
        }
    }
}

private struct LegacyShareImportView: View {
    @ObservedObject var model: LegacyShareImport
    @State private var confirmingRemoval = false

    var body: some View {
        NavigationView {
            List {
                if model.busy { ProgressView("正在导入…") }
                if let message = model.message { Text(message).foregroundStyle(.secondary) }
                if let draft = model.selected {
                    if !draft.text.isEmpty { Text(draft.text).textSelection(.enabled) }
                    ForEach(draft.files, id: \.name) { file in
                        Button { model.preview(file, in: draft) } label: {
                            Label(file.name, systemImage: file.mediaType.hasPrefix("image/") ? "photo" : "doc")
                        }
                        .disabled(model.busy)
                    }
                    if draft.omitted > 0 { Text("有 \(draft.omitted) 项无法导入。").foregroundStyle(.secondary) }
                    Button("放入当前对话") { model.addToConversation(draft) }
                        .disabled(model.busy)
                        .accessibilityIdentifier("fish-pocket-import-attach")
                    Button("删除这条导入", role: .destructive) { confirmingRemoval = true }
                        .disabled(model.busy)
                        .confirmationDialog("删除这条导入？", isPresented: $confirmingRemoval, titleVisibility: .visible) {
                            Button("删除", role: .destructive) { model.remove(draft) }
                        }
                } else {
                    Button("从“文件”选择…", action: model.chooseFiles)
                        .disabled(model.busy)
                        .accessibilityIdentifier("fish-pocket-import-files")
                    ForEach(model.drafts) { draft in
                        Button { model.selected = draft } label: {
                            Label(draft.text.isEmpty ? (draft.files.first?.name ?? "附件") : draft.text, systemImage: "tray")
                                .lineLimit(2)
                        }
                        .disabled(model.busy)
                    }
                }
            }
            .navigationTitle(model.selected == nil ? "导入" : "预览导入内容")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if model.selected != nil {
                        Button("返回", action: model.showList).disabled(model.busy)
                    } else {
                        Button("关闭", action: model.close).disabled(model.busy)
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
