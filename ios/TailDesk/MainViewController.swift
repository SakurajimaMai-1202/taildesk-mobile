import UIKit

/// 唯一的畫面：主機位址和權杖、連線／中斷、遠端畫面、把文字送到主機的輸入列。
final class MainViewController: UIViewController, SessionControllerDelegate, UITextFieldDelegate {
    private let addressField = UITextField()
    private let tokenField = UITextField()
    private let connectButton = UIButton(type: .system)
    private let statusLabel = UILabel()
    private let noticeLabel = UILabel()
    private let canvas = RemoteTouchCanvasView()
    private let textField = UITextField()
    private let sendButton = UIButton(type: .system)
    private let hideKeyboardButton = UIButton(type: .system)
    private let sasButton = UIButton(type: .system)
    private let inputRow = UIStackView()

    private var controller: SessionController?
    private var noticeClearWork: DispatchWorkItem?

    /// 一則訊息在畫面上留幾秒
    private static let noticeSeconds: TimeInterval = 8

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        addressField.placeholder = "主機網址：https://… （Serve）或 http://位址:連接埠（Direct）"
        addressField.borderStyle = .roundedRect
        addressField.keyboardType = .URL
        addressField.textContentType = .URL
        addressField.autocapitalizationType = .none
        addressField.autocorrectionType = .no
        addressField.spellCheckingType = .no
        addressField.clearButtonMode = .whileEditing
        addressField.returnKeyType = .next
        addressField.delegate = self

        tokenField.placeholder = "權杖（Direct 模式才需要，不會被儲存）"
        tokenField.borderStyle = .roundedRect
        tokenField.isSecureTextEntry = true
        tokenField.autocapitalizationType = .none
        tokenField.autocorrectionType = .no
        tokenField.spellCheckingType = .no
        tokenField.returnKeyType = .go
        tokenField.delegate = self

        connectButton.setTitle("連線", for: .normal)
        connectButton.addTarget(self, action: #selector(connectTapped), for: .touchUpInside)

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 2

        noticeLabel.font = .preferredFont(forTextStyle: .footnote)
        noticeLabel.textColor = .systemOrange
        noticeLabel.numberOfLines = 0
        noticeLabel.isHidden = true

        textField.placeholder = "輸入文字後按送出，會打到主機上"
        textField.borderStyle = .roundedRect
        textField.autocapitalizationType = .none
        textField.autocorrectionType = .no
        textField.returnKeyType = .send
        textField.delegate = self

        sendButton.setTitle("送出", for: .normal)
        sendButton.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        hideKeyboardButton.setTitle("收鍵盤", for: .normal)
        hideKeyboardButton.addTarget(self, action: #selector(hideKeyboardTapped), for: .touchUpInside)
        sasButton.setTitle("Ctrl+Alt+Del", for: .normal)
        sasButton.addTarget(self, action: #selector(sasTapped), for: .touchUpInside)
        // 只有 Windows 主機有這個功能，知道平台之前先藏著
        sasButton.isHidden = true

        let controlRow = UIStackView(arrangedSubviews: [connectButton, statusLabel])
        controlRow.axis = .horizontal
        controlRow.spacing = 12
        controlRow.alignment = .center
        connectButton.setContentHuggingPriority(.required, for: .horizontal)
        connectButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        inputRow.axis = .horizontal
        inputRow.spacing = 8
        inputRow.alignment = .center
        inputRow.addArrangedSubview(textField)
        inputRow.addArrangedSubview(sendButton)
        inputRow.addArrangedSubview(hideKeyboardButton)
        inputRow.addArrangedSubview(sasButton)
        for button in [sendButton, hideKeyboardButton, sasButton] {
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        inputRow.isHidden = true

        let header = UIStackView(arrangedSubviews: [addressField, tokenField, controlRow, noticeLabel])
        header.axis = .vertical
        header.spacing = 6
        header.isLayoutMarginsRelativeArrangement = true
        header.layoutMargins = UIEdgeInsets(top: 6, left: 12, bottom: 0, right: 12)

        let footer = UIStackView(arrangedSubviews: [inputRow])
        footer.axis = .vertical
        footer.isLayoutMarginsRelativeArrangement = true
        footer.layoutMargins = UIEdgeInsets(top: 0, left: 12, bottom: 6, right: 12)

        let root = UIStackView(arrangedSubviews: [header, canvas, footer])
        root.axis = .vertical
        root.spacing = 6
        root.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(root)

        // 多出來的高度都給遠端畫面
        canvas.setContentHuggingPriority(UILayoutPriority(1), for: .vertical)
        canvas.setContentCompressionResistancePriority(UILayoutPriority(1), for: .vertical)
        header.setContentHuggingPriority(.required, for: .vertical)
        footer.setContentHuggingPriority(.required, for: .vertical)

        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            root.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            // 鍵盤出來時整個版面往上縮，輸入列留在鍵盤上方
            root.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        ])

        let session = SessionController(canvas: canvas)
        session.delegate = self
        controller = session
        render(session.state)
    }

    // MARK: 按鈕

    private var sessionIsActive: Bool {
        guard let state = controller?.state else { return false }
        switch state {
        case .idle, .failed:
            return false
        case .connecting, .connected, .unstable, .reconnecting:
            return true
        }
    }

    @objc private func connectTapped() {
        guard let controller = controller else { return }
        if sessionIsActive {
            controller.stop()
            return
        }
        let address = (addressField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else {
            showNotice("請先輸入主機網址")
            return
        }
        view.endEditing(true)
        clearNotice()
        controller.connect(address: address, token: tokenField.text)
    }

    @objc private func sendTapped() {
        sendTypedText()
    }

    @objc private func hideKeyboardTapped() {
        view.endEditing(true)
    }

    @objc private func sasTapped() {
        controller?.sendCtrlAltDel()
    }

    /// 把輸入列裡已經確定的文字送到主機。輸入列是空的就送一個 Enter。
    private func sendTypedText() {
        // 輸入法還在組字（注音、倉頡選字中）時不送，等使用者確定
        guard textField.markedTextRange == nil else { return }
        let text = textField.text ?? ""
        if text.isEmpty {
            controller?.sendEnter()
        } else {
            controller?.sendText(text)
            textField.text = ""
        }
    }

    // MARK: UITextFieldDelegate

    func textFieldShouldReturn(_ field: UITextField) -> Bool {
        if field === addressField {
            tokenField.becomeFirstResponder()
        } else if field === tokenField {
            connectTapped()
        } else if field === textField {
            sendTypedText()
        }
        return false
    }

    // MARK: SessionControllerDelegate

    func sessionController(_ controller: SessionController, didChange state: SessionController.State) {
        render(state)
    }

    func sessionController(_ controller: SessionController, didPost notice: String) {
        showNotice(notice)
    }

    func sessionController(_ controller: SessionController, needsTokenWith message: String) {
        // 錯的權杖不留著，也不自動重試
        tokenField.text = ""
        tokenField.becomeFirstResponder()
    }

    func sessionControllerDidUpdateHost(_ controller: SessionController) {
        sasButton.isHidden = !controller.isWindowsHost
    }

    // MARK: 畫面

    private func render(_ state: SessionController.State) {
        let active: Bool
        switch state {
        case .idle:
            statusLabel.text = "尚未連線"
            active = false
        case .connecting:
            statusLabel.text = "連線中…"
            active = true
        case .connected:
            statusLabel.text = "已連線"
            active = true
        case .unstable:
            statusLabel.text = "連線不穩，等它恢復…"
            active = true
        case .reconnecting(let attempt):
            statusLabel.text = "連線中斷，第 \(attempt) 次重新連線…"
            active = true
        case .failed(let message):
            statusLabel.text = message
            active = false
        }
        connectButton.setTitle(active ? "中斷連線" : "連線", for: .normal)
        addressField.isHidden = active
        tokenField.isHidden = active
        inputRow.isHidden = !active
        if !active {
            textField.resignFirstResponder()
            sasButton.isHidden = true
        } else {
            sasButton.isHidden = !(controller?.isWindowsHost ?? false)
        }
        // 看遠端畫面時不讓螢幕自己關掉
        UIApplication.shared.isIdleTimerDisabled = active
    }

    private func showNotice(_ text: String) {
        noticeClearWork?.cancel()
        noticeLabel.text = text
        noticeLabel.isHidden = false
        let work = DispatchWorkItem { [weak self] in
            self?.clearNotice()
        }
        noticeClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + MainViewController.noticeSeconds, execute: work)
    }

    private func clearNotice() {
        noticeClearWork?.cancel()
        noticeClearWork = nil
        noticeLabel.text = nil
        noticeLabel.isHidden = true
    }
}
