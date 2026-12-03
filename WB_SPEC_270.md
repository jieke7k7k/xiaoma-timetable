# WB_SPEC_270：2.17.0 真机反馈合批（行数自适应 + 同名周数显示 + 新建学期表单 + 带子推算 + 设置行暗示）

## §0 背景与根因（2026-12-03 他真机实测，逐条已亲核）

他用 2.17.0 从大连海洋教务官网导入 Whm 课表（28 门、51 节次）后连发 6 点反馈。
逐条核实结论：

1. **同名周数弹窗**：数据是真的（同门课不同排课周次不同），已告诉他点「保持不变」。
   显示 bug 已亲核：`_formatWeeks`（import_review_page.dart:870）只显示最小–最大周，
   「1-15周、1-15周」看着相同，实则一组是 1-3、5-12、14-15（有缺口），另一组才是完整 1-15。
2. **「显示非本周课程」找不到**：开关在设置 → 课表排版与细节 → 课表网格与表头
   （/settings-appearance-grid）第一行。他说不说都不知道能点。
3. **周视图多出 13、14 两行**：作息合并（`TimeSlotsChecker.compare` 的 mergedMap =
   `{...currentMap, ...incomingMap}`）保留旧节次所致；第 13 节是浙师大旧作息，
   第 14 节应是教务页节次栏自带 14 行。周视图行数 = `slots.length`
  （week_view_page.dart:1515 `sectionCount`），有多少作息就画多少行。
4. **周二给排水专业基础实验跨晚间带子**：已用真实大连 PDF 本地探针核实，
   数据本身就是周二 8-11 节（15:15–19:35，1-3、5 周，水质资源室），渲染正确、不是 bug。
   带子只是分隔线，长课跨过去正常。本项不改代码，只记结论。
5. **新建学期表单三点**：① `_startDate` 为 null 时提交用今天对齐周一，界面文案就写
   「默认从本周开始」（semester_form_dialog.dart:196-197、:247）；② 提交时的
   「确认开学日期」弹窗（268 时我自作主张保留的那处）他说多余；③ 总周数让用户填，
   应按检测的课表自动算。
6. **晚间带子时间**：应按学校库（预设作息）推算，不再沿用浙师大默认
   （午间 12:00–14:00 / 晚间 17:10–18:00）。
   已核实：`_applyTimeSlotDiff`（import_review_page.dart:533）在用户选「切换/去修改」
   时已同步带子位置与时间（`_applyBreakBands`）；`inferBreakBands`
   （time_slots_checker.dart:296）按合并后作息推算明显空档（午间/晚间空档 ≥45 分钟）。
   本批工作 = 测试锁定已有逻辑 + 补齐「一致」分支不同步带子的缺口（见 §1-4）。

**产品原则（他 2026-12-03 18:23 亲口定，长期有效）**：
能软件检测就不要让用户点击，减少用户操作步骤。

## §1 方案（他 2026-12-03 18:33 点选「确认，270 按这个开工」）

1. **周视图行数自适应**：按当前学期所有课程的最晚结束节次决定显示到第几节，
   后面没课的空行不渲染；作息表本身不动，换学期该几节还是几节。
2. **同名周数弹窗显示**：改成显示真实周次（与核对页卡片同一口径，
   `WeekParser.toText`，如 1-3、5-12、14-15），不再只显示最小–最大。
3. **新建学期表单三改**：
   a. 开学日期默认不再是「本周一」，改按季节默认（`defaultStartDateFor`：
      8月–次年1月取当年9月1日本身，2–7月取当年3月1日本身，
      1月取上年9月1日本身；2026-12-03 晚他定「存 9.1 本身」——名义开学日
      直接存库，周数计算内部对齐周一，见 §2.3 末尾），表单直接预填该日期；
      开学日期行下方加两个快捷日期：①本季默认；②另一学期默认（相邻季节）；
      点芯片即选中，仍可点日历任意选。
   b. 提交时的「确认开学日期」弹窗，新建时删掉；编辑时改了日期仍弹（真改日期才需要守门）。
   c. 总周数不让用户填：导入新建学期时按解析出的课表自动算（取所有课程的最大周次），
      核对页顶部显示出来让用户确认（点导入即确认）；手动新建（+ 菜单/学期管理，
      没有课表可检测）仍保留总周数输入，默认跟当前学期、读不到回落 20。
4. **带子时间按学校推算**：导入切换作息时同步带子（已有逻辑，补测试锁定）；
   「作息一致」分支也同步一次带子（作息相同，带子按同一份作息推算校正；
   无明显空档时保持原样）。「保持不变」仍不碰带子（用户明确选择）。
5. **设置行点按暗示加强**：`SettingsEntryRow` 的 chevron 改明显
   （主色、全不透明、22px），入口行一眼能看出能点；全站入口行统一生效。

## §2 核心改动

### 2.1 行数自适应（纯函数 + 两处调用）
- 新增纯函数 `effectiveSectionCount({required List<TimeSlot> slots, required List<Course> courses})`
  （放 `lib/utils/time_slots_checker.dart` 或 week_view_page 附近，定稿时选一处）：
  无课程 → `slots.length`；有课程 → `max(课程 endSection)` 再钳到 `[1, slots.length]`。
- 周视图（week_view_page.dart:1515、:1816、:2102）改用该值；`computeActiveBands` 已有
  `after < sectionCount` 过滤，带子超限自动消失。
- 导出图不改：导出是定高画布成品（239/244 口径：14 节满格），行数收起是周视图的交互行为，
  不进导出（2026-12-03 实施中发现导出满格测试 wb244 依赖 14 行，确认收回导出改动）。
- 注意：长按空白格新建/选区只在已渲染的行内可用；想在最晚一节之后建课走 + 菜单手动新建。
  交互测试（242/ jumper）的夹具须补一门晚节课把网格撑到足够高（见 §5）。

### 2.2 同名周数弹窗显示
- `_formatWeeks` 改走 `WeekParser.toText(weeks, 0)`（与核对页卡片同一口径），
  空列表仍返回 ''。分组逻辑（`findInconsistentWeekGroups`，精确集合比对）不动。

### 2.3 新建学期表单（semester_form_dialog.dart）
- 新建模式 initState：`_startDate = TermStartDateHelper.defaultStartDateFor(DateTime.now())`
  （名义开学日，如 2026-09-01；仍保留 `_startDate ?? defaultStartDateFor` 回落防御）。
- 新增纯函数 `seasonDefaultPair({DateTime? now})`（放 term_start_date_helper.dart 附近，
  可单测）：返回 `(season: 本季默认, other: 另一季默认)`；
  本季是秋季（9月）→ 另一季取次年 3 月 1 日本身；本季是春季（3月）→
  另一季取当年 9 月 1 日本身；1 月（本季取上年 9 月）→ 另一季取当年 3 月。
- 开学日期行下方（仅新建模式）加两个快捷芯片，文案「秋季 2026-09-01」/
  「春季 2027-03-01」式（季节 + 日期）；点芯片置 `_startDate` 并记 `_userPickedDate = true`；
  选中态 = `_startDate` 与芯片日期同一天。
- `_pickDate` 选定后同样记 `_userPickedDate = true`。
- `_submit`：删掉新建模式的 `showSemesterStartConfirmDialog` 调用；
  编辑模式保留（仅当日期真的改了才弹）。
- 2026-12-03 晚（9.1 补改）：开学日期**存名义日本身**（秋季 9.1 / 春季 3.1），
  不再全 App 强制对齐周一。实测周数计算本来就内部对齐：
  `WeekCalc.currentWeek` / `weekDatesOf` / `TermStartDateHelper.calculateWeekNumber`
  与 Kotlin `OngoingFocusCalculator` 都先取当周周一再算，`IcsParser` 走
  `WeekCalc.currentWeek`、`ics_export` 走 `weekDatesOf`，所以只改写路径：
  `defaultStartDateFor` / `seasonDefaultPair` 返回名义日；
  表单（回填/日历/芯片/提交）、核对页（初值/修改）、确认弹窗（改日期）、
  设置页改开学日四处写路径删 `alignToMonday`；日期行「（周一）」硬编码改真实星期；
  确认弹窗「第 1 周范围」按当周周一算（开学日本身是周二时范围是当周周一–周日）；
  表单提示文案改「开学日期按所选保存，第 1 周从当周周一开始算」；
  核对页轻提醒文案改「当前按本季默认填写，请核对。」。`WeekCalc.alignToMonday`
  本身与 `parseStartDate` 脏数据回落保留。测试：wb249 三条锚点、season_pair 六条
  锚点改名义日；表单/核对页点选非周一日期的用例改断言「按所选那天本身存」
  （268 T-1/D-2、表单点选 15 号）；周次等价性一条新用例（9.1 与 8.31 同为第 1 周）。
  `startDatePicked` 新口径：新建 = `_userPickedDate`（只预填默认、用户没碰过即 false，
  核对页轻提醒逻辑不变）；编辑恒为 true。
- 「默认从本周开始」文案随预填消失而删除（全仓 grep 零残留）。
- 总周数输入：`showSemesterFormDialog` 加 `hideWeeksField` 参数（默认 false）；
  导入新建时传 true，表单不显示总周数行、不校验周数（提交时用 `defaultWeeksForNewSemester`
  的回落值占位，见 2.4）。

### 2.4 总周数自动检测（import_page.dart `_openReview`）
- `_openReview` 开头：若 `_freshStartDatePicked != null`（本次是刚新建的学期）
  且 courses 非空，算 `detectedMaxWeek = max(courses.weeks)`；
  若 >0 且与 `target.totalWeeks` 不同，走 `SemestersNotifier.updateSemester`
  更新总周数并刷新本地 `_target`，再打开核对页（顶部「共 X 周」即显示检测值，用户确认）。
  检测失败/无课程时不动（沿用表单回落值）。
- 已有学期导入不触发（`_freshStartDatePicked == null` 时不算不改）。

### 2.5 带子同步补齐（import_review_page.dart）
- `_checkAndPromptTimeSlots` 的「一致」分支：在弹窗确认后同样调一次带子同步
  （用 `compare.breakBands`；无明显空档时不动，与 `_applyTimeSlotDiff` 同一口径）。
  为此把带子同步抽成 `_applyBreakBands` 的独立调用（已存在，直接复用）。
- 「保持不变」分支不动（不写库、不碰带子）。

### 2.6 设置行 chevron（lib/ui/settings_entry_row.dart）
- `Icons.chevron_right` 改 `size: 22`、`color: scheme.primary`（全不透明）；
  其余布局（233 §3 右缘对齐口径）不动。

## §3 要改的文件 / 函数

- `lib/widgets/semester_form_dialog.dart`：`_startDate` 预填、`seasonDefaultPair` 调用、
  快捷芯片、`_userPickedDate`、`_submit` 删新建确认弹窗、`hideWeeksField` 参数、
  删「默认从本周开始」。
- `lib/utils/term_start_date_helper.dart`：新增 `seasonDefaultPair`（纯函数）。
- `lib/pages/import_page.dart`：`_createNewSemester` 传 `hideWeeksField: true`；
  `_openReview` 加检测总周数。
- `lib/pages/import_review_page.dart`：`_formatWeeks` 改 `WeekParser.toText`；
  「一致」分支补带子同步。
- `lib/pages/week_view_page.dart`：`sectionCount` 改 `effectiveSectionCount`（周视图 3 处；
  `_renderSemesterBytes` 的导出带子不动，仍用 `slots.length`）。
- `lib/utils/time_slots_checker.dart`：新增 `effectiveSectionCount`（纯函数）。
- `lib/ui/settings_entry_row.dart`：chevron 样式。
- 测试：`test/wb270_*_test.dart`（见 §5）。

## §4 边界与不做

- 行数自适应只按当前学期全部课程的最晚结束节次，不按周、不按天（周视图行是全周共用的）；
  导出图（本周/整学期单图）不收行，仍按满格作息画。
- `_suggestedStart`（推测下学期月份）新建时已无实际作用（日历打开在预填值那月），
  留作兜底不删，纯函数测试仍覆盖 `guessNextSemesterStartMonth` 本身。
- 总周数检测只取最大周次，不改开学日期、不碰已有学期。
- 带子仍是全局设置：导入同步后，切换回另一学期不会自动换带子（学期本身不存学校，
  本批不做按学期存带子）。
- 设置行只改 chevron 样式，不改行高/字号/布局口径（233 §3 不动）。
- 第 4 点（周二实验课跨带子）是数据本身正确，不改代码。

## §5 测试计划

- `test/wb270_section_count_test.dart`：effectiveSectionCount：无课程回落 slots.length；
  有课程取最大 endSection；endSection 超 slots.length 时钳住；空 slots 不崩。
- `test/wb270_format_weeks_test.dart`：_formatWeeks（经公开口径或抽纯函数）：
  1-3、5-12、14-15 原样显示；单周/双周后缀行为与卡片一致；空列表 ''。
- `test/wb270_season_pair_test.dart`：seasonDefaultPair：12月→（2026-09-01 秋季，
  2027-03-01 春季）；4月→（2026-03-01 春季，2026-09-01 秋季）；1月→
  （上年 9 月秋季，当年 3 月春季）；均为名义开学日本身（不对齐周一），
  另加一条「名义日与当周周一算出同一周次」（calculateWeekNumber 内部对齐）。
- `test/wb270_semester_form_test.dart`（widget）：新建表单预填本季默认日期；
  点另一季芯片切换日期；不碰日期提交时 startDatePicked=false；
  点日历选一天后 startDatePicked=true；新建提交不再弹确认开学日期弹窗；
  hideWeeksField=true 时无总周数行。
- `test/wb270_bands_test.dart`：inferBreakBands（大连 12 节）→ 午间 12:15–13:30（5 节后）、
  晚间 16:55–18:00（9 节后）；_applyTimeSlotDiff 切换时带子同步（widget/集成口径，
  视可测性定）。
- 交互测试夹具：wb242 长按用例与 week_jumper §8 用例各补一门 11–12 节的课
  （网格撑到 12 行，否则长按目标行不存在）；其余用例不动。
- 全量回归 + analyze 干净后送 g 审查（任务模式、最高档、格式 B）。

## §6 红线

- 不碰 `WeekParser.parse` 的多区间并集逻辑（269 已定）。
- 不改 `TimeSlotsChecker.compare` 的合并口径（incoming 覆盖、未读到保留 current）。
- 不改作息确认三档弹窗本身（2026-11-24 他定：读到没读到都要弹窗确认）。
- 不对 g 落盘过的文件跑 `dart format`；`muse.write`/heredoc 写文件时全角方括号转义、
  代码类文件优先 heredoc 并 grep 核对缩进。
- 提交拆分按批次（270 一个提交），排除 WB_SPEC_223.md；不 `git stash pop`。
- 需求文档 `## 变更记录` 只在发版时加条目，不在本批内提前写。

## §7 实施步骤

1. 写规格（本文件）→ 2. 小马写代码（§3 清单）→ 3. 定向测试 + 全量回归 +
   analyze → 4. 送 g 任务模式最高档审查（格式 B verdict 表），BLOCK 修到 PASS →
   5. 进待发版批次（与回到本周动效/震动四档/258/横幅修复同批，版本号发版时定）。

## §9 记录

- 2026-12-03 18:33：他点选「确认，270 按这个开工」。规格初版。
- 2026-12-03 18:36–19:0x：规格 WB_SPEC_270.md 写完；代码落盘（行数自适应、_formatWeeks 改真实分段、表单三改、总周数检测、带子一致分支补同步、chevron 加强）；定向测试 31 条已过（含 268 旧用例按新行为改写：新建提交不再弹确认框，D-1 弹窗用例删除），另 3 条 detectedTotalWeeks 新用例随全量回归一起跑；全量回归后台跑（g270_audit/01_fulltest.log），跑完送 g 审查。
- 2026-12-03 19:17：第一轮全量 913 通过、373 挂——全是换机丢 sqlite3 软链的假失败（已恢复、重跑）。
- 2026-12-03 19:27：第二轮全量 1274 通过、12 挂：6 条是 270 改行为的旧用例（224/256 表单「不预填日期」与确认弹窗），按新行为改写；另 6 条是行数收起的连带——导出满格（wb243/wb244）是我的越界（导出不该收行，已收回 share_image 改动），242/jumper 长按用例是夹具只有一门 1–2 节课、目标行不存在（各补一门 11–12 节课）。
- 2026-12-03 22:2x：第三轮全量 1286/1286 全过（g270_audit/03_fulltest.log），待送 g 审查。
- 2026-12-03 22:26：他提两点：①秋季开学默认改 9.1；②按学校把开学日期放内置库。可行性已查：①分两种做法——只改显示（芯片写 9.1，存的仍是周一）或存 9.1 本身（须改 WeekCalc 的 weekDatesOf/currentWeek 内部对齐周一，startDateParsed 全仓 13 处消费点都要过一遍，中改动），等他选；春季同理 3.1（2026-03-01 是周日）。②整库不可行：搜大连海洋/浙师大校历返回的全是别的学校（南昌航空校历 PDF、大连海事、舞蹈学校），无统一数据源，每年都变，报到与上课是两个日子；各校确实不同（浙江各校 2027 春季开课 2 月 15 日–3 月 2 日），但拿不到靠谱数据。导入时核对页已从课表读「当前第 X 周」反推开学周一（evaluateStartDateWeek），按学校按年都准，静态库只对新建空学期有用。折中：只给浙师大+大连两所加手工值（从他自己课表来，两所现都是 2026-09-07），待他定。
- 2026-12-03 23:07：他点选「存 9.1 本身，周数计算跟着改」。已落盘：defaultStartDateFor/seasonDefaultPair 返回名义日（秋季 9.1/春季 3.1）；表单/核对页/确认弹窗/设置页四处写路径删 alignToMonday；日期行显示真实星期；确认弹窗第 1 周范围按当周周一算；表单与核对页文案同步改。定向 142 条全过（16 个文件，含 268 T-1/D-2 与表单点选 15 号按新行为改写）；analyze 干净。第四轮全量在跑（g270_audit/04_fulltest_91.log），一次性复查 cron g270-91-fulltest-check 定于 23:40；绿了就送 g 审查（270 整包，含 9.1）。
- 2026-12-04 00:04：g 第一轮审查总体 PASS（可发版），对话 https://gemini.google.com/app/10ad4059ddf90361 （新对话，任务模式 Hydrogen）。但 verdict 表引用的文件（core/week_index.dart、lib/src/ics/ics.dart、lib/core/day_utils.dart 等）在仓库里都不存在（lib/core、lib/src 目录本身就没有；grep weekIndexFor/resolveWeekIndex 在 lib/ 零命中）——g 是按另一个项目的文件结构编的条目，无法采信，不当修清单。唯一值得核的底层问题（非午夜 DateTime 会不会算错周次）已对照真实代码核过：WeekCalc.alignToMonday / mondayOfWeek 入口先归零到午夜，currentWeek / calculateWeekNumber 用 UTC 日历日期作差（DST 已处理），defaultStartDateFor 本身返回午夜——无 bug，本轮无代码改动。详见 g270_audit/06_g_review_verdict.md。
- 真机反馈原始记录：本旁聊 2026-12-03 18:12–18:23 四轮消息 + 截图；
  周二实验课探针：真实大连 PDF 本地跑 `PdfImport.extractAndParseWithSlots`，
  给排水专业基础实验 day=2 sec=8-11 weeks=[1,2,3,5] room=水质资源室（探针测试已删）。
