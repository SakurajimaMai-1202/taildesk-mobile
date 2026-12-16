package com.taildesk.mobile

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.os.SystemClock
import android.util.AttributeSet
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.ViewConfiguration
import android.widget.FrameLayout
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * 遠端畫面加觸控板。所有方法都在主執行緒上用。
 *
 * 畫面：解碼器把影像拉滿整個 Surface，所以這裡把 [surfaceView] 排進「畫面矩形」
 * （影像等比例縮放後置中的那一塊，由 [NativeBridge.videoRectInView] 算），四周留黑邊。
 * 還不知道影像大小之前，畫面矩形就是整個 View，跟以前一樣。
 *
 * 游標：[cursorX]、[cursorY] 是相對於畫面矩形的 0 到 1，送給主機的就是這兩個值，
 * 本地的游標箭頭也畫在畫面矩形裡面。手指移動的距離除以畫面矩形的寬高，
 * 所以手指移一段、螢幕上的游標就移同樣一段（再乘上加速），有沒有黑邊手感都一樣。
 *
 * 手勢（時間和門檻沿用原本的：長按 420 ms、每個取樣 2.5 px、加速 1 到 2.8 倍）：
 * - 單指移動：移游標。
 * - 單指輕點：左鍵點一下。
 * - 單指按住不動超過 420 ms 再移動：按住左鍵拖曳，放開手指時放開左鍵。
 * - 雙指移動：捲動（以像素為單位）。
 * - 雙指輕點：右鍵點一下。
 *
 * 手勢的回饋（都畫在這個 View 自己的 dispatchDraw 裡，先把輸入送出去才更新回饋）：
 * - 輕點：游標位置一圈往外擴散再淡掉的圓環（180 ms）；右鍵是兩圈。
 * - 拖曳：游標外面一圈固定的圓環，放開就消失。
 * - 雙指捲動：畫面矩形邊上一條短短的指示，往捲動的方向偏，放開後淡掉。
 * 畫筆和路徑都先建好，onDraw 和 onTouch 裡不配置物件；只有動畫還在跑的時候才要求下一幀。
 *
 * 示範模式（[setDemoMode]）：不綁工作階段、不呼叫任何原生函式，影像的位置換成 [DemoPatternView]，
 * 游標和手勢的回饋照常在本機動，什麼都不送。
 *
 * 跟原本不一樣的三個地方，都是修錯：
 * - 右鍵改在雙指「沒有捲動就抬起」時才送。原本第二指一碰到就送，所以每次雙指捲動都會先點一下右鍵。
 * - 手指數目改變時重設上一個觸控點。原本雙指抬起一指之後，游標會跳一段。
 * - 手指離按下的位置超過系統的觸控門檻就算移動。原本很慢地移游標（每個取樣都不到 2.5 px）
 *   超過 420 ms 會被當成長按拖曳。
 */
class RemoteSessionView @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null
) : FrameLayout(context, attrs) {
    val surfaceView = SurfaceView(context)

    /**
     * 目前綁定的工作階段。原生呼叫一律經過 [SessionHandle.use]：
     * handle 已經（或正在）被 destroy 時整個呼叫會被略過，不會碰到已經釋放的記憶體。
     */
    private var session: SessionHandle? = null

    private var videoWidth = 0
    private var videoHeight = 0

    /** 畫面矩形，單位是這個 View 的像素 */
    private val picture = Rect()

    /** 主機自己把游標畫進影像時，本地就不畫 */
    private var cursorEmbedded = false

    private var cursorX = 0.5f
    private var cursorY = 0.5f
    private var lastTouchX = 0f
    private var lastTouchY = 0f
    private var downX = 0f
    private var downY = 0f
    private var downTimeMs = 0L
    private var isDraggingLeft = false
    private var movedBeyondTap = false

    private var twoFingerActive = false
    private var twoFingerTapPossible = false
    private var twoFingerScrolling = false
    private var pendingScrollX = 0f
    private var pendingScrollY = 0f

    private val touchSlop = ViewConfiguration.get(context).scaledTouchSlop.toFloat()

    // ---- 設定（MainActivity 從 AppSettings 套進來） ----

    /** 指標速度：乘在原本的加速上（慢 0.7、標準 1.0、快 1.4） */
    var pointerGainMultiplier = 1.0f

    /** 這一次觸控算了幾次游標移動、其中幾次有送進工作階段。只給 [DebugLog] 用 */
    private var debugMoves = 0
    private var debugMovesSent = 0

    /** 捲動方向反過來 */
    var reverseScroll = false

    /** 輕點、右鍵、開始拖曳時要不要震一下 */
    var hapticsEnabled = true

    // ---- 示範模式 ----

    private var demoMode = false
    private val demoPattern = DemoPatternView(context)

    // ---- 回饋要用的狀態和畫筆 ----

    private val density = resources.displayMetrics.density

    /** 游標箭頭，尖端在 (0, 0) */
    private val cursorPath = Path()

    private val cursorFillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        style = Paint.Style.FILL
    }
    private val cursorOutlinePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = context.getColor(R.color.bg)
        style = Paint.Style.STROKE
        strokeJoin = Paint.Join.ROUND
        strokeWidth = 2.5f * density
    }
    private val ringPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = context.getColor(R.color.text_primary)
        style = Paint.Style.STROKE
        strokeWidth = 2f * density
    }
    private val dragRingPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = context.getColor(R.color.accent)
        style = Paint.Style.STROKE
        strokeWidth = 2f * density
    }
    private val dragFillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = context.getColor(R.color.accent_tint)
        style = Paint.Style.FILL
    }
    private val scrollTrackPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = context.getColor(R.color.surface_high)
        style = Paint.Style.FILL
    }
    private val scrollThumbPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = context.getColor(R.color.accent)
        style = Paint.Style.FILL
    }

    /** 0 = 沒有，1 = 左鍵（一圈），2 = 右鍵（兩圈） */
    private var rippleKind = RIPPLE_NONE
    private var rippleStartMs = 0L
    private var rippleX = 0f
    private var rippleY = 0f

    /** 捲動指示：手指還在捲的時候一直顯示，放開之後從 [scrollFadeStartMs] 開始淡掉 */
    private var scrollIndicatorOn = false
    private var scrollIndicatorShown = false
    private var scrollFadeStartMs = 0L
    private var scrollHorizontal = false

    /** 指示裡那一小段往哪邊偏，-1 到 1 */
    private var scrollLean = 0f

    init {
        setWillNotDraw(false)
        // 影像四周的邊，用頁面的底色
        setBackgroundColor(context.getColor(R.color.bg))
        addView(surfaceView, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        demoPattern.visibility = GONE
        addView(demoPattern, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))

        // 箭頭的形狀，單位是 dp 乘上螢幕密度
        val d = density * 1.15f
        cursorPath.moveTo(0f, 0f)
        cursorPath.lineTo(0f, 16.0f * d)
        cursorPath.lineTo(4.2f * d, 12.4f * d)
        cursorPath.lineTo(7.0f * d, 18.6f * d)
        cursorPath.lineTo(9.6f * d, 17.4f * d)
        cursorPath.lineTo(6.9f * d, 11.4f * d)
        cursorPath.lineTo(12.0f * d, 11.4f * d)
        cursorPath.close()

        surfaceView.holder.addCallback(object : SurfaceHolder.Callback {
            override fun surfaceCreated(holder: SurfaceHolder) {
                session?.use { NativeBridge.attachSurface(it, holder.surface) }
            }

            override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
                // 摺疊機展開、旋轉或畫面矩形改變時換輸出 Surface，不中斷連線
                session?.use { NativeBridge.attachSurface(it, holder.surface) }
            }

            override fun surfaceDestroyed(holder: SurfaceHolder) {
                // 回去之後系統就會收掉 Surface，所以要確定解碼器已經放開它：
                // handle 正在別的執行緒上 destroy 的話，等它做完（wait = true）
                session?.use(wait = true) { NativeBridge.attachSurface(it, null) }
            }
        })
    }

    /**
     * 換一個工作階段，或用 null 解除綁定。
     * 換成另一個工作階段時留著原本的影像大小和游標位置（重連時畫面不會跳一下）；解除綁定時全部歸零。
     */
    fun bindSession(handle: SessionHandle?) {
        if (handle === session) return
        releaseHeldInput()
        session = handle
        DebugLog.d { "bindSession bound=${handle != null}" }
        if (handle == null) {
            videoWidth = if (demoMode) DEMO_VIDEO_WIDTH else 0
            videoHeight = if (demoMode) DEMO_VIDEO_HEIGHT else 0
            cursorEmbedded = false
            cursorX = 0.5f
            cursorY = 0.5f
            requestLayout()
        } else {
            val surface = surfaceView.holder.surface
            if (surface != null && surface.isValid) {
                handle.use { NativeBridge.attachSurface(it, surface) }
            }
        }
        invalidate()
    }

    /** 主機回報的影像大小（[NativeBridge.Listener.onVideoSize]，已經轉到主執行緒） */
    fun setVideoSize(width: Int, height: Int) {
        if (width <= 0 || height <= 0) return
        if (width == videoWidth && height == videoHeight) return
        videoWidth = width
        videoHeight = height
        requestLayout()
        invalidate()
    }

    /** 主機有沒有把游標畫進影像（[NativeBridge.HOST_CURSOR_EMBEDDED]） */
    fun setCursorEmbedded(embedded: Boolean) {
        if (cursorEmbedded == embedded) return
        cursorEmbedded = embedded
        DebugLog.d { "cursorEmbedded=$embedded" }
        invalidate()
    }

    /** 還按著左鍵拖曳的話，放開它。換工作階段、退到背景和觸控被取消時用 */
    fun releaseHeldInput() {
        if (isDraggingLeft) {
            isDraggingLeft = false
            session?.use { NativeBridge.mouseButton(it, false, NativeBridge.BUTTON_LEFT, cursorX, cursorY) }
            invalidate()
        }
        twoFingerActive = false
        endScrollIndicator()
    }

    /**
     * 開或關示範模式。開的時候影像換成本機畫的測試圖（當成 1920x1080 的畫面來排），
     * 不會呼叫任何原生函式；要在沒有綁工作階段的時候用。
     */
    fun setDemoMode(on: Boolean) {
        if (demoMode == on) return
        releaseHeldInput()
        demoMode = on
        surfaceView.visibility = if (on) GONE else VISIBLE
        demoPattern.visibility = if (on) VISIBLE else GONE
        if (session == null) {
            videoWidth = if (on) DEMO_VIDEO_WIDTH else 0
            videoHeight = if (on) DEMO_VIDEO_HEIGHT else 0
        }
        cursorEmbedded = false
        cursorX = 0.5f
        cursorY = 0.5f
        rippleKind = RIPPLE_NONE
        scrollIndicatorOn = false
        scrollIndicatorShown = false
        requestLayout()
        invalidate()
    }

    private fun computePicture(viewWidth: Int, viewHeight: Int) {
        var left = 0
        var top = 0
        var width = viewWidth
        var height = viewHeight
        if (demoMode && session == null) {
            // 示範模式不碰原生函式庫，等比例縮放置中在這裡自己算
            if (videoWidth > 0 && videoHeight > 0 && viewWidth > 0 && viewHeight > 0) {
                val scale = min(viewWidth.toFloat() / videoWidth, viewHeight.toFloat() / videoHeight)
                width = (videoWidth * scale).roundToInt().coerceIn(1, viewWidth)
                height = (videoHeight * scale).roundToInt().coerceIn(1, viewHeight)
                left = (viewWidth - width) / 2
                top = (viewHeight - height) / 2
            }
        } else if (videoWidth > 0 && videoHeight > 0 && viewWidth > 0 && viewHeight > 0) {
            // 只有收過 onVideoSize 才會走到這裡，那時原生函式庫一定已經載入
            val rect = NativeBridge.videoRectInView(
                videoWidth,
                videoHeight,
                viewWidth.toFloat(),
                viewHeight.toFloat()
            )
            if (rect != null && rect.size >= 4) {
                width = rect[2].roundToInt().coerceIn(1, viewWidth)
                height = rect[3].roundToInt().coerceIn(1, viewHeight)
                left = rect[0].roundToInt().coerceIn(0, viewWidth - width)
                top = rect[1].roundToInt().coerceIn(0, viewHeight - height)
            }
        }
        picture.set(left, top, left + width, top + height)
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
        computePicture(measuredWidth, measuredHeight)
        val widthSpec = MeasureSpec.makeMeasureSpec(picture.width(), MeasureSpec.EXACTLY)
        val heightSpec = MeasureSpec.makeMeasureSpec(picture.height(), MeasureSpec.EXACTLY)
        surfaceView.measure(widthSpec, heightSpec)
        demoPattern.measure(widthSpec, heightSpec)
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        computePicture(right - left, bottom - top)
        surfaceView.layout(picture.left, picture.top, picture.right, picture.bottom)
        demoPattern.layout(picture.left, picture.top, picture.right, picture.bottom)
    }

    override fun dispatchDraw(canvas: Canvas) {
        super.dispatchDraw(canvas)
        if (session == null && !demoMode) return
        val now = SystemClock.uptimeMillis()
        var animating = false

        val px = picture.left + cursorX * picture.width()
        val py = picture.top + cursorY * picture.height()

        // 拖曳中：游標外面一圈固定的圓環
        if (isDraggingLeft) {
            val radius = DRAG_RING_DP * density
            canvas.drawCircle(px, py, radius, dragFillPaint)
            canvas.drawCircle(px, py, radius, dragRingPaint)
        }

        // 輕點：往外擴散再淡掉的圓環，右鍵多一圈小的
        if (rippleKind != RIPPLE_NONE) {
            val t = (now - rippleStartMs).toFloat() / RIPPLE_MS
            if (t >= 1f || t < 0f) {
                rippleKind = RIPPLE_NONE
            } else {
                // 減速：一開始快，後面慢
                val eased = 1f - (1f - t) * (1f - t)
                ringPaint.alpha = ((1f - t) * 230f).toInt()
                val outer = (RIPPLE_START_DP + (RIPPLE_END_DP - RIPPLE_START_DP) * eased) * density
                canvas.drawCircle(rippleX, rippleY, outer, ringPaint)
                if (rippleKind == RIPPLE_RIGHT) {
                    canvas.drawCircle(rippleX, rippleY, outer * 0.58f, ringPaint)
                }
                animating = true
            }
        }

        // 雙指捲動的指示
        if (scrollIndicatorShown) {
            var fade = 1f
            if (!scrollIndicatorOn) {
                fade = 1f - (now - scrollFadeStartMs).toFloat() / SCROLL_FADE_MS
                if (fade <= 0f) {
                    scrollIndicatorShown = false
                } else {
                    animating = true
                }
            }
            if (scrollIndicatorShown) drawScrollIndicator(canvas, fade.coerceIn(0f, 1f))
        }

        // 本地畫游標，不用等影像（offer 裡 showCursor = false）；主機自己畫進影像時就不畫
        if (!cursorEmbedded) {
            canvas.save()
            canvas.translate(px, py)
            canvas.drawPath(cursorPath, cursorOutlinePaint)
            canvas.drawPath(cursorPath, cursorFillPaint)
            canvas.restore()
        }

        if (animating) postInvalidateOnAnimation()
    }

    /** 畫面矩形的右邊（直的捲動）或下邊（橫的捲動）一條短短的軌道，裡面那一段往捲動的方向偏 */
    private fun drawScrollIndicator(canvas: Canvas, fade: Float) {
        val thickness = SCROLL_THICKNESS_DP * density
        val length = SCROLL_LENGTH_DP * density
        val thumb = length * 0.42f
        val margin = SCROLL_MARGIN_DP * density
        val radius = thickness / 2f
        val travel = (length - thumb) / 2f
        scrollTrackPaint.alpha = (fade * 215f).toInt()
        scrollThumbPaint.alpha = (fade * 255f).toInt()
        if (scrollHorizontal) {
            val left = picture.exactCenterX() - length / 2f
            val bottom = picture.bottom - margin
            val top = bottom - thickness
            canvas.drawRoundRect(left, top, left + length, bottom, radius, radius, scrollTrackPaint)
            val thumbLeft = left + travel + scrollLean * travel
            canvas.drawRoundRect(thumbLeft, top, thumbLeft + thumb, bottom, radius, radius, scrollThumbPaint)
        } else {
            val right = picture.right - margin
            val left = right - thickness
            val top = picture.exactCenterY() - length / 2f
            canvas.drawRoundRect(left, top, right, top + length, radius, radius, scrollTrackPaint)
            val thumbTop = top + travel + scrollLean * travel
            canvas.drawRoundRect(left, thumbTop, right, thumbTop + thumb, radius, radius, scrollThumbPaint)
        }
    }

    private fun startRipple(kind: Int) {
        rippleKind = kind
        rippleStartMs = SystemClock.uptimeMillis()
        rippleX = picture.left + cursorX * picture.width()
        rippleY = picture.top + cursorY * picture.height()
        postInvalidateOnAnimation()
    }

    /** 捲動已經送出去之後呼叫：更新指示往哪邊偏 */
    private fun noteScroll(dx: Float, dy: Float) {
        scrollHorizontal = abs(dx) > abs(dy)
        val amount = if (scrollHorizontal) dx else dy
        val target = (amount / (SCROLL_FULL_LEAN_DP * density)).coerceIn(-1f, 1f)
        scrollLean = (scrollLean * 0.6f + target * 0.4f).coerceIn(-1f, 1f)
        scrollIndicatorOn = true
        scrollIndicatorShown = true
        postInvalidateOnAnimation()
    }

    private fun endScrollIndicator() {
        if (!scrollIndicatorOn) return
        scrollIndicatorOn = false
        scrollFadeStartMs = SystemClock.uptimeMillis()
        postInvalidateOnAnimation()
    }

    private fun haptic(kind: Int) {
        if (hapticsEnabled) performHapticFeedback(kind)
    }

    private fun applyTrackpadDelta(dxPx: Float, dyPx: Float) {
        if (dxPx == 0f && dyPx == 0f) return
        val width = picture.width()
        val height = picture.height()
        if (width <= 0 || height <= 0) return
        val step = hypot(dxPx, dyPx)
        val gain = (1.0f + (step / 18.0f).coerceIn(0f, 1.8f)) * pointerGainMultiplier
        cursorX = (cursorX + (dxPx * gain) / width).coerceIn(0f, 1f)
        cursorY = (cursorY + (dyPx * gain) / height).coerceIn(0f, 1f)
        val sent = session?.use { NativeBridge.pointerMove(it, cursorX, cursorY) } != null
        debugMoves++
        if (sent) debugMovesSent++
        postInvalidateOnAnimation()
    }

    /** 單指的一個取樣點：判斷還算不算輕點，再移游標 */
    private fun moveCursorTo(x: Float, y: Float) {
        val dx = x - lastTouchX
        val dy = y - lastTouchY
        if (hypot(dx, dy) > TAP_SAMPLE_SLOP_PX) movedBeyondTap = true
        if (hypot(x - downX, y - downY) > touchSlop) movedBeyondTap = true
        applyTrackpadDelta(dx, dy)
        lastTouchX = x
        lastTouchY = y
    }

    private fun click(button: Int) {
        val sent = session?.use {
            NativeBridge.mouseButton(it, true, button, cursorX, cursorY)
            NativeBridge.mouseButton(it, false, button, cursorX, cursorY)
        } != null
        DebugLog.d { "click button=$button at=$cursorX,$cursorY sent=$sent" }
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        // 沒有工作階段時不接觸控；示範模式例外，游標和回饋照常在本機動
        if (session == null && !demoMode) return false
        val scrollSign = if (reverseScroll) -1f else 1f

        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                lastTouchX = event.x
                lastTouchY = event.y
                downX = event.x
                downY = event.y
                downTimeMs = event.eventTime
                movedBeyondTap = false
                isDraggingLeft = false
                twoFingerActive = false
                debugMoves = 0
                debugMovesSent = 0
                DebugLog.d {
                    "touch down at=${event.x},${event.y} bound=${session != null} embedded=$cursorEmbedded " +
                        "cursor=$cursorX,$cursorY picture=${picture.width()}x${picture.height()} gain=$pointerGainMultiplier"
                }
            }
            MotionEvent.ACTION_POINTER_DOWN -> {
                if (event.pointerCount == 2) {
                    twoFingerActive = true
                    // 第一指已經在移游標或拖曳的話，這次雙指就不算輕點
                    twoFingerTapPossible = !movedBeyondTap
                    twoFingerScrolling = false
                    pendingScrollX = 0f
                    pendingScrollY = 0f
                } else {
                    // 三指以上：不是輕點
                    twoFingerTapPossible = false
                }
                movedBeyondTap = true
                lastTouchX = event.getX(0)
                lastTouchY = event.getY(0)
            }
            MotionEvent.ACTION_MOVE -> {
                if (event.pointerCount == 1) {
                    // 讀完整批歷史取樣點，快速滑動時游標才不會走折線
                    for (h in 0 until event.historySize) {
                        moveCursorTo(event.getHistoricalX(0, h), event.getHistoricalY(0, h))
                    }
                    if (!movedBeyondTap && (event.eventTime - downTimeMs) > LONG_PRESS_MS) {
                        // 長按之後移動 = 按住左鍵拖曳
                        isDraggingLeft = true
                        movedBeyondTap = true
                        session?.use { NativeBridge.mouseButton(it, true, NativeBridge.BUTTON_LEFT, cursorX, cursorY) }
                        DebugLog.d { "drag start at=$cursorX,$cursorY" }
                        haptic(HapticFeedbackConstants.LONG_PRESS)
                        invalidate()
                    }
                    moveCursorTo(event.x, event.y)
                } else if (event.pointerCount == 2) {
                    // 雙指捲動：取負號，內容跟著手指走；單位是像素
                    val x = event.getX(0)
                    val y = event.getY(0)
                    val dx = -(x - lastTouchX) * scrollSign
                    val dy = -(y - lastTouchY) * scrollSign
                    lastTouchX = x
                    lastTouchY = y
                    if (twoFingerScrolling) {
                        session?.use { NativeBridge.wheel(it, dx, dy, true) }
                        noteScroll(dx, dy)
                    } else {
                        // 還在觸控門檻內：先累積，免得雙指輕點時手指的抖動被送成捲動
                        pendingScrollX += dx
                        pendingScrollY += dy
                        if (hypot(pendingScrollX, pendingScrollY) > touchSlop) {
                            twoFingerScrolling = true
                            twoFingerTapPossible = false
                            val sx = pendingScrollX
                            val sy = pendingScrollY
                            session?.use { NativeBridge.wheel(it, sx, sy, true) }
                            noteScroll(sx, sy)
                        }
                    }
                    movedBeyondTap = true
                }
            }
            MotionEvent.ACTION_POINTER_UP -> {
                if (event.pointerCount == 2 && twoFingerActive && twoFingerTapPossible) {
                    // 雙指輕點 = 右鍵點一下
                    click(NativeBridge.BUTTON_RIGHT)
                    haptic(HapticFeedbackConstants.CONTEXT_CLICK)
                    startRipple(RIPPLE_RIGHT)
                }
                if (event.pointerCount <= 2) {
                    twoFingerActive = false
                    endScrollIndicator()
                }
                twoFingerTapPossible = false
                movedBeyondTap = true
                // 這一指離開之後排在最前面的那一指
                val next = if (event.actionIndex == 0) 1 else 0
                lastTouchX = event.getX(next)
                lastTouchY = event.getY(next)
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                DebugLog.d {
                    "touch end action=${event.actionMasked} moves=$debugMoves sent=$debugMovesSent cursor=$cursorX,$cursorY " +
                        "dragging=$isDraggingLeft moved=$movedBeyondTap heldMs=${event.eventTime - downTimeMs}"
                }
                if (isDraggingLeft) {
                    releaseHeldInput()
                } else if (!movedBeyondTap && event.actionMasked == MotionEvent.ACTION_UP) {
                    click(NativeBridge.BUTTON_LEFT)
                    haptic(HapticFeedbackConstants.KEYBOARD_TAP)
                    startRipple(RIPPLE_LEFT)
                }
                twoFingerActive = false
                endScrollIndicator()
            }
        }
        return true
    }

    private companion object {
        const val LONG_PRESS_MS = 420L
        const val TAP_SAMPLE_SLOP_PX = 2.5f

        const val RIPPLE_NONE = 0
        const val RIPPLE_LEFT = 1
        const val RIPPLE_RIGHT = 2
        const val RIPPLE_MS = 180f
        const val RIPPLE_START_DP = 8f
        const val RIPPLE_END_DP = 28f
        const val DRAG_RING_DP = 15f

        const val SCROLL_FADE_MS = 280f
        const val SCROLL_THICKNESS_DP = 5f
        const val SCROLL_LENGTH_DP = 64f
        const val SCROLL_MARGIN_DP = 8f
        const val SCROLL_FULL_LEAN_DP = 14f

        /** 示範模式假裝的影像大小，只用來決定測試圖的長寬比 */
        const val DEMO_VIDEO_WIDTH = 1920
        const val DEMO_VIDEO_HEIGHT = 1080
    }
}
