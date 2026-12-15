package com.jieke.xiaomakebiao

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 桌面小部件样式预设映射的纯 JVM 单测（WB_SPEC_281）
 *
 * 测 [CourseWidgetProvider.presetBgViewId] 与
 * [CourseWidgetProvider.presetContentDescription] 两块纯映射：
 * 四档存储值各自对应 drawable，无键 / 未知值一律回原版。
 * 存储值与 Dart 端 WidgetStylePreset.storageValue 对齐，改一处须同步另一处。
 */
class CourseWidgetProviderTest {

    @Test
    fun `原版与默认回原版背景`() {
        assertEquals(
            R.id.widget_bg_original_light,
            CourseWidgetProvider.presetBgViewId("original", false),
        )
        assertEquals(
            R.id.widget_bg_original_light,
            CourseWidgetProvider.presetBgViewId(null, false),
        )
    }

    @Test
    fun `玻璃三档各对应自己的背景`() {
        assertEquals(
            R.id.widget_bg_glass_light_light,
            CourseWidgetProvider.presetBgViewId("glass_light", false),
        )
        assertEquals(
            R.id.widget_bg_glass_mid_light,
            CourseWidgetProvider.presetBgViewId("glass_mid", false),
        )
        assertEquals(
            R.id.widget_bg_glass_strong_light,
            CourseWidgetProvider.presetBgViewId("glass_strong", false),
        )
    }

    @Test
    fun `无障碍描述四档各不同且为自然语言`() {
        assertEquals(
            "小部件样式：原版",
            CourseWidgetProvider.presetContentDescription("original"),
        )
        assertEquals(
            "小部件样式：玻璃淡",
            CourseWidgetProvider.presetContentDescription("glass_light"),
        )
        assertEquals(
            "小部件样式：玻璃中",
            CourseWidgetProvider.presetContentDescription("glass_mid"),
        )
        assertEquals(
            "小部件样式：玻璃浓",
            CourseWidgetProvider.presetContentDescription("glass_strong"),
        )
        assertEquals(
            "小部件样式：原版",
            CourseWidgetProvider.presetContentDescription(null),
        )
        assertEquals(
            "小部件样式：原版",
            CourseWidgetProvider.presetContentDescription(""),
        )
    }

    @Test
    fun `磨砂覆盖层仅玻璃档且默认中档`() {
        assertNull(CourseWidgetProvider.frostViewId("original", "mid", false))
        assertNull(CourseWidgetProvider.frostViewId(null, "strong", false))
        assertNull(CourseWidgetProvider.frostViewId("glass_mid", "off", false))
        assertEquals(
            R.id.widget_frost_light_light,
            CourseWidgetProvider.frostViewId("glass_light", "light", false),
        )
        assertEquals(
            R.id.widget_frost_mid_light,
            CourseWidgetProvider.frostViewId("glass_mid", null, false),
        )
        assertEquals(
            R.id.widget_frost_strong_light,
            CourseWidgetProvider.frostViewId("glass_strong", "strong", false),
        )
        assertEquals(
            R.id.widget_frost_mid_light,
            CourseWidgetProvider.frostViewId("glass_mid", "junk", false),
        )
    }

    @Test
    fun `未知值回原版不黑框`() {
        assertEquals(
            R.id.widget_bg_original_light,
            CourseWidgetProvider.presetBgViewId("glass", false),
        )
        assertEquals(
            R.id.widget_bg_original_light,
            CourseWidgetProvider.presetBgViewId("", false),
        )
    }

    @Test
    fun `有效深浅三档六组合`() {
        assertFalse(CourseWidgetProvider.effectiveDark("light", true))
        assertFalse(CourseWidgetProvider.effectiveDark("light", false))
        assertTrue(CourseWidgetProvider.effectiveDark("dark", false))
        assertTrue(CourseWidgetProvider.effectiveDark("dark", true))
        assertTrue(CourseWidgetProvider.effectiveDark("system", true))
        assertFalse(CourseWidgetProvider.effectiveDark(null, false))
        assertEquals(
            R.id.widget_bg_glass_mid_dark,
            CourseWidgetProvider.presetBgViewId("glass_mid", true),
        )
        assertEquals(
            R.id.widget_frost_strong_dark,
            CourseWidgetProvider.frostViewId("glass_strong", "strong", true),
        )
    }
}
