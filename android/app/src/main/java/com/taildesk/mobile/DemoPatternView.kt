package com.taildesk.mobile

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.view.View

/**
 * 示範模式用的測試圖：深色格線、一排色條、中間一行大字「示範畫面：沒有連到主機」。
 * 全部在本機畫出來，不是主機的影像，所以圖上自己就寫明了。
 * 畫筆都先建好，onDraw 裡不配置物件；內容不會動，所以只在大小改變時重畫。
 */
class DemoPatternView(context: Context) : View(context) {
    private val density = resources.displayMetrics.density
    private val label: String = context.getString(R.string.demo_pattern_text)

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
        color = context.getColor(R.color.text_tertiary)
        style = Paint.Style.STROKE
        strokeWidth = 1.5f * density
    }
    private val barPaint = Paint()
    private val platePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = context.getColor(R.color.surface)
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

        // 色條：上面四分之一高的那一段，左右各留一格
        val barsLeft = cell
        val barsRight = w - cell
        val barsTop = h * 0.14f
        val barsBottom = h * 0.34f
        val barWidth = (barsRight - barsLeft) / barColors.size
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

        // 中間的大字，底下墊一塊底色，格線才不會穿過字
        var size = w / 16f
        textPaint.textSize = size
        val maxTextWidth = w - cell * 3f
        val measured = textPaint.measureText(label)
        if (measured > maxTextWidth && measured > 0f) {
            size *= maxTextWidth / measured
            textPaint.textSize = size
        }
        val textWidth = textPaint.measureText(label)
        val centerX = w / 2f
        val baseline = h * 0.62f
        val padX = size * 0.8f
        val padY = size * 0.6f
        val radius = size * 0.5f
        canvas.drawRoundRect(
            centerX - textWidth / 2f - padX,
            baseline - size - padY,
            centerX + textWidth / 2f + padX,
            baseline + padY,
            radius,
            radius,
            platePaint
        )
        canvas.drawRoundRect(
            centerX - textWidth / 2f - padX,
            baseline - size - padY,
            centerX + textWidth / 2f + padX,
            baseline + padY,
            radius,
            radius,
            framePaint
        )
        canvas.drawText(label, centerX, baseline - size * 0.12f, textPaint)
    }
}
