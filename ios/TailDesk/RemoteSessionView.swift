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

/// 示範模式用的接收端：什麼都不送，只讓游標和手勢回饋在本機動起來
private final class LocalDemoSink: RemoteInputSink {
    var isInputActive: Bool { true }
    func pointerMove(xNorm: Float, yNorm: Float) {}
    func mouseButton(down: Bool, button: UInt8, xNorm: Float, yNorm: Float) {}
    func wheel(dx: Float, dy: Float, pixelUnits: Bool) {}
}

/// 遠端畫面加上觸控板式的操作。手指的移動先換成滑鼠事件送出去，之後才更新畫面上的回饋
/// （游標、點擊的波紋、拖曳的圓環、捲動的小標示）。回饋全部是 CALayer，移動時不觸發排版。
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

    /// 示範模式：不顯示影像，改畫測試圖樣；手勢只在本機有反應，不送出任何東西
    var isDemo: Bool = false {
        didSet {
            if oldValue != isDemo {
                applyDemoMode()
            }
        }
    }

    private let demoSink = LocalDemoSink()
    private var demoPattern: DemoPatternView?

    /// 所有回饋圖層的容器，永遠疊在影像上面
    private let feedbackLayer = CALayer()
    private let cursorLayer = CAShapeLayer()
    private let dragRing = CAShapeLayer()
    private let scrollBadge = CALayer()
    private let scrollGlyph = CAShapeLayer()

    /// 游標位置：相對於影像畫面的比例（0 到 1）
    private var cursorNorm = CGPoint(x: 0.5, y: 0.5)
    private var cursorShape = "default"
    private var cursorEmbedded = false

    private var lastTouchPt = CGPoint.zero
    private var touchDownTime: TimeInterval = 0
    private var isDragging = false
    private var movedBeyondTap = false
    private var twoFingerActive = false
    private var twoFingerTapPossible = false
    private var twoFingerScrolling = false
    private var pendingScroll = CGPoint.zero
    private var lastTwoFingerPt = CGPoint.zero
    private let hapticTap = UIImpactFeedbackGenerator(style: .light)

    // 設定的快取：手指移動時不去讀 UserDefaults
    private var pointerSpeed: CGFloat = 1.0
    private var reverseScroll = false
    private var hapticsOn = true
    private var settingsObserver: NSObjectProtocol?

    private var scrollBadgeVisible = false
    private var scrollBadgeDirection: Int = -1
    private var lastScrollTime: CFTimeInterval = 0
    private var scrollHidePending = false

    private static let ringColor: UIColor = Theme.Color.accent
    private static let scrollBadgeOffset = CGPoint(x: 0, y: -34)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        // UI 測試靠這個名字找到遠端畫面（多指手勢要對著一個具體的元件做）；不影響 VoiceOver
        accessibilityIdentifier = "remote_session"
        backgroundColor = .black
        layer.addSublayer(pipeline.displayLayer)

        feedbackLayer.zPosition = 10
        layer.addSublayer(feedbackLayer)

        // 拖曳中的圓環
        let dragRadius: CGFloat = 15
        dragRing.path = CGPath(
            ellipseIn: CGRect(x: -dragRadius, y: -dragRadius, width: dragRadius * 2, height: dragRadius * 2),
            transform: nil
        )
        dragRing.fillColor = RemoteTouchCanvasView.ringColor.withAlphaComponent(0.16).cgColor
        dragRing.strokeColor = RemoteTouchCanvasView.ringColor.cgColor
        dragRing.lineWidth = 2
        dragRing.opacity = 0
        feedbackLayer.addSublayer(dragRing)

        // 捲動時的小標示：圓底加兩個箭頭
        scrollBadge.bounds = CGRect(x: 0, y: 0, width: 30, height: 30)
        scrollBadge.cornerRadius = 15
        scrollBadge.backgroundColor = Theme.Color.surfaceHigh.withAlphaComponent(0.92).cgColor
        scrollBadge.borderWidth = 1
        scrollBadge.borderColor = Theme.Color.stroke.cgColor
        scrollBadge.opacity = 0
        let chevrons = CGMutablePath()
        chevrons.move(to: CGPoint(x: -5, y: -0.5))
        chevrons.addLine(to: CGPoint(x: 0, y: -5.5))
        chevrons.addLine(to: CGPoint(x: 5, y: -0.5))
        chevrons.move(to: CGPoint(x: -5, y: 5.5))
        chevrons.addLine(to: CGPoint(x: 0, y: 0.5))
        chevrons.addLine(to: CGPoint(x: 5, y: 5.5))
        scrollGlyph.path = chevrons
        scrollGlyph.fillColor = UIColor.clear.cgColor
        scrollGlyph.strokeColor = Theme.Color.textPrimary.cgColor
        scrollGlyph.lineWidth = 2
        scrollGlyph.lineCap = .round
        scrollGlyph.lineJoin = .round
        scrollGlyph.position = CGPoint(x: 15, y: 15)
        scrollBadge.addSublayer(scrollGlyph)
        feedbackLayer.addSublayer(scrollBadge)

        // 游標
        cursorLayer.fillColor = UIColor.white.cgColor
        cursorLayer.strokeColor = Theme.Color.bg.cgColor
        cursorLayer.lineWidth = 1.2
        cursorLayer.lineJoin = .round
        cursorLayer.shadowColor = UIColor.black.cgColor
        cursorLayer.shadowOpacity = 0.45
        cursorLayer.shadowRadius = 2.5
        cursorLayer.shadowOffset = CGSize(width: 0, height: 1)
        feedbackLayer.addSublayer(cursorLayer)

        applyCursorAppearance()
        loadSettings()
        settingsObserver = NotificationCenter.default.addObserver(
            forName: AppSettings.didChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.loadSettings()
        }
        hapticTap.prepare()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let observer = settingsObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pipeline.displayLayer.frame = bounds
        feedbackLayer.frame = bounds
        CATransaction.commit()
        updateCursorLayer()
    }

    private func loadSettings() {
        let settings = AppSettings.shared
        pointerSpeed = settings.pointerSpeed.multiplier
        reverseScroll = settings.reverseScroll
        hapticsOn = settings.hapticsEnabled
    }

    private func applyDemoMode() {
        if isDemo {
            if demoPattern == nil {
                let pattern = DemoPatternView(frame: bounds)
                pattern.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                insertSubview(pattern, at: 0)
                demoPattern = pattern
            }
            pipeline.displayLayer.isHidden = true
        } else {
            demoPattern?.removeFromSuperview()
            demoPattern = nil
            pipeline.displayLayer.isHidden = false
        }
        applyCursorAppearance()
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
        setDragRing(visible: false)
        hideScrollBadge()
        applyCursorAppearance()
    }

    /// 手勢做到一半但不能繼續（App 進背景、工作階段要關了）：放開拖曳中的左鍵，這次手勢不再算點擊
    func cancelActiveGesture() {
        if isDragging {
            isDragging = false
            activeSink?.mouseButton(down: false, button: 0, xNorm: Float(cursorNorm.x), yNorm: Float(cursorNorm.y))
            setDragRing(visible: false)
        }
        movedBeyondTap = true
    }

    /// 在游標的位置放一次點擊的波紋（效能量測的腳本用）
    func pulseForProbe() {
        playTapRipple(double: false)
    }

    // MARK: 座標

    private var activeSink: RemoteInputSink? {
        if isDemo {
            return demoSink
        }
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

    private var cursorPoint: CGPoint {
        TrackpadCursor.position(of: cursorNorm, in: pictureRect)
    }

    private func updateCursorLayer() {
        let point: CGPoint = cursorPoint
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursorLayer.position = point
        dragRing.position = point
        if scrollBadgeVisible {
            scrollBadge.position = CGPoint(
                x: point.x + RemoteTouchCanvasView.scrollBadgeOffset.x,
                y: point.y + RemoteTouchCanvasView.scrollBadgeOffset.y
            )
        }
        CATransaction.commit()
    }

    private static let arrowPath: CGPath = {
        // 箭頭的尖端在 (0, 0)，也就是游標真正指的位置
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: 0, y: 17))
        path.addLine(to: CGPoint(x: 4.2, y: 13.2))
        path.addLine(to: CGPoint(x: 7.2, y: 20))
        path.addLine(to: CGPoint(x: 10, y: 18.8))
        path.addLine(to: CGPoint(x: 7.1, y: 12.2))
        path.addLine(to: CGPoint(x: 12.6, y: 12.2))
        path.closeSubpath()
        return path
    }()

    private static let textBarPath: CGPath = CGPath(
        roundedRect: CGRect(x: -1.5, y: -9, width: 3, height: 18),
        cornerWidth: 1.5,
        cornerHeight: 1.5,
        transform: nil
    )

    private func applyCursorAppearance() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // 文字游標畫成一條直線，其他都畫箭頭
        let path: CGPath = (cursorShape == "text")
            ? RemoteTouchCanvasView.textBarPath
            : RemoteTouchCanvasView.arrowPath
        cursorLayer.path = path
        cursorLayer.shadowPath = path
        // 主機自己畫了游標就不重複畫；主機把游標藏起來時留一個淡的，免得找不到位置
        cursorLayer.isHidden = cursorEmbedded && !isDemo
        cursorLayer.opacity = (cursorShape == "none") ? 0.35 : 1.0
        CATransaction.commit()
        updateCursorLayer()
    }

    /// 手指移動 (dx, dy) 點：游標在影像畫面的範圍內跟著移動，比例以畫面矩形為準
    private func applyDelta(dx: CGFloat, dy: CGFloat) {
        guard bounds.width > 0, bounds.height > 0, let sink = activeSink else { return }
        cursorNorm = TrackpadCursor.advance(
            cursorNorm,
            dx: dx,
            dy: dy,
            pictureSize: pictureRect.size,
            speed: pointerSpeed
        )
        sink.pointerMove(xNorm: Float(cursorNorm.x), yNorm: Float(cursorNorm.y))
        updateCursorLayer()
    }

    // MARK: 回饋

    private func tapHaptic() {
        if hapticsOn {
            hapticTap.impactOccurred()
        }
    }

    /// 點擊的波紋：一圈從小放大、同時淡掉。右鍵是兩圈
    private func playTapRipple(double: Bool) {
        let point: CGPoint = cursorPoint
        addRipple(at: point, radius: 20, delay: 0)
        if double {
            addRipple(at: point, radius: 30, delay: 0.06)
        }
    }

    private func addRipple(at point: CGPoint, radius: CGFloat, delay: CFTimeInterval) {
        let ring = CAShapeLayer()
        ring.path = CGPath(
            ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2),
            transform: nil
        )
        ring.fillColor = UIColor.clear.cgColor
        ring.strokeColor = RemoteTouchCanvasView.ringColor.cgColor
        ring.lineWidth = 2
        ring.opacity = 0

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.position = point
        feedbackLayer.insertSublayer(ring, below: cursorLayer)
        CATransaction.commit()

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.35
        scale.toValue = 1.0
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0.0, 0.95, 0.0]
        fade.keyTimes = [0.0, 0.25, 1.0]
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 0.18
        group.beginTime = ring.convertTime(CACurrentMediaTime(), from: nil) + delay
        group.fillMode = .backwards
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.isRemovedOnCompletion = true

        CATransaction.begin()
        CATransaction.setCompletionBlock {
            ring.removeFromSuperlayer()
        }
        ring.add(group, forKey: "ripple")
        CATransaction.commit()
    }

    private func setDragRing(visible: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.12)
        dragRing.opacity = visible ? 1.0 : 0.0
        CATransaction.commit()
    }

    /// 兩指捲動時在游標上方顯示方向；停下來一下子就淡掉
    private func showScrollBadge(fingerDx: CGFloat, fingerDy: CGFloat) {
        let direction: Int
        if abs(fingerDy) >= abs(fingerDx) {
            direction = fingerDy < 0 ? 0 : 2
        } else {
            direction = fingerDx > 0 ? 1 : 3
        }
        lastScrollTime = CACurrentMediaTime()

        if direction != scrollBadgeDirection || !scrollBadgeVisible {
            let point: CGPoint = cursorPoint
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if direction != scrollBadgeDirection {
                scrollBadgeDirection = direction
                scrollGlyph.transform = CATransform3DMakeRotation(CGFloat(direction) * CGFloat.pi / 2, 0, 0, 1)
            }
            scrollBadge.position = CGPoint(
                x: point.x + RemoteTouchCanvasView.scrollBadgeOffset.x,
                y: point.y + RemoteTouchCanvasView.scrollBadgeOffset.y
            )
            CATransaction.commit()
        }
        if !scrollBadgeVisible {
            scrollBadgeVisible = true
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.1)
            scrollBadge.opacity = 1.0
            CATransaction.commit()
        }
        scheduleScrollBadgeHide()
    }

    private func scheduleScrollBadgeHide() {
        guard !scrollHidePending else { return }
        scrollHidePending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self = self else { return }
            self.scrollHidePending = false
            guard self.scrollBadgeVisible else { return }
            if CACurrentMediaTime() - self.lastScrollTime >= 0.22 {
                self.hideScrollBadge()
            } else {
                self.scheduleScrollBadgeHide()
            }
        }
    }

    private func hideScrollBadge() {
        guard scrollBadgeVisible else { return }
        scrollBadgeVisible = false
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.16)
        scrollBadge.opacity = 0.0
        CATransaction.commit()
    }

    // MARK: 觸控

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeSink != nil else {
            // 沒有工作階段時開始的手勢，放開時不能算成點擊
            movedBeyondTap = true
            twoFingerActive = false
            twoFingerTapPossible = false
            return
        }
        let down = touchesDown(event, fallback: touches)
        if down.count == touches.count {
            // 螢幕上的手指全部是這一刻才放下的：新的一次手勢，上一次留下的狀態不能帶過來
            // （兩指同時落下時也走這裡，不然前一次點擊留下的 movedBeyondTap 會把雙指輕點吃掉）
            isDragging = false
            movedBeyondTap = false
            twoFingerActive = false
            twoFingerTapPossible = false
            if let first = touches.first {
                lastTouchPt = first.location(in: self)
                touchDownTime = first.timestamp
            }
        }
        if down.count == 2 {
            twoFingerActive = true
            // 第一指已經在移游標或拖曳的話，這次雙指就不算輕點
            twoFingerTapPossible = !movedBeyondTap
            twoFingerScrolling = false
            pendingScroll = .zero
            lastTwoFingerPt = centroid(of: down)
            movedBeyondTap = true
        } else if down.count > 2 {
            // 三指以上：不是輕點
            twoFingerTapPossible = false
            movedBeyondTap = true
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let sink = activeSink, let primary = touches.first else { return }
        let down = touchesDown(event, fallback: touches)
        if down.count == 1 {
            // 拿滿 ProMotion 120Hz / 240Hz coalescedTouches 觸控採樣
            let samples = event?.coalescedTouches(for: primary) ?? [primary]
            for sample in samples {
                let pt = sample.location(in: self)
                let dx = pt.x - lastTouchPt.x
                let dy = pt.y - lastTouchPt.y
                if !movedBeyondTap && (sample.timestamp - touchDownTime) > 0.42 {
                    isDragging = true
                    movedBeyondTap = true
                    sink.mouseButton(down: true, button: 0, xNorm: Float(cursorNorm.x), yNorm: Float(cursorNorm.y))
                    tapHaptic()
                    setDragRing(visible: true)
                }
                if hypot(dx, dy) > 2.0 { movedBeyondTap = true }
                applyDelta(dx: dx, dy: dy)
                lastTouchPt = pt
            }
        } else if down.count == 2 {
            // 用兩指的中點算位移：touches.first 每次可能是不同的手指，拿它算會亂跳
            let pt = centroid(of: down)
            let fingerDx: CGFloat = pt.x - lastTwoFingerPt.x
            let fingerDy: CGFloat = pt.y - lastTwoFingerPt.y
            lastTwoFingerPt = pt
            movedBeyondTap = true
            // 「自然」是原本的方向；設定成反向就整個反過來
            let sign: CGFloat = reverseScroll ? 1.0 : -1.0
            if twoFingerScrolling {
                sink.wheel(dx: Float(sign * fingerDx), dy: Float(sign * fingerDy), pixelUnits: true)
                if fingerDx != 0 || fingerDy != 0 {
                    showScrollBadge(fingerDx: fingerDx, fingerDy: fingerDy)
                }
            } else {
                // 還在門檻內：先累積，免得雙指輕點時手指的抖動被送成捲動
                pendingScroll.x += fingerDx
                pendingScroll.y += fingerDy
                if hypot(pendingScroll.x, pendingScroll.y) > 10.0 {
                    twoFingerScrolling = true
                    twoFingerTapPossible = false
                    sink.wheel(dx: Float(sign * pendingScroll.x), dy: Float(sign * pendingScroll.y), pixelUnits: true)
                    showScrollBadge(fingerDx: pendingScroll.x, fingerDy: pendingScroll.y)
                }
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        liftTouches(touches, with: event, cancelled: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        liftTouches(touches, with: event, cancelled: true)
    }

    /// 還按在螢幕上的手指（放開或取消的不算）
    private func touchesDown(_ event: UIEvent?, fallback: Set<UITouch>) -> [UITouch] {
        let all = event?.allTouches ?? fallback
        return Array(all).filter { $0.phase != .ended && $0.phase != .cancelled }
    }

    private func centroid(of list: [UITouch]) -> CGPoint {
        if list.isEmpty { return lastTouchPt }
        var x: CGFloat = 0.0
        var y: CGFloat = 0.0
        for touch in list {
            let pt = touch.location(in: self)
            x += pt.x
            y += pt.y
        }
        return CGPoint(x: x / CGFloat(list.count), y: y / CGFloat(list.count))
    }

    private func liftTouches(_ touches: Set<UITouch>, with event: UIEvent?, cancelled: Bool) {
        let remaining = touchesDown(event, fallback: []).filter { !touches.contains($0) }
        if twoFingerActive {
            if twoFingerTapPossible && !cancelled, let sink = activeSink {
                // 雙指輕點 = 右鍵點一下。放開時才送，雙指捲動才不會先多按一次右鍵
                sink.mouseButton(down: true, button: 2, xNorm: Float(cursorNorm.x), yNorm: Float(cursorNorm.y))
                sink.mouseButton(down: false, button: 2, xNorm: Float(cursorNorm.x), yNorm: Float(cursorNorm.y))
                tapHaptic()
                playTapRipple(double: true)
            }
            twoFingerActive = false
            twoFingerTapPossible = false
            twoFingerScrolling = false
            movedBeyondTap = true
        }
        if let rest = remaining.first {
            // 還有手指留在螢幕上：從它現在的位置接著算，放開時不算點擊
            lastTouchPt = rest.location(in: self)
            movedBeyondTap = true
            return
        }
        finishGesture(cancelled: cancelled)
    }

    private func finishGesture(cancelled: Bool) {
        let sink = activeSink
        if isDragging {
            // 就算工作階段剛好沒了也要把狀態清掉，不然下一次手勢會以為還在拖
            isDragging = false
            sink?.mouseButton(down: false, button: 0, xNorm: Float(cursorNorm.x), yNorm: Float(cursorNorm.y))
            setDragRing(visible: false)
        } else if !cancelled && !movedBeyondTap, let sink = sink {
            sink.mouseButton(down: true, button: 0, xNorm: Float(cursorNorm.x), yNorm: Float(cursorNorm.y))
            sink.mouseButton(down: false, button: 0, xNorm: Float(cursorNorm.x), yNorm: Float(cursorNorm.y))
            // 第二根手指放開時不要再點一次
            movedBeyondTap = true
            tapHaptic()
            playTapRipple(double: false)
        }
    }
}
