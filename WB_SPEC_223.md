# WB_SPEC_223 — 周数跳转条：点外面收起（只收起，不触发底下操作）

- 版本：2.1.7 同版本修复（不升版、不新 tag）
- 需求来源：他 2026-11-07 22:16 原话「点开周数的时候，我要点击其他地方能退出这个菜单」
- 精准版确认：2026-11-07 22:36 他点「可以，就这么办」
- Argon 方案：2026-11-07 22:36–22:40，Gemini 已有对话「小马课表 App 底部栏设计方案优化指南」，Argon／Medium
- **⚠️ 本规格书与 Argon 方案有三处实质分歧（见第 6 节），均已按 Flutter SDK 源码核实，以本规格书为准**

## 1. 现状（已翻代码核实）

- 跳转条 `_WeekJumper`（`lib/pages/week_view_page.dart` 约 1036 行）是直接嵌在主页 body `Column` 里的：`AnimatedSize(200ms)` 包着它，收起态是 `SizedBox.shrink()`。**现有 AnimatedSize 既没有 `alignment` 也没有 `curve` 参数**（默认 center／linear）——Argon 误以为已有 `easeOutCubic`，见第 6 节 C3。
- body `Column` 从上到下：`_ClassFocusBar`（可选）→ 更新横幅 `_ChannelBanner`（可选）→ 公告横幅 `_ChannelBanner`（可选）→ `AnimatedSize` 跳转条 → `_HeaderRow`（`onDayTap` 点某天看当天考试）→ `Divider` → `Expanded(Stack[_GridArea, 回到本周按钮])`。
- 标题按钮：AppBar title 的 `InkWell`（221 版聚焦框），`onTap` 切换 `_showJumper`。
- 底部标签栏在 `lib/main.dart` 的壳里（`_buildShell`，`Stack`：`Positioned.fill(view)`＋底部悬浮 `HomeTabBar`），回调 `onSelectTab`／`onTapSchedule`；`HomeTabBar` 本身是纯 UI（不依赖 Riverpod），两格都是 `InkWell`。
- 网格手势（`_WeekGrid` 约 1634 行，外层 `GestureDetector(behavior: opaque)`）：
  - `onTapUp`：点空白格（编辑模式新建／高亮确认／取消高亮）；
  - `onLongPressStart／MoveUpdate／End／Cancel`：长按空白格起高亮拖动（编辑模式开不开都行），`onScrollLockChanged(true)` 锁滚动；
  - 课程卡片本身（`_PositionedCourseCard` → `CourseCard`，约 1946／2002 行）有自己的点按进详情和 `onLongPress` 菜单。
- 网格滚动：`_GridArea` 里 `SingleChildScrollView`（纵向）包 `PageView.builder`（横向切周）；注意 `_GridArea` 外层包了 `MediaQuery(gestureSettings: DeviceGestureSettings(touchSlop: 30))`——网格的手势判定距离是 30，不是系统默认 18。
- 状态管理规矩：Riverpod 手写 Notifier（`lib/providers/providers.dart`，`NotifierProvider` 风格，禁 build_runner；flutter_riverpod 2.6.1）。

## 2. 需求（他确认的精准版，一字不差执行）

1. 点跳转条以外任何地方（课表网格、星期表头、空白处、底部栏）都能收起跳转条。
2. 这一下点**只负责收起，不触发底下那个位置原本的操作**：点某节课不打开课程详情，点底部「设置」不进设置页，点右上角「＋」不弹新建，点横幅按钮不跳转（下拉菜单的通用做法）。
3. 点标题还是切换（已展开时点标题收起，不变）；点周数格子还是跳周＋收起（不变）。
4. 滚动课表时也一起收起（跳转条占地方）；**手指这一次滚动丝滑继续、完全不中断**（第一把不能吞手势）。
5. 不加遮罩、不变暗（跳转条本来就是嵌在页面里的）。
6. 不升版；不动跳转条本身、不动选周逻辑、不动标题聚焦框（221 版）。

## 3. 落地方案（以本节为准，不照抄 Argon 草稿代码）

### 3.1 状态：跳转条开关改由 provider 持有（单一事实来源）

- 新增 `lib/providers/providers.dart`：`WeekJumperNotifier extends Notifier<bool>`（`build() => false`，`setOpen(bool v)`，值不变时不写——避免无谓重建），`weekJumperOpenProvider = NotifierProvider<WeekJumperNotifier, bool>`。风格照抄同文件的 `DisplayWeekNotifier`。
- `WeekViewPage` 删掉本地 `_showJumper` 字段，build 里 `final jumperOpen = ref.watch(weekJumperOpenProvider);`，原来读 `_showJumper` 的地方（标题聚焦框 4 处、AnimatedSize 条件、全部守卫）一律改读 `jumperOpen`。
- 本页统一收起入口：`void _closeJumper() => ref.read(weekJumperOpenProvider.notifier).setOpen(false);`（已关时 no-op）。标题 `onTap` 改为 `setOpen(!jumperOpen)`；跳转条 `onTap` 里 `setState(() => _showJumper = false)` 改为 `_closeJumper()`。
- `dispose()` 里**不**重置 provider：Riverpod 2.x 里 `dispose()` 时 `ref` 已失效（实测 `Cannot use "ref" after the widget was disposed`，且写 provider 会反向通知已卸载的 element）。陈旧 true 在生产上到不了：能离开本页的路（底部栏、⋮ 菜单、AppBar 动作、横幅）展开时全被守卫，只剩进程退出（provider 随容器一起死）。
- 这样底部栏（在 `main.dart` 的壳里，WeekViewPage 的祖先）才能读到开关（见 3.5），且不存在本地 state 与 provider 两份事实来源打架。

### 3.2 主机制：跳转条下方盖一层透明点按层（translucent，绝不用 opaque）

- body 重组（只动结构，不动视觉顺序）：把 `_HeaderRow`＋`Divider`＋`_GridArea` 一起收进跳转条下方的 `Expanded` 里：

```dart
// body Column（横幅与跳转条保持原位不动）：
AnimatedSize( ... ),  // 跳转条
Expanded(
  child: NotificationListener<ScrollStartNotification>(  // 见 3.4
    onNotification: (n) {
      if (jumperOpen && n.dragDetails != null) _closeJumper();
      return false;
    },
    child: Stack(
      children: [
        Column(
          children: [
            _HeaderRow(...),          // 原样挪进来，参数不动
            const Divider(height: 1),
            Expanded(child: _GridArea(..., contentLocked: jumperOpen)),  // 见 3.3
          ],
        ),
        if (displayWeek != todayWeek) Align(...),  // 「回到本周」按钮，原样
        // 点按层必须放最后（Stack 里最后 = 画在最上 = 命中测试最先），
        // 只在展开时存在，收起时零开销。
        if (jumperOpen)
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _closeJumper,
              child: const SizedBox.expand(),
            ),
          ),
      ],
    ),
  ),
)
```

- 布局等价性（重组前后网格高度一致，须由测试复核）：重组前网格高＝整高－横幅－跳转条－表头－分割线；重组后 `Expanded` 内的 `Column` 同样先扣表头＋分割线再把剩余分给网格。`_GridArea` 的 `LayoutBuilder` 约束不变。
- **为什么是 translucent 而不是 opaque（Argon §4 写 opaque 是错的）**：opaque 会截断命中测试，底下的 `SingleChildScrollView`／`PageView` 的拖动手势识别器根本进不了竞技场，第一把滚动直接被吞；translucent 让底下的滚动体照常参与命中，拖动时拖动识别器在位移超 slop 后赢得竞技场、滚动继续，点按层只在抬手时赢（点按层在 Stack 里最上、命中顺序最先，抬手事件先到它）。
- 点按层盖住的范围：表头、分割线、网格、回到本周按钮——这些位置的点按都被它吃掉，底下的课程详情／当天考试弹窗／回到本周一律不触发。
- 点按层盖不住的范围（AppBar、横幅、底部栏）：见 3.5 各自守卫。点按层也盖不住跳转条本身和标题按钮（它们在 Stack 之外、在点按层上方）——点周数、点标题照常。

### 3.3 补洞：网格内容层加 IgnorePointer，堵住长按

- 点按层拦不住长按：长按识别器在约 500ms 超时时就赢得竞技场（比抬手早），点按层的点按识别器要等抬手才裁决——展开时在空白格长按会照常起高亮、在课程卡片长按会照常弹菜单。
- 修法：`_GridArea` 新增 `contentLocked` 参数（bool，WeekViewPage 传 `jumperOpen`），`PageView.builder` 的 `itemBuilder` 里用 `IgnorePointer(ignoring: contentLocked, child: _WeekGrid(...))` 包住每一页的 `_WeekGrid`。
- IgnorePointer 只包 `_WeekGrid`，不包 `SingleChildScrollView`／`PageView` 本身（它俩是 `_WeekGrid` 的祖先，不受影响）——滚动照常，长按／点按进不了网格。
- 已有先例：同一文件 1224 行，网格线 `CustomPaint` 外就包着 `IgnorePointer`。

### 3.4 滚动收起：ScrollStartNotification（不用 Argon 的 ScrollUpdate＋1.5px）

- `NotificationListener<ScrollStartNotification>` 包在 3.2 的 `Stack` 外（见代码块位置）：`jumperOpen && notification.dragDetails != null` 时 `_closeJumper()`，返回 `false`（绝不打断滚动）。
- `dragDetails != null` 才是「用户手指在拖」：程序化 `jumpToPage`（点周数跳周、回到本周、外部改周联动）产生的通知 `dragDetails` 为 null，不会误触发。
- 纵向滚动（SingleChildScrollView）和横向滑切周（PageView）的通知都会冒泡到这里；用 `ScrollStart`（拖动开始即触发）而不用 `ScrollUpdate`（要攒位移、还要阈值 1.5px 才触发，纯属多余延迟）。
- 返回 `false` 的意思是通知继续冒泡，不拦截。

### 3.5 盖不住的地方：逐个守卫（共 10 处，一个不漏）

- 统一写法：各回调开头 `if (jumperOpen) { _closeJumper(); return; }`（异步回调先守卫再走原逻辑）。
- AppBar 右侧 3 处（都在 `WeekViewPage.build` 的 `actions` 里）：
  1. 编辑模式开关 `IconButton` 的 `onPressed`；
  2. 新建 `IconButton`（`_showCreateSheet`）的 `onPressed`；
  3. 更多菜单：`_buildMoreMenu` 返回的是 `PopupMenuButton`（点按即开菜单，没有 onPressed 可守卫）——展开时改渲染一个同图标的普通 `IconButton(icon: Icons.more_vert, onPressed: _closeJumper)`；收起时照常渲染 `_buildMoreMenu`。`rawMenuItems.length <= 1` 分支的设置 `IconButton`（直进 `/settings`）按 1、2 同样守卫。
- 横幅与状态条 5 处（都在 body `Column` 上半部、跳转条上方，点按层盖不到）：
  4. `_ClassFocusBar` 的 `onTap`（`_goToday`）；
  5. 更新横幅 `_ChannelBanner` 的 `onAction`（进 `/about`）；
  6. 更新横幅的 `onClose`（dismiss）；
  7. 公告横幅 `_ChannelBanner` 的 `onAction`（进 `/announcements`）；
  8. 公告横幅的 `onClose`（dismiss）。
- 底部栏 2 处（`lib/main.dart` 的 `_buildShell` 回调里，读 provider）：
  9. `onSelectTab: (tab) { if (ref.read(weekJumperOpenProvider)) { ref.read(weekJumperOpenProvider.notifier).setOpen(false); return; } setState(() => _tab = tab); }`；
  10. `onTapSchedule` 同样先判 provider：开着就只关跳转条、不执行 `_onTapScheduleKey()`。
- 标题按钮本身不守卫（它就是开关）；跳转条格子不守卫（点周数照常跳周＋收起）。

### 3.6 收起动画小修（Argon §5，数值已核对）

- `AnimatedSize` 加 `alignment: Alignment.topCenter`（默认 center，收起时内容会往中间挤、文字上下抖）＋`curve: Curves.easeOutCubic`（与标题聚焦框 180ms 的曲线口径一致；收起 200ms 不变）。
- 收起态占位 `SizedBox.shrink()` 改为 `const SizedBox(width: double.infinity, height: 0)`——只做纯高度动画，宽度不再从屏宽缩到 0。
- `clipBehavior` 不用写（AnimatedSize 默认就是 `Clip.hardEdge`）。

### 3.7 无障碍

- 标题按钮包 `Semantics(button: true, expanded: jumperOpen, label: '$titleText，点击${jumperOpen ? '收起' : '选择'}周次')`，其中 `titleText` 就是标题实际显示的文案（`ui.showWeekParity ? WeekCalc.weekTitle(displayWeek) : '第 $displayWeek 周'`）。
- 点按层不加语义（不是模态弹窗，不锁焦点；TalkBack 用户照常点周数格子）。

### 3.8 明确不做的（超出确认范围）

- 不加 `PopScope` 接管系统返回键（Argon §8 建议——用户没提，返回行为不改）。
- 横幅顺序不动（Argon §8 建议把跳转条挪到横幅上面——会改布局顺序，超出本轮范围；点按层盖不到横幅，横幅用 3.5 的守卫处理）。
- 不把 `_WeekJumper` 改成 Overlay 弹窗（保持 Column 内嵌推挤布局）。

## 4. 测试（新增 `test/week_jumper_outside_tap_test.dart`，沿用 `week_title_focus_frame_test.dart` 的泵页模式）

1. 点课程卡片：展开 → 点一张课程卡 → 跳转条收起，且课程详情未打开（无详情页／底部表）。
2. 点表头某天：展开 → 点某天表头 → 跳转条收起，且当天考试弹窗未出现。
3. 点底部栏「设置」：展开 → 点设置格 → 跳转条收起，且仍停留在课表视图（未进设置页）。
4. 点底部栏「课表」格：展开 → 点课表格 → 跳转条收起，且未触发回到本周（周次不变）。
5. 点右上角「＋」：展开 → 点新建 → 跳转条收起，且新建表未出现。
6. 点横幅按钮：展开（需先造一条横幅条件）→ 点「去看看」→ 跳转条收起，且未进 `/about`。
7. 纵向拖动：展开 → 在网格上纵向拖 → 跳转条收起，且滚动偏移量真的变了（滚动没被吞）。
8. 横向滑切周：展开 → 横向滑 → 跳转条收起，且周次真的切了。
9. 长按空白格：展开 → 长按空白格 → 跳转条收起，且高亮未起（无选区 UI、滚动未锁）。
10. 点标题：展开 → 点标题 → 跳转条收起（开关照常）；再点 → 重新展开。
11. 点周数格子：展开 → 点 12 → 跳到第 12 周＋收起（既有行为不变）。
12. 结构断言：`AnimatedSize` 的 `alignment == Alignment.topCenter`、`curve == Curves.easeOutCubic`；收起态子节点是 `SizedBox(width: double.infinity, height: 0)`；标题 `Semantics(expanded: true)`。
13. 回归：`flutter analyze` 干净；全量测试全绿。

## 5. 交付

- 实现（本地改）→ 测试 → 换模型只读复审（附他原话＋本规格书＋互查模板的审查方提示词）→ 修 P0/P1 → 提交＋推送＋CI → 验包。
- 发版与 221／222 合并：不单独走分享流程；等他说「重发」时直接发含 223 的最新包（分享＋挪旧文件＋通道＋Release＋附件＋PushPlus 一次做完）。

## 6. 与 Argon 方案的分歧（已按 SDK 源码核实，复审方请重点核对本节）

### C1（致命）：Argon 的 `_GlobalOutsideTapBlocker`（pointerRouter＋arena 成员）根本拦不住点按

- Argon 的写法：全局路由监听 `PointerDownEvent`，在白名单外把自己加进竞技场，等 `PointerUpEvent` 时 `resolve(accepted)` 抢赢底下的点按。
- 实际裁决顺序（`pointer_router.dart` 的 `route()`：先走 pointer routes、后走 global routes；`binding.dart` 的 `handleEvent`：down 事件路由完调 `close()`、up 事件路由完调 `sweep()`；`arena.dart` 的 `_resolve`：arena 已关闭时 resolve accepted 立即 `_resolveInFavorOf` 当场获胜）：
  - 抬手时，底下的点按识别器先在 pointer routes 里收到 up 事件、立即获胜（arena 在 down 分发完就已关闭）；blocker 的全局路由后执行，此时 arena 已被移除，`resolve` 是空操作。点按照常触发。
  - 若改成在 down 时立即 resolve accepted，确实能抢成 eagerWinner，但拖动识别器还没机会裁决——第一把滚动也被杀死，违反「滚动继续」。
  - 结论：全局路由＋arena 成员这条路在 tap-vs-drag 二选一里无解，废弃。改用 3.2 的命中层级点按层（Stack 里最上、命中顺序最先，抬手事件先到它）＋3.3 的 IgnorePointer（堵长按）。
- 同理，`Listener(onPointerDown)` 只监听不吞事件（Argon 自己也判了 ❌），不用。

### C2：`ModalBarrier` 与「透明 GestureDetector 会挡住滚动」的说法不成立

- Argon 称 ModalBarrier「手指滑动会被挡住命中测试、第一把根本滑不动」——不对。点按识别器只在抬手时裁决；手指一动超 slop，拖动识别器就赢得竞技场、滚动继续。ModalBarrier 不采用的真正原因是：它是模态语义，且盖不住 AppBar／底部栏（跨层级），不是它挡滚动。
- Argon §4 又写「普通的 GestureDetector(behavior: opaque) 会挡住 SingleChildScrollView 的命中测试」——opaque 确实会（opaque 截断命中测试，底下的拖动识别器进不了竞技场），所以 3.2 明确规定只能用 **translucent**，opaque 是错的。

### C3：现有 AnimatedSize 既无 alignment 也无 curve

- Argon §5 写「完全保留你现有的 AnimatedSize(duration: 200ms, curve: Curves.easeOutCubic)」——代码里根本没有 curve 参数（默认 linear），也没有 alignment（默认 center）。3.6 的两项是新增改动，不是保留。

### C4：Argon 草稿代码的三处笔误／冗余

- `Text('第 $currentWeek 周')` 的 `currentWeek` 不存在，现状是 `displayWeek`＋`WeekCalc.weekTitle(displayWeek)`／`'第 $displayWeek 周'`（3.7 同样按现状写）。
- `static const Object _jumperTapGroup = 'xiaoma_week_jumper_group'` 定义了但 §7 代码里根本没用 TapRegion——不用，删。
- §6 `Semantics` 的 label 用 `$currentWeek`——同上，按 3.7 修正。

### C5：`TapRegion.consumeOutsideTaps` 是模态行为，不满足「滚动继续」

- 查 SDK（`tap_region.dart`）：`consumeOutsideTaps` 时，surface 在 `PointerDownEvent` 上把一个 dummy 成员加进竞技场并**立即** resolve accepted，成 eagerWinner——之后所有手势（点按、长按、拖动）全被拒。这是给下拉菜单那种模态关闭用的；我们的需求是「滑一下顺滑收起、滚动本身继续」，第一把拖动不能被吞，所以不用。

### C6：滚动收起用 ScrollStart，不用 Argon 的 ScrollUpdate＋1.5px

- `ScrollStartNotification` 在手指拖动开始即触发（`dragDetails != null` 区分人工拖动与程序化 `jumpToPage`），无需等位移攒到 1.5px；`ScrollUpdate` 还要逐帧判断阈值，纯属多余延迟。

---

## 复审与修复（2026-11-07 23:39，Kimi-K2.8-Preview 只读，报告 ~/workspace/.tmp/223-review.md）

- 结论：高 1、中 1、低 2、优化建议 2；C1、C2、C3、C5、C6 均核实属实，
  C4 审查方手头无 Argon 草稿原文、无法独立核对（规格书自述与 diff 一致、无内部矛盾）。
- Bug 1（高，横幅守卫零测试覆盖，规格 §4 第 6 项缺口）——已修：
  补 4 例（更新横幅 onAction／onClose、公告横幅 onAction／onClose，guard 5–8）。
  横幅条件用 seedChannelCache 造：给 path_provider 接返回临时目录的 mock，
  往 channel_state.json 预置 cache（最新版 2.1.7/2032＋一条 normal 公告），
  _loadChannel 首帧读 cached() 即渲染横幅；关闭按钮按纵坐标区分（更新在上、公告在下）。
- Bug 2（中，guard 1／3／4／6／8 无测试）——已修：
  guard 6／8 随横幅 4 例覆盖；另补 3 例（编辑按钮 guard 1、⋮ 菜单 guard 3、
  状态条 guard 4；状态条需 uiSettings 覆盖开 showClassBroadcast，默认 false）。
- Bug 3（低，表头测试断言 find.textContaining('日的考试') 被指「猜文案」）——
  核实后不是问题：_showDayExams 的弹窗标题就是 '${month}月${day}日的考试'
  （week_view_page.dart 约 337 行），断言与生产文案逐字一致，不改。
- Bug 4（低，布局等价性无测试）——已修：补 1 例结构断言，
  收起／展开两态下量 Stack 内三者（表头高＋分割线 1＋网格高＝Stack 高、
  网格顶边紧贴分割线底边、网格底边与 Stack 底边重合）。
- O1（§4 清单 13 项、实交付 12 项口径不一致）——随 Bug 1 补齐，13/13。
- O2（openJumper 注释「第一次 pump 动画高度还是 0」措辞不准）——已改：
  「第一帧仍按旧尺寸布局」。
- 修复后：analyze 干净，week_jumper_outside_tap_test.dart 20 例全绿。
