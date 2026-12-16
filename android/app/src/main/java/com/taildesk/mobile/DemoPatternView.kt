package com.taildesk.mobile

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Typeface
import android.view.View

/**
 * 示範模式用的測試圖：深色格線、一排圓角色條、中間一行大字「示範畫面：沒有連到主機」和一行小字說明。
 * 全部在本機畫出來，不是主機的影像，所以圖上自己就寫明了。
 * 畫筆和色條的圓角路徑都先建好，onDraw 裡不配置物件；內容不會動，所以只在大小改變時重畫。
 */
class DemoPatternView(context: Context) : View(context) {
    private val density = resources.displayMetrics.density
    private val label: String = context.getString(R.string.demo_pattern_text)
    private val hint: String = context.getString(R.string.demo_pattern_hint)

    private val background = context.getColor(R.color.bg)
    private val barColors = intArrayOf(
        context.getColor(R.color.text_primary),
        context.getColor(R.color.warning),
        context.getColor(R.color.success),
        context.getColor(R.color.accent),
        context.getColor(R.color.danger),
        context.getColor(R.color.text_secondary),
        context.getColor(R.color.text_tertiary),
        context.getColor(R.color.surface_high)
    )

    private val gridPaint = Paint().apply {
        color = context.getColor(R.color.stroke)
        strokeWidth = 1f
    }
    private val framePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = context.getColor(R.color.stroke)
        style = Paint.Style.STROKE
        strokeWidth = 1f * density
    }
    private val barPaint = Paint()
    private val platePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = context.getColor(R.color.bg)
    }
    private val hintPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = context.getColor(R.color.text_secondary)
        textAlign = Paint.Align.CENTER
    }
    private val barsClip = Path()

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        val cell = w / 16f
        val radius = h * 0.03f
        barsClip.reset()
        barsClip.addRoundRect(cell, h * 0.16f, w - cell, h * 0.36f, radius, radius, Path.Direction.CW)
    }
    private val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = context.getColor(R.color.text_primary)
        textAlign = Paint.Align.CENTER
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
    }

    override fun onDraw(canvas: Canvas) {
        val w = width.toFloat()
        val h = height.toFloat()
        if (w <= 0f || h <= 0f) return
        canvas.drawColor(background)

        // 格線：每一格的邊長是寬度的 1/16，從中心往外對稱
        val cell = w / 16f
        var x = w / 2f
        while (x < w) {
            canvas.drawLine(x, 0f, x, h, gridPaint)
            canvas.drawLine(w - x, 0f, w - x, h, gridPaint)
            x += cell
        }
        var y = h / 2f
        while (y < h) {
            canvas.drawLine(0f, y, w, y, gridPaint)
            canvas.drawLine(0f, h - y, w, h - y, gridPaint)
            y += cell
        }

        // 外框
        val inset = framePaint.strokeWidth
        canvas.drawRect(inset, inset, w - inset, h - inset, framePaint)

        // 色條：上面那一段，左右各留一格，整排裁成圓角
        val barsLeft = cell
        val barsRight = w - cell
        val barsTop = h * 0.16f
        val barsBottom = h * 0.36f
        val barWidth = (barsRight - barsLeft) / barColors.size
        canvas.save()
        canvas.clipPath(barsClip)
        for (i in barColors.indices) {
            barPaint.color = barColors[i]
            canvas.drawRect(
                barsLeft + i * barWidth,
                barsTop,
                barsLeft + (i + 1) * barWidth,
                barsBottom,
                barPaint
            )
        }
        canvas.restore()

        // 中間的大字和一行小字，底下墊一塊背景色，格線才不會穿過字
        var size = w / 17f
        textPaint.textSize = size
        val maxTextWidth = w - cell * 2.5f
        val measured = textPaint.measureText(label)
        if (measured > maxTextWidth && measured > 0f) {
            size *= maxTextWidth / measured
            textPaint.textSize = size
        }
        var hintSize = size * 0.42f
        hintPaint.textSize = hintSize
        val hintMeasured = hintPaint.measureText(hint)
        if (hintMeasured > maxTextWidth && hintMeasured > 0f) {
            hintSize *= maxTextWidth / hintMeasured
            hintPaint.textSize = hintSize
        }
        val blockWidth = maxOf(textPaint.measureText(label), hintPaint.measureText(hint))
        val centerX = w / 2f
        val baseline = h * 0.60f
        val hintBaseline = baseline + size * 0.55f + hintSize
        val padX = size * 0.7f
        val padY = size * 0.45f
        val radius = size * 0.4f
        canvas.drawRoundRect(
            centerX - blockWidth / 2f - padX,
            baseline - size - padY,
            centerX + blockWidth / 2f + padX,
            hintBaseline + padY,
            radius,
            radius,
            platePaint
        )
        canvas.drawText(label, centerX, baseline - size * 0.12f, textPaint)
        canvas.drawText(hint, centerX, hintBaseline, hintPaint)
    }
}
