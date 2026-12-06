import CoreFoundation
import UIKit

struct LegacyBrowserError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private enum LegacyBrowserCatalog {
    private struct Action {
        let name: String
        let does: String
        let takes: [String]
        var needs: [String] = []
        var image = false
    }

    private static let actions = [
        Action(name: "open", does: "Ask the user to open a web address. Wait for their native confirmation, then read the page.", takes: ["url"], needs: ["url"]),
        Action(name: "read", does: "Read the page and number its interactive elements.", takes: []),
        Action(name: "click", does: "Click an element by its latest number. Leaving the page can require confirmation.", takes: ["index"], needs: ["index"]),
        Action(name: "type", does: "Replace the contents of a numbered field. Ask the user to enter passwords and other secrets.", takes: ["index", "text"], needs: ["index", "text"]),
        Action(name: "scroll", does: "Scroll the page or a numbered region.", takes: ["direction", "pages", "index"]),
        Action(name: "screenshot", does: "Capture the visible portion of the browser page.", takes: [], image: true),
    ]

    private static let params: [(String, [String: Any])] = [
        ("url", ["type": "string", "description": "Complete HTTP or HTTPS address"]),
        ("index", ["type": "integer", "description": "Element number from the latest page result"]),
        ("text", ["type": "string", "description": "Text to place in the field"]),
        ("direction", ["type": "string", "enum": ["up", "down"], "description": "Scroll direction, down if omitted"]),
        ("pages", ["type": "number", "description": "Number of screens to scroll, one if omitted"]),
    ]

    static let dictionary: [String: Any] = [
        "description": "Use this conversation's Fish Pocket browser. The user can watch via the Browser button and take over to sign in or interact. Open requests wait for the person to press Open. Browser commands pause during manual control. After control is returned, read to obtain fresh element numbers.",
        "actions": actions.map { ["name": $0.name, "does": $0.does, "takes": $0.takes, "needs": $0.needs, "image": $0.image] },
        "params": params.map { ["name": $0.0, "schema": $0.1] },
    ]

    static func check(_ operation: String, args: [String: Any]) throws {
        guard let action = actions.first(where: { $0.name == operation }) else {
            throw LegacyBrowserError("Unsupported browser operation: \(operation)")
        }
        for name in action.needs where args[name] == nil || args[name] is NSNull {
            throw LegacyBrowserError("\(operation) requires \(name).")
        }
        for (name, value) in args where name != "session" && !(value is NSNull) {
            guard action.takes.contains(name) else { throw LegacyBrowserError("Unexpected browser argument: \(name)") }
            let numeric = (value as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? nil : $0.doubleValue }
            let valid: Bool
            switch name {
            case "url": valid = value is String
            case "text": valid = (value as? String).map { $0.utf8.count <= 32_768 } ?? false
            case "index": valid = numeric.map { $0.isFinite && $0 >= 0 && $0 <= Double(Int32.max) && $0.rounded() == $0 } ?? false
            case "direction": valid = (value as? String).map { ["up", "down"].contains($0) } ?? false
            case "pages": valid = numeric.map { $0.isFinite && $0 > 0 && $0 <= 20 } ?? false
            default: valid = false
            }
            guard valid else { throw LegacyBrowserError("Invalid browser argument: \(name)") }
        }
    }
}

@MainActor
final class LegacyBrowserAgent: NSObject {
    static let shared = LegacyBrowserAgent()

    private struct Approval {
        let id: UUID
        let page: LegacyBrowserPage
        let alert: UIAlertController
        let window: UIWindow
        let deadline: DispatchTime
        let reply: (Bool) -> Void
        let timeout: Task<Void, Never>
    }

    private weak var latestWindow: UIWindow?
    private var sessions: [String: LegacyBrowserPage] = [:]
    private var recentSessions: [String] = []
    private lazy var manualPage = LegacyBrowserPage(standalone: true)
    private var approval: Approval?

    private override init() { super.init() }

    static func install() { DshBrowserSetProvider(shared) }

    func use(window: UIWindow) { latestWindow = window }

    func disconnect(window: UIWindow) {
        if let pending = approval, pending.window === window {
            finish(pending.id, accepted: false, dismiss: true)
        }
        if latestWindow === window { latestWindow = nil }
    }

    var activeWindow: UIWindow? {
        if let window = latestWindow, window.isKeyWindow, window.windowScene?.activationState == .foregroundActive {
            return window
        }
        return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }.compactMap(\.keyWindow).first
    }

    func showBrowser(from presenter: UIViewController) {
        let page = recentSessions.last.flatMap { sessions[$0] } ?? manualPage
        if page.panel != nil {
            let alert = UIAlertController(title: "浏览器", message: "这个页面已在另一个窗口打开。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .cancel))
            presenter.present(alert, animated: true)
            return
        }
        let panel = LegacyBrowserViewController(page: page)
        let navigation = UINavigationController(rootViewController: panel)
        navigation.modalPresentationStyle = .fullScreen
        presenter.present(navigation, animated: true)
    }

    private func page(for session: String, opening: Bool) throws -> LegacyBrowserPage {
        let page: LegacyBrowserPage
        if let existing = sessions[session] {
            page = existing
        } else {
            guard opening else { throw LegacyBrowserError("No page is open in this conversation. Use browser open first.") }
            if sessions.count >= 4 {
                guard let oldest = recentSessions.first(where: { id in
                    guard let candidate = sessions[id] else { return false }
                    return candidate.panel == nil && !candidate.busy && approval?.page !== candidate
                }) else { throw LegacyBrowserError("The browser's pages are busy. Close a browser window or try again later.") }
                sessions.removeValue(forKey: oldest)?.detach()
                recentSessions.removeAll { $0 == oldest }
            }
            page = LegacyBrowserPage()
            sessions[session] = page
        }
        recentSessions.removeAll { $0 == session }
        recentSessions.append(session)
        return page
    }

    func hasApproval(for page: LegacyBrowserPage) -> Bool { approval?.page === page }

    func cancelApproval(for page: LegacyBrowserPage) {
        if let pending = approval, pending.page === page {
            finish(pending.id, accepted: false, dismiss: true)
        }
    }

    func approve(_ url: URL, method: String, for page: LegacyBrowserPage, reply: @escaping (Bool) -> Void) {
        let pageWindow = page.panel?.viewIfLoaded?.window
        let foregroundWindow = pageWindow?.windowScene?.activationState == .foregroundActive ? pageWindow : activeWindow
        guard approval == nil, let window = foregroundWindow, var presenter = window.rootViewController else {
            reply(false)
            return
        }
        while let presented = presenter.presentedViewController { presenter = presented }
        guard !(presenter is UIAlertController), !presenter.isBeingDismissed, !presenter.isBeingPresented,
              presenter.viewIfLoaded?.window != nil else { reply(false); return }

        // Text comes from the validated URL and WebKit's real method.
        let address = String(url.absoluteString.prefix(350)) + (url.absoluteString.count > 350 ? "…" : "")
        let alert = UIAlertController(
            title: "打开网页",
            message: "智能体请求打开 \(url.host ?? "")\n\(method.uppercased() == "GET" ? "" : "\(method.uppercased()) · ")\(address)",
            preferredStyle: .alert
        )
        let id = UUID()
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { [weak self] _ in
            self?.finish(id, accepted: false)
        })
        alert.addAction(UIAlertAction(title: "打开", style: .default) { [weak self] _ in
            self?.finish(id, accepted: true)
        })
        let deadline = DispatchTime.now() + .seconds(35)
        let timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 35_000_000_000) } catch { return }
            self?.finish(id, accepted: false, dismiss: true)
        }
        approval = Approval(id: id, page: page, alert: alert, window: window, deadline: deadline, reply: reply, timeout: timeout)
        presenter.present(alert, animated: true)
    }

    private func finish(_ id: UUID, accepted: Bool, dismiss: Bool = false) {
        guard let pending = approval, pending.id == id else { return }
        approval = nil
        pending.timeout.cancel()
        if dismiss { pending.alert.dismiss(animated: true) }
        pending.reply(accepted && DispatchTime.now() <= pending.deadline && !pending.page.manualControl
            && pending.window.windowScene?.activationState == .foregroundActive)
    }
}

extension LegacyBrowserAgent: DshBrowserProviding {
    nonisolated func catalog() -> [String: Any] { LegacyBrowserCatalog.dictionary }

    nonisolated func performOperation(
        _ operation: String,
        arguments args: [String: Any],
        completion reply: @escaping ([String: Any]?, String?) -> Void
    ) {
        Task { @MainActor in
            do {
                try LegacyBrowserCatalog.check(operation, args: args)
                guard let session = args["session"] as? String, !session.isEmpty else {
                    throw LegacyBrowserError("The browser needs a conversation session.")
                }
                let url = operation == "open" ? try LegacyBrowserPage.address(args["url"] as? String ?? "") : nil
                let page = try self.page(for: session, opening: url != nil)
                reply(try await page.perform(operation, args: args, url: url), nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }
}
