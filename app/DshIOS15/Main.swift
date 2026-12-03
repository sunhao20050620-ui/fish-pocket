import Combine
import UIKit
import WebKit

@main
@MainActor
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = LegacyViewController()
        window.makeKeyAndVisible()
        self.window = window
        return true
    }
}

@MainActor
private final class LegacyViewController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    private let engine = LegacyEngine.shared
    private let status = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let retry = UIButton(type: .system)
    private let webView: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(WKUserScript(
            source: compatibilityJavaScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        return WKWebView(frame: .zero, configuration: configuration)
    }()
    private var observation: AnyCancellable?
    private var engineURL: URL?
    private var loading: WKNavigation?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.isHidden = true
        view.addSubview(webView)

        status.textAlignment = .center
        status.numberOfLines = 0
        status.font = .preferredFont(forTextStyle: .body)
        status.adjustsFontForContentSizeCategory = true
        spinner.hidesWhenStopped = true
        retry.setTitle("重试", for: .normal)
        retry.addTarget(self, action: #selector(retryLoading), for: .touchUpInside)

        let panel = UIStackView(arrangedSubviews: [spinner, status, retry])
        panel.axis = .vertical
        panel.alignment = .center
        panel.spacing = 12
        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel)
        let safeArea = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: safeArea.topAnchor),
            webView.bottomAnchor.constraint(equalTo: safeArea.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor),
            panel.centerXAnchor.constraint(equalTo: safeArea.centerXAnchor),
            panel.centerYAnchor.constraint(equalTo: safeArea.centerYAnchor),
            panel.leadingAnchor.constraint(greaterThanOrEqualTo: safeArea.leadingAnchor, constant: 24),
            panel.trailingAnchor.constraint(lessThanOrEqualTo: safeArea.trailingAnchor, constant: -24),
        ])

        observation = engine.$phase.sink { [weak self] phase in self?.render(phase) }
        engine.start()
    }

    private func render(_ phase: LegacyEngine.Phase) {
        webView.stopLoading()
        loading = nil
        engineURL = nil
        switch phase {
        case .starting:
            showStatus("正在启动本机引擎…", busy: true)
        case let .running(url, _):
            engineURL = url
            loadPage(url)
        case let .failed(message):
            showStatus(message, canRetry: engine.canRestart)
        case .unsupported:
            showStatus("这台 iPhone 的处理器无法运行本机引擎。")
        }
    }

    private func loadPage(_ url: URL) {
        showStatus("正在打开会话…", busy: true)
        loading = webView.load(URLRequest(url: url))
    }

    private func showStatus(_ message: String, busy: Bool = false, canRetry: Bool = false) {
        webView.isHidden = true
        status.text = message
        status.isHidden = false
        retry.isHidden = !canRetry
        if busy { spinner.startAnimating() } else { spinner.stopAnimating() }
    }

    @objc private func retryLoading() {
        if let engineURL { loadPage(engineURL) } else { engine.restart() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation === loading else { return }
        loading = nil
        spinner.stopAnimating()
        status.isHidden = true
        retry.isHidden = true
        webView.isHidden = false
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard loading === navigation else { return }
        loading = nil
        showStatus("无法打开本机会话。", canRetry: engineURL != nil)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard engineURL != nil else { return }
        showStatus("会话页面已关闭。", canRetry: true)
    }

    private func isEnginePage(_ url: URL) -> Bool {
        guard let engineURL else { return false }
        return url.scheme == engineURL.scheme && url.host == engineURL.host && url.port == engineURL.port
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        if isEnginePage(url) || (action.targetFrame?.isMainFrame == false && url.absoluteString == "about:blank") {
            return decisionHandler(.allow)
        }
        if action.navigationType == .linkActivated, ["http", "https"].contains(url.scheme ?? "") {
            UIApplication.shared.open(url)
        }
        decisionHandler(.cancel)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if action.targetFrame == nil, let url = action.request.url, isEnginePage(url) {
            webView.load(action.request)
        }
        return nil
    }

    // The bundled frontend uses APIs shipped after the first iOS 15 WebKit releases.
    private static let compatibilityJavaScript = """
    (function () {
        if (!Array.prototype.at) {
            Object.defineProperty(Array.prototype, 'at', {
                configurable: true, writable: true,
                value: function (index) {
                    'use strict';
                    if (this == null) throw new TypeError('Array.at called on null or undefined');
                    const length = Math.min(Math.max(Math.trunc(+this.length) || 0, 0), Number.MAX_SAFE_INTEGER);
                    const offset = Math.trunc(+index) || 0;
                    const resolved = offset < 0 ? length + offset : offset;
                    return resolved >= 0 && resolved < length ? this[resolved] : undefined;
                }
            });
        }
        if (!Object.hasOwn) {
            Object.defineProperty(Object, 'hasOwn', {
                configurable: true, writable: true,
                value: function (object, key) { return Object.prototype.hasOwnProperty.call(object, key); }
            });
        }
        try {
            if (localStorage.getItem('ds-bot:surface') === null) localStorage.setItem('ds-bot:surface', 'agent');
        } catch (_) {}
    })();
    """
}
