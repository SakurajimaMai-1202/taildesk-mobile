import UIKit

/// 示範模式：不連網路、不建立工作階段，只是讓連線中的畫面在沒有主機時也看得到。
/// 畫面上一直會有「示範模式」的標示，測試圖樣也寫明沒有連到主機。
///
/// 也可以用啟動參數直接開到某個狀態（自動化截圖用）：
///     xcrun simctl launch booted com.example.taildesk -demo keys
enum DemoState: String, CaseIterable {
    /// 連線頁（就是平常的連線頁）
    case connect
    /// 連線頁加一則範例錯誤訊息
    case error
    case connecting
    case reconnecting
    case unstable
    case session
    /// 已連線，特殊按鍵列和文字列打開，Ctrl 亮著
    case keys
    /// 連線頁上面打開設定
    case settings

    /// 啟動參數 `-demo <state>`；沒有給或認不得就是 nil
    static var launchState: DemoState? {
        guard let raw = UserDefaults.standard.string(forKey: "demo") else { return nil }
        return DemoState(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// 這個狀態是不是要顯示工作階段頁
    var showsSessionPage: Bool {
        switch self {
        case .connect, .error, .settings:
            return false
        case .connecting, .reconnecting, .unstable, .session, .keys:
            return true
        }
    }

    /// 對應到畫面要呈現的連線狀態
    var sessionState: SessionController.State {
        switch self {
        case .connecting:
            return .connecting
        case .reconnecting:
            return .reconnecting(attempt: 2)
        case .unstable:
            return .unstable
        case .connect, .error, .settings, .session, .keys:
            return .connected
        }
    }

    static let hostLabel = "示範主機"
    static let sampleError = "連不上主機，請確認位址和 Tailscale 連線"
    static let sampleErrorCaption = "示範模式：範例訊息"
}

/// 示範模式用的測試圖樣：深色格線、色條和一行大字。整張都是 App 自己畫的，不是主機畫面。
final class DemoPatternView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        isUserInteractionEnabled = false
        contentMode = .redraw
        backgroundColor = UIColor(hex: 0x0E1218)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let size: CGSize = bounds.size
        guard size.width > 0, size.height > 0 else { return }

        context.setFillColor(UIColor(hex: 0x0E1218).cgColor)
        context.fill(bounds)

        // 格線
        let step: CGFloat = 40
        context.setLineWidth(1)
        context.setStrokeColor(UIColor(hex: 0x1C232E).cgColor)
        var x: CGFloat = 0.5
        while x < size.width {
            context.move(to: CGPoint(x: x, y: 0))
            context.addLine(to: CGPoint(x: x, y: size.height))
            x += step
        }
        var y: CGFloat = 0.5
        while y < size.height {
            context.move(to: CGPoint(x: 0, y: y))
            context.addLine(to: CGPoint(x: size.width, y: y))
            y += step
        }
        context.strokePath()

        // 色條
        let bars: [UInt32] = [0xEEF2F7, 0xFBBF24, 0x22D3EE, 0x34D399, 0xC084FC, 0xF87171, 0x4F8CFF, 0x6B7786]
        let barsWidth: CGFloat = min(size.width - 40, 520)
        let barHeight: CGFloat = min(72, size.height * 0.14)
        let barsX: CGFloat = (size.width - barsWidth) / 2
        let barsY: CGFloat = size.height * 0.22
        let barWidth: CGFloat = barsWidth / CGFloat(bars.count)
        let barsRect = CGRect(x: barsX, y: barsY, width: barsWidth, height: barHeight)
        context.saveGState()
        UIBezierPath(roundedRect: barsRect, cornerRadius: 10).addClip()
        for (index, hex) in bars.enumerated() {
            context.setFillColor(UIColor(hex: hex).cgColor)
            context.fill(CGRect(
                x: barsX + CGFloat(index) * barWidth,
                y: barsY,
                width: barWidth + 0.5,
                height: barHeight
            ))
        }
        context.restoreGState()

        // 文字
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        let titleSize: CGFloat = max(18, min(30, size.width / 14))
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: titleSize, weight: .semibold),
            .foregroundColor: Theme.Color.textPrimary,
            .paragraphStyle: paragraph,
        ]
        let captionAttributes: [NSAttributedString.Key: Any] = [
            .font: Theme.Font.caption,
            .foregroundColor: Theme.Color.textSecondary,
            .paragraphStyle: paragraph,
        ]
        let textTop: CGFloat = barsY + barHeight + 28
        let title = "示範畫面：沒有連到主機" as NSString
        let titleRect = CGRect(x: 20, y: textTop, width: size.width - 40, height: titleSize * 2.8)
        title.draw(in: titleRect, withAttributes: titleAttributes)
        let caption = "這是 App 自己畫的測試圖樣，可以試游標、手勢和按鍵列，不會送出任何東西" as NSString
        let captionRect = CGRect(
            x: 20,
            y: textTop + titleSize * 1.5 + 12,
            width: size.width - 40,
            height: 60
        )
        caption.draw(in: captionRect, withAttributes: captionAttributes)
    }
}
