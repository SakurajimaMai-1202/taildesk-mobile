import UIKit

/// 按鈕放在捲動區裡：按下去馬上有反應，手指一拖還是可以捲。
private final class KeyScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool {
        true
    }
}

/// 可以左右捲的特殊按鍵列。按鍵代碼是 W3C 的 `KeyboardEvent.code`。
/// 這個 View 只回報「點了哪個鍵」；修飾鍵要不要亮由外面決定。
final class KeyRowView: UIView {
    struct Key {
        let title: String
        let code: String
        let accessibilityName: String
    }

    static let keys: [Key] = {
        var list: [Key] = [
            Key(title: "Esc", code: "Escape", accessibilityName: "Escape"),
            Key(title: "Tab", code: "Tab", accessibilityName: "Tab"),
            Key(title: "Ctrl", code: "ControlLeft", accessibilityName: "Control"),
            Key(title: "Alt", code: "AltLeft", accessibilityName: "Alt"),
            Key(title: "Shift", code: "ShiftLeft", accessibilityName: "Shift"),
            Key(title: "Meta", code: "MetaLeft", accessibilityName: "Meta"),
            Key(title: "←", code: "ArrowLeft", accessibilityName: L("key_arrow_left")),
            Key(title: "↓", code: "ArrowDown", accessibilityName: L("key_arrow_down")),
            Key(title: "↑", code: "ArrowUp", accessibilityName: L("key_arrow_up")),
            Key(title: "→", code: "ArrowRight", accessibilityName: L("key_arrow_right")),
            Key(title: "Home", code: "Home", accessibilityName: "Home"),
            Key(title: "End", code: "End", accessibilityName: "End"),
            Key(title: "PgUp", code: "PageUp", accessibilityName: "Page Up"),
            Key(title: "PgDn", code: "PageDown", accessibilityName: "Page Down"),
            Key(title: "Del", code: "Delete", accessibilityName: "Delete"),
            Key(title: "⌫", code: "Backspace", accessibilityName: L("key_backspace")),
            Key(title: "⏎", code: "Enter", accessibilityName: "Enter"),
        ]
        for number in 1...12 {
            list.append(Key(title: "F\(number)", code: "F\(number)", accessibilityName: "F\(number)"))
        }
        return list
    }()

    static let rowHeight: CGFloat = 40

    /// 點了某個鍵（參數是按鍵代碼）
    var onKey: ((String) -> Void)?

    private let scrollView = KeyScrollView()
    private let stack = UIStackView()
    private var buttons: [PressableButton] = []
    private var highlightedCodes: Set<String> = []

    override init(frame: CGRect) {
        super.init(frame: frame)

        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = true
        scrollView.delaysContentTouches = false
        scrollView.canCancelContentTouches = true
        scrollView.contentInset = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        stack.axis = .horizontal
        stack.spacing = 6
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)

        for (index, key) in KeyRowView.keys.enumerated() {
            let button = PressableButton(frame: .zero)
            button.tag = index
            button.setTitle(key.title, for: .normal)
            button.titleLabel?.font = Theme.Font.keycap
            button.extraSize = CGSize(width: 22, height: 0)
            button.layer.cornerRadius = Theme.Radius.keycap
            button.layer.cornerCurve = .continuous
            button.layer.borderWidth = 1
            button.accessibilityLabel = key.accessibilityName
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            button.addTarget(self, action: #selector(keyTapped(_:)), for: .touchUpInside)
            applyStyle(to: button, highlighted: false)
            buttons.append(button)
            stack.addArrangedSubview(button)
        }

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            heightAnchor.constraint(equalToConstant: KeyRowView.rowHeight),

            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            stack.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 哪些鍵要亮起來（按住中的修飾鍵）。只改有變的那幾顆
    func setHighlighted(codes: Set<String>) {
        guard codes != highlightedCodes else { return }
        let changed: Set<String> = codes.symmetricDifference(highlightedCodes)
        highlightedCodes = codes
        for (index, key) in KeyRowView.keys.enumerated() where changed.contains(key.code) {
            applyStyle(to: buttons[index], highlighted: codes.contains(key.code))
        }
    }

    private func applyStyle(to button: PressableButton, highlighted: Bool) {
        if highlighted {
            button.setTitleColor(Theme.Color.onAccent, for: .normal)
            button.pressedBackground = Theme.Color.accentPressed
            button.normalBackground = Theme.Color.accent
            button.layer.borderColor = Theme.Color.accent.cgColor
            button.accessibilityTraits = [.button, .selected]
        } else {
            button.setTitleColor(Theme.Color.textPrimary, for: .normal)
            button.pressedBackground = Theme.Color.stroke
            button.normalBackground = Theme.Color.surfaceHigh
            button.layer.borderColor = Theme.Color.stroke.cgColor
            button.accessibilityTraits = [.button]
        }
    }

    @objc private func keyTapped(_ sender: UIButton) {
        let index: Int = sender.tag
        guard index >= 0, index < KeyRowView.keys.count else { return }
        onKey?(KeyRowView.keys[index].code)
    }

    // MARK: 效能量測用

    /// 把按鍵列捲到最右邊或捲回最左邊（只有效能量測的腳本會叫）
    func scrollForProbe(toEnd: Bool, duration: TimeInterval) {
        layoutIfNeeded()
        let inset: UIEdgeInsets = scrollView.contentInset
        let minX: CGFloat = -inset.left
        let maxX: CGFloat = max(minX, scrollView.contentSize.width - scrollView.bounds.width + inset.right)
        let target = CGPoint(x: toEnd ? maxX : minX, y: 0)
        UIView.animate(
            withDuration: duration,
            delay: 0,
            options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState],
            animations: {
                self.scrollView.contentOffset = target
            },
            completion: nil
        )
    }
}
