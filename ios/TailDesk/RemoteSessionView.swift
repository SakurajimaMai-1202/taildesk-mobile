import UIKit

/// 觸控換成的滑鼠事件要送去的地方（實作在 SessionController）。都在主執行緒呼叫。
/// 座標是相對於影像畫面的比例，0 到 1。
protocol RemoteInputSink: AnyObject {
    /// 現在有沒有可以收輸入的工作階段
    var isInputActive: Bool { get }
    func pointerMove(xNorm: Float, yNorm: Float)
    /// button：0 左鍵、1 中鍵、2 右鍵
    func mouseButton(down: Bool, button: UInt8, xNorm: Float, yNorm: Float)
    func wheel(dx: Float, dy: Float, pixelUnits: Bool)
}

final class RemoteTouchCanvasView: UIView {
    weak var inputSink: RemoteInputSink?
    let pipeline = VideoDecoderPipeline()

    /// 影像畫面的大小（像素）。nil 代表還不知道，這時游標以整個 View 為範圍
    var videoPictureSize: CGSize? {
        didSet {
            if oldValue != videoPictureSize {
                updateCursorLayer()
            }
        }
    }

    private let cursorDot = CALayer()
    /// 游標位置：相對於影像畫面的比例（0 到 1）
    private var cursorNorm = CGPoint(x: 0.5, y: 0.5)
    private var cursorShape = "default"
    private var cursorEmbedded = false
    private var lastTouchPt = CGPoint.zero
    private var touchDownTime: TimeInterval = 0
    private var isDragging = false
    private var movedBeyondTap = false
    private let hapticTap = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .black
        layer.addSublayer(pipeline.displayLayer)

        cursorDot.backgroundColor = UIColor.white.cgColor
        cursorDot.borderWidth = 1.5
        cursorDot.borderColor = UIColor.black.cgColor
        layer.addSublayer(cursorDot)
        applyCursorAppearance()
        hapticTap.prepare()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pipeline.displayLayer.frame = bounds
        CATransaction.commit()
        updateCursorLayer()
    }

    // MARK: 主機回報的游標狀態

    /// 主機的游標形狀（CSS 游標名稱）
    func setRemoteCursorShape(_ name: String) {
        cursorShape = name
        applyCursorAppearance()
    }

    /// 主機有沒有把游標畫進畫面。有的話就不用自己再畫一個
    func setRemoteCursorEmbedded(_ embedded: Bool) {
        cursorEmbedded = embedded
        applyCursorAppearance()
    }

    /// 工作階段結束：游標回到中間，狀態清掉
    func resetRemoteCursor() {
        cursorNorm = CGPoint(x: 0.5, y: 0.5)
        cursorShape = "default"
        cursorEmbedded = false
        applyCursorAppearance()
    }

    /// 手勢做到一半但不能繼續（App 進背景、工作階段要關了）：放開拖曳中的左鍵，這次手勢不再算點擊
    func cancelActiveGesture() {
        if isDragging {
            isDragging = false
            activeSink?.mouseButton(down: false, button: 0, xNorm: Float(cursorNorm.x), yNorm: Float(cursorNorm.y))
        }
        movedBeyondTap = true
    }

    // MARK: 座標

    private var activeSink: RemoteInputSink? {
        guard let sink = inputSink, sink.isInputActive else { return nil }
        return sink
    }

    /// 影像畫面在 View 裡佔的矩形（等比例置中，跟 displayLayer 的 resizeAspect 一樣）。
    /// 還不知道畫面大小時是整個 View。
    private var pictureRect: CGRect {
        guard let size = videoPictureSize,
              let videoW = UInt32(exactly: size.width.rounded()),
              let videoH = UInt32(exactly: size.height.rounded()),
              videoW > 0, videoH > 0,
              bounds.width > 0, bounds.height > 0 else {
            return bounds
        }
        var x: Float = 0
        var y: Float = 0
        var w: Float = 0
        var h: Float = 0
        let ok = tr_video_rect_in_view(videoW, videoH, Float(bounds.width), Float(bounds.height), &x, &y, &w, &h)
        guard ok, w > 0, h > 0 else { return bounds }
        return CGRect(
            x: bounds.minX + CGFloat(x),
            y: bounds.minY + CGFloat(y),
            width: CGFloat(w),
            height: CGFloat(h)
        )
    }

    private func updateCursorLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursorDot.position = TrackpadCursor.position(of: cursorNorm, in: pictureRect)
        CATransaction.commit()
    }

    private func applyCursorAppearance() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if cursorShape == "text" {
            // 文字游標：畫成一條直線
            cursorDot.bounds = CGRect(x: 0, y: 0, width: 4, height: 18)
            cursorDot.cornerRadius = 2
        } else {
            cursorDot.bounds = CGRect(x: 0, y: 0, width: 12, height: 12)
            cursorDot.cornerRadius = 6
        }
        // 主機自己畫了游標就不重複畫；主機把游標藏起來時留一個淡的，免得找不到位置
        cursorDot.isHidden = cursorEmbedded
        cursorDot.opacity = (cursorShape == "none") ? 0.35 : 1.0
        CATransaction.commit()
        updateCursorLayer()
    }

    /// 手指移動 (dx, dy) 點：游標在影像畫面的範圍內跟著移動，比例以畫面矩形為準
    private func applyDelta(dx: CGFloat, dy: CGFloat) {
        guard bounds.width > 0, bounds.height > 0, let sink = activeSink else { return }
        cursorNorm = TrackpadCursor.advance(cursorNorm, dx: dx, dy: dy, pictureSize: pictureRect.size)
        sink.pointerMove(xNorm: Float(cursorNorm.x), yNorm: Float(cursorNorm.y))
        updateCursorLayer()
    }

    // MARK: 觸控

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let sink = activeSink else {
            // 沒有工作階段時開始的手勢，放開時不能算成點擊
            movedBeyondTap = true
            return
        }
        let allTouches = event?.allTouches ?? touches
        if allTouches.count == 2 && !movedBeyondTap {
            hapticTap.impactOccurred()
            sink.mouseButton(down: true, button: 2, xNorm: Float(cursorNorm.x), yNorm: Float(cursorNorm.y))
            sink.mouseButton(down: false, button: 2, xNorm: Float(cursorNorm.x), yNorm: Float(cursorNorm.y))
            movedBeyondTap = true
            return
        }
        if let first = touches.first, allTouches.count == 1 {
            lastTouchPt = first.location(in: self)
            touchDownTime = first.timestamp
            isDragging = false
            movedBeyondTap = false
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let sink = activeSink, let primary = touches.first else { return }
        let allTouches = event?.allTouches ?? touches

        if allTouches.count == 1 {
            // 拿滿 ProMotion 120Hz / 240Hz coalescedTouches 觸控採樣
            let samples = event?.coalescedTouches(for: primary) ?? [primary]
            for sample in samples {
                let pt = sample.location(in: self)
                let dx = pt.x - lastTouchPt.x
                let dy = pt.y - lastTouchPt.y
                if !movedBeyondTap && (sample.timestamp - touchDownTime) > 0.42 {
                    isDragging = true
                    movedBeyondTap = true
                    hapticTap.impactOccurred()
                    sink.mouseButton(down: true, button: 0, xNorm: Float(cursorNorm.x), yNorm: Float(cursorNorm.y))
                }
                if hypot(dx, dy) > 2.0 { movedBeyondTap = true }
                applyDelta(dx: dx, dy: dy)
                lastTouchPt = pt
            }
        } else if allTouches.count == 2 {
            let pt = primary.location(in: self)
            let dx = -(pt.x - lastTouchPt.x)
            let dy = -(pt.y - lastTouchPt.y)
            sink.wheel(dx: Float(dx), dy: Float(dy), pixelUnits: true)
            lastTouchPt = pt
            movedBeyondTap = true
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        finishGesture(cancelled: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        finishGesture(cancelled: true)
    }

    private func finishGesture(cancelled: Bool) {
        let sink = activeSink
        if isDragging {
            // 就算工作階段剛好沒了也要把狀態清掉，不然下一次手勢會以為還在拖
            isDragging = false
            sink?.mouseButton(down: false, button: 0, xNorm: Float(cursorNorm.x), yNorm: Float(cursorNorm.y))
        } else if !cancelled && !movedBeyondTap, let sink = sink {
            hapticTap.impactOccurred()
            sink.mouseButton(down: true, button: 0, xNorm: Float(cursorNorm.x), yNorm: Float(cursorNorm.y))
            sink.mouseButton(down: false, button: 0, xNorm: Float(cursorNorm.x), yNorm: Float(cursorNorm.y))
            // 第二根手指放開時不要再點一次
            movedBeyondTap = true
        }
    }
}
