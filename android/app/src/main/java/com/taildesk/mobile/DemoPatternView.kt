package com.taildesk.mobile

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Typeface
import android.view.View

/**
 * 示範模式用的測試圖：深色格線、一排圓角色條，左下角一個小標籤「示範畫面」。
 * 全部在本機畫出來，不是主機的影像，所以圖上自己有標；上方工具列另外還有「示範模式」的標示。
 * 畫筆和色條的圓角路徑都先建好，onDraw 裡不配置物件；內容不會動，所以只在大小改變時重畫。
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
        color = context.getColor(R.color.stroke)
        style = Paint.Style.STROKE
        strokeWidth = 1f * density
    }
    private val barPaint = Paint()
    private val platePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = context.getColor(R.color.bg)
    }
    private val barsClip = Path()

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        val cell = w / 16f
        val radius = h * 0.03f
        barsClip.reset()
        barsClip.addRoundRect(cell, h * 0.40f, w - cell, h * 0.60f, radius, radius, Path.Direction.CW)
    }

    private val tagPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = context.getColor(R.color.text_secondary)
        textAlign = Paint.Align.LEFT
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

        // 色條：中間那一段，左右各留一格，整排裁成圓角
        val barsLeft = cell
        val barsRight = w - cell
        val barsTop = h * 0.40f
        val barsBottom = h * 0.60f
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

        // 左下角的小標籤，底下墊一塊背景色，格線才不會穿過字
        val size = (w / 60f).coerceAtLeast(9f * density)
        tagPaint.textSize = size
        val padX = size * 0.8f
        val padY = size * 0.45f
        val margin = cell * 0.4f
        val textWidth = tagPaint.measureText(label)
        val bottom = h - margin
        val top = bottom - size - padY * 2f
        val radius = (bottom - top) / 2f
        canvas.drawRoundRect(margin, top, margin + textWidth + padX * 2f, bottom, radius, radius, platePaint)
        canvas.drawRoundRect(margin, top, margin + textWidth + padX * 2f, bottom, radius, radius, framePaint)
        canvas.drawText(label, margin + padX, bottom - padY - size * 0.14f, tagPaint)
    }
}
