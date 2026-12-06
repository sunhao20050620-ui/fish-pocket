import Combine
import OSLog
import SafariServices
import SwiftUI
import UIKit
import UserNotifications
import WebKit

@main
@MainActor
final class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        NativeBridge.install()
        LegacyBrowserAgent.install()
        return true
    }

    func applicationWillTerminate(_ application: UIApplication) {
        LegacyBackgroundKeeper.shared.stop()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}

@MainActor
final class LegacySceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private static var connected = Set<String>()
    private static var onScreen = Set<String>()
    private var viewController: LegacyViewController? { window?.rootViewController as? LegacyViewController }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        Self.connected.insert(session.persistentIdentifier)
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = LegacyViewController()
        self.window = window
        window.makeKeyAndVisible()
        route(options.urlContexts)
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        Self.onScreen.insert(scene.session.persistentIdentifier)
        Self.updateKeepAlive()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        Self.onScreen.insert(scene.session.persistentIdentifier)
        Self.updateKeepAlive()
        if let window {
            NativeBridge.install(window: window)
            LegacyBrowserAgent.shared.use(window: window)
        }
        viewController?.refreshShareImports()
        viewController?.showPendingShareInbox()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        Self.onScreen.remove(scene.session.persistentIdentifier)
        Self.updateKeepAlive()
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        if let window { LegacyBrowserAgent.shared.disconnect(window: window) }
        Self.onScreen.remove(scene.session.persistentIdentifier)
        Self.connected.remove(scene.session.persistentIdentifier)
        Self.updateKeepAlive()
        window = nil
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        route(contexts)
    }

    private func route(_ contexts: Set<UIOpenURLContext>) {
        let scheme = Bundle.main.object(forInfoDictionaryKey: "DshURLScheme") as? String
        if contexts.contains(where: { context in
            let url = context.url
            return scheme != nil && url.scheme?.lowercased() == scheme && url.host == "share"
                && (url.path.isEmpty || url.path == "/") && url.query == nil
                && url.fragment == nil && url.user == nil && url.password == nil && url.port == nil
        }) {
            viewController?.requestShareInbox()
        }
    }

    private static func updateKeepAlive() {
        if connected.isEmpty {
            LegacyBackgroundKeeper.shared.stop()
        } else {
            LegacyBackgroundKeeper.shared.setBackgrounded(onScreen.isEmpty)
        }
    }
}

@MainActor
private final class LegacyViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    private static let log = Logger(subsystem: "com.wsw.dsh-ios.legacy15", category: "startup")
    private static let startupHandler = "fishPocketStartup"
    private static let deepSeekLoginHandler = "fishPocketDeepSeekLogin"

    private let engine = LegacyEngine.shared
    private let shareButton = UIButton(type: .system)
    private let overlay = UIView()
    private let status = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let retry = UIButton(type: .system)
    private lazy var webView: WKWebView = {
        let configuration = WKWebViewConfiguration()
        let scripts = configuration.userContentController
        let messages = WebMessages(owner: self)
        scripts.add(messages, name: Self.startupHandler)
        scripts.add(messages, name: Self.deepSeekLoginHandler)
        return WKWebView(frame: .zero, configuration: configuration)
    }()
    private lazy var shareImport = LegacyShareImport(owner: self, webView: webView) { [weak self] in
        guard let self, self.overlay.isHidden, let url = self.webView.url, self.isEnginePage(url),
              let port = url.port else { return nil }
        return "http://127.0.0.1:\(port)"
    }
    private var observation: AnyCancellable?
    private var engineURL: URL?
    private var loading: WKNavigation?
    private var startupID: String?
    private var startupTimeout: Task<Void, Never>?
    private var startupError: StartupEvent?
    private var sessionExport: (download: WKDownload, file: URL)?
    private var hasAppeared = false
    private var shareInboxRequested = false

    private static let compatibilityJavaScript: String? = {
        guard let url = Bundle.main.url(forResource: "ios15-web-compat", withExtension: "js", subdirectory: "nodejs-project") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)

        // WebKit can defer layout in a hidden view. Cover it while its controls render.
        overlay.backgroundColor = .systemBackground
        overlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(overlay)

        let nativeSettings = UIButton(type: .system)
        var nativeSettingsStyle = UIButton.Configuration.plain()
        nativeSettingsStyle.title = "本机能力"
        nativeSettings.configuration = nativeSettingsStyle
        nativeSettings.accessibilityIdentifier = "fish-pocket-native-settings"
        nativeSettings.addTarget(self, action: #selector(openNativeSettings), for: .touchUpInside)

        let browserButton = UIButton(type: .system)
        browserButton.configuration = .plain()
        browserButton.configuration?.title = "浏览器"
        browserButton.accessibilityIdentifier = "fish-pocket-browser"
        browserButton.addTarget(self, action: #selector(openBrowser), for: .touchUpInside)

        shareButton.configuration = .plain()
        shareButton.accessibilityIdentifier = "fish-pocket-import"
        shareButton.addTarget(self, action: #selector(openShareImport), for: .touchUpInside)
        shareImport.countChanged = { [weak self] count in
            self?.shareButton.configuration?.title = count > 0 ? "导入（\(count)）" : "导入"
        }
        refreshShareImports()

        let toolbar = UIStackView(arrangedSubviews: [browserButton, shareButton, nativeSettings])
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(toolbar)

        status.textAlignment = .center
        status.numberOfLines = 0
        status.font = .preferredFont(forTextStyle: .body)
        status.adjustsFontForContentSizeCategory = true
        overlay.accessibilityIdentifier = "fish-pocket-startup"
        spinner.hidesWhenStopped = true
        retry.setTitle("重试", for: .normal)
        retry.addTarget(self, action: #selector(retryLoading), for: .touchUpInside)

        let panel = UIStackView(arrangedSubviews: [spinner, status, retry])
        panel.axis = .vertical
        panel.alignment = .center
        panel.spacing = 12
        panel.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(panel)
        let safeArea = overlay.safeAreaLayoutGuide
        let webArea = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: webArea.topAnchor),
            toolbar.leadingAnchor.constraint(greaterThanOrEqualTo: webArea.leadingAnchor, constant: 8),
            toolbar.trailingAnchor.constraint(equalTo: webArea.trailingAnchor, constant: -8),
            toolbar.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            webView.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            webView.bottomAnchor.constraint(equalTo: webArea.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: webArea.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: webArea.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            overlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            panel.centerXAnchor.constraint(equalTo: safeArea.centerXAnchor),
            panel.centerYAnchor.constraint(equalTo: safeArea.centerYAnchor),
            panel.leadingAnchor.constraint(greaterThanOrEqualTo: safeArea.leadingAnchor, constant: 24),
            panel.trailingAnchor.constraint(lessThanOrEqualTo: safeArea.trailingAnchor, constant: -24),
        ])

        observation = engine.$phase.sink { [weak self] phase in self?.render(phase) }
        engine.start()
    }

    func refreshShareImports() {
        if isViewLoaded { shareImport.refresh() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasAppeared = true
        showPendingShareInbox()
    }

    func requestShareInbox() {
        shareInboxRequested = true
        showPendingShareInbox()
    }

    func showPendingShareInbox() {
        guard shareInboxRequested, hasAppeared,
              viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive else { return }
        openShareImport()
    }

    @objc private func openShareImport() {
        if shareImport.open() { shareInboxRequested = false }
    }

    @objc private func openBrowser() {
        guard presentedViewController == nil else { return }
        LegacyBrowserAgent.shared.showBrowser(from: self)
    }

    private func render(_ phase: LegacyEngine.Phase) {
        stopStartup()
        engineURL = nil
        switch phase {
        case .starting:
            recordStartup("starting")
            Self.log.info("engine-starting")
            showStatus("正在启动本机引擎…", busy: true)
        case let .running(url, _):
            recordStartup("engine-ready")
            Self.log.info("engine-ready")
            engineURL = url
            loadPage(url)
        case let .failed(message):
            recordStartup("chat-failed", code: "engine")
            Self.log.error("chat-failed engine")
            showStatus(message, canRetry: engine.canRestart)
        case .unsupported:
            recordStartup("chat-failed", code: "unsupported-cpu")
            Self.log.error("chat-failed unsupported-cpu")
            showStatus("这台 iPhone 的处理器无法运行本机引擎。")
        }
    }

    private func loadPage(_ url: URL) {
        stopStartup()
        startupError = nil
        guard let compatibility = Self.compatibilityJavaScript else {
            failStartup("missing-compatibility", message: "安装包缺少会话页面的兼容文件。")
            return
        }
        let id = UUID().uuidString
        startupID = id
        let scripts = webView.configuration.userContentController
        scripts.removeAllUserScripts()
        scripts.addUserScript(WKUserScript(source: Self.startupJavaScript(id: id), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        scripts.addUserScript(WKUserScript(source: compatibility, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        recordStartup("page-loading")
        Self.log.info("chat-loading")
        showStatus("正在打开会话…", busy: true)
        loading = webView.load(URLRequest(url: url))
        startupTimeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 40_000_000_000) } catch { return }
            guard let self else { return }
            let code = self.startupError?.rawValue ?? "page-timeout"
            self.failStartup(code, message: "会话界面加载超时。\n（\(code)）")
        }
    }

    private func stopStartup() {
        startupTimeout?.cancel()
        startupTimeout = nil
        loading = nil
        startupID = nil
        webView.stopLoading()
    }

    private func failStartup(_ code: String, message: String, canRetry: Bool = true) {
        stopStartup()
        recordStartup("chat-failed", code: code)
        Self.log.error("chat-failed \(code, privacy: .public)")
        showStatus(message, canRetry: canRetry)
    }

    private func recordStartup(_ stage: String, code: String? = nil) {
        var fields = ["stage": stage]
        fields["code"] = code
        do {
            let directory = try FileManager.default.url(
                for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            )
            let data = try JSONEncoder().encode(fields)
            try data.write(to: directory.appendingPathComponent("FishPocket-startup.json"), options: .atomic)
        } catch {
            Self.log.error("startup-state-write-failed")
        }
    }

    private func showStatus(_ message: String, busy: Bool = false, canRetry: Bool = false) {
        overlay.isHidden = false
        webView.accessibilityElementsHidden = true
        status.text = message
        retry.isHidden = !canRetry
        if busy { spinner.startAnimating() } else { spinner.stopAnimating() }
    }

    @objc private func retryLoading() {
        if let engineURL { loadPage(engineURL) } else { engine.restart() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let loading, loading === navigation else { return }
        recordStartup("page-loaded")
        Self.log.info("chat-html-loaded")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard let loading, loading === navigation else { return }
        let code = (error as NSError).code
        failStartup("navigation-\(code)", message: "无法打开本机会话。\n（\(code)）", canRetry: engineURL != nil)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard engineURL != nil else { return }
        failStartup("web-process", message: "会话页面已关闭。")
    }

    private func isEnginePage(_ url: URL) -> Bool {
        guard let engineURL else { return false }
        return url.scheme == engineURL.scheme && url.host == engineURL.host && url.port == engineURL.port
    }

    private func isSessionExport(_ url: URL) -> Bool {
        isEnginePage(url) && url.path == "/api/session.export"
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        if action.shouldPerformDownload, isSessionExport(url) {
            return decisionHandler(.download)
        }
        if isEnginePage(url) || (action.targetFrame?.isMainFrame == false && url.absoluteString == "about:blank") {
            return decisionHandler(.allow)
        }
        if action.navigationType == .linkActivated, ["http", "https"].contains(url.scheme ?? "") {
            if !openDeepSeekLogin(url) { UIApplication.shared.open(url) }
        }
        decisionHandler(.cancel)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor response: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        if let url = response.response.url, isSessionExport(url) {
            let status = (response.response as? HTTPURLResponse)?.statusCode
            if status == 200, response.response.mimeType == "application/zip" {
                decisionHandler(.download)
            } else {
                decisionHandler(.cancel)
                showSessionExportError("无法下载会话日志，请重试。")
            }
            return
        }
        guard loading != nil, response.isForMainFrame,
              let http = response.response as? HTTPURLResponse, http.statusCode >= 400 else {
            return decisionHandler(.allow)
        }
        decisionHandler(.cancel)
        failStartup("http-\(http.statusCode)", message: "无法打开本机会话。\n（HTTP \(http.statusCode)）")
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.mimeType == "application/zip", let url = http.url, isSessionExport(url) else {
            completionHandler(nil)
            showSessionExportError("无法下载会话日志，请重试。")
            return
        }
        guard sessionExport == nil else {
            completionHandler(nil)
            showSessionExportError("已有会话日志正在导出，请稍后重试。")
            return
        }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let suggested = (suggestedFilename as NSString).lastPathComponent
        let filename = suggested.hasPrefix("dsh-session-") && suggested.hasSuffix(".zip") ? suggested : "dsh-session.zip"
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let file = directory.appendingPathComponent(filename)
            sessionExport = (download, file)
            completionHandler(file)
        } catch {
            completionHandler(nil)
            showSessionExportError("无法保存会话日志，请重试。")
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let export = sessionExport, export.download === download else { return }
        var presenter: UIViewController = self
        while let presented = presenter.presentedViewController, !presented.isBeingDismissed { presenter = presented }
        guard presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil else {
            removeSessionExport(export.file)
            return
        }
        let share = UIActivityViewController(activityItems: [export.file], applicationActivities: nil)
        if let popover = share.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        share.completionWithItemsHandler = { [weak self] _, _, _, _ in
            self?.removeSessionExport(export.file)
        }
        presenter.present(share, animated: true)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let export = sessionExport, export.download === download else { return }
        removeSessionExport(export.file)
        showSessionExportError("会话日志下载失败，请重试。")
    }

    private func removeSessionExport(_ file: URL) {
        sessionExport = nil
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    private func showSessionExportError(_ message: String) {
        guard viewIfLoaded?.window != nil, presentedViewController == nil else { return }
        let alert = UIAlertController(title: "会话日志", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if action.targetFrame == nil, let url = action.request.url {
            if isEnginePage(url) {
                webView.load(action.request)
            } else if action.navigationType == .linkActivated {
                _ = openDeepSeekLogin(url)
            }
        }
        return nil
    }

    private func openDeepSeekLogin(_ url: URL) -> Bool {
        guard url.scheme == "https", url.host == "platform.deepseek.com",
              url.port == nil || url.port == 443, url.user == nil, url.password == nil,
              url.path == "/dsh/authorize", url.fragment == nil else { return false }
        if viewIfLoaded?.window != nil, presentedViewController == nil {
            // Keep the local OAuth listener active while Safari handles the account page.
            let browser = SFSafariViewController(url: url)
            browser.modalPresentationStyle = .pageSheet
            present(browser, animated: true)
        }
        return true
    }

    @objc private func openNativeSettings() {
        guard viewIfLoaded?.window != nil, presentedViewController == nil else { return }
        let settings = UIHostingController(rootView: LegacyNativeCapabilitiesView())
        settings.modalPresentationStyle = .formSheet
        present(settings, animated: true)
    }

    @MainActor
    private final class WebMessages: NSObject, WKScriptMessageHandler {
        weak var owner: LegacyViewController?

        init(owner: LegacyViewController) { self.owner = owner }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let owner, message.frameInfo.isMainFrame,
                  let url = message.frameInfo.request.url, owner.isEnginePage(url) else { return }
            if message.name == LegacyViewController.deepSeekLoginHandler {
                guard let address = message.body as? String, let loginURL = URL(string: address) else { return }
                _ = owner.openDeepSeekLogin(loginURL)
                return
            }
            guard message.name == LegacyViewController.startupHandler, let startupID = owner.startupID,
                  let fields = message.body as? [String: String], fields["id"] == startupID,
                  let name = fields["event"], let event = StartupEvent(rawValue: name) else { return }
            owner.receiveStartupEvent(event)
        }
    }

    private func receiveStartupEvent(_ event: StartupEvent) {
        if event == .ready {
            startupTimeout?.cancel()
            startupTimeout = nil
            loading = nil
            startupID = nil
            spinner.stopAnimating()
            overlay.isHidden = true
            webView.accessibilityElementsHidden = false
            recordStartup("chat-ready")
            Self.log.info("chat-ready")
        } else {
            if event.isError, startupError == nil { startupError = event }
            Self.log.info("chat-web \(event.rawValue, privacy: .public)")
        }
    }

    private enum StartupEvent: String {
        case entered = "document-start"
        case boot = "scripts-ready"
        case ready = "controls-ready"
        case syntax = "javascript-syntax"
        case reference = "javascript-reference"
        case type = "javascript-type"
        case script = "javascript-error"
        case resource = "script-resource"
        case rejection = "javascript-rejection"

        var isError: Bool { self != .entered && self != .boot && self != .ready }
    }

    private static func startupJavaScript(id: String) -> String {
        """
    (function () {
        // Report fixed event names only. URLs, error messages and stacks may contain tokens or text.
        const channel = window.webkit.messageHandlers.\(startupHandler);
        const events = new Set();
        const report = (event) => {
            if (events.has(event)) return;
            events.add(event);
            channel.postMessage({ id: '\(id)', event });
        };
        report('document-start');
        function scriptError(event) {
            if (event.target instanceof HTMLScriptElement) return report('script-resource');
            switch (event.error && event.error.name) {
                case 'SyntaxError': return report('javascript-syntax');
                case 'ReferenceError': return report('javascript-reference');
                case 'TypeError': return report('javascript-type');
                default: if (event instanceof ErrorEvent) report('javascript-error');
            }
        }
        function rejection() { report('javascript-rejection'); }
        addEventListener('error', scriptError, true);
        addEventListener('unhandledrejection', rejection);
        try {
            if (localStorage.getItem('ds-bot:surface') === null) localStorage.setItem('ds-bot:surface', 'agent');
        } catch (_) {}
        function visible(element) {
            const box = element.getBoundingClientRect();
            return box.width > 0 && box.height > 0 && box.right > 0 && box.bottom > 0
                && box.left < innerWidth && box.top < innerHeight && getComputedStyle(element).visibility === 'visible';
        }
        let sawBoot = false;
        function stop() {
            clearInterval(timer);
            clearTimeout(deadline);
            removeEventListener('error', scriptError, true);
            removeEventListener('unhandledrejection', rejection);
        }
        const timer = setInterval(() => {
            if (!sawBoot && window.__DSH_BOOT_READY__) {
                sawBoot = true;
                window.__DSH_BOOT_READY__.promise.then(() => report('scripts-ready'));
            }
            const input = [...document.querySelectorAll('[data-composer-input][contenteditable="true"]')].some(visible);
            // DS Bot and DSH supply different model buttons, and their accessible names are localized.
            const model = [...document.querySelectorAll('button.bt-model-trigger, button._7KE1Ra_trigger')].some(visible);
            if (!input || !model) return;
            stop();
            report('controls-ready');
        }, 200);
        const deadline = setTimeout(stop, 40000);
    })();
    """
    }
}
