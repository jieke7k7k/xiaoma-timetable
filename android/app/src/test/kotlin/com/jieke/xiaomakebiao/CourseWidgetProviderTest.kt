package com.jieke.xiaomakebiao

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * 桌面小部件样式预设映射的纯 JVM 单测（WB_SPEC_281）
 *
 * 只测 [CourseWidgetProvider.presetDrawableRes] 这块纯映射：
 * 四档存储值各自对应 drawable，无键 / 未知值一律回原版。
 * 存储值与 Dart 端 WidgetStylePreset.storageValue 对齐，改一处须同步另一处。
 */
class CourseWidgetProviderTest {

    @Test
    fun `原版与默认回原版背景`() {
        assertEquals(
            R.drawable.course_widget_background,
            CourseWidgetProvider.presetDrawableRes("original"),
        )
        assertEquals(
            R.drawable.course_widget_background,
            CourseWidgetProvider.presetDrawableRes(null),
        )
    }

    @Test
    fun `玻璃三档各对应自己的背景`() {
        assertEquals(
            R.drawable.course_widget_bg_glass_light,
            CourseWidgetProvider.presetDrawableRes("glass_light"),
        )
        assertEquals(
            R.drawable.course_widget_bg_glass_mid,
            CourseWidgetProvider.presetDrawableRes("glass_mid"),
        )
        assertEquals(
            R.drawable.course_widget_bg_glass_strong,
            CourseWidgetProvider.presetDrawableRes("glass_strong"),
        )
    }

    @Test
    fun `未知值回原版不黑框`() {
        assertEquals(
            R.drawable.course_widget_background,
            CourseWidgetProvider.presetDrawableRes("glass"),
        )
        assertEquals(
            R.drawable.course_widget_background,
            CourseWidgetProvider.presetDrawableRes(""),
        )
    }
}
