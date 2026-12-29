package com.investtracker.app.widget

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Shader
import android.graphics.Typeface
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.Layout
import android.text.TextPaint
import android.text.style.ForegroundColorSpan
import android.text.style.StyleSpan
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.RemoteViews
import com.investtracker.app.R
import java.text.DecimalFormat
import java.text.DecimalFormatSymbols
import java.util.Calendar
import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * Собирает одну раскладку виджета под конкретный размер (в точках): что
 * показать — из конструктора, как — из оформления.
 *
 * Размер карточки, отступ под тень и высота «по содержимому» задаются
 * только на Android 12+ (флаг modern) — на старых версиях этих вызовов нет.
 */
@SuppressLint("NewApi")
object WidgetRenderer {
    private val ru = Locale("ru")
    private val months = arrayOf(
        "января", "февраля", "марта", "апреля", "мая", "июня",
        "июля", "августа", "сентября", "октября", "ноября", "декабря",
    )

    /** Цвета текущего оформления. */
    private class Colors(st: StyleCfg) {
        val text = 0xFF000000.toInt() or st.text
        val dim = 0x94000000.toInt() or st.text
        val line = 0x24000000 or st.text
        val up = 0xFF000000.toInt() or st.up
        val down = 0xFF000000.toInt() or st.down
        val accent = 0xFF000000.toInt() or st.accent
    }

    /** Название размера: столбцы и ряды клеток. */
    fun sizeName(widthDp: Float, heightDp: Float): String {
        val cols = when {
            widthDp < 200f -> 2
            widthDp < 300f -> 3
            else -> 4
        }
        val rows = if (heightDp < 130f) 1 else 2
        return "s$cols$rows"
    }

    private fun layoutOf(name: String, compact: Boolean, compactBudget: Boolean) = when (name) {
        "s21" -> if (compact) R.layout.widget_small_compact else R.layout.widget_small
        "s31", "s41" -> R.layout.widget_wide
        "s22" -> R.layout.widget_square
        "s32" -> R.layout.widget_mid
        else -> if (compactBudget) R.layout.widget_large_compact else R.layout.widget_large
    }

    fun build(
        context: Context,
        widthDp: Float,
        heightDp: Float,
        state: WidgetState?,
        click: PendingIntent,
        modern: Boolean,
        eye: PendingIntent? = null,
    ): RemoteViews {
        val name = sizeName(widthDp, heightDp)
        val st = state?.style ?: StyleCfg()
        val sc = state?.size(name) ?: SizeCfg.defaults(name)
        val c = Colors(st)
        val shadow = modern && st.shadow != "none"
        val fit = modern && sc.fit
        // Actual space after constructor dimensions and shadow, rather than a cell label.
        val cardW = widthDp * (if (modern) sc.width else 100) / 100f - if (shadow) 12f else 0f
        val cardH = heightDp * (if (modern && !fit) sc.height else 100) / 100f - if (shadow) 12f else 0f
        val small = name == "s21"
        val wide = name == "s31" || name == "s41"
        val horizontal = wide || name == "s42"
        val compact = small && (cardW < 150f || cardH < 82f)
        val budgetRequired = if (state != null && name == "s42" && sc.slot == "budget") budgetColumnHeight(state, false) else 0f
        val compactBudget = budgetRequired > cardH - 16f
        val hp = if (compact) 5f else 8f
        val vp = if (compact) 3f else if (small || wide) 5f else if (compactBudget) 6f else 8f
        val contentW = cardW - 2 * hp
        val contentH = cardH - 2 * vp
        val hasSlot = sc.slot != "none"
        val heroW = if (horizontal && hasSlot) {
            (contentW - 6f) * if (wide) 0.5f else 0.58f
        } else contentW
        val sideW = if (horizontal) contentW - 6f - heroW else contentW
        val slotW = sideW - if (horizontal || small) 8f else 12f
        val lineH = if (compact) 12f else if (small || wide) 13f else 15f
        val titleH = if (compact) 18f else if (small || wide) 20f else 24f
        val valueH = if (compact) 20f else if (small || wide) 22f else 28f
        val metrics = (if (sc.today) 1 else 0) + (if (sc.total) 1 else 0)
        val panelH = if (small && metrics > 0) (if (compact) 2f else 4f) else 0f
        val headerH = titleH + valueH + metrics * lineH + panelH
        val v = RemoteViews(context.packageName, layoutOf(name, compact, compactBudget))
        v.setOnClickPendingIntent(R.id.root, click)
        if (eye != null) {
            v.setOnClickPendingIntent(R.id.eye, eye)
            if (small) v.setOnClickPendingIntent(R.id.budget_eye, eye)
        }
        frame(v, st, sc, widthDp, heightDp, modern)
        paint(v, c, st)
        v.setViewVisibility(R.id.content, View.VISIBLE)
        v.setViewVisibility(R.id.space_notice, View.GONE)
        v.setViewVisibility(R.id.hdr, View.VISIBLE)
        v.setViewVisibility(R.id.right, View.VISIBLE)
        v.setViewVisibility(R.id.vdiv, View.VISIBLE)
        v.setViewVisibility(R.id.slot, View.VISIBLE)
        v.setViewVisibility(R.id.time, View.GONE)
        v.setViewVisibility(R.id.day, View.VISIBLE)
        v.setViewVisibility(R.id.total, View.VISIBLE)
        if (small) v.setViewVisibility(R.id.changes_box, View.VISIBLE)

        if (state == null) {
            v.setTextViewText(R.id.title, "Invest Tracker")
            v.setTextViewText(R.id.value, "—")
            v.setTextViewText(R.id.day, "Откройте приложение")
            v.setTextColor(R.id.day, c.dim)
            v.setViewVisibility(R.id.total, View.GONE)
            hideAll(v, R.id.budget_box, R.id.list_box, R.id.chart_box, R.id.bl_box, R.id.month_box, R.id.div, R.id.vdiv, R.id.right)
            if (contentW < 76f || contentH < titleH + valueH + lineH) showNotice(v, c, fit)
            return v
        }

        // At the minimum launcher size (110×40) or reduced constructor card,
        // a readable complete configuration may be physically impossible.
        // Never silently remove an enabled indicator or clip the monetary value.
        val budgetH = if (state.hidden) 48f else 58f
        val needed = when {
            small && sc.budgetOnly -> budgetH
            small -> headerH
            wide -> max(headerH, if (hasSlot) 52f else 0f)
            name == "s42" -> max(
                headerH + if (sc.chart) 28f else 0f,
                when (sc.slot) {
                    "budget" -> budgetColumnHeight(state, compactBudget)
                    "payouts", "leaders" -> 64f
                    else -> 0f
                },
            )
            else -> headerH + when (sc.slot) {
                "chartBudget" -> 57f
                "chart" -> 28f
                "budget" -> budgetH
                "payouts", "leaders" -> 62f
                else -> 0f
            }
        }
        if (contentW < 88f || (horizontal && hasSlot && (heroW < 76f || slotW < 65f)) ||
            contentH + 0.5f < needed) {
            showNotice(v, c, fit)
            return v
        }

        val fitter = TextFitter(context, v)
        if (!(small && sc.budgetOnly)) {
            header(v, state, sc, c, name, fitter, heroW, compact, valueH)
        }
        when (name) {
            "s21" -> {
                if (sc.budgetOnly) {
                    v.setViewVisibility(R.id.hdr, View.GONE)
                    paintEye(v, R.id.budget_eye, state, c)
                    budgetBlock(v, state, c, withNext = true, fitter = fitter, width = contentW - 8f)
                } else {
                    v.setViewVisibility(R.id.budget_box, View.GONE)
                    if (metrics == 0) v.setViewVisibility(R.id.changes_box, View.GONE)
                }
            }
            "s31", "s41" -> {
                hideAll(v, R.id.budget_box, R.id.list_box, R.id.chart_box)
                when (sc.slot) {
                    "budget" -> {
                        v.setViewVisibility(R.id.budget_box, View.VISIBLE)
                        budgetBlock(v, state, c, withNext = true, fitter = fitter, width = slotW)
                    }
                    "chart" -> chart(v, context, state, c, slotW, 46f)
                    "payouts", "leaders" -> list(v, state, c, sc.slot, wide = true, fitter = fitter, width = slotW)
                    else -> hideAll(v, R.id.right, R.id.vdiv)
                }
            }
            "s22", "s32" -> {
                hideAll(v, R.id.div, R.id.budget_box, R.id.list_box, R.id.chart_box, R.id.bl_box)
                if (modern) v.setViewLayoutHeight(R.id.slot, if (fit) ViewGroup.LayoutParams.WRAP_CONTENT.toFloat() else 0f, TypedValue.COMPLEX_UNIT_PX)
                val budgetH = if (sc.slot == "chartBudget") 31f else 0f
                val chartH = if (fit) min(56f, contentH - headerH - 4f - budgetH) else max(20f, contentH - headerH - 4f - budgetH)
                when (sc.slot) {
                    "chart", "chartBudget" -> {
                        chart(v, context, state, c, slotW, chartH - 8f)
                        if (modern) v.setViewLayoutHeight(R.id.chart_box, if (fit) chartH else 0f, TypedValue.COMPLEX_UNIT_DIP)
                        if (sc.slot == "chartBudget") budgetLine(v, state, c, fitter, slotW)
                    }
                    "budget" -> {
                        v.setViewVisibility(R.id.budget_box, View.VISIBLE)
                        budgetBlock(v, state, c, withNext = true, fitter = fitter, width = slotW)
                    }
                    "payouts", "leaders" -> list(v, state, c, sc.slot, wide = false, fitter = fitter, width = slotW)
                    else -> v.setViewVisibility(R.id.slot, View.GONE)
                }
            }
            else -> {
                hideAll(v, R.id.budget_box, R.id.list_box, R.id.month_box, R.id.chart_box)
                if (sc.chart) {
                    val chartH = if (fit) min(60f, contentH - headerH - 4f) else max(24f, contentH - headerH - 4f)
                    chart(v, context, state, c, heroW - 8f, chartH - 6f)
                    if (modern) v.setViewLayoutHeight(R.id.chart_box, if (fit) chartH else 0f, TypedValue.COMPLEX_UNIT_DIP)
                }
                if (modern) {
                    val h = if (fit) ViewGroup.LayoutParams.WRAP_CONTENT.toFloat() else ViewGroup.LayoutParams.MATCH_PARENT.toFloat()
                    v.setViewLayoutHeight(R.id.left, h, TypedValue.COMPLEX_UNIT_PX)
                    v.setViewLayoutHeight(R.id.right, h, TypedValue.COMPLEX_UNIT_PX)
                }
                when (sc.slot) {
                    "budget" -> budgetColumn(v, state, c, fitter, slotW, compactBudget)
                    "payouts", "leaders" -> list(v, state, c, sc.slot, wide = false, fitter = fitter, width = slotW)
                    else -> hideAll(v, R.id.right, R.id.vdiv)
                }
            }
        }
        if (!fitter.fits) showNotice(v, c, fit)
        return v
    }

    private fun showNotice(v: RemoteViews, c: Colors, fit: Boolean) {
        v.setViewVisibility(R.id.content, View.GONE)
        v.setViewVisibility(R.id.space_notice, View.VISIBLE)
        v.setTextColor(R.id.space_notice, c.text)
        if (fit) {
            // Keep the notice and its background measurable in wrap-content mode.
            v.setViewLayoutHeight(android.R.id.background, ViewGroup.LayoutParams.MATCH_PARENT.toFloat(), TypedValue.COMPLEX_UNIT_PX)
            v.setViewLayoutHeight(R.id.inner, ViewGroup.LayoutParams.MATCH_PARENT.toFloat(), TypedValue.COMPLEX_UNIT_PX)
        }
    }

    /**
     * Exact line fitting also works before API 26; text never needs ellipsis
     * for a numeric amount. Measure styled text using the same density/typeface
     * as the TextView. The explicit minimum is a readability floor.
     */
    private class TextFitter(context: Context, private val views: RemoteViews) {
        private val density = context.resources.displayMetrics.density
        private val p = TextPaint(Paint.ANTI_ALIAS_FLAG)
        var fits = true
            private set

        fun canFit(text: CharSequence, width: Float, size: Float, bold: Boolean = false, height: Float? = null): Boolean {
            p.typeface = if (bold) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
            p.textSize = size * density
            val fm = p.fontMetrics
            val fitsHeight = height == null || fm.descent - fm.ascent <= height * density
            return fitsHeight && Layout.getDesiredWidth(text, p) <= max(0f, width - 1f) * density
        }

        fun line(id: Int, text: CharSequence, width: Float, largest: Float, smallest: Float = 10f, bold: Boolean = false, height: Float? = null) {
            var size = largest
            while (size >= smallest && !canFit(text, width, size, bold, height)) size -= 0.5f
            if (size < smallest) {
                fits = false
                size = smallest
            }
            views.setTextViewTextSize(id, TypedValue.COMPLEX_UNIT_DIP, size)
            views.setTextViewText(id, text)
        }
    }

    private fun hideAll(v: RemoteViews, vararg ids: Int) {
        for (id in ids) v.setViewVisibility(id, View.GONE)
    }

    // --- Карточка и цвета ---

    private fun frame(v: RemoteViews, st: StyleCfg, sc: SizeCfg, w: Float, h: Float, modern: Boolean) {
        val (fill, stroke, edge, shadowRes) = when (st.radius) {
            "small" -> listOf(R.drawable.wfill_s, R.drawable.wstroke_s, R.drawable.wedge_s, R.drawable.wshadow_s)
            "large" -> listOf(R.drawable.wfill_l, R.drawable.wstroke_l, R.drawable.wedge_l, R.drawable.wshadow_l)
            else -> listOf(R.drawable.wfill_sys, R.drawable.wstroke_sys, R.drawable.wedge_sys, R.drawable.wshadow_sys)
        }
        v.setImageViewResource(R.id.fill, fill)
        v.setInt(R.id.fill, "setColorFilter", 0xFF000000.toInt() or st.bg)
        v.setInt(R.id.fill, "setImageAlpha", st.bgAlpha * 255 / 100)

        val borderAlpha = st.borderAlpha * 255 / 100
        val borderColor = 0xFF000000.toInt() or st.borderColor
        v.setViewVisibility(R.id.stroke, View.VISIBLE)
        v.setViewVisibility(R.id.edge, View.GONE)
        when (st.border) {
            "none" -> hideAll(v, R.id.stroke, R.id.edge)
            "edge" -> {
                v.setImageViewResource(R.id.stroke, stroke)
                v.setInt(R.id.stroke, "setColorFilter", borderColor)
                v.setInt(R.id.stroke, "setImageAlpha", borderAlpha / 3)
                v.setViewVisibility(R.id.edge, View.VISIBLE)
                v.setImageViewResource(R.id.edge, edge)
                v.setInt(R.id.edge, "setColorFilter", borderColor)
                v.setInt(R.id.edge, "setImageAlpha", min(255, borderAlpha * 2))
                v.setInt(R.id.edge, "setImageLevel", 4000)
            }
            else -> {
                v.setImageViewResource(R.id.stroke, stroke)
                v.setInt(R.id.stroke, "setColorFilter", borderColor)
                v.setInt(R.id.stroke, "setImageAlpha", borderAlpha)
            }
        }

        if (!modern) return
        v.setViewVisibility(R.id.shadow, View.GONE)
        if (st.shadow != "none") {
            v.setViewVisibility(R.id.shadow, View.VISIBLE)
            v.setImageViewResource(R.id.shadow, shadowRes)
            v.setInt(R.id.shadow, "setImageAlpha", if (st.shadow == "strong") 255 else 150)
        }
        for (side in intArrayOf(RemoteViews.MARGIN_LEFT, RemoteViews.MARGIN_TOP, RemoteViews.MARGIN_RIGHT, RemoteViews.MARGIN_BOTTOM)) {
            v.setViewLayoutMargin(R.id.inner, side, if (st.shadow == "none") 0f else 6f, TypedValue.COMPLEX_UNIT_DIP)
        }
        val vertical = when (sc.align) {
            "top" -> Gravity.TOP
            "bottom" -> Gravity.BOTTOM
            else -> Gravity.CENTER_VERTICAL
        }
        v.setInt(R.id.root, "setGravity", Gravity.CENTER_HORIZONTAL or vertical)
        if (sc.width < 100) {
            v.setViewLayoutWidth(android.R.id.background, w * sc.width / 100f, TypedValue.COMPLEX_UNIT_DIP)
        } else {
            v.setViewLayoutWidth(android.R.id.background, ViewGroup.LayoutParams.MATCH_PARENT.toFloat(), TypedValue.COMPLEX_UNIT_PX)
        }
        if (sc.fit) {
            val wrap = ViewGroup.LayoutParams.WRAP_CONTENT.toFloat()
            v.setViewLayoutHeight(android.R.id.background, wrap, TypedValue.COMPLEX_UNIT_PX)
            v.setViewLayoutHeight(R.id.inner, wrap, TypedValue.COMPLEX_UNIT_PX)
            v.setViewLayoutHeight(R.id.content, wrap, TypedValue.COMPLEX_UNIT_PX)
        } else {
            val match = ViewGroup.LayoutParams.MATCH_PARENT.toFloat()
            v.setViewLayoutHeight(R.id.inner, match, TypedValue.COMPLEX_UNIT_PX)
            v.setViewLayoutHeight(R.id.content, match, TypedValue.COMPLEX_UNIT_PX)
            if (sc.height < 100) {
                v.setViewLayoutHeight(android.R.id.background, h * sc.height / 100f, TypedValue.COMPLEX_UNIT_DIP)
            } else {
                v.setViewLayoutHeight(android.R.id.background, match, TypedValue.COMPLEX_UNIT_PX)
            }
        }
    }

    private val textIds = intArrayOf(
        R.id.value, R.id.b1_main, R.id.b2_main, R.id.bl_val,
        R.id.r1_name, R.id.r2_name, R.id.r3_name, R.id.r1_val, R.id.r2_val, R.id.r3_val,
    )
    private val dimIds = intArrayOf(
        R.id.title, R.id.time, R.id.total, R.id.b1_title, R.id.b1_sub, R.id.b2_title, R.id.b2_sub,
        R.id.l_title, R.id.r1_sub, R.id.r2_sub, R.id.r3_sub, R.id.bl_title, R.id.m_text, R.id.chart_empty,
    )
    private val bars = intArrayOf(R.id.b1_bar, R.id.b2_bar, R.id.bl_bar, R.id.m_bar)

    private fun barFg(bar: Int) = when (bar) {
        R.id.b1_bar -> R.id.b1_bar_fg
        R.id.b2_bar -> R.id.b2_bar_fg
        R.id.bl_bar -> R.id.bl_bar_fg
        else -> R.id.m_bar_fg
    }

    private fun barBg(bar: Int) = when (bar) {
        R.id.b1_bar -> R.id.b1_bar_bg
        R.id.b2_bar -> R.id.b2_bar_bg
        R.id.bl_bar -> R.id.bl_bar_bg
        else -> R.id.m_bar_bg
    }

    private fun paint(v: RemoteViews, c: Colors, st: StyleCfg) {
        for (id in textIds) v.setTextColor(id, c.text)
        for (id in dimIds) v.setTextColor(id, c.dim)
        v.setInt(R.id.div, "setBackgroundColor", c.line)
        v.setInt(R.id.vdiv, "setBackgroundColor", android.graphics.Color.TRANSPARENT)
        // A theme-relative translucent module, not a second opaque card.
        // Scaling opacity by bgAlpha preserves the fully transparent option.
        for (id in intArrayOf(
            R.id.changes_module_fill, R.id.budget_module_fill, R.id.list_module_fill,
            R.id.chart_module_fill, R.id.bl_module_fill, R.id.budget_one_module_fill,
            R.id.budget_two_module_fill, R.id.month_module_fill,
        )) {
            v.setInt(id, "setColorFilter", c.text)
            v.setInt(id, "setImageAlpha", (255f * 0.06f * st.bgAlpha / 100f).toInt())
        }
        for (b in bars) {
            v.setInt(barBg(b), "setColorFilter", c.text)
            v.setInt(barFg(b), "setColorFilter", c.accent)
        }
    }

    private fun progress(v: RemoteViews, bar: Int, share: Double) {
        v.setViewVisibility(bar, View.VISIBLE)
        v.setInt(barFg(bar), "setImageLevel", (share.coerceIn(0.0, 1.0) * 10000).toInt())
    }

    // --- Шапка ---

    private fun paintEye(v: RemoteViews, id: Int, s: WidgetState, c: Colors) {
        v.setImageViewResource(id, if (s.hidden) R.drawable.weye_off else R.drawable.weye_on)
        v.setInt(id, "setColorFilter", c.dim)
        v.setContentDescription(id, if (s.hidden) "Показать суммы" else "Скрыть суммы")
    }

    private fun header(
        v: RemoteViews, s: WidgetState, sc: SizeCfg, c: Colors, name: String,
        fitter: TextFitter, width: Float, compact: Boolean, valueH: Float,
    ) {
        v.setTextViewText(R.id.title, s.title)
        if (sc.time) {
            v.setViewVisibility(R.id.time, View.VISIBLE)
            v.setTextViewText(R.id.time, timeText(s.updatedAt))
        }
        fitter.line(R.id.value, if (s.hidden) "••••••" else money(s.value), width,
            largest = if (name == "s21" || name == "s31" || name == "s41") 22f else 24f,
            smallest = 13f, bold = true, height = valueH)
        paintEye(v, R.id.eye, s, c)

        val small = name == "s21"
        val metricWidth = width - if (small) 8f else 0f
        val metricH = if (compact) 12f else if (small || name == "s31" || name == "s41") 13f else 15f
        if (!sc.today) {
            v.setViewVisibility(R.id.day, View.GONE)
        } else {
            val dayRub = s.dayRub
            if (dayRub == null) {
                fitter.line(R.id.day, "Нет цен с биржи", metricWidth, if (compact) 10f else 11f, bold = true, height = metricH)
                v.setContentDescription(R.id.day, "День: нет цен с биржи")
                v.setTextColor(R.id.day, c.dim)
            } else {
                val up = dayRub >= 0
                val arrow = if (small) { if (up) "+" else "−" } else { if (up) "▲ " else "▼ " }
                val pct = s.dayPct?.let { percent(abs(it)) }
                val main = if (s.hidden) pct?.let { arrow + it } ?: "•••" else arrow + money(abs(dayRub)) + (if (pct != null) " · $pct" else "")
                var sb = SpannableStringBuilder()
                if (small) {
                    sb.append("День ")
                    sb.setSpan(ForegroundColorSpan(c.dim), 0, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    sb.setSpan(StyleSpan(Typeface.NORMAL), 0, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                }
                sb.append(main)
                // Keep all exact daily numbers at minimum readable size; the caption
                // is redundant on the first compact metric row, accessible as its description.
                if (small && !fitter.canFit(sb, metricWidth, 10f, bold = true, height = metricH)) {
                    sb = SpannableStringBuilder(main)
                } else if (!small && (name == "s32" || name == "s42" || s.hidden) &&
                    fitter.canFit(main + " сегодня", metricWidth, 10f, bold = true, height = metricH)) {
                    val start = sb.length
                    sb.append(" сегодня")
                    sb.setSpan(ForegroundColorSpan(c.dim), start, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    sb.setSpan(StyleSpan(Typeface.NORMAL), start, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                }
                v.setContentDescription(R.id.day, "День: $main")
                fitter.line(R.id.day, sb, metricWidth, if (compact) 10f else 11.5f, bold = true, height = metricH)
                v.setTextColor(R.id.day, if (up) c.up else c.down)
            }
        }

        if (!sc.total) {
            v.setViewVisibility(R.id.total, View.GONE)
        } else {
            val amount = if (s.hidden) {
                s.profitPct?.let { signed(it) + "%" } ?: "•••"
            } else signedMoney(s.profit)
            fun withCaption(caption: String): SpannableStringBuilder {
                val sb = SpannableStringBuilder(caption)
                val start = sb.length
                sb.append(amount)
                sb.setSpan(ForegroundColorSpan(if (s.profit >= 0) c.up else c.down), start, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                sb.setSpan(StyleSpan(Typeface.BOLD), start, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                return sb
            }
            val full = withCaption("За всё время ")
            val short = withCaption("Всего ")
            val sb = when {
                fitter.canFit(full, metricWidth, 10f, height = metricH) -> full
                fitter.canFit(short, metricWidth, 10f, height = metricH) -> short
                else -> withCaption("")
            }
            v.setContentDescription(R.id.total, "За всё время: $amount")
            fitter.line(R.id.total, sb, metricWidth, if (compact) 10f else 11f, height = metricH)
        }
    }

    // --- График ---

    private fun chart(v: RemoteViews, context: Context, s: WidgetState, c: Colors, wDp: Float, hDp: Float) {
        v.setViewVisibility(R.id.chart_box, View.VISIBLE)
        if (s.chart.size >= 2) {
            v.setViewVisibility(R.id.chart, View.VISIBLE)
            v.setImageViewBitmap(R.id.chart, chartBitmap(context, s.chart, wDp, hDp, c.accent))
            v.setViewVisibility(R.id.chart_empty, View.GONE)
        } else {
            v.setViewVisibility(R.id.chart, View.GONE)
            v.setViewVisibility(R.id.chart_empty, View.VISIBLE)
        }
    }

    private fun chartBitmap(context: Context, values: List<Double>, wDp: Float, hDp: Float, color: Int): Bitmap {
        val density = context.resources.displayMetrics.density
        val w = (max(wDp, 40f) * density).toInt().coerceIn(80, 1200)
        val h = (max(hDp, 24f) * density).toInt().coerceIn(40, 500)
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)

        val lo = values.minOrNull() ?: 0.0
        val hi = values.maxOrNull() ?: 0.0
        val flat = hi - lo < 1e-6
        val span = if (flat) 1.0 else hi - lo
        val stroke = 1.8f * density
        val top = stroke * 2
        val bottom = h - stroke
        val xs = FloatArray(values.size) { i -> stroke + (w - 2 * stroke) * i / (values.size - 1).toFloat() }
        val ys = FloatArray(values.size) { i ->
            if (flat) (top + bottom) / 2 else (bottom - (bottom - top) * ((values[i] - lo) / span)).toFloat()
        }

        val line = Path()
        line.moveTo(xs[0], ys[0])
        for (i in 1 until xs.size) {
            // Плавная линия: кривая через середины отрезков.
            val cx = (xs[i - 1] + xs[i]) / 2
            line.cubicTo(cx, ys[i - 1], cx, ys[i], xs[i], ys[i])
        }
        val fill = Path(line)
        fill.lineTo(xs.last(), h.toFloat())
        fill.lineTo(xs[0], h.toFloat())
        fill.close()

        val rgb = color and 0xFFFFFF
        val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG)
        fillPaint.shader = LinearGradient(
            0f, min(ys.minOrNull() ?: 0f, bottom), 0f, h.toFloat(),
            (0x38 shl 24) or rgb, rgb, Shader.TileMode.CLAMP,
        )
        canvas.drawPath(fill, fillPaint)

        val linePaint = Paint(Paint.ANTI_ALIAS_FLAG)
        linePaint.style = Paint.Style.STROKE
        linePaint.strokeWidth = stroke
        linePaint.strokeCap = Paint.Cap.ROUND
        linePaint.strokeJoin = Paint.Join.ROUND
        linePaint.color = color
        canvas.drawPath(line, linePaint)
        return bmp
    }

    // --- Бюджет ---

    private class Pays(val current: WidgetPayout?, val next: WidgetPayout?, val upcoming: List<WidgetPayout>)

    private fun pays(s: WidgetState): Pays {
        val today = WidgetData.dayOf(System.currentTimeMillis())
        val sorted = s.payouts.sortedBy { it.day }
        val upcoming = sorted.filter { it.day > today }
        return Pays(sorted.lastOrNull { it.day <= today }, upcoming.firstOrNull(), upcoming)
    }

    private fun emptyBudget(s: WidgetState) = s.payouts.isEmpty() || s.payouts.all { it.plan <= 0.5 }

    /** Ближайшая выплата одним блоком (b1). */
    private fun budgetBlock(v: RemoteViews, s: WidgetState, c: Colors, withNext: Boolean, fitter: TextFitter, width: Float) {
        v.setViewVisibility(R.id.budget_box, View.VISIBLE)
        val p = pays(s)
        val cur = p.current
        when {
            emptyBudget(s) -> emptyBlock(v, c, 1, fitter, width)
            cur != null && cur.plan > 0.5 && cur.left > 0.5 -> left(v, c, 1, cur, s.hidden, fitter, width)
            cur != null && cur.plan > 0.5 -> done(v, c, 1, cur, if (withNext) p.next else null, fitter, width)
            p.next != null -> left(v, c, 1, p.next, s.hidden, fitter, width)
            else -> emptyBlock(v, c, 1, fitter, width)
        }
    }

    private fun budgetColumnHeight(s: WidgetState, compact: Boolean): Float {
        val p = pays(s)
        val second = when {
            emptyBudget(s) -> null
            p.current?.plan?.let { it > 0.5 } == true -> p.next
            p.next != null -> p.upcoming.getOrNull(1)
            else -> null
        }
        val tile = if (compact) 49f else 54f
        val month = if (s.month?.plan?.let { it > 0.5 } == true) {
            if (compact) 25f else 30f
        } else 0f
        return tile + (if (second == null) 0f else tile + 4f) + month
    }

    /** Правая колонка 4×2: текущая выплата, следующая и итог месяца. */
    private fun budgetColumn(v: RemoteViews, s: WidgetState, c: Colors, fitter: TextFitter, width: Float, compact: Boolean) {
        v.setViewVisibility(R.id.budget_box, View.VISIBLE)
        val p = pays(s)
        val mainSize = if (compact) 11.5f else 13f
        val subSize = if (compact) 10f else 11f
        val cur = p.current
        var second: WidgetPayout? = p.next
        when {
            emptyBudget(s) -> {
                emptyBlock(v, c, 1, fitter, width, mainSize, subSize)
                second = null
            }
            cur != null && cur.plan > 0.5 && cur.left > 0.5 -> left(v, c, 1, cur, s.hidden, fitter, width, mainSize, subSize)
            cur != null && cur.plan > 0.5 -> done(v, c, 1, cur, null, fitter, width, mainSize, subSize)
            p.next != null -> {
                left(v, c, 1, p.next, s.hidden, fitter, width, mainSize, subSize)
                second = p.upcoming.getOrNull(1)
            }
            else -> {
                emptyBlock(v, c, 1, fitter, width, mainSize, subSize)
                second = null
            }
        }
        if (second == null) {
            hideAll(v, R.id.b_gap, R.id.budget_second)
        } else {
            v.setViewVisibility(R.id.b_gap, View.VISIBLE)
            v.setViewVisibility(R.id.budget_second, View.VISIBLE)
            left(v, c, 2, second, s.hidden, fitter, width, mainSize, subSize)
        }
        val m = s.month
        if (m != null && m.plan > 0.5) {
            v.setViewVisibility(R.id.month_box, View.VISIBLE)
            val share = (m.done / m.plan).coerceIn(0.0, 1.0)
            val sb = SpannableStringBuilder(m.name + ": отложено ")
            val start = sb.length
            sb.append(String.format(ru, "%d%%", Math.round(share * 100)))
            sb.setSpan(ForegroundColorSpan(c.text), start, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            sb.setSpan(StyleSpan(Typeface.BOLD), start, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            fitter.line(R.id.m_text, sb, width, subSize)
            progress(v, R.id.m_bar, share)
        }
    }

    /** Ближайшая выплата одной строкой (3×2). */
    private fun budgetLine(v: RemoteViews, s: WidgetState, c: Colors, fitter: TextFitter, width: Float) {
        if (emptyBudget(s)) return
        val p = pays(s)
        val cur = p.current
        val pay = if (cur != null && cur.plan > 0.5 && cur.left > 0.5) cur else p.next ?: return
        v.setViewVisibility(R.id.bl_box, View.VISIBLE)
        v.setTextViewText(R.id.bl_title, payTitle(pay))
        val share = if (pay.plan > 0.5) ((pay.plan - pay.left) / pay.plan).coerceIn(0.0, 1.0) else 0.0
        val sb = SpannableStringBuilder(dim(if (s.hidden) "отложено " else "осталось ", c))
        sb.append(if (s.hidden) String.format(ru, "%d%%", Math.round(share * 100)) else money(pay.left))
        fitter.line(R.id.bl_val, sb, width * 0.68f, 11f, bold = true)
        progress(v, R.id.bl_bar, share)
    }

    private fun ids(block: Int) = if (block == 1) {
        intArrayOf(R.id.b1_title, R.id.b1_main, R.id.b1_sub, R.id.b1_bar)
    } else {
        intArrayOf(R.id.b2_title, R.id.b2_main, R.id.b2_sub, R.id.b2_bar)
    }

    private fun left(v: RemoteViews, c: Colors, block: Int, p: WidgetPayout, hidden: Boolean, fitter: TextFitter, width: Float, mainSize: Float = 13f, subSize: Float = 11f) {
        val id = ids(block)
        v.setTextViewText(id[0], payTitle(p))
        if (p.plan <= 0.5) {
            fitter.line(id[1], dim("ещё не распределено", c), width, min(12f, mainSize), bold = true)
            hideAll(v, id[2], id[3])
            return
        }
        val share = ((p.plan - p.left) / p.plan).coerceIn(0.0, 1.0)
        val sb = SpannableStringBuilder(dim(if (hidden) "отложено " else "осталось ", c))
        sb.append(if (hidden) String.format(ru, "%d%%", Math.round(share * 100)) else money(p.left))
        fitter.line(id[1], sb, width, mainSize, bold = true)
        if (hidden) {
            v.setViewVisibility(id[2], View.GONE)
        } else {
            v.setViewVisibility(id[2], View.VISIBLE)
            fitter.line(id[2], "из " + money(p.plan), width, subSize)
        }
        progress(v, id[3], share)
    }

    private fun done(v: RemoteViews, c: Colors, block: Int, p: WidgetPayout, next: WidgetPayout?, fitter: TextFitter, width: Float, mainSize: Float = 13f, subSize: Float = 11f) {
        val id = ids(block)
        v.setTextViewText(id[0], payTitle(p))
        val sb = SpannableStringBuilder("Всё отложено ✓")
        sb.setSpan(ForegroundColorSpan(c.up), 0, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        fitter.line(id[1], sb, width, mainSize, bold = true)
        if (next != null) {
            v.setViewVisibility(id[2], View.VISIBLE)
            fitter.line(id[2], "дальше " + lowerFirst(next.name) + " " + dateText(next.day), width, subSize)
        } else {
            v.setViewVisibility(id[2], View.GONE)
        }
        v.setViewVisibility(id[3], View.GONE)
    }

    private fun emptyBlock(v: RemoteViews, c: Colors, block: Int, fitter: TextFitter, width: Float, mainSize: Float = 13f, subSize: Float = 11f) {
        val id = ids(block)
        v.setTextViewText(id[0], "Бюджет")
        fitter.line(id[1], dim("не заполнен", c), width, min(12f, mainSize), bold = true)
        hideAll(v, id[2], id[3])
    }

    // --- Списки: выплаты по бумагам и лидеры дня ---

    private val rows = intArrayOf(R.id.r1, R.id.r2, R.id.r3)
    private val rowName = intArrayOf(R.id.r1_name, R.id.r2_name, R.id.r3_name)
    private val rowVal = intArrayOf(R.id.r1_val, R.id.r2_val, R.id.r3_val)
    private val rowSub = intArrayOf(R.id.r1_sub, R.id.r2_sub, R.id.r3_sub)

    private fun list(v: RemoteViews, s: WidgetState, c: Colors, kind: String, wide: Boolean, fitter: TextFitter, width: Float) {
        v.setViewVisibility(R.id.list_box, View.VISIBLE)
        for (r in rows) v.setViewVisibility(r, View.GONE)
        if (kind == "payouts") {
            v.setTextViewText(R.id.l_title, "Выплаты по бумагам")
            val items = s.dividends.take(if (wide) 1 else 2)
            if (items.isEmpty()) return emptyRow(v, c, "пока не объявлены")
            items.forEachIndexed { i, d ->
                v.setViewVisibility(rows[i], View.VISIBLE)
                v.setTextViewText(rowName[i], d.name)
                fitter.line(rowVal[i], if (s.hidden) "•••" else money(d.rub), width * 0.68f, 11f, bold = true)
                v.setViewVisibility(rowSub[i], View.VISIBLE)
                v.setTextViewText(rowSub[i], d.kind + " " + dateText(d.day))
            }
        } else {
            v.setTextViewText(R.id.l_title, "Сегодня в портфеле")
            val items = s.leaders.take(if (wide) 2 else 3)
            if (items.isEmpty()) return emptyRow(v, c, "нет цен с биржи")
            items.forEachIndexed { i, (name, pct) ->
                v.setViewVisibility(rows[i], View.VISIBLE)
                v.setTextViewText(rowName[i], name)
                fitter.line(rowVal[i], (if (pct >= 0) "▲ " else "▼ ") + percent(abs(pct)), width * 0.60f, 11f, bold = true)
                v.setTextColor(rowVal[i], if (pct >= 0) c.up else c.down)
                v.setViewVisibility(rowSub[i], View.GONE)
            }
        }
    }

    private fun emptyRow(v: RemoteViews, c: Colors, text: String) {
        v.setViewVisibility(rows[0], View.VISIBLE)
        v.setTextViewText(rowName[0], text)
        v.setTextColor(rowName[0], c.dim)
        v.setTextViewText(rowVal[0], "")
        v.setViewVisibility(rowSub[0], View.GONE)
    }

    // --- Форматирование ---

    private fun dim(text: String, c: Colors): SpannableStringBuilder {
        val sb = SpannableStringBuilder(text)
        sb.setSpan(ForegroundColorSpan(c.dim), 0, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        sb.setSpan(StyleSpan(Typeface.NORMAL), 0, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        return sb
    }

    private fun payTitle(p: WidgetPayout) = p.name + " " + dateText(p.day)

    private fun lowerFirst(s: String) =
        if (s.isEmpty()) s else s.substring(0, 1).lowercase(ru) + s.substring(1)

    private val moneyFormat: DecimalFormat by lazy {
        val symbols = DecimalFormatSymbols(ru)
        symbols.groupingSeparator = ' '
        DecimalFormat("#,##0", symbols)
    }

    private fun money(v: Double) = moneyFormat.format(Math.round(v)) + " ₽"

    private fun signedMoney(v: Double) = (if (v >= 0) "+" else "−") + money(abs(v))

    private fun percent(v: Double) = String.format(ru, "%.2f%%", v)

    private fun signed(v: Double) = (if (v >= 0) "+" else "−") + String.format(ru, "%.2f", abs(v))

    private fun dateText(day: Int) = "${day % 100} ${months[(day / 100 % 100) - 1]}"

    private fun timeText(millis: Long): String {
        val c = Calendar.getInstance()
        c.timeInMillis = millis
        return if (WidgetData.dayOf(millis) == WidgetData.dayOf(System.currentTimeMillis())) {
            String.format(ru, "%02d:%02d", c.get(Calendar.HOUR_OF_DAY), c.get(Calendar.MINUTE))
        } else {
            dateText(WidgetData.dayOf(millis))
        }
    }
}
