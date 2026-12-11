# WB_SPEC_280：桌面小部件改玻璃质感（跟随系统深浅色）

## §0 用户原话

- 2026-12-11 他发手机桌面截图问：「能不能把小部件做成上面日历那种玻璃质感」。
- 截图里：上方是小米系统日历小部件（半透明磨砂玻璃质感，壁纸透过来且被磨糊）；下方是小马课表小部件（纯白不透明卡片，「大三下 12.12 第14周 周六 暂无课程」）。
- 2026-12-11 他点选确认：「做，跟随系统深浅色」。

## §1 结论先行（已核实，不用再论证）

- 第三方小部件做不出日历那种真模糊：RemoteViews / Glance 没有模糊壁纸的接口，小部件读不到壁纸，系统也不让它模糊背后内容。已用网页搜索核实两处独立来源（一个 Glance 小部件项目的代码注释、WidgetCraft 玻璃小部件指南），结论一致：所谓玻璃质感一律是半透明底色模拟。
- 系统日历能真模糊，是因为它是小米系统应用，走系统原生模糊通道，第三方拿不到。
- 所以本批做「半透明模拟玻璃」：半透明底色 + 细浅色描边 + 实色文字，盖在壁纸上看是磨砂玻璃；壁纸本身不会被磨糊，只是隔一层纱。
- 另交代过他：他现在那张壁纸颜色很花，半透明盖上去是雾蒙蒙一层，不如日历那个干净；壁纸换素一点的效果更好。他已知情，仍决定做。

## §2 现状（已读源码）

- 布局 `android/app/src/main/res/layout/course_widget.xml`：根布局 `widget_root`，`android:background="@drawable/course_widget_background"`，padding 14dp；顶栏（学期名 + 日期·周次）+ 最多 4 行课程（色条 + 课名/教室教师 + 起止时间）+ 尾注「还有 N 节课」/当日备注；无课显示「暂无课程」。
- 背景 drawable：
  - 浅色 `res/drawable/course_widget_background.xml`：纯色 `#F8F8F8`，圆角 16dp。文件头注释写「深色模式适配留到阶段五」——已过时，深色早已存在，改时顺手修正注释。
  - 深色 `res/drawable-night/course_widget_background.xml`：纯色 `#2B2B2B`，圆角 16dp；系统深色主题下自动选用。
- 文字颜色已分深浅：浅色标题 #1A1A1A / 行 #444444 / 次 #8A8A8A；深色标题 #EAE6E0 / 行 #B8B4AE / 次 #8F8B85（`values/colors.xml` 与 `values-night/colors.xml` 的 widget_*）。
- 预览：`course_widget_preview.xml` 共用同一背景 drawable；另有静态预览图 `widget_preview.png`（400×300，drawable-nodpi），HyperOS 小部件选择器与负一屏列表只认这张图，不认 previewLayout。
- 背景只在两个布局 XML 里引用，Dart / Kotlin 代码没有任何地方设置它；改 drawable 即改全部小部件外观，不动 provider。
- 布局头注释：`CourseWidgetProvider.WidgetMetrics` 里有一份尺寸度量（padding 14×2 / 顶栏 22 / 行高 36 / 行距 12 / footer 16+8），改 padding / 字号 / 行高须同步常量——本批不改几何尺寸，只改背景 drawable，不触度量。
- 版本：当前 2.22.1+66；本批升 2.23.0+67（versionCode 2067），玻璃质感属可见新功能，按版本号规矩升中号。

## §3 方案（拟定，请 g 评审拍板）

- 浅色（g 设计评审 2026-12-11 定）：白色填充不透明度 40%（#66FFFFFF）+ 1dp 描边白色 60%（#99FFFFFF），圆角保持 16dp；文字颜色不动（深色字），另加轻微深色阴影（见下）。
- 深色（g 设计评审 2026-12-11 定）：黑色填充不透明度 50%（#80000000）+ 1dp 描边白色 25%（#40FFFFFF），圆角保持 16dp；文字颜色除次要文字外不动（见下）；深色不加阴影。
- 文字阴影（g 定）：浅色全部文字加轻微深色阴影 shadowColor #40000000、radius 1.5、dx 0、dy 1；深色不加。实现方式：阴影色做成颜色资源（浅色 #40000000，深色夜值 #00000000 透明），同一份布局按系统深浅色自动取，布局不拆两份。
- 深色次要文字（g 定）：widget_sub_color 深色值由 #8F8B85 改浅为 #A8A29E；标题 #EAE6E0 与行文字 #B8B4AE 保留。注意：g 在 Q2 括号里把深色行文字写成 #C8C3BC，与源码 values-night/colors.xml 的 #B8B4AE 不符——已核对源码，以 #B8B4AE 为准，不采纳 #C8C3BC。
- 备选规则变更（g 定）：g 要求「提不透明度 + 加阴影」两项同时上，与规格原备选「二选一、不要两个都上」冲突；按 g 的结论改规则为两项同上，已明确写进本节。
- 不改：布局结构、padding、字号、行高、色条、尾注逻辑、刷新周期（30 分钟）、深浅色切换机制（沿用 drawable-night 限定符，系统自动选）。
- 预览图：按新玻璃背景重出 `widget_preview.png`（400×300），否则 HyperOS 选择器里仍显示旧纯白卡片。g 建议 Android Studio Layout Inspector / Layout Validation 截图法；本机 VM 无 Android Studio，改用 PIL 按预览布局内容等价渲染，生成后在 HyperOS 选择器里肉眼核对（g 第 6 条要求，纯色静态图在选择器列表里可能偏亮）。
- 备选（已决）：g 已定两项同上（见上），无剩余备选。若真机验收对比度仍不达标，继续加深填充，不加阴影强度（g 第 5 条）。
- 不做：真模糊（做不到）；Haze 等 Compose 模糊库（只模糊组件内部内容，模糊不到壁纸，且小部件是 RemoteViews 不是 Compose）；壁纸截图再模糊后垫底（拿不到小部件在屏幕上的准确位置，换壁纸 / 移位置就错位）；新增用户可调透明度设置（先给固定值，他真机看过再说）；改圆角（Android 12+ 启动器自带圆角，内圆角 16dp 保持）。

## §4 验收

- 真机验收（他小米 14，HyperOS）：桌面小部件浅色 / 深色各截一张，壁纸透过来、文字清晰可读；切系统深浅色，小部件背景跟着变；小部件选择器里的预览图是新玻璃样式；删旧部件重加一次，确认新背景生效（旧实例可能缓存旧 RemoteViews）。
- 本地：flutter analyze 零问题；全量 flutter 测试全绿（本批不动 Dart，预期零新增失败）；Kotlin 单测跑通（CI 会跑）。
- 回归：4 行课程、尾注「还有 N 节课」、当日备注、无课「暂无课程」四种状态各看一次，玻璃底下不遮字。
- 对比度（g 第 5 条）：在他现在那张花壁纸上，浅色与深色各截一张，按 WCAG AA 检查文字对比度（大字 ≥3:1、正文 ≥4.5:1）；若不达标，继续加深填充，不加阴影强度。
- 残留检查（g 第 7 条）：App 内设置页小部件预览、负一屏列表、删旧部件重加三项逐一核对，确认无旧纯白底残留。
- 实现前全文检索（g 第 7 条）：widget_background、#F8F8F8、#2B2B2B、setInt、setColorStateList，确认无代码级背景覆盖；检索结果记入 §8。

## §5 发版

- 按既定流程：g 设计评审 → 实现 → g 代码审查 → 全量测试 → CI → GitHub / Gitee 双发行版 → 更新通道 → 聊天 + PushPlus 双推汇报并附 APK。
- 发版说明通用文案：桌面小部件改为玻璃质感，浅色 / 深色跟随系统；无其他改动。

## §6 请 g 回答的问题

以下问题已在 2026-12-11 设计评审中全部解答，结论见 §3（已按 g 的定值改）与 §7；本节保留原文备查，不再作为未决问题。

1. §3 的默认不透明度（浅 30% / 深 35%）与描边（浅白 50% / 深白 20%）在花壁纸上是否够读？要不要提到 45% 或加文字阴影？
2. 深色文字颜色（#EAE6E0 等）在 35% 黑底 + 花壁纸下是否够对比？要不要改？
3. 圆角 16dp 在 Android 12+ 启动器圆角下是否合适？要不要跟到 24dp？
4. 预览图 `widget_preview.png` 重出有没有更省事的办法（比如直接截新布局的渲染）？
5. 除了 drawable 两处与预览图，还有没有漏掉的、会让旧纯白底残留的地方（比如小部件设置页里的预览、负一屏列表）？

## §7 g 设计评审记录（2026-12-11）

- 对话：https://gemini.google.com/u/1/app/aaea668646ddfd4c?pageId=none（电脑 Chrome，jieke 账号；三个具名模型 Hydrogen / Neon / Carbon 均带锁需订阅 Pro，用最强可用「自动」）。
- 总体结论：小修后开工。方向正确，§1 半透明模拟玻璃成立；7 条改入规格（§3 数值、阴影、深色次要文字、§4 对比度验收、预览图截图法、实现前全文检索、修正过时注释）。
- 已核对纠正：g 写错的深色行文字 #C8C3BC 不采纳，以源码 #B8B4AE 为准；g 未核对的 WidgetMetrics 一条已由小马亲自核实（CourseWidgetProvider.kt:151 确有 private object WidgetMetrics），规格无误；g 的「两项同上」改了规格备选规则，已在 §3 明确写清。

## §8 实现记录

- 全文检索（g 第 7 条，2026-12-11）：`widget_background` 只在两布局 XML 里引用；`#F8F8F8` 只在浅色 drawable、`#2B2B2B` 只在深色 drawable；provider 里 `setInt` 只有一处注释（1.2.7 色条改位图填充的历史说明），无 `setColorStateList`；无代码级背景覆盖。WidgetSettingsPage 只有文字 +「立即刷新桌面小部件」按钮 + 状态记录，无预览缩略图。负一屏与选择器缓存待真机删旧重加验证（§4）。
- 改动文件：实现与版本号改动共 9 个文件（不含规格书本身；连同规格书共 10 个文件）：两处背景 drawable（浅 `#66FFFFFF` 填充 + `#99FFFFFF` 1dp 描边，深 `#80000000` 填充 + `#40FFFFFF` 1dp 描边，圆角均 16dp）、`values/colors.xml` 与 `values-night/colors.xml`（深色 `widget_sub_color` #8F8B85 → #A8A29E；新增 `widget_text_shadow` 浅 #40000000 / 夜 #00000000）、`values/styles.xml`（新增 `WidgetGlassText` 样式，阴影 #40000000 / radius 1.5 / dx 0 / dy 1；文件为 CRLF，改动保持 CRLF）、两布局（全部 TextView 引用该样式：主布局 21 个、预览布局 14 个）、`widget_preview.png`（PIL 等价渲染，见下）、`pubspec.yaml`（2.23.0+67）。
- 阴影实现：样式 + 颜色资源夜值透明，同一份布局按系统深浅色自动取，布局不拆两份；深色不加阴影。
- 预览图重出：本机 VM 无 Android Studio，g 建议的 Layout Inspector 截图法不可用；改用 PIL 按预览布局内容等价渲染（脚本 `/tmp/render_widget_preview.py`，Noto Sans CJK 字体，内容与旧图一致：默认学期 / 药理学实验 / 计算机辅助药物设计 / 大学体育），背景换玻璃（40% 白底透出渐变壁纸 + 60% 白描边），生成后已目视核对；HyperOS 选择器里再肉眼核对一次（§4）。
- 纠正记录：g 写错的深色行文字 #C8C3BC 不采纳，以源码 #B8B4AE 为准；g 未核对的 WidgetMetrics 已亲自核实（CourseWidgetProvider.kt:151 确有 private object WidgetMetrics），规格无误。
- 过时注释已修正：浅色 drawable 头注释「深色模式适配留到阶段五」改为玻璃背景说明。
