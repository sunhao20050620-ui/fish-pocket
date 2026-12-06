import Foundation
import UniformTypeIdentifiers

/// A draft stays where it was staged until the app confirms the handoff to its composer.
enum LegacyShareInbox {
    struct Attachment: Codable {
        let name: String
        let bytes: Int
        let mediaType: String
    }

    struct Draft: Identifiable {
        let folder: URL
        fileprivate let manifest: Manifest

        var id: String { folder.path }
        var revision: Date { manifest.createdAt }
        var text: String { manifest.text }
        var files: [Attachment] { manifest.files }
        var omitted: Int { manifest.omitted }

        func url(for attachment: Attachment) -> URL {
            folder.appendingPathComponent(attachment.name)
        }
    }

    fileprivate struct Manifest: Codable {
        let text: String
        let files: [Attachment]
        let omitted: Int
        let createdAt: Date
    }

    enum ImportError: Error {
        case unsupportedFile, limitExceeded
    }

    static let maxFiles = 20
    static let maxTextBytes = 128 * 1024
    static let maxFileBytes = 32 * 1024 * 1024
    static let maxTotalBytes = 64 * 1024 * 1024
    private static let manifestName = ".draft.json"

    static var shared: URL? {
        guard let identifier = Bundle.main.object(forInfoDictionaryKey: "DshAppGroup") as? String,
              identifier.hasPrefix("group."),
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) else {
            return nil
        }
        return container.appendingPathComponent("LegacyShareInbox", isDirectory: true)
    }

    static var local: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LegacyShareInbox", isDirectory: true)
    }

    static func create(in inbox: URL) throws -> URL {
        let folder = inbox.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [
            .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
        ])
        return folder
    }

    static func stageFile(_ source: URL, named name: String? = nil, type: UTType? = nil,
                          in folder: URL, after existing: [Attachment]) throws -> Attachment {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        var coordinationError: NSError?
        var result: Result<Attachment, Error> = .failure(ImportError.unsupportedFile)
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { url in
            result = Result {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true, let bytes = values.fileSize else {
                    throw ImportError.unsupportedFile
                }
                let filename = name ?? source.lastPathComponent
                let mediaType = type ?? UTType(filenameExtension: (filename as NSString).pathExtension)
                let attachment = try item(named: filename, mediaType: mediaType, bytes: bytes, after: existing)
                try FileManager.default.copyItem(at: url, to: folder.appendingPathComponent(attachment.name))
                return attachment
            }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    static func stageData(_ data: Data, named name: String, type: UTType,
                          in folder: URL, after existing: [Attachment]) throws -> Attachment {
        let attachment = try item(named: name, mediaType: type, bytes: data.count, after: existing)
        try data.write(to: folder.appendingPathComponent(attachment.name), options: .atomic)
        return attachment
    }

    private static func item(named name: String, mediaType: UTType?, bytes: Int,
                             after existing: [Attachment]) throws -> Attachment {
        guard existing.count < maxFiles, bytes >= 0, bytes <= maxFileBytes,
              existing.reduce(bytes, { $0 + $1.bytes }) <= maxTotalBytes else { throw ImportError.limitExceeded }
        let clean = name.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .components(separatedBy: .controlCharacters).joined()
        let safe = clean.isEmpty || clean.hasPrefix(".") ? "文件" + clean : clean
        let ext = (safe as NSString).pathExtension
        var base = (safe as NSString).deletingPathExtension
        while base.utf8.count > 160 { base.removeLast() }
        let suffix = ext.utf8.count <= 48 && !ext.isEmpty ? ".\(ext)" : ""
        let taken = Set(existing.map { $0.name.lowercased() })
        var candidate = base + suffix
        var index = 2
        while taken.contains(candidate.lowercased()) {
            candidate = "\(base) \(index)" + suffix
            index += 1
        }
        return Attachment(name: candidate, bytes: bytes, mediaType: mediaType?.preferredMIMEType ?? "application/octet-stream")
    }

    static func publish(folder: URL, text: String, files: [Attachment], omitted: Int) throws -> Draft {
        let manifest = Manifest(text: text, files: files, omitted: omitted, createdAt: Date())
        let data = try JSONEncoder().encode(manifest)
        // Publish last. Readers can never take a folder the extension is still preparing.
        try data.write(to: folder.appendingPathComponent(manifestName), options: .atomic)
        return Draft(folder: folder, manifest: manifest)
    }

    static func drafts(in inbox: URL) -> [Draft] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .creationDateKey]
        let folders = (try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: Array(keys))) ?? []
        let abandoned = Date().addingTimeInterval(-24 * 60 * 60)
        return folders.compactMap { folder -> Draft? in
            guard UUID(uuidString: folder.lastPathComponent) != nil,
                  let values = try? folder.resourceValues(forKeys: keys), values.isDirectory == true,
                  values.isSymbolicLink != true else { return nil }
            let manifestURL = folder.appendingPathComponent(manifestName)
            guard let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else {
                if let created = values.creationDate, created < abandoned { discard(folder) }
                return nil
            }
            guard manifest.files.count <= maxFiles, manifest.text.utf8.count <= maxTextBytes,
                  manifest.files.allSatisfy({ file in
                      !file.name.isEmpty && !file.name.hasPrefix(".") && !file.name.contains("/") && !file.name.contains("\\")
                          && (0...maxFileBytes).contains(file.bytes)
                  }), manifest.files.reduce(0, { $0 + $1.bytes }) <= maxTotalBytes else { return nil }
            return Draft(folder: folder, manifest: manifest)
        }.sorted { $0.manifest.createdAt > $1.manifest.createdAt }
    }

    static func discard(_ folder: URL) {
        try? FileManager.default.removeItem(at: folder)
    }
}
