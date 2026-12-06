import UIKit

@MainActor
final class LegacyBrowserViewController: UIViewController, UITextFieldDelegate {
    private let page: LegacyBrowserPage
    private let address = UITextField()
    private let message = UILabel()
    private lazy var handoff = UIBarButtonItem(title: nil, style: .plain, target: self, action: #selector(toggleControl))
    private lazy var back = UIBarButtonItem(
        image: UIImage(systemName: "chevron.backward"), style: .plain, target: self, action: #selector(goBack)
    )
    private lazy var reload = UIBarButtonItem(
        image: UIImage(systemName: "arrow.clockwise"), style: .plain, target: self, action: #selector(reloadPage)
    )

    init(page: LegacyBrowserPage) {
        self.page = page
        super.init(nibName: nil, bundle: nil)
        page.panel = self
    }

    required init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "浏览器"
        view.backgroundColor = .systemBackground

        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "关闭", style: .done, target: self, action: #selector(close))
        handoff.accessibilityIdentifier = "fish-pocket-browser-control"
        back.accessibilityLabel = "后退"
        reload.accessibilityLabel = "重新载入"
        navigationItem.rightBarButtonItems = page.standalone ? [reload, back] : [handoff, reload, back]

        address.borderStyle = .roundedRect
        address.placeholder = "输入网页地址"
        address.accessibilityIdentifier = "fish-pocket-browser-address"
        address.keyboardType = .URL
        address.returnKeyType = .go
        address.autocapitalizationType = .none
        address.autocorrectionType = .no
        address.clearButtonMode = .whileEditing
        address.delegate = self

        let go = UIButton(type: .system)
        go.configuration = .plain()
        go.configuration?.title = "前往"
        go.accessibilityIdentifier = "fish-pocket-browser-go"
        go.setContentCompressionResistancePriority(.required, for: .horizontal)
        go.addTarget(self, action: #selector(goToAddress), for: .touchUpInside)
        let addressBar = UIStackView(arrangedSubviews: [address, go])
        addressBar.spacing = 6
        addressBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(addressBar)

        message.font = .preferredFont(forTextStyle: .footnote)
        message.adjustsFontForContentSizeCategory = true
        message.numberOfLines = 0
        message.textColor = .secondaryLabel

        let webView = page.webView
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = false
        let content = UIStackView(arrangedSubviews: [message, webView])
        content.axis = .vertical
        content.spacing = 6
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            addressBar.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
            addressBar.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
            addressBar.topAnchor.constraint(equalTo: guide.topAnchor, constant: 6),
            addressBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            content.topAnchor.constraint(equalTo: addressBar.bottomAnchor, constant: 6),
            content.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
        ])
        refresh()
    }

    func refresh() {
        guard isViewLoaded else { return }
        handoff.title = page.manualControl ? "交回智能体" : "接管"
        if !address.isFirstResponder { address.text = page.webView.url?.absoluteString }
        back.isEnabled = page.webView.canGoBack
        reload.isEnabled = page.webView.url != nil
        let status = page.notice ?? (page.busy && !page.manualControl ? "智能体正在操作…" : nil)
        message.text = status
        message.isHidden = status == nil
    }

    func textFieldDidBeginEditing(_ textField: UITextField) { page.setManualControl(true) }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        goToAddress()
        return false
    }

    @objc private func goToAddress() {
        let input = address.text ?? ""
        address.resignFirstResponder()
        page.manuallyOpen(input)
    }

    @objc private func toggleControl() {
        page.setManualControl(!page.manualControl)
    }

    @objc private func goBack() { page.manuallyBack() }

    @objc private func reloadPage() { page.manuallyReload() }

    @objc private func close() {
        let window = view.window
        dismiss(animated: true) { [page, weak self] in
            guard page.panel == nil || page.panel === self else { return }
            page.panel = nil
            if let window { page.park(in: window) }
        }
    }
}
