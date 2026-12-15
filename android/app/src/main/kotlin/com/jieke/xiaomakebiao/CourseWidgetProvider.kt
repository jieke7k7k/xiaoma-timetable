package com.jieke.xiaomakebiao

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetProvider
import org.json.JSONObject
import java.time.LocalDate
import java.time.LocalTime
import kotlin.math.ceil

/**
 * 今日课程桌面小部件 Provider（Android only）
 *
 * 继承 home_widget 的 [HomeWidgetProvider]：Dart 端 [HomeWidget.saveWidgetData]
 * 写入的 SharedPreferences 作为第 4 个参数 data 注入，本类只做「哑渲染」。
 *
 * 1.2.2 列表式改版：数据契约改为整包 JSON（键 widget_payload，结构由
 * Flutter 端 utils/widget_data.dart 定义）：顶栏（学期名 + 日期/第X周/周X）、
 * 最多 4 行课程（色条色值 + 课名 + 教室教师 + 起止时间）、尾注、空文案。
 * 内容决策（今天剩余课 / 今天没课换明天 / 颜色映射）全部在 Flutter 端完成。
 *
 * 1.3.4：另有一份逐日表 widget_payload_days（键 yyyy-MM-dd → 该日 payload JSON），
 * 由 [resolvePayload] 按本地今天日期优先取用，取不到才回退 widget_payload。
 *
 * v3（备注）：payload 可选字段 notes（字符串数组，最多 3 条当日备注）。
 * 有就渲染在列表下方的 widget_footer 里（复用现有 footer，最多 2 行），
 * 没有这个字段的老 payload 走 [parsePayload] 的默认空列表，渲染行为完全不变。
 *
 * 1.3.7（尺寸自适应）：渲染前读 [AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT]，
 * 按 [WidgetMetrics] 里与 course_widget.xml 逐条对齐的尺寸常量算出「能完整放下几行」，
 * 只渲染整行，放不下的行 GONE 并把节数并进 footer（「还有 X 节课」）；
 * [onAppWidgetOptionsChanged] 在拉大/缩小后走同一条渲染链。
 * 取不到 options（老系统/异常）时回退「全显」，全程 runCatching，绝不因算尺寸变黑框。
 *
 * 2.24.0（WB_SPEC_281 样式预设）：背景按 widget_style_preset 四档切换
 * （原版默认 / 玻璃淡 / 玻璃中 / 玻璃浓），设置页点选即时生效。
 *
 * 任一环节解析失败都回退默认文案，绝不崩溃；单实例渲染异常不拖垮其他实例。
 */
class CourseWidgetProvider : HomeWidgetProvider() {

    override fun onUpdate(
        context: Context,
        manager: AppWidgetManager,
        ids: IntArray,
        data: SharedPreferences,
    ) {
        val payload = resolvePayload(data)
        val fontScale = context.resources.configuration.fontScale.coerceAtLeast(1.0f)
        var firstError: String? = null
        ids.forEach { id ->
            runCatching {
                val views = RemoteViews(context.packageName, R.layout.course_widget)
                render(views, payload, maxHeightDp(manager, id), fontScale)
                // WB_SPEC_287：背景四档预置层只控显隐（background 写死
                // XML）。禁用 setInt setBackgroundResource：与 285 磨砂层
                // 同病，HyperOS 启动器 reapply 跨包加载 drawable 极慢。
                val stylePreset = data.getString(KEY_STYLE_PRESET, null)
                // WB_SPEC_292：有效深浅单一解析，背景/磨砂/文字全消费它。
                val dark = effectiveDark(
                    data.getString(KEY_THEME_MODE, null),
                    (context.resources.configuration.uiMode and
                        android.content.res.Configuration.UI_MODE_NIGHT_MASK) ==
                        android.content.res.Configuration.UI_MODE_NIGHT_YES,
                )
                val bgView = presetBgViewId(stylePreset, dark)
                for (viewId in BG_VIEW_IDS) {
                    views.setViewVisibility(
                        viewId,
                        if (viewId == bgView) View.VISIBLE else View.GONE,
                    )
                }
                // WB_SPEC_282：每档写不同的 contentDescription，让 RemoteViews
                // 必然随档位变化，防 HyperOS 缓存吞掉纯背景变化。
                views.setContentDescription(R.id.widget_root, presetContentDescription(stylePreset) + if (dark) "，深色" else "，浅色")
                // WB_SPEC_284/285：磨砂柔光覆盖层三档 src 写死在布局里，
                // 这里只控显隐。禁用 setImageViewResource：HyperOS 启动器
                // reapply 时跨包加载 nine-patch 失败会静默吞掉整个更新，
                // 表现为切换档位桌面不变（285 真机实测）。
                val frostView = frostViewId(stylePreset, data.getString(KEY_FROST_LEVEL, null), dark)
                for (viewId in FROST_VIEW_IDS) {
                    views.setViewVisibility(
                        viewId,
                        if (viewId == frostView) View.VISIBLE else View.GONE,
                    )
                }
                // WB_SPEC_292：文字色按有效深浅逐个下发，绕开 night 资源。
                for (viewId in TITLE_TEXT_IDS) views.setTextColor(viewId, if (dark) DARK_TITLE else LIGHT_TITLE)
                for (viewId in LINE_TEXT_IDS) views.setTextColor(viewId, if (dark) DARK_LINE else LIGHT_LINE)
                for (viewId in SUB_TEXT_IDS) views.setTextColor(viewId, if (dark) DARK_SUB else LIGHT_SUB)
                views.setOnClickPendingIntent(R.id.widget_root, openAppIntent(context, id))
                manager.updateAppWidget(id, views)
            }.onFailure {
                if (firstError == null) firstError = it.toString()
            }
        }
        // 自检记录（1.2.7）：写回同一份偏好，设置页「部件状态」可读——
        // 宿主侧渲染失败时不再盲猜，能看到更新时间/实例数/首个异常
        runCatching {
            data.edit().apply {
                putLong(KEY_DBG_TS, System.currentTimeMillis())
                putInt(KEY_DBG_IDS, ids.size)
                if (firstError != null) {
                    putString(KEY_DBG_ERROR, firstError)
                } else {
                    remove(KEY_DBG_ERROR)
                }
                apply()
            }
        }
    }

    /**
     * 尺寸变化（手动拖拽 / 系统换网格）重新排版（1.3.7）
     *
     * 这里拿不到 HomeWidgetProvider 注入的 SharedPreferences，故不直接渲染：
     * 发一条显式的 APPWIDGET_UPDATE 广播回自己，走与系统刷新完全相同的
     * onReceive → onUpdate 链路取数据（避免硬编码 home_widget 的偏好文件名）。
     * 广播在 options 落库之后才发出，onUpdate 里读到的就是新尺寸。
     * 广播失败只吞掉：下次系统刷新/App 推送会再渲染一次，不阻断。
     */
    override fun onAppWidgetOptionsChanged(
        context: Context,
        manager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) {
        runCatching {
            context.sendBroadcast(
                Intent(context, CourseWidgetProvider::class.java).apply {
                    action = AppWidgetManager.ACTION_APPWIDGET_UPDATE
                    putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, intArrayOf(appWidgetId))
                }
            )
        }
    }

    /**
     * 当前实例的最大可用高度（dp）；取不到返回 null → 渲染层回退「全显」。
     * 老系统/宿主没写这个 option、id 已失效都会抛或给 0，一律由 runCatching 吞掉。
     */
    private fun maxHeightDp(manager: AppWidgetManager, appWidgetId: Int): Int? =
        runCatching {
            val h = manager.getAppWidgetOptions(appWidgetId)
                .getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 0)
            if (h > 0) h else null
        }.getOrNull()

    private fun barBitmap(color: Int): Bitmap = synchronized(barBitmapCache) {
        barBitmapCache.getOrPut(color) {
            Bitmap.createBitmap(6, 54, Bitmap.Config.ARGB_8888).apply {
                eraseColor(color)
            }
        }
    }

    private data class Row(
        val name: String,
        val sub: String,
        val start: String,
        val end: String,
        val color: Int,
    )

    private data class Payload(
        val headerLeft: String,
        val headerRight: String,
        val rows: List<Row>,
        val footer: String,
        val emptyText: String,
        val notes: List<String> = emptyList(),
    )

    /** 一屏排版结果：可见课程行数 + footer 是否还有位置显示 */
    private data class RowPlan(val visibleRows: Int, val showFooter: Boolean)

    /**
     * 与 course_widget.xml 逐条对齐的尺寸度量（dp），文本相关高度按系统 fontScale 缩放（F52①）。
     *
     * 改布局（根 padding / 顶栏字号 / 色条高度 / 行间距 / footer 字号）时必须同步这里，
     * 否则又会回到「最后一行被底边切一半」。数值取整并略偏保守（宁可少放一行也不切边）。
     */
    private object WidgetMetrics {
        /** 根布局 padding=14dp，上下各一份 */
        const val verticalPadding = 28
        /** 行间距：每个课程行 layout_marginTop=12dp（第一行也有） */
        const val rowMargin = 12
        /** footer 的 marginTop=8dp */
        const val footerGap = 8
        /** 顶栏：15sp 单行（CJK 行距 + 字体上下留白）≈ 22dp × fontScale */
        fun header(fontScale: Float): Int = ceil(22.0 * fontScale).toInt()
        /** 单行课程：色条固定 36dp，「15sp 课名 + 12sp 副文」两行约 38dp × fontScale，取大者 */
        fun rowHeight(fontScale: Float): Int = maxOf(36, ceil(38.0 * fontScale).toInt())
        /** 一行课程实际占高（行高 + 行间距） */
        fun rowBlock(fontScale: Float): Int = rowHeight(fontScale) + rowMargin
        /** footer / 备注一行 11sp ≈ 16dp × fontScale */
        fun footerLine(fontScale: Float): Int = ceil(16.0 * fontScale).toInt()
    }

    /**
     * 取「今天」该渲染的 payload（1.3.4 跨天自动切换；B23 按当前时间过滤已结束行）
     *
     * 优先读逐日表 widget_payload_days：按设备本地今天日期（yyyy-MM-dd）取对应那份，
     * 用户长假不开 App 时也能跟着日期走；若该份内容属于今天（而非 Dart 侧已顺延至明天），
     * 按当前 [LocalTime.now] 过滤掉 `end <= now` 的已结束行，全部结束时顺延读取次日条目，
     * 最后统一截断至 [MAX_ROWS] 并重算 footer。
     * 取不到（无此键 / 日期不在范围内 / 解析失败）一律回退 widget_payload（旧逻辑，行为不变）。
     * 全程 runCatching：任何异常都不能让小部件变回黑框错误态。
     */
    private fun resolvePayload(data: SharedPreferences): Payload? {
        val daysJson = data.getString(KEY_PAYLOAD_DAYS, null)
        if (!daysJson.isNullOrBlank()) {
            val fromDays = runCatching {
                val o = JSONObject(daysJson)
                val today = LocalDate.now()
                val dayObj = o.optJSONObject(today.toString())
                if (dayObj != null) {
                    val todayPayload = parsePayload(dayObj, limitRows = false)
                    resolveDayPayloadForNow(o, todayPayload, today, LocalTime.now())
                } else {
                    null
                }
            }.getOrNull()
            if (fromDays != null) return fromDays
        }
        return runCatching { parsePayload(data.getString(KEY_PAYLOAD, null)) }.getOrNull()
    }

    /**
     * B23：对从逐日表取出的今日 payload 执行「过滤已结束行 + 全部结束顺延明日 + 截前 4 行」。
     * 仅当 headerRight 确属 [today] 时才按 [nowTime] 过滤，避免把 Dart 侧已顺延到明天的课误当成今天课过滤掉。
     */
    private fun resolveDayPayloadForNow(
        daysRoot: JSONObject,
        todayPayload: Payload,
        today: LocalDate,
        nowTime: LocalTime,
    ): Payload {
        if (!isPayloadForDate(todayPayload, today)) {
            return capRows(todayPayload)
        }
        if (todayPayload.rows.isEmpty()) {
            return todayPayload
        }
        val remaining = todayPayload.rows.filter { row ->
            val endTime = parseLocalTime(row.end)
            // 时间文本无法解析时保守保留，避免脏格式误删整行
            endTime == null || endTime.isAfter(nowTime)
        }
        if (remaining.isNotEmpty()) {
            return capRows(todayPayload.copy(rows = remaining))
        }
        // 今天全部课程已结束：顺延读取明天条目（与 Dart buildWidgetPayload 顺延口径一致）
        val tomorrowObj = daysRoot.optJSONObject(today.plusDays(1).toString())
        if (tomorrowObj != null) {
            return capRows(parsePayload(tomorrowObj, limitRows = false))
        }
        return todayPayload.copy(rows = emptyList(), footer = "")
    }

    /** 判定 payload 顶栏日期是否属于指定日期（headerRight 固定以 "M.d " 开头） */
    private fun isPayloadForDate(payload: Payload, date: LocalDate): Boolean =
        payload.headerRight.startsWith("${date.monthValue}.${date.dayOfMonth} ")

    /** 解析 "HH:mm"（兼容 "H:mm"）；格式非法或越界返回 null */
    private fun parseLocalTime(hhmm: String): LocalTime? {
        val parts = hhmm.trim().split(":")
        if (parts.size != 2) return null
        val h = parts[0].toIntOrNull() ?: return null
        val m = parts[1].toIntOrNull() ?: return null
        if (h !in 0..23 || m !in 0..59) return null
        return LocalTime.of(h, m)
    }

    /** 超过 [MAX_ROWS] 行时截断为前 4 行，并把溢出节数并入 footer（兼容旧版已带 footer 的 payload） */
    private fun capRows(payload: Payload): Payload {
        if (payload.rows.size <= MAX_ROWS) return payload
        val extra = payload.rows.size - MAX_ROWS
        return payload.copy(
            rows = payload.rows.take(MAX_ROWS),
            footer = mergeFooter(payload.footer, extra),
        )
    }

    /** 解析整包 JSON 字符串；缺失/损坏时返回 null（render 用默认文案兜底） */
    private fun parsePayload(json: String?): Payload? {
        if (json.isNullOrBlank()) return null
        return try {
            parsePayload(JSONObject(json))
        } catch (_: Exception) {
            null
        }
    }

    /**
     * 直接解析已构造的 JSONObject（避免逐日表场景二次序列化/解析）。
     * [limitRows] 为 false 时读取全部课程行，供 [resolveDayPayloadForNow] 过滤已结束行后再截断（B23）。
     */
    private fun parsePayload(o: JSONObject, limitRows: Boolean = true): Payload {
        val arr = o.optJSONArray("rows")
        val rows = mutableListOf<Row>()
        if (arr != null) {
            val count = if (limitRows) minOf(arr.length(), MAX_ROWS) else arr.length()
            for (i in 0 until count) {
                val r = arr.optJSONObject(i) ?: continue
                rows.add(
                    Row(
                        name = r.optString("name"),
                        sub = r.optString("sub"),
                        start = r.optString("start"),
                        end = r.optString("end"),
                        // JSON 数字按 double/long 读，统一转 Int（ARGB 位模式不变）
                        color = r.optLong("color", 0).toInt(),
                    )
                )
            }
        }
        return Payload(
            headerLeft = o.optString("headerLeft", DEFAULT_TITLE),
            headerRight = o.optString("headerRight"),
            rows = rows,
            footer = o.optString("footer"),
            emptyText = o.optString("emptyText", DEFAULT_EMPTY),
            // 备注是 v3 才加的可选字段：老 payload 没有 notes 键时为空列表，
            // 下面的 notesText 直接跳过，渲染与升级前完全一致
            notes = parseNotes(o),
        )
    }

    /**
     * 解析备注数组；字段缺失/不是数组/元素非字符串时返回空列表。
     * JSON 里取出的元素一律用 optString(i) 读，拿不到就跳过该条，不抛异常。
     */
    private fun parseNotes(o: JSONObject): List<String> {
        val arr = o.optJSONArray("notes") ?: return emptyList()
        val out = mutableListOf<String>()
        for (i in 0 until minOf(arr.length(), MAX_NOTES)) {
            val s = arr.optString(i, "").trim()
            if (s.isNotEmpty()) out.add(s)
        }
        return out
    }

    /** 备注要显示的前缀：第一条挂「备注：」，后续行对齐留两个空格 */
    private fun notesText(notes: List<String>): String =
        notes.take(MAX_NOTE_LINES).mapIndexed { i, s ->
            if (i == 0) "备注：$s" else "  $s"
        }.joinToString("\n")

    /**
     * 渲染一份 payload
     *
     * @param maxHeightDp 宿主给的最大可用高度（dp）。null/<=0（老系统取不到 options）
     *   时按老行为全显，不做任何裁剪。
     * @param fontScale 系统字体缩放（下限 1.0），文本相关高度按此缩放（F52①）。
     */
    private fun render(
        views: RemoteViews,
        payload: Payload?,
        maxHeightDp: Int?,
        fontScale: Float,
    ) {
        views.setTextViewText(R.id.widget_header_left, payload?.headerLeft ?: DEFAULT_TITLE)
        views.setTextViewText(R.id.widget_header_right, payload?.headerRight ?: "")
        val rows = payload?.rows ?: emptyList()
        val footerText = payload?.footer ?: ""
        val notes = notesText(payload?.notes ?: emptyList())
        val noteLines = if (notes.isEmpty()) 0 else notes.count { it == '\n' } + 1
        val footerLines = (if (footerText.isEmpty()) 0 else 1) + noteLines
        // 尺寸自适应（1.3.7 / F52①）：只渲染能完整放下的整行，footer/备注先占位
        // （备注优先保留，空间不够先砍课程行；极端矮小时才让位，见 planRows）
        val plan = planRows(rows.size, footerLines, maxHeightDp, fontScale)
        val visible = minOf(plan.visibleRows, rows.size)
        val overflow = maxOf(0, rows.size - visible)
        if (rows.isEmpty()) {
            views.setTextViewText(R.id.widget_empty, payload?.emptyText ?: DEFAULT_EMPTY)
            views.setViewVisibility(R.id.widget_empty, View.VISIBLE)
        } else {
            views.setViewVisibility(R.id.widget_empty, View.GONE)
        }
        for (i in 0 until MAX_ROWS) {
            val rowId = ROW_IDS[i]
            if (i >= visible) {
                views.setViewVisibility(rowId, View.GONE)
                continue
            }
            val row = rows[i]
            views.setTextViewText(NAME_IDS[i], row.name)
            views.setTextViewText(SUB_IDS[i], row.sub)
            views.setTextViewText(START_IDS[i], row.start)
            views.setTextViewText(END_IDS[i], row.end)
            // 1.2.7：色条改位图填充——setInt 反射调用在个别厂商宿主上会让
            // 整个 RemoteViews 应用失败（桌面报「载入窗口小部件时出现问题」），
            // 位图是一级动作，兼容性最稳
            views.setImageViewBitmap(BAR_IDS[i], barBitmap(row.color))
            views.setViewVisibility(rowId, View.VISIBLE)
        }
        // F53：底部拆为独立尾注（右对齐单行）与当日备注（左对齐最多 2 行），
        // 避免备注被右对齐破坏缩进，且避免长备注视觉折行打破高度预算。
        val footerWithOverflow = mergeFooter(footerText, overflow)
        val hasFooter = footerWithOverflow.isNotEmpty()
        val hasNotes = notes.isNotEmpty()
        if (plan.showFooter && (hasFooter || hasNotes)) {
            views.setViewVisibility(R.id.widget_footer_container, View.VISIBLE)
            if (hasFooter) {
                views.setTextViewText(R.id.widget_footer, footerWithOverflow)
                views.setViewVisibility(R.id.widget_footer, View.VISIBLE)
            } else {
                views.setViewVisibility(R.id.widget_footer, View.GONE)
            }
            if (hasNotes) {
                views.setTextViewText(R.id.widget_notes, notes)
                views.setViewVisibility(R.id.widget_notes, View.VISIBLE)
            } else {
                views.setViewVisibility(R.id.widget_notes, View.GONE)
            }
        } else {
            views.setViewVisibility(R.id.widget_footer_container, View.GONE)
        }
    }

    /**
     * 把「被裁掉的行数」并进 footer
     *
     * Dart 端 footer 的既有文案恰好也是「还有 N 节课」（payload 只带 4 行，超出的
     * 已在 Dart 算过）。若直接再追加一句就成了「还有 2 节课 还有 1 节课」，
     * 所以能认出自家格式时把两个数量相加（2+1=还有 3 节课），
     * 其它任意 footer 文案按需求原样在其后追加。
     */
    private fun mergeFooter(footer: String, overflow: Int): String {
        if (overflow <= 0) return footer
        val prefix = "还有 "
        val suffix = " 节课"
        val existing = if (footer.startsWith(prefix) && footer.endsWith(suffix)) {
            footer.substring(prefix.length, footer.length - suffix.length).toIntOrNull()
        } else {
            null
        }
        return when {
            existing != null -> "还有 ${existing + overflow} 节课"
            footer.isEmpty() -> "还有 $overflow 节课"
            else -> "$footer 还有 $overflow 节课"
        }
    }

    /**
     * 根据高度预算算出「放得下几行 + footer 是否还显示」
     *
     * 高度从 [WidgetMetrics]（与布局逐条对齐）扣：上下 padding → 顶栏 →
     * footer（尾注/备注行，裁行时至少预留 1 行放「还有 N 节课」）→ 剩下的除以行块高。
     * 一行都放不下时（约 110dp 的极限缩档）优先保 1 行课程、砍掉 footer，
     * 避免出现「只剩标题和还有 N 节课」的空壳。
     */
    private fun planRows(
        rowCount: Int,
        footerLines: Int,
        maxHeightDp: Int?,
        fontScale: Float,
    ): RowPlan {
        if (maxHeightDp == null || maxHeightDp <= 0) return RowPlan(rowCount, true)
        if (rowCount <= 0) return RowPlan(0, true)
        val rowBlock = WidgetMetrics.rowBlock(fontScale)
        val content = maxHeightDp - WidgetMetrics.verticalPadding - WidgetMetrics.header(fontScale)
        // 全部行 + 不需要 footer 时直接全显，别白扣一行
        if (footerLines <= 0 && content >= rowCount * rowBlock) {
            return RowPlan(rowCount, true)
        }
        val footerBlock = WidgetMetrics.footerGap + maxOf(footerLines, 1) * WidgetMetrics.footerLine(fontScale)
        val fit = (content - footerBlock) / rowBlock
        if (fit >= 1) return RowPlan(minOf(fit, rowCount), true)
        val oneRow = if (content >= rowBlock) 1 else 0
        return RowPlan(minOf(oneRow, rowCount), showFooter = oneRow == 0)
    }

    /** 点击小部件任意处唤起 App 主界面（回首页） */
    private fun openAppIntent(context: Context, widgetId: Int): PendingIntent =
        PendingIntent.getActivity(
            context,
            widgetId,
            Intent(context, MainActivity::class.java).apply {
                action = ACTION_OPEN_APP
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

    companion object {
        private const val KEY_PAYLOAD = "widget_payload"
        private const val KEY_PAYLOAD_DAYS = "widget_payload_days"
        private const val DEFAULT_TITLE = "小马课表"
        private const val DEFAULT_EMPTY = "暂无课程"
        private const val MAX_ROWS = 4
        /** payload 里最多带几条备注（与 Dart 端 kWidgetMaxNotes 对齐） */
        private const val MAX_NOTES = 3
        /** 备注在部件里最多渲染几行（4×2 空间有限，再多行会挤掉课程） */
        private const val MAX_NOTE_LINES = 2
        private const val ACTION_OPEN_APP =
            "com.jieke.xiaomakebiao.action.OPEN_WIDGET"
        private const val KEY_DBG_TS = "dbg_widget_ts"
        private const val KEY_DBG_IDS = "dbg_widget_ids"
        private const val KEY_DBG_ERROR = "dbg_widget_error"
        /** 样式预设键（WB_SPEC_281）：Dart 端 WidgetService.setStylePreset 写入 */
        private const val KEY_STYLE_PRESET = "widget_style_preset"

        /** 磨砂强度键（WB_SPEC_284）：Dart 端 WidgetService.setFrostLevel 写入 */
        private const val KEY_FROST_LEVEL = "widget_frost_level"

        /** 深浅模式键（WB_SPEC_292）：Dart 端 WidgetService.setThemeMode 写入 */
        private const val KEY_THEME_MODE = "widget_theme_mode"

        private val BG_VIEW_IDS = intArrayOf(
            R.id.widget_bg_original_light, R.id.widget_bg_glass_light_light,
            R.id.widget_bg_glass_mid_light, R.id.widget_bg_glass_strong_light,
            R.id.widget_bg_original_dark, R.id.widget_bg_glass_light_dark,
            R.id.widget_bg_glass_mid_dark, R.id.widget_bg_glass_strong_dark,
        )
        private val FROST_VIEW_IDS = intArrayOf(
            R.id.widget_frost_light_light, R.id.widget_frost_mid_light,
            R.id.widget_frost_strong_light, R.id.widget_frost_light_dark,
            R.id.widget_frost_mid_dark, R.id.widget_frost_strong_dark,
        )
        private val TITLE_TEXT_IDS = intArrayOf(
            R.id.widget_header_left, R.id.widget_name_1, R.id.widget_name_2,
            R.id.widget_name_3, R.id.widget_name_4,
        )
        private val LINE_TEXT_IDS = intArrayOf(
            R.id.widget_header_right, R.id.widget_start_1, R.id.widget_end_1,
            R.id.widget_start_2, R.id.widget_end_2, R.id.widget_start_3,
            R.id.widget_end_3, R.id.widget_start_4, R.id.widget_end_4,
        )
        private val SUB_TEXT_IDS = intArrayOf(
            R.id.widget_empty, R.id.widget_sub_1, R.id.widget_sub_2,
            R.id.widget_sub_3, R.id.widget_sub_4, R.id.widget_footer,
            R.id.widget_notes,
        )

        // 文字色与 Dart WidgetTextColors / values colors 对齐，改一处同步。
        private const val LIGHT_TITLE = 0xFF1A1A1A.toInt()
        private const val LIGHT_LINE = 0xFF333333.toInt()
        private const val LIGHT_SUB = 0xFF555555.toInt()
        private const val DARK_TITLE = 0xFFEAE6E0.toInt()
        private const val DARK_LINE = 0xFFB8B4AE.toInt()
        private const val DARK_SUB = 0xFFA8A29E.toInt()

        /** 有效深浅单一解析（WB_SPEC_292）：固定档压过系统，跟随读系统。 */
        internal fun effectiveDark(mode: String?, systemNight: Boolean): Boolean =
            when (mode) {
                "light" -> false
                "dark" -> true
                else -> systemNight
            }

        /**
         * 样式预设 → 背景 drawable（WB_SPEC_281）：原版为默认，
         * 无键 / 未知值一律回原版，绝不因脏数据变黑框。
         * 存储值与 Dart 端 WidgetStylePreset.storageValue 对齐。
         */
        internal fun presetBgViewId(preset: String?, dark: Boolean): Int = when (preset) {
            "glass_light" -> if (dark) R.id.widget_bg_glass_light_dark else R.id.widget_bg_glass_light_light
            "glass_mid" -> if (dark) R.id.widget_bg_glass_mid_dark else R.id.widget_bg_glass_mid_light
            "glass_strong" -> if (dark) R.id.widget_bg_glass_strong_dark else R.id.widget_bg_glass_strong_light
            else -> if (dark) R.id.widget_bg_original_dark else R.id.widget_bg_original_light
        }

        /**
         * 样式预设 → 无障碍描述（WB_SPEC_282）：每档不同，让 RemoteViews
         * 必然随档位变化（防 HyperOS 缓存吞掉纯背景变化）；用自然语言档位名，
         * TalkBack 朗读不暴露内部存储值，无键 / 未知值回「原版」。
         */
        internal fun presetContentDescription(preset: String?): String = when (preset) {
            "glass_light" -> "小部件样式：玻璃淡"
            "glass_mid" -> "小部件样式：玻璃中"
            "glass_strong" -> "小部件样式：玻璃浓"
            else -> "小部件样式：原版"
        }

        /**
         * 磨砂强度 → 覆盖层 drawable（WB_SPEC_284）：仅玻璃三档生效，
         * 原版 / 关闭 / 未知值回 null（隐藏覆盖层）；无键默认中档。
         * 存储值与 Dart 端 WidgetFrostLevel.storageValue 对齐。
         */
        internal fun frostViewId(preset: String?, frost: String?, dark: Boolean): Int? {
            if (preset != "glass_light" && preset != "glass_mid" && preset != "glass_strong") {
                return null
            }
            return when (frost) {
                "off" -> null
                "light" -> if (dark) R.id.widget_frost_light_dark else R.id.widget_frost_light_light
                "strong" -> if (dark) R.id.widget_frost_strong_dark else R.id.widget_frost_strong_light
                else -> if (dark) R.id.widget_frost_mid_dark else R.id.widget_frost_mid_light
            }
        }

        /** 色条位图缓存上限（C19）：16 色方案为主，32 条足以覆盖切方案且防内存膨胀 */
        private const val MAX_BAR_BITMAP_CACHE = 32

        /** 色条位图缓存：按颜色生成一张小纯色图（替代反射 setBackgroundColor），跨实例复用 */
        private val barBitmapCache = object : LinkedHashMap<Int, Bitmap>(16, 0.75f, true) {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Int, Bitmap>?): Boolean =
                size > MAX_BAR_BITMAP_CACHE
        }

        private val ROW_IDS = intArrayOf(
            R.id.widget_row_1, R.id.widget_row_2, R.id.widget_row_3, R.id.widget_row_4,
        )
        private val BAR_IDS = intArrayOf(
            R.id.widget_bar_1, R.id.widget_bar_2, R.id.widget_bar_3, R.id.widget_bar_4,
        )
        private val NAME_IDS = intArrayOf(
            R.id.widget_name_1, R.id.widget_name_2, R.id.widget_name_3, R.id.widget_name_4,
        )
        private val SUB_IDS = intArrayOf(
            R.id.widget_sub_1, R.id.widget_sub_2, R.id.widget_sub_3, R.id.widget_sub_4,
        )
        private val START_IDS = intArrayOf(
            R.id.widget_start_1, R.id.widget_start_2, R.id.widget_start_3, R.id.widget_start_4,
        )
        private val END_IDS = intArrayOf(
            R.id.widget_end_1, R.id.widget_end_2, R.id.widget_end_3, R.id.widget_end_4,
        )
    }
}
