import Combine
import Darwin
import Foundation
import NodeMobile

/// Starts the same on-device DSH worker as Fish Pocket's primary app.
@MainActor
final class LegacyEngine: ObservableObject {
    enum Phase: Equatable {
        case starting
        case running(URL, generation: Int)
        case failed(String)
        case unsupported
    }

    static let shared = LegacyEngine()

    @Published private(set) var phase: Phase = .starting
    private var launched = false
    private var nodeRunning = false
    private var startingSince = Date()

    private static let urlFile = EnginePaths.real(EnginePaths.shared + "/web-url")
    private static let recoveryRequest = EnginePaths.real(EnginePaths.shared + "/recovery-request.json")
    private static let recoveryState = EnginePaths.real(EnginePaths.shared + "/recovery-state.json")
    private static let startTimeout: TimeInterval = 30

    private init() {}

    var canRestart: Bool { nodeRunning }

    func start() {
        guard !launched else { return }
        guard Self.cpuRunsEngine else {
            phase = .unsupported
            return
        }
        guard Bundle.main.url(forResource: "main", withExtension: "mjs", subdirectory: "nodejs-project") != nil else {
            phase = .failed("安装包缺少本机引擎。")
            return
        }
        guard EnginePaths.install() else {
            phase = .failed("无法初始化本机引擎的存储目录。")
            return
        }

        let files = FileManager.default
        do {
            try files.createDirectory(at: Self.urlFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            for file in [Self.urlFile, Self.recoveryRequest, Self.recoveryState] where files.fileExists(atPath: file.path) {
                try files.removeItem(at: file)
            }
        } catch {
            phase = .failed("无法准备本机引擎的启动文件。")
            return
        }

        setenv("DSH_IOS_HOME", EnginePaths.home, 1)
        setenv("DSH_IOS_DATA", EnginePaths.shared, 1)
        setenv("DSH_IOS_DOCUMENTS", EnginePaths.documents, 1)

        DshNativePrepare()
        launched = true
        nodeRunning = true
        startingSince = Date()
        phase = .starting

        let thread = Thread {
            let exitCode = Self.runNode(["node", "--expose-internals", EnginePaths.script])
            Task { @MainActor in
                let engine = Self.shared
                engine.nodeRunning = false
                engine.phase = .failed("本机引擎已退出（\(exitCode)）。请退出 App 后重新打开。")
            }
        }
        thread.name = "node"
        // The engine's V8 stack limit is derived from the thread stack.
        thread.stackSize = 16 * 1024 * 1024
        thread.start()

        Task { await watchWorker() }
    }

    func restart() {
        guard nodeRunning else {
            start()
            return
        }
        let request = ["id": UUID().uuidString, "action": "restart"]
        do {
            let bytes = try JSONEncoder().encode(request)
            try bytes.write(to: Self.recoveryRequest, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            startingSince = Date()
            phase = .starting
        } catch {
            phase = .failed("无法发送引擎重启请求。")
        }
    }

    private func watchWorker() async {
        let files = FileManager.default
        var lastPublication: Date?
        var lastFailure: Date?
        var generation = 0

        while nodeRunning, !Task.isCancelled {
            let published = (try? files.attributesOfItem(atPath: Self.urlFile.path))?[.modificationDate] as? Date
            if let published, published != lastPublication,
               let text = try? String(contentsOf: Self.urlFile, encoding: .utf8),
               let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
               url.scheme == "http", url.host == "127.0.0.1", url.port != nil,
               url.user == nil, url.password == nil {
                lastPublication = published
                generation += 1
                phase = .running(url, generation: generation)
            } else if published == nil, case .running = phase {
                startingSince = Date()
                phase = .starting
            }

            if case .starting = phase {
                let modified = (try? files.attributesOfItem(atPath: Self.recoveryState.path))?[.modificationDate] as? Date
                if let modified, modified != lastFailure,
                   let bytes = try? Data(contentsOf: Self.recoveryState),
                   let status = try? JSONDecoder().decode(RecoveryStatus.self, from: bytes), status.state == "failed" {
                    lastFailure = modified
                    phase = .failed("本机引擎启动失败。可以重试。")
                } else if Date().timeIntervalSince(startingSince) > Self.startTimeout {
                    phase = .failed("等待本机引擎超时。可以重试。")
                }
            }
            do {
                try await Task.sleep(nanoseconds: 250_000_000)
            } catch {
                return
            }
        }
    }

    private struct RecoveryStatus: Decodable {
        let state: String
    }

    /// NodeMobile's prebuilt V8 uses ARMv8.1 atomic instructions.
    private nonisolated static var cpuRunsEngine: Bool {
        for name in ["hw.optional.arm.FEAT_LSE", "hw.optional.armv8_1_atomics"] {
            var value: Int32 = 0
            var size = MemoryLayout<Int32>.size
            if sysctlbyname(name, &value, &size, nil, 0) == 0 { return value != 0 }
        }

        // Some iOS 15 releases do not expose these feature flags.
        var info = utsname()
        guard uname(&info) == 0 else { return true }
        let capacity = MemoryLayout.size(ofValue: info.machine)
        let model = withUnsafePointer(to: &info.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: capacity) { String(cString: $0) }
        }
        for (family, earliest) in [("iPhone", 10), ("iPad", 8), ("iPod", 10)] where model.hasPrefix(family) {
            let number = model.dropFirst(family.count).prefix(while: { $0.isNumber })
            if let major = Int(number) { return major >= earliest }
        }
        return true
    }

    /// libuv expects argv's strings in one contiguous allocation.
    private nonisolated static func runNode(_ arguments: [String]) -> Int32 {
        let count = arguments.reduce(0) { $0 + $1.utf8.count + 1 }
        let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: count)
        // libuv may point the process environment at this storage.
        var cursor = buffer
        var argv: [UnsafeMutablePointer<CChar>?] = []
        for argument in arguments {
            argument.withCString { source in
                let length = strlen(source) + 1
                cursor.update(from: source, count: length)
                argv.append(cursor)
                cursor += length
            }
        }
        argv.append(nil)
        return argv.withUnsafeMutableBufferPointer {
            node_start(Int32(arguments.count), $0.baseAddress)
        }
    }
}
