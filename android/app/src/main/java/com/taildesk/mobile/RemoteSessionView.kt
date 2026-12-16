package com.taildesk.mobile

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.util.AttributeSet
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.ViewConfiguration
import android.widget.FrameLayout
import kotlin.math.hypot
import kotlin.math.roundToInt

/**
 * 遠端畫面加觸控板。所有方法都在主執行緒上用。這個檔案沒有編譯過，也沒有在裝置上跑過。
 *
 * 畫面：解碼器把影像拉滿整個 Surface，所以這裡把 [surfaceView] 排進「畫面矩形」
 * （影像等比例縮放後置中的那一塊，由 [NativeBridge.videoRectInView] 算），四周留黑邊。
 * 還不知道影像大小之前，畫面矩形就是整個 View，跟以前一樣。
 *
 * 游標：[cursorX]、[cursorY] 是相對於畫面矩形的 0 到 1，送給主機的就是這兩個值，
 * 本地的游標圓點也畫在畫面矩形裡面。手指移動的距離除以畫面矩形的寬高，
 * 所以手指移一段、螢幕上的游標就移同樣一段（再乘上加速），有沒有黑邊手感都一樣。
 *
 * 手勢（時間和門檻沿用原本的：長按 420 ms、每個取樣 2.5 px、加速 1 到 2.8 倍）：
 * - 單指移動：移游標。
 * - 單指輕點：左鍵點一下。
 * - 單指按住不動超過 420 ms 再移動：按住左鍵拖曳，放開手指時放開左鍵。
 * - 雙指移動：捲動（以像素為單位）。
 * - 雙指輕點：右鍵點一下。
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

    private val cursorPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        style = Paint.Style.FILL
        setShadowLayer(4f, 1f, 1f, Color.BLACK)
    }

    init {
        setWillNotDraw(false)
        // 黑邊
        setBackgroundColor(Color.BLACK)
        addView(surfaceView, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))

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
        if (handle == null) {
            videoWidth = 0
            videoHeight = 0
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
        invalidate()
    }

    /** 還按著左鍵拖曳的話，放開它。換工作階段和觸控被取消時用 */
    fun releaseHeldInput() {
        if (isDraggingLeft) {
            isDraggingLeft = false
            session?.use { NativeBridge.mouseButton(it, false, NativeBridge.BUTTON_LEFT, cursorX, cursorY) }
        }
        twoFingerActive = false
    }

    private fun computePicture(viewWidth: Int, viewHeight: Int) {
        var left = 0
        var top = 0
        var width = viewWidth
        var height = viewHeight
        if (videoWidth > 0 && videoHeight > 0 && viewWidth > 0 && viewHeight > 0) {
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
        surfaceView.measure(
            MeasureSpec.makeMeasureSpec(picture.width(), MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(picture.height(), MeasureSpec.EXACTLY)
        )
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        computePicture(right - left, bottom - top)
        surfaceView.layout(picture.left, picture.top, picture.right, picture.bottom)
    }

    override fun dispatchDraw(canvas: Canvas) {
        super.dispatchDraw(canvas)
        if (session == null || cursorEmbedded) return
        // 本地畫游標，不用等影像（offer 裡 showCursor = false）
        val px = picture.left + cursorX * picture.width()
        val py = picture.top + cursorY * picture.height()
        canvas.drawCircle(px, py, CURSOR_RADIUS_PX, cursorPaint)
    }

    private fun applyTrackpadDelta(dxPx: Float, dyPx: Float) {
        if (dxPx == 0f && dyPx == 0f) return
        val width = picture.width()
        val height = picture.height()
        if (width <= 0 || height <= 0) return
        val step = hypot(dxPx, dyPx)
        val gain = 1.0f + (step / 18.0f).coerceIn(0f, 1.8f)
        cursorX = (cursorX + (dxPx * gain) / width).coerceIn(0f, 1f)
        cursorY = (cursorY + (dyPx * gain) / height).coerceIn(0f, 1f)
        session?.use { NativeBridge.pointerMove(it, cursorX, cursorY) }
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
        session?.use {
            NativeBridge.mouseButton(it, true, button, cursorX, cursorY)
            NativeBridge.mouseButton(it, false, button, cursorX, cursorY)
        }
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        val current = session ?: return false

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
                        performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
                        current.use { NativeBridge.mouseButton(it, true, NativeBridge.BUTTON_LEFT, cursorX, cursorY) }
                    }
                    moveCursorTo(event.x, event.y)
                } else if (event.pointerCount == 2) {
                    // 雙指捲動：取負號，內容跟著手指走；單位是像素
                    val x = event.getX(0)
                    val y = event.getY(0)
                    val dx = -(x - lastTouchX)
                    val dy = -(y - lastTouchY)
                    lastTouchX = x
                    lastTouchY = y
                    if (twoFingerScrolling) {
                        current.use { NativeBridge.wheel(it, dx, dy, true) }
                    } else {
                        // 還在觸控門檻內：先累積，免得雙指輕點時手指的抖動被送成捲動
                        pendingScrollX += dx
                        pendingScrollY += dy
                        if (hypot(pendingScrollX, pendingScrollY) > touchSlop) {
                            twoFingerScrolling = true
                            twoFingerTapPossible = false
                            val sx = pendingScrollX
                            val sy = pendingScrollY
                            current.use { NativeBridge.wheel(it, sx, sy, true) }
                        }
                    }
                    movedBeyondTap = true
                }
            }
            MotionEvent.ACTION_POINTER_UP -> {
                if (event.pointerCount == 2 && twoFingerActive && twoFingerTapPossible) {
                    // 雙指輕點 = 右鍵點一下
                    performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK)
                    click(NativeBridge.BUTTON_RIGHT)
                }
                if (event.pointerCount <= 2) twoFingerActive = false
                twoFingerTapPossible = false
                movedBeyondTap = true
                // 這一指離開之後排在最前面的那一指
                val next = if (event.actionIndex == 0) 1 else 0
                lastTouchX = event.getX(next)
                lastTouchY = event.getY(next)
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                if (isDraggingLeft) {
                    releaseHeldInput()
                } else if (!movedBeyondTap && event.actionMasked == MotionEvent.ACTION_UP) {
                    performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                    click(NativeBridge.BUTTON_LEFT)
                }
                twoFingerActive = false
            }
        }
        return true
    }

    private companion object {
        const val LONG_PRESS_MS = 420L
        const val TAP_SAMPLE_SLOP_PX = 2.5f
        const val CURSOR_RADIUS_PX = 10f
    }
}
