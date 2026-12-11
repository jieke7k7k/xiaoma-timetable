# WB_SPEC_281：桌面小部件样式预设（原版 / 玻璃三档）+ 设置页预览

## §0 用户原话

- 2026-12-11 15:00 他装好 2.23.0 后发手机桌面截图（深色模式）：上方系统日历是深色玻璃面板，中间是天气小部件，下方小马课表小部件只剩一圈细描边轮廓，背景几乎全透明，深色插画壁纸完全透过来，浅色文字「大三下 / 12.12 第14周 周六 / 暂无课程」。他的原话：「透明度太高了，最好软件内能调整，然后最好可以预览」。
- 助手先提滑杆连续调节方案，他改口：「做预设吧 然后也可以选择不带玻璃质感的原版 默认原版」。
- 助手整理四档预设 + 设置页预览 + 默认原版 + 选择器静态预览图换回原版 + 原版浅色保留淡文字阴影，他 15:04 点选确认：「就按这个做」。

## §1 结论先行

- 280 的玻璃（浅色白 40% / 深色黑 50%）在他那张深色花壁纸上太透，面板几乎消失。281 把小部件背景做成四档预设，软件内可切换、带预览；默认回到原版实心。
- 四档：原版（默认）/ 玻璃淡 / 玻璃中 / 玻璃浓。深浅跟随系统（drawable-night 限定符）。
- 切换即时生效：设置页点选 → 写 home_widget 偏好 → updateWidget → provider 按预设换背景 drawable，不用删小部件重加。

## §2 现状（已读源码，2026-12-11）

- 背景 drawable：`res/drawable/course_widget_background.xml` 为 #66FFFFFF 填充 + #99FFFFFF 1dp 描边，圆角 16dp；`res/drawable-night/course_widget_background.xml` 为 #80000000 + #40FFFFFF 描边。布局 `course_widget.xml` 根 `widget_root` 引用它，padding 14dp；预览布局 `course_widget_preview.xml` 共用同一 drawable；静态预览图 `widget_preview.png`（400×300，drawable-nodpi）是 280 渲染的玻璃版，HyperOS 选择器与负一屏只认这张图。
- 文字：`WidgetGlassText` 样式（values/styles.xml）给两布局全部 35 个 TextView 加阴影，阴影色 `widget_text_shadow` 浅 #40000000 / 夜 #00000000（透明）；深色次要文字 280 已调浅为 #A8A29E。文字色浅：标题 #1A1A1A / 行 #444444 / 次 #8A8A8A；深：标题 #EAE6E0 / 行 #B8B4AE / 次 #A8A29E。
- 数据通道：home_widget 插件。Dart 端 `WidgetService.refreshWidgets()`（lib/services/widget_service.dart）用 `HomeWidget.saveWidgetData` 写 `widget_payload` / `widget_payload_days`，再 `HomeWidget.updateWidget(name: 'CourseWidgetProvider', qualifiedAndroidName: 'com.jieke.xiaomakebiao.CourseWidgetProvider')`。原生 `CourseWidgetProvider : HomeWidgetProvider`，`onUpdate(context, manager, ids, data: SharedPreferences)` 逐个实例建 RemoteViews → render → setOnClickPendingIntent → updateAppWidget，全程 runCatching；末尾回写 dbg_widget_ts/ids/error 供设置页「部件状态」读。代码摘录见 §9。
- 设置页：`lib/pages/settings_sections.dart` 的 `WidgetSettingsPage`（路由 /settings-widget），StatefulWidget，ListView 三行：说明行 / 立即刷新桌面小部件 / 部件状态。无样式选择、无预览。
- 版本：当前 2.23.0+67；本批升 2.24.0+68（versionCode 2068），新功能升中号。

## §3 方案（拟定，请 g 评审拍板）

### 3.1 预设与数值

| 预设 | 存储值 | 浅色填充 | 浅色描边 | 深色填充 | 深色描边 |
|---|---|---|---|---|---|
| 原版 | original | #F8F8F8 | 无 | #2B2B2B | 无 |
| 玻璃淡 | glass_light | #66FFFFFF（40%） | #99FFFFFF 1dp | #80000000（50%） | #40FFFFFF 1dp |
| 玻璃中 | glass_mid | #99FFFFFF（60%） | #99FFFFFF 1dp | #B3000000（70%） | #40FFFFFF 1dp |
| 玻璃浓 | glass_strong | #CCFFFFFF（80%） | #99FFFFFF 1dp | #D9000000（85%） | #40FFFFFF 1dp |

全部圆角 16dp。玻璃三档描边恒定，不随填充变化。默认 original：无存储键或值不认识一律 original。2.23.0 升级上来的用户先变回原版，是他亲口定的，不做迁移保留。

### 3.2 drawable 文件

- `course_widget_background.xml`（drawable + drawable-night）改回原版实心（#F8F8F8 / #2B2B2B，无描边，圆角 16dp）。两布局引用不变，系统选择器 previewLayout 显示原版，与默认一致。
- 新增 `course_widget_bg_glass_light.xml` / `course_widget_bg_glass_mid.xml` / `course_widget_bg_glass_strong.xml`，各一份 drawable + drawable-night，共 6 个文件，值按 3.1 表（玻璃淡即 280 现值，等于把现值挪过去）。
- `widget_preview.png` 重渲染为原版实心样子（PIL 等价渲染，沿用 280 脚本改参数；内容仍是预览布局那几行示例文字）。

### 3.3 provider 切换背景

- onUpdate 里 render 前后加一行：`views.setInt(R.id.widget_root, "setBackgroundResource", presetDrawableRes(data))`。
- `presetDrawableRes(data)`：读 `data.getString("widget_style_preset", "original")`，when 映射到 `R.drawable.course_widget_background` / `course_widget_bg_glass_light` / `_mid` / `_strong`；未知值回 original。
- 依据（g 设计评审确认）：RemoteViews.setInt 经反射调用 View.setBackgroundResource(int)；资源 ID 解析仍走限定符，drawable-night 在深色下自动选用。setBackground 的规则是新 drawable 有 padding 才覆盖 View 的 padding；我们的 shape 无 <padding> 标签，getPadding() 为 false，根布局 XML 的 padding 14dp 被系统保留。HyperOS 对 RemoteViews 缓存激进：每次 onUpdate 构造全新 RemoteViews（现状已满足）；真机若背景不刷新，再考虑脏化视图树（setViewVisibility 或文本微调），见 §4 验收。
- 映射抽成 internal 纯函数（入参预设字符串，出参 drawable resId 常量），Kotlin 单测覆盖四档 + 未知值 + null，CI 跑。

### 3.4 Dart 端

- WidgetService 新增：`Future<WidgetStylePreset> stylePreset()`（getWidgetData 读 `widget_style_preset`，空/未知/抛异常一律回 original，内部 try/catch，绝不让设置页白屏）；`Future<void> setStylePreset(WidgetStylePreset preset)`（saveWidgetData 后 updateWidget，异常 try/catch 中文日志，与 refreshWidgets 同款）。
- refreshWidgets 不动预设键；provider 每次 onUpdate 都读预设，任何刷新路径（数据变更、手动刷新、系统 30 分钟周期、尺寸变化广播）都自动带当前预设。
- 预设定义放 `lib/utils/widget_style.dart`（g 定）：`enum WidgetStylePreset { original, glassLight, glassMid, glassStrong }`，扩展属性 storageValue / label / 浅深填充与描边色值；Service 只管 IO，设置页与 Service 单向依赖它，消灭魔法字符串。

### 3.5 设置页 UI 与预览

- WidgetSettingsPage 在说明行之后、立即刷新之前加「小部件样式」区：四档选项横排（原版 / 玻璃淡 / 玻璃中 / 玻璃浓），选中态高亮；点选即 setStylePreset 并更新预览。不弹 SnackBar（g 定：预览与桌面即时变化已是双重反馈）。
- 连点防竞态（g 必改）：State 加 `_isUpdating` 锁，点选后禁用四档按钮，await setStylePreset 完成再解锁，防快速连点导致桌面停在中间档。
- 进页面先读当前预设再渲染选中态：`_isLoading` 占位（等高 SizedBox 或 CircularProgressIndicator），读完再渲染四档与预览，防选中态从原版闪跳（g 必改）。
- 预览面板：示例壁纸底用高对比度色块（CustomPaint 画几块撞色形状，模拟他那张花壁纸的细节穿透，不用柔和渐变，g 建议）+ 面板 mock（圆角 16，填充/描边按当前预设与预览深浅；内含顶栏「大三下 / 12.12 第14周 周六」+ 两行示例课程：色条 + 课名 + 教室教师 + 起止时间），文字色镜像小部件色值（浅带淡阴影、深无阴影，色值见 §2）。
- 预览深浅：默认跟随 App 当前主题，面板角上放「浅色 / 深色」SegmentedButton 小切换，可一次确认两套效果（g 定必加）。
- 预览是 Flutter mock，不渲染真实 RemoteViews；色值与 drawable 同源（3.4 枚举属性），保证预览与真机一致。

### 3.6 文字阴影

- 原版浅色保留 WidgetGlassText 的淡阴影（#40000000 / radius 1.5 / dy 1），他已确认留着。不拆第二份布局。深色阴影色本就是透明，四档一致。

## §4 验收

- 本地：analyze 零问题；全量 flutter test 全绿（新增：预设常量与服务读写、设置页点选与预览切换的 widget 测试）；Kotlin 单测（预设映射四档 + 未知 + null）随 CI 跑绿。
- 真机（他验）：升级后小部件先变回原版实心；设置页四档逐个点，桌面小部件立刻跟着变、不用删了重加（若 HyperOS 缓存导致背景不刷新，记录现象，下一版加脏化视图树处理）；浅色/深色各看一遍四档；预览与桌面实物对照一致；选择器里预览图是原版样子；负一屏无旧玻璃残留。
- 发版：2.24.0+68，GitHub + Gitee 发行版、更新通道、聊天附件 + PushPlus 双推照旧；说明通用文案：「桌面小部件新增样式预设（原版 / 玻璃淡 / 玻璃中 / 玻璃浓），默认原版，可在小部件设置页切换并预览。」

## §5 不做与风险

- 不做滑杆连续调节（他改口预设）；不做每实例独立样式（全部小部件共用一档）；不做自定义颜色；不动布局几何与 WidgetMetrics；不动 payload 契约。
- 预设键在 home_widget 偏好里，不进课表备份；换机/重装后回默认原版，可接受（请 g 确认，见 §6d）。
- 风险：setBackgroundResource 在 HyperOS 启动器上的实际表现（限定符解析、padding、旧 RemoteViews 缓存）只能真机验；若某档不生效，兜底是删旧重加，验收项已含。

## §6 请 g 回答

a) setInt + setBackgroundResource 换背景：根布局 padding 14dp 会不会被 shape drawable 顶掉？按资源 ID 设置时 drawable-night 限定符是否仍按系统深浅解析？HyperOS 启动器有无已知坑？
b) 预设数值（中：浅 60% / 深 70%；浓：浅 80% / 深 85%；描边恒定）是否合理？玻璃中在他那张深色花壁纸上够不够压得住，还是中档要再浓一点？
c) 预览用 Flutter mock + 与 drawable 同源的常量，够不够？预览深浅小切换要不要？
d) 默认 original、升级不迁移、预设不进备份，有无遗漏？
e) 预设常量放哪、Kotlin 映射纯函数 + 单测这样安排行不行？R.drawable 常量在普通 JUnit 单测里引用有无问题？
f) 其他遗漏：设置页点选要不要 SnackBar、连点竞态、读预设失败的兜底、进页面选中态闪烁。

## §7 g 设计评审记录

- 2026-12-11 完成（云端浏览器，jieke 账号，免费版自动模型；对话 https://gemini.google.com/app/bca44d64c91506b4 ），结论「小修后开工」，无阻断。规格全文一次粘贴发送成功。
- a) setBackgroundResource：padding 因 shape 无 <padding> 标签被系统保留（结论对、依据已按 g 说法修正入 §3.3）；drawable-night 按 ID 设置仍正常解析；HyperOS 缓存激进，每次全新 RemoteViews 现状已满足，真机不刷新再脏化视图树（已入 §4）。
- b) 数值梯度合理不改：深 50→70→85→100，70% 黑已把花壁纸明度压到 30% 以下；描边恒定正确。
- c) Flutter mock 预览够且是最佳实践，不要 PlatformView；深浅小切换必加（已入 §3.5）。
- d) 默认 original 不迁移、不进备份，决策正确无遗漏。
- e) 常量放 lib/utils/widget_style.dart，enum WidgetStylePreset 带 storageValue/label/色值（已入 §3.4）；Kotlin 纯函数 + JUnit 引用 R.drawable 常量无问题。
- f) 必改四项已入 §3.4/§3.5：不弹 SnackBar、连点 _isUpdating 锁、stylePreset try/catch 回 original、进页面 _isLoading 防闪烁；预览壁纸改高对比度色块 CustomPaint。

## §8 实现记录

- 2026-12-11 实现（分支 wb281，提交 12c3f93，18 文件）：原版 drawable 改回实心 + 玻璃三档 6 个新 drawable；provider onUpdate 按预设 setInt 换背景 + presetDrawableRes 纯函数 + Kotlin 单测；lib/utils/widget_style.dart 枚举 + WidgetTextColors；WidgetService.stylePreset/setStylePreset；设置页样式区（四档 SegmentedButton + 预览 mock + 深浅切换 + 连点锁 + 加载占位）；widget_preview.png 重渲染为原版实心（31,665 字节）；pubspec 升 2.24.0+68；新增 Dart 测试 6 条，既有 Divider 计数断言 2→3。
- 本地验证：analyze 零问题；全量测试 1425 条全绿（1419 + 新增 6）。
- g 代码审查 2026-12-11 完成（云端浏览器，jieke 账号，自动模型；对话 https://gemini.google.com/app/7db086951b10a90d ），结论 PASS 无阻断，(a)–(f) 全过。两条非阻断：第 1 条（setStylePreset 失败不回滚 UI）g 自评可接受、不改；第 2 条（预览顶栏大字体下可能溢出）已在跟进提交给顶栏两段文字加 Flexible + 省略号。
- 材料说明：代码审查材料分两段，预览 mock/painter 与 drawable、测试按清单概括未逐字贴，已向 g 明示；逻辑代码（状态、枚举、服务、provider）逐字贴。

## §9 代码现状摘录（2026-12-11 读源码）

CourseWidgetProvider.onUpdate 核心段（android/app/src/main/kotlin/com/jieke/xiaomakebiao/CourseWidgetProvider.kt）：

```kotlin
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
            views.setOnClickPendingIntent(R.id.widget_root, openAppIntent(context, id))
            manager.updateAppWidget(id, views)
        }.onFailure {
            if (firstError == null) firstError = it.toString()
        }
    }
    // 末尾回写 dbg_widget_ts/ids/error（略）
}
```

WidgetService 推送模式（lib/services/widget_service.dart）：

```dart
await HomeWidget.saveWidgetData<String>('widget_payload_days', daysJson);
await HomeWidget.updateWidget(
  name: _androidWidgetName,               // 'CourseWidgetProvider'
  qualifiedAndroidName: _qualifiedAndroidName,
  // 'com.jieke.xiaomakebiao.CourseWidgetProvider'
);
```

当前背景 drawable（浅色，drawable/course_widget_background.xml；深色同构，#80000000 + #40FFFFFF）：

```xml
<shape xmlns:android="http://schemas.android.com/apk/res/android"
    android:shape="rectangle">
    <solid android:color="#66FFFFFF" />
    <stroke android:width="1dp" android:color="#99FFFFFF" />
    <corners android:radius="16dp" />
</shape>
```
