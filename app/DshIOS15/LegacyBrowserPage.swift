import Darwin
import UIKit
import WebKit

@MainActor
final class LegacyBrowserPage: NSObject, WKNavigationDelegate, WKUIDelegate {
    private static let world = WKContentWorld.world(name: "fish-pocket-browser")
    private static let script: WKUserScript? = {
        guard let url = Bundle.main.url(forResource: "PageControllerLegacy", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world)
    }()

    let webView: WKWebView
    let standalone: Bool
    private(set) var manualControl: Bool
    private(set) var busy = false
    private(set) var notice: String?
    weak var panel: LegacyBrowserViewController?
    private var controlGeneration = 0
    private var documentGeneration = 0
    private var indexed = false
    private var approvedURL: URL?
    private var provisionalHost: String?
    private var loadError: Error?
    private var refusedNavigation = false

    init(standalone: Bool = false) {
        self.standalone = standalone
        manualControl = standalone
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        if let script = Self.script { configuration.userContentController.addUserScript(script) }
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.isUserInteractionEnabled = manualControl
    }

    static func address(_ input: String) throws -> URL {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalid = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        guard trimmed.utf8.count <= 4096, trimmed.rangeOfCharacter(from: invalid) == nil, !trimmed.contains("\\"),
              let components = URLComponents(string: trimmed), let url = components.url,
              allowed(url) else {
            throw LegacyBrowserError("Enter a complete HTTP or HTTPS address outside the app's local engine.")
        }
        return url
    }

    private static func allowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.user == nil, url.password == nil, var host = url.host?.lowercased(),
              !host.isEmpty else { return false }
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty, host != "localhost", !host.hasSuffix(".localhost") else { return false }

        // Numeric aliases still reach the host's loopback, where the chat engine lives.
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        var ipv4 = in_addr()
        if host.withCString({ inet_aton($0, &ipv4) }) == 1 {
            let first = UInt32(bigEndian: ipv4.s_addr) >> 24
            return first != 0 && first != 127
        }
        var ipv6 = in6_addr()
        if host.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 {
            let bytes = withUnsafeBytes(of: &ipv6) { Array($0) }
            if bytes.dropLast().allSatisfy({ $0 == 0 }) && bytes[15] <= 1 { return false }
            if bytes.prefix(10).allSatisfy({ $0 == 0 }) && bytes[10] == 255 && bytes[11] == 255 {
                return bytes[12] != 0 && bytes[12] != 127
            }
        }
        return true
    }

    func park(in window: UIWindow) {
        guard panel == nil, webView.superview !== window else { return }
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.frame = window.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.insertSubview(webView, at: 0)
    }

    func detach() {
        LegacyBrowserAgent.shared.cancelApproval(for: self)
        webView.stopLoading()
        webView.removeFromSuperview()
    }

    func setManualControl(_ active: Bool) {
        guard !standalone, active != manualControl else { return }
        manualControl = active
        controlGeneration += 1
        indexed = false
        webView.isUserInteractionEnabled = active
        if active {
            approvedURL = nil
            provisionalHost = nil
            LegacyBrowserAgent.shared.cancelApproval(for: self)
        } else {
            panel?.view.endEditing(true)
        }
        webView.callAsyncJavaScript("globalThis.__dshBrowser?.clearIndex?.()", arguments: [:], in: nil, in: Self.world) { _ in }
        setNotice(nil)
    }

    func manuallyOpen(_ input: String) {
        do {
            let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw LegacyBrowserError("请输入网页地址。") }
            let url = try Self.address(text.contains("://") ? text : "https://" + text)
            setManualControl(true)
            load(URLRequest(url: url))
        } catch {
            setNotice("请输入有效的 HTTP 或 HTTPS 网页地址。")
        }
    }

    func manuallyBack() {
        setManualControl(true)
        webView.goBack()
    }

    func manuallyReload() {
        guard webView.url != nil else { return }
        setManualControl(true)
        webView.reload()
    }

    func perform(_ operation: String, args: [String: Any], url: URL?) async throws -> [String: Any] {
        guard Self.script != nil else { throw LegacyBrowserError("This installation is missing the browser page controller.") }
        let generation = controlGeneration
        try checkControl(generation)
        guard !busy else { throw LegacyBrowserError("The browser is still performing another operation.") }
        guard let window = LegacyBrowserAgent.shared.activeWindow else {
            throw LegacyBrowserError("Bring Fish Pocket to the foreground to use its browser.")
        }
        if let panel, panel.viewIfLoaded?.window?.windowScene?.activationState != .foregroundActive {
            throw LegacyBrowserError("Bring the window showing this browser to the foreground.")
        }
        park(in: window)
        busy = true
        refusedNavigation = false
        panel?.refresh()
        defer {
            busy = false
            panel?.refresh()
        }

        if let url {
            let approved = await withCheckedContinuation { continuation in
                LegacyBrowserAgent.shared.approve(url, method: "GET", for: self) { continuation.resume(returning: $0) }
            }
            try checkControl(generation)
            guard approved else {
                throw LegacyBrowserError("The user did not approve opening the browser address. No page was opened.")
            }
            approvedURL = url
            load(URLRequest(url: url))
            try await waitForPage(generation)
            return try await read(generation)
        }

        guard webView.url != nil else { throw LegacyBrowserError("Use browser open to load a page first.") }
        if webView.isLoading { try await waitForPage(generation) }
        switch operation {
        case "read": return try await read(generation)
        case "screenshot": return try await screenshot(generation)
        default: return try await interact(operation, args: args, generation: generation)
        }
    }

    private func checkControl(_ generation: Int) throws {
        guard !manualControl, generation == controlGeneration else {
            throw LegacyBrowserError("The user has taken over this browser. Wait for them to return control.")
        }
    }

    private func read(_ generation: Int) async throws -> [String: Any] {
        try checkControl(generation)
        if let loadError { throw LegacyBrowserError("The webpage did not load: \(loadError.localizedDescription)") }
        let value = try await run("return await globalThis.__dshBrowser.read()")
        try checkControl(generation)
        guard var state = value as? [String: Any] else { throw LegacyBrowserError("This page could not be read.") }
        indexed = true
        state["loading"] = webView.isLoading
        return state
    }

    private func interact(_ operation: String, args: [String: Any], generation: Int) async throws -> [String: Any] {
        if operation != "scroll" && !indexed {
            throw LegacyBrowserError("Read this page to get fresh element numbers before clicking or typing.")
        }
        let index = args["index"] as? NSNumber
        let script: String
        let arguments: [String: Any]
        switch operation {
        case "click":
            script = "return await globalThis.__dshBrowser.click(index)"
            arguments = ["index": index ?? 0]
        case "type":
            script = "return await globalThis.__dshBrowser.type(index, text)"
            arguments = ["index": index ?? 0, "text": args["text"] as? String ?? ""]
        default:
            script = """
            if (index !== null && !globalThis.__dshBrowser.indexed()) await globalThis.__dshBrowser.read();
            return await globalThis.__dshBrowser.scroll(down, pages, undefined, index ?? undefined);
            """
            arguments = [
                "index": index.map { $0 as Any } ?? NSNull(),
                "down": (args["direction"] as? String) != "up",
                "pages": (args["pages"] as? NSNumber) ?? 1,
            ]
            if index != nil && !indexed { throw LegacyBrowserError("Read this page to number its scrollable regions.") }
        }
        let before = webView.url
        let result: [String: Any]?
        do {
            result = try await run(script, arguments: arguments) as? [String: Any]
        } catch {
            try checkControl(generation)
            guard webView.isLoading || webView.url != before || LegacyBrowserAgent.shared.hasApproval(for: self) else { throw error }
            result = nil
        }
        try checkControl(generation)
        if result?["success"] as? Bool == false {
            throw LegacyBrowserError(result?["message"] as? String ?? "The page refused the browser action.")
        }
        try await waitForPage(generation)
        var state = try await read(generation)
        state["action"] = result?["message"] as? String ?? "Browser interaction completed."
        return state
    }

    private func screenshot(_ generation: Int) async throws -> [String: Any] {
        guard webView.bounds.width > 0, webView.bounds.height > 0 else {
            throw LegacyBrowserError("The browser page is not visible to WebKit yet.")
        }
        let document = documentGeneration
        try await checkScreenshotPage(generation, document)
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = true
        configuration.snapshotWidth = NSNumber(value: Double(min(webView.bounds.width, 850)))
        let image: UIImage = try await awaitWebKit { complete in
            webView.takeSnapshot(with: configuration) { image, error in
                if let image { complete(.success(image)) }
                else { complete(.failure(error ?? LegacyBrowserError("WebKit could not capture the page."))) }
            }
        }
        try await checkScreenshotPage(generation, document)
        guard let data = image.jpegData(compressionQuality: 0.75) else {
            throw LegacyBrowserError("WebKit's screenshot could not be encoded.")
        }
        return [
            "image": ["data": data.base64EncodedString(), "mediaType": "image/jpeg"],
            "title": webView.title ?? "",
            "url": webView.url?.absoluteString ?? "",
        ]
    }

    private func checkScreenshotPage(_ generation: Int, _ document: Int) async throws {
        // The controller identifies sensitive controls in the current document.
        // Check around capture so pending navigation cannot switch the screenshot to a login page.
        try checkControl(generation)
        guard (try await run("return globalThis.__dshBrowser?.containsCredentialFields?.() === false") as? Bool) == true else {
            throw LegacyBrowserError("This page contains a sign-in or verification field. Use the browser's manual view.")
        }
        try checkControl(generation)
        guard documentGeneration == document else {
            throw LegacyBrowserError("The page changed while capturing the screenshot. Read it again first.")
        }
    }

    private func run(_ script: String, arguments: [String: Any] = [:]) async throws -> Any? {
        try await awaitWebKit { complete in
            webView.callAsyncJavaScript(script, arguments: arguments, in: nil, in: Self.world) { result in
                switch result {
                case .success(let value): complete(.success(value))
                case .failure(let error): complete(.failure(error))
                }
            }
        }
    }

    private func awaitWebKit<T>(_ start: (@escaping (Result<T, Error>) -> Void) -> Void) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let reply = LegacyBrowserWebKitReply(continuation)
            reply.timeout = Task { @MainActor in
                do { try await Task.sleep(nanoseconds: 12_000_000_000) } catch { return }
                reply.finish(.failure(LegacyBrowserError("The page did not answer in 12 seconds.")))
            }
            start { reply.finish($0) }
        }
    }

    private func waitForPage(_ generation: Int) async throws {
        try await Task.sleep(nanoseconds: 300_000_000)
        let deadline = DispatchTime.now() + .seconds(46)
        while webView.isLoading || LegacyBrowserAgent.shared.hasApproval(for: self) {
            try checkControl(generation)
            guard DispatchTime.now() < deadline else {
                LegacyBrowserAgent.shared.cancelApproval(for: self)
                throw LegacyBrowserError("The browser is still waiting for the page or its confirmation.")
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        try checkControl(generation)
        if refusedNavigation { throw LegacyBrowserError("The requested navigation was not approved.") }
        if let loadError { throw LegacyBrowserError("The webpage did not load: \(loadError.localizedDescription)") }
    }

    private func load(_ request: URLRequest) {
        webView.stopLoading()
        loadError = nil
        indexed = false
        setNotice(nil)
        webView.load(request)
    }

    private func authorize(_ request: URLRequest, url: URL, then apply: @escaping (Bool) -> Void) {
        let generation = controlGeneration
        LegacyBrowserAgent.shared.approve(url, method: request.httpMethod ?? "GET", for: self) { [weak self] accepted in
            guard let self else { apply(false); return }
            let allowed = accepted && !self.manualControl && generation == self.controlGeneration
            if !allowed && generation == self.controlGeneration {
                self.refusedNavigation = true
                self.setNotice("未确认打开网页。")
            }
            apply(allowed)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        if action.targetFrame?.isMainFrame == false {
            return decisionHandler(Self.allowed(url) || url.absoluteString == "about:blank" ? .allow : .cancel)
        }
        guard Self.allowed(url), !action.shouldPerformDownload else { return decisionHandler(.cancel) }
        if action.targetFrame == nil || manualControl { return decisionHandler(.allow) }
        if approvedURL == url {
            approvedURL = nil
            provisionalHost = url.host?.lowercased()
            return decisionHandler(.allow)
        }
        if action.navigationType == .other, webView.isLoading, provisionalHost == url.host?.lowercased(),
           (action.request.httpMethod ?? "GET") == "GET" {
            return decisionHandler(.allow)
        }
        authorize(action.request, url: url) { [weak self] accepted in
            if accepted { self?.provisionalHost = url.host?.lowercased() }
            decisionHandler(accepted ? .allow : .cancel)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard let url = navigationResponse.response.url,
              Self.allowed(url) || (!navigationResponse.isForMainFrame && url.absoluteString == "about:blank"),
              navigationResponse.canShowMIMEType else { return decisionHandler(.cancel) }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard action.targetFrame == nil, let url = action.request.url, Self.allowed(url) else { return nil }
        if manualControl { load(action.request) }
        else {
            authorize(action.request, url: url) { [weak self] accepted in
                guard accepted, let self else { return }
                self.approvedURL = url
                self.load(action.request)
            }
        }
        return nil
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        documentGeneration += 1
        approvedURL = nil
        provisionalHost = nil
        loadError = nil
        indexed = false
        setNotice(nil)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        documentGeneration += 1
        indexed = false
        panel?.refresh()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { panel?.refresh() }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        failed(LegacyBrowserError("The browser page closed. Reload the address."))
    }

    private func failed(_ error: Error) {
        let nsError = error as NSError
        guard nsError.domain != NSURLErrorDomain || nsError.code != NSURLErrorCancelled else { return }
        approvedURL = nil
        provisionalHost = nil
        indexed = false
        loadError = error
        setNotice("网页加载失败。\n\(error.localizedDescription)")
    }

    private func setNotice(_ message: String?) {
        notice = message
        panel?.refresh()
    }
}

@MainActor
private final class LegacyBrowserWebKitReply<Value> {
    private var continuation: CheckedContinuation<Value, Error>?
    var timeout: Task<Void, Never>?

    init(_ continuation: CheckedContinuation<Value, Error>) { self.continuation = continuation }

    func finish(_ result: Result<Value, Error>) {
        guard let pending = continuation else { return }
        continuation = nil
        timeout?.cancel()
        timeout = nil
        pending.resume(with: result)
    }
}
