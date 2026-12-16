import UIKit

// 整個 App 的顏色、圓角、字級和動畫時間都放這裡，Android 那邊用的是同一組數值。

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: alpha
        )
    }
}

enum Theme {
    enum Color {
        static let bg = UIColor(hex: 0x0B0E13)
        static let surface = UIColor(hex: 0x141922)
        static let surfaceHigh = UIColor(hex: 0x1C232E)
        static let stroke = UIColor(hex: 0x283140)
        static let textPrimary = UIColor(hex: 0xEEF2F7)
        static let textSecondary = UIColor(hex: 0x9BA7B6)
        static let textTertiary = UIColor(hex: 0x6B7786)
        static let accent = UIColor(hex: 0x4F8CFF)
        static let accentPressed = UIColor(hex: 0x3B73E0)
        static let onAccent = UIColor(hex: 0xFFFFFF)
        static let success = UIColor(hex: 0x34D399)
        static let warning = UIColor(hex: 0xFBBF24)
        static let danger = UIColor(hex: 0xF87171)
    }

    enum Radius {
        static let card: CGFloat = 20
        static let field: CGFloat = 14
        static let button: CGFloat = 14
        static let keycap: CGFloat = 10
    }

    enum Space {
        static let unit: CGFloat = 8
        static let page: CGFloat = 20
    }

    enum Font {
        static let title = UIFont.systemFont(ofSize: 28, weight: .semibold)
        static let section = UIFont.systemFont(ofSize: 13, weight: .medium)
        static let body = UIFont.systemFont(ofSize: 16, weight: .regular)
        static let bodyStrong = UIFont.systemFont(ofSize: 16, weight: .semibold)
        static let caption = UIFont.systemFont(ofSize: 13, weight: .regular)
        static let keycap = UIFont.systemFont(ofSize: 14, weight: .medium)
    }

    enum Motion {
        /// 換頁：淡入加一點點放大
        static let screen: TimeInterval = 0.22
        /// 蓋在畫面上的卡片、提示
        static let overlay: TimeInterval = 0.16
        /// 按下去縮到多少
        static let pressedScale: CGFloat = 0.97
    }

    /// 卡片：深色底、細邊、大圓角
    static func styleCard(_ view: UIView) {
        view.backgroundColor = Color.surface
        view.layer.cornerRadius = Radius.card
        view.layer.cornerCurve = .continuous
        view.layer.borderWidth = 1
        view.layer.borderColor = Color.stroke.cgColor
    }

    static func makeLabel(_ text: String, font: UIFont, color: UIColor, lines: Int = 1) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = font
        label.textColor = color
        label.numberOfLines = lines
        return label
    }

    /// 主要按鈕：整塊強調色
    static func makePrimaryButton(title: String) -> PressableButton {
        let button = PressableButton(frame: .zero)
        button.setTitle(title, for: .normal)
        button.setTitleColor(Color.onAccent, for: .normal)
        button.titleLabel?.font = Font.bodyStrong
        button.normalBackground = Color.accent
        button.pressedBackground = Color.accentPressed
        button.layer.cornerRadius = Radius.button
        button.layer.cornerCurve = .continuous
        button.heightAnchor.constraint(equalToConstant: 52).isActive = true
        return button
    }

    /// 次要的文字按鈕
    static func makeQuietButton(title: String) -> PressableButton {
        let button = PressableButton(frame: .zero)
        button.setTitle(title, for: .normal)
        button.setTitleColor(Color.textSecondary, for: .normal)
        button.setTitleColor(Color.textPrimary, for: .highlighted)
        button.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .medium)
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        return button
    }

    /// 膠囊形的小按鈕（頂端列用）
    static func makePillButton(title: String, textColor: UIColor, background: UIColor) -> PressableButton {
        let button = PressableButton(frame: .zero)
        button.setTitle(title, for: .normal)
        button.setTitleColor(textColor, for: .normal)
        button.titleLabel?.font = Font.keycap
        button.normalBackground = background
        button.pressedBackground = Color.stroke
        button.extraSize = CGSize(width: 24, height: 0)
        button.layer.cornerRadius = 17
        button.heightAnchor.constraint(equalToConstant: 34).isActive = true
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    /// 圓形的圖示按鈕（頂端列用）
    static func makeIconButton(systemName: String) -> PressableButton {
        let button = PressableButton(frame: .zero)
        let config = UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        button.setImage(UIImage(systemName: systemName, withConfiguration: config), for: .normal)
        button.tintColor = Color.textPrimary
        button.normalBackground = Color.surfaceHigh
        button.pressedBackground = Color.stroke
        button.layer.cornerRadius = 17
        button.widthAnchor.constraint(equalToConstant: 34).isActive = true
        button.heightAnchor.constraint(equalToConstant: 34).isActive = true
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }
}

/// 按下去會縮一點、底色變深的按鈕。
class PressableButton: UIButton {
    var normalBackground: UIColor? {
        didSet {
            if !isHighlighted {
                backgroundColor = normalBackground
            }
        }
    }
    var pressedBackground: UIColor?
    /// 在文字本身的大小之外多留的空間（左右加起來、上下加起來）
    var extraSize: CGSize = .zero {
        didSet { invalidateIntrinsicContentSize() }
    }

    override var intrinsicContentSize: CGSize {
        let base: CGSize = super.intrinsicContentSize
        return CGSize(width: base.width + extraSize.width, height: base.height + extraSize.height)
    }

    override var isHighlighted: Bool {
        didSet {
            guard oldValue != isHighlighted else { return }
            let pressed: Bool = isHighlighted
            UIView.animate(
                withDuration: 0.12,
                delay: 0,
                options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut],
                animations: {
                    self.transform = pressed
                        ? CGAffineTransform(scaleX: Theme.Motion.pressedScale, y: Theme.Motion.pressedScale)
                        : .identity
                    if let normal = self.normalBackground, let down = self.pressedBackground {
                        self.backgroundColor = pressed ? down : normal
                    }
                },
                completion: nil
            )
        }
    }
}

/// 深色的輸入框：左右留白，取得焦點時邊框變成強調色。
final class ThemedTextField: UITextField {
    private static let inset = UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Theme.Color.surfaceHigh
        textColor = Theme.Color.textPrimary
        tintColor = Theme.Color.accent
        font = Theme.Font.body
        keyboardAppearance = .dark
        borderStyle = .none
        layer.cornerRadius = Theme.Radius.field
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = Theme.Color.stroke.cgColor
        addTarget(self, action: #selector(focusChanged), for: .editingDidBegin)
        addTarget(self, action: #selector(focusChanged), for: .editingDidEnd)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setPlaceholder(_ text: String) {
        attributedPlaceholder = NSAttributedString(
            string: text,
            attributes: [.foregroundColor: Theme.Color.textTertiary]
        )
    }

    @objc private func focusChanged() {
        layer.borderColor = (isEditing ? Theme.Color.accent : Theme.Color.stroke).cgColor
    }

    override func textRect(forBounds bounds: CGRect) -> CGRect {
        super.textRect(forBounds: bounds).inset(by: ThemedTextField.inset)
    }

    override func editingRect(forBounds bounds: CGRect) -> CGRect {
        super.editingRect(forBounds: bounds).inset(by: ThemedTextField.inset)
    }

    override func placeholderRect(forBounds bounds: CGRect) -> CGRect {
        super.placeholderRect(forBounds: bounds).inset(by: ThemedTextField.inset)
    }

    override func clearButtonRect(forBounds bounds: CGRect) -> CGRect {
        super.clearButtonRect(forBounds: bounds).offsetBy(dx: -8, dy: 0)
    }
}

/// 四周有留白的文字（狀態、提示用的膠囊）
final class PaddedLabel: UILabel {
    var padding = UIEdgeInsets(top: 8, left: 12, bottom: 8, right: 12) {
        didSet { invalidateIntrinsicContentSize() }
    }

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: padding))
    }

    override func textRect(forBounds bounds: CGRect, limitedToNumberOfLines numberOfLines: Int) -> CGRect {
        let inner: CGRect = bounds.inset(by: padding)
        let rect: CGRect = super.textRect(forBounds: inner, limitedToNumberOfLines: numberOfLines)
        return CGRect(
            x: rect.minX - padding.left,
            y: rect.minY - padding.top,
            width: rect.width + padding.left + padding.right,
            height: rect.height + padding.top + padding.bottom
        )
    }

    override var intrinsicContentSize: CGSize {
        let base: CGSize = super.intrinsicContentSize
        return CGSize(
            width: base.width + padding.left + padding.right,
            height: base.height + padding.top + padding.bottom
        )
    }
}
