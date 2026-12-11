# WB_SPEC_282 小部件玻璃三档间距拉大（2.24.1）

## 1. 背景
2.24.0 真机验收（2026-12-11 晚）：他点原版桌面变实心，切换链路可用；
但玻璃淡/中/浓在他亮壁纸（白钢琴键+白玫瑰）上看起来一个样。
原因：浅色三档白 40/60/80% 盖在亮壁纸上差异被吃掉，
小部件大半压在亮处，三档全是白。他确认「就这么改，发个小版本」。

## 2. 改动
1. 三档间距拉大（描边、圆角不变）：
   - 浅色：淡 25% #40FFFFFF / 中 55% #8CFFFFFF / 浓 85% #D9FFFFFF
   - 深色：淡 35% #59000000 / 中 65% #A6000000 / 浓 90% #E6000000
   同步改：6 个 drawable XML、lib/utils/widget_style.dart 枚举色值与注释、
   test/wb281_widget_style_test.dart 断言。
2. provider 强制重绘兜底：onUpdate 里 setBackgroundResource 后，
   再 setContentDescription(widget_root, "style:<preset>")，
   让每档 RemoteViews 必然不同，防 HyperOS 缓存吞掉背景变化。
3. 设置页点选锁兜底释放：_selectPreset 的 await 包 try/finally，
   写入 future 异常或挂起时锁也能释放（setStylePreset 内部已吞异常，
   此为防御性改动）。
4. 升版 2.24.1+69（修复升小号）。

## 3. 不改
原版数值、描边、预览 mock 结构、预设存储键、备份格式均不动。
预览自动跟随枚举色值，无需单独改。

## 4. 验证
flutter analyze 零问题；全量测试全绿；g 代码审查 PASS 后发版；
真机验收：浅色淡/中/浓逐档点选，桌面差异一眼可辨。

## 5. g 代码审查（2026-12-11，云端浏览器，jieke 账号自动模型）
对话 https://gemini.google.com/app/8c5260a225d0703d ，结论 BLOCK 两条：
1. contentDescription 写 "style:glass_mid" 会被 TalkBack 朗读出内部标识，
   null 时还会念 style:null。已修：新增 presetContentDescription 纯函数，
   四档自然语言「小部件样式：原版/玻璃淡/玻璃中/玻璃浓」，无键/未知回原版；
   Kotlin 单测补四档+null+空串断言。
2. 多实例是否全刷新：已核源码，onUpdate 对 ids.forEach 逐个
   updateAppWidget，单实例异常 runCatching 隔离，不漏实例。
非阻断：数值间距认可；点击不受影响；锁竞态为理论风险（写入期间选项禁用，
无并发点选）；枚举与 drawable 一致性已有测试断言覆盖。
