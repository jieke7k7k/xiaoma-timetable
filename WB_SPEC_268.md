# WB_SPEC_268：新建课表流程——开学日期确认收口到核对页（方案 B）

## §0 范围与背景

- 用户原问（2026-12-03 08:31）：「现在新建课表的交互逻辑正确吗？先选开学日期再导入？这个合适吗」。
- 已读代码核实 + 发 g 评审（新对话 https://gemini.google.com/app/ff99dfa1c8fcf0ac ，Task 模式最高可用档，附件 4 个源文件）。g 结论：选目标学期前置没问题，但把「强制确认开学日期」挡在教务网页导入之前不合适；ICS 例外（解析器确需 semesterStart 换算周次）。
- 他 2026-12-03 08:43 点选方案 B（体验最优版）：除 ICS 外，导入前不再拦；开学日期收口到核对页内联展示 + 高亮提示条，点「确认导入」前一次搞定。
- 本批只做方案 B。不在本批：①新建学期表单提交时的 showSemesterStartConfirmDialog 保留（见 §2.4 原因）；②「导入完成」弹窗、同名周数检查、作息确认弹窗不动；③「导入课表 vs 新建课表」叫法统一（新建课表/新建学期/学期管理）与「新建完是死胡同」（建完不问要不要顺手导入）另立规格，不在本批改。

## §1 方案总览：新的主路径

选目标学期 → 选学校 → 登教务抓课 → 核对页一次核对完课程与开学日期 → 完成。

- 网页/图片/PDF 导入：导入前不再弹任何开学日期确认；选校器只管选学校，点完直接进教务。
- ICS 导入：唯一例外，保留 ImportPage._guardedImport 前置确认（解析器依赖 semesterStart）。
- 核对页（ImportReviewPage）顶部目标学期信息栏内联展示开学日期；教务读到当前周数且与日期算出的周数不一致时，用高亮提示条给出一键采纳；教务读不到周数时，已有日期静默展示可点改，仅「刚新建且用户未主动选过日期」时给一次轻量提示。
- 开学日期的保存收口到点「确认导入」时：以内联值（采纳提示条后的值或用户手动改过的值）为准，与 target.startDate 不同则 updateSemester。

## §2 各文件改动

### §2.1 SchoolPickerPage：删选校器弹窗

- 删除 `_showConfirmStartDateDialog` 全部代码（school_picker_page.dart 约 190-260 行）与 `_openWebImport` 里的调用分支。
- `_openWebImport` 不再等日期确认：选完学校（或手动输入网址）直接 push WebImportPage；取消死锁随之消失。
- `confirmedStartDate` 不再是「用户在选校器确认的日期」，改为「目标学期已存的开学日期」：由调用方经新增构造参数 `semesterStartDate` 传入（ImportPage 传 `target.startDateParsed`；核对页 S5 的 pickOnly 调用不传，用不到），`_openWebImport` 原样透传进 SchoolWebImportResult。选校器本身不读库（保持纯展示、测试不用搭数据库）。`if (confirmed == null) return;` 的短路陷阱（import_review_page.dart:708）因此不再触发——web 流永远有值。
- 删除 `enableStartDateConfirm` 参数，核对全部调用点：import_page（默认 true）、import_review_page.dart:641（false）、test/pages/school_picker_page_test.dart（多处 false）。pickOnly 模式（266 新增）本来就不弹窗，不动。
- 文案「将以此日期作为第 1 周周一，导入后将与教务系统当前周数核对」随弹窗一并删除，不留孤儿文案。

### §2.2 ImportPage：_guardedImport 只留给 ICS

- 四个导入入口（import_page.dart:79/88/97/106）改走：网页、图片、PDF 经 `_guardedImport` 时传 `confirmStartDate: false`；ICS 不传（默认 true）。落盘修正：`_guardedImport` 同时承载 F8 防重入锁（`_importing`），四个入口都必须经过它才能防连点并发，所以不是「绕过方法」，而是给方法加一个确认开关——只跳过日期确认，锁照走。
- `_guardedImport` 与 `_startConfirmedForId` 保留（ICS 仍在用），不删方法。`_createNewSemester` 不用补记 `_startConfirmedForId`（web 流已不经过确认分支）。
- `_openReview` 与 `_importWeb` 的 confirmedStartDate 透传不变（值现在是已存日期，见 §2.1）。
- 第一轮审查 D-3（状态失步）追加：①核对页返回后 `_openReview` 从 semestersProvider 按 id 同步最新学期到 `_target`（核对页可能改了开学日期已落库，ImportPage 手里的旧对象不能继续用，尤其二次导入 ICS 会拿旧日期解析）；②同处把 `_freshStartDatePicked` 置 null（「刚新建未选日期」只提醒一次，二次导入不重复）；③`_guardedImport` 确认分支成功后同步置 `_freshStartDatePicked = null`（ICS 前置确认过日期，不再是「新建未选日期」，核对页不应再弹轻提醒）。

### §2.3 ImportReviewPage：内联展示 + 提示条 + 保存收口

- 顶部目标学期信息栏新增一行内联展示：`开学日期：yyyy-MM-dd（周一）· 修改`。默认值 = `widget.confirmedStartDate ?? target.startDateParsed`。点「修改」开日期选择器：范围统一用表单的口径（kSemesterFirstDate 2020-01-01 至 kSemesterLastDate 2035-12-31），取代选校器旧弹窗的 selected.year ± 1 年；选后 WeekCalc.alignToMonday 对齐周一。
- 周数比对（纯函数，须可单测）：由内联日期算当前周数（用现有 WeekCalc/TermStartDateHelper），与 `widget.detectedCurrentWeek` 比对。
  - detectedCurrentWeek != null 且不一致：在内联行下方显示高亮提示条，文案「教务显示当前第 X 周，建议调整为 yyyy-mm-dd（周一）」，带 [采纳] / [保持不变] 两个动作。采纳后内联日期更新为建议日期；保持不变则内联日期不动，提示条消失，不再追问。
  - detectedCurrentWeek == null：已有日期静默展示，可点改；仅当「刚新建且用户未主动选过日期」时，在内联行下方显示一次轻量提示（非弹窗，文案如「请核对开学日期是否正确」），用户改或不改都不再追问。
- 「刚新建且未主动选过日期」的透传：`showSemesterFormDialog` 返回值改为记录 `({Semester semester, bool startDatePicked})`（startDatePicked = 用户是否在表单里主动选过日期；未选时表单内部仍按今天对齐周一落库，行为不变）。4 处调用点同步改：semester_manage_page.dart（新建/编辑两处）、import_page.dart `_createNewSemester`、week_view_page.dart `_createSemesterFromMenu`；除 import 流程外其余调用点忽略该标记。ImportPage 把它记在 state 里，经 `_openReview` 以布尔参数透传给 ImportReviewPage（参数名如 `isFreshSemesterWithoutPickedDate`）。
- 保存收口：删除导入完成后对 `_checkAndPromptTermStartDate` 的调用（import_review_page.dart:437）及该方法本身（:704 起，含 :737 的改日期弹窗）。落盘修正：`_saveStartDate`（:826）保留不删——复用它来写库（它先读最新学期再写，避免盖掉总周数补齐）。改为在 `_importAll`（确认导入的真实方法名，规格初稿误写作 `_confirmImport`）写完课程、补齐总周数、同步作息之后、弹「导入完成」之前：以内联日期为准，与 target.startDate 不同则调 `_saveStartDate`（回落路径用补齐后的总周数兜底）；相同则不写；写失败只记日志、不回滚已导入的课程。
- 目标学期横幅里的「开学」日期同步改显示内联日期（用户改过/采纳后横幅跟着变，不再与内联行打架）。
- 第一轮审查 R-1（ICS 只读）：ICS 课程的周次已在 ImportPage._importIcs 里按导入前确认的开学日期静态换算，核对页改日期会让整表周次静默错位。ICS 路径（`widget.timeBlocks.isNotEmpty`，只有 ICS 会传）在核对页只读展示开学日期，不提供「修改」（行不可点、「修改」字样隐藏）；其余来源照常可改。
- 第一轮审查 D-2：核对页手动改过日期后轻提醒消失——state 加 `_startDateModifiedInReview` 标记，`_pickStartDate` 选定后置 true，轻提醒条件追加 `&& !_startDateModifiedInReview`。
- 第一轮审查 D-4：内联日期初值归一化到周一（`WeekCalc.alignToMonday(confirmedStartDate ?? target.startDateParsed)`），历史脏数据不进 UI。
- 第一轮审查 R-2：内联日期行热区不低于 44dp（InkWell 内包 ConstrainedBox minHeight 44）。
- 不动：`导入完成` 弹窗（:379）、同名周数检查（:431 前后）、作息确认弹窗（:431）。

### §2.4 保留：新建学期表单提交时的确认弹窗

- semester_form_dialog.dart:202 的 showSemesterStartConfirmDialog 保留。原因：表单是开学日期的「设定」处，提交弹窗是唯一一次把「你没选日期，默认按今天」摆到用户面前的地方；若删掉，只手动加课、永不导入的用户将永远没人帮他核对这个默认值。核对页内联展示是「校验」处，两者职责不同。
- 后果：新建学期仍会在表单提交时确认 1 次日期 + 核对页内联展示 1 次；但导入路径上的阻塞式确认已清零（新建学期 → 立即导入：表单 1 次 + 核对页内联 0 次弹窗）。
- 第一轮审查 D-1：提交确认弹窗里改了日期也算主动选过——返回记录的 startDatePicked 为 `_startDate != null || iso != format(start)`（confirmed 与表单默认值不同即用户在弹窗里动过日期），否则新建未选日期进无周数核对页会误弹轻提醒。

## §3 边界情况（g 评审的 6 条，逐条有落点）

1. 跳过弹窗短路核对页安全网：§2.1 已处理——confirmedStartDate 改传已存日期，`if (confirmed == null) return;` 不再触发；保存收口到 _confirmImport（§2.3）。
2. 新建未选日期回落「今天」+ 教务读不到周数：§2.3 轻量提示覆盖（刚新建 + 未主动选 + 无周数时提醒一次）；用户采纳/修改/忽略后不再追问。
3. 假期/期末提前导下学期，教务周数与目标学期错位：提示条只在「教务周数与内联日期算出的周数不一致」时出现，文案写明是「建议」，用户点「保持不变」即不采纳，不强制改；核对页不因教务周数错位而拦截导入。
4. 选校器点取消死锁：§2.1 删弹窗后消失——用户可先进教务看校历/当前周数，再回核对页改日期。
5. 跨年与日期范围口径不一：§2.3 统一用表单口径 2020-01-01 至 2035-12-31；1 月 1 日对齐周一跨回上一年 12 月底时，内联展示照实显示对齐后的日期，不做额外换算。
6. 导入完成后连环弹窗：本批不动（§0）。开学日期那一环已从「导入完成后的第 4 个弹窗」挪到「确认导入前的内联提示条」，链上少一环。

## §4 测试计划

- school_picker_page_test.dart：选学校后直接进 WebImportPage（mock builder），全程无日期弹窗；手动输入网址同样；pickOnly 模式回归；删除 enableStartDateConfirm 参数后全部调用点更新。
- import_page 相关测试：网页/图片/PDF 入口不再弹 showSemesterStartConfirmDialog；ICS 入口仍弹；新建学期后立即走网页导入全程无日期弹窗。
- import_review_page 新增测试（纯函数 + widget）：
  - 内联行展示 confirmedStartDate；confirmedStartDate 为空时回落 target.startDateParsed。
  - detectedCurrentWeek 与内联日期算出的周数不一致 → 提示条出现，文案含建议日期；点采纳 → 内联日期变为建议日期；点保持不变 → 提示条消失、日期不动。
  - detectedCurrentWeek 为空 + 刚新建未选日期 → 轻量提示出现；detectedCurrentWeek 为空 + 已有日期 → 静默展示、无提示。
  - 点「确认导入」时内联日期与 target.startDate 不同 → updateSemester 被调一次；相同 → 不调。
  - 「修改」点开日期选择器，范围 2020–2035，选后对齐周一。
- 第一轮审查追加（T-1/T-2）：
  - 「点修改」用例必须点非周一（如 19 号周三）断言对齐到当周周一，并断言确认导入后写库；补 confirmedStartDate 为空回落 target.startDateParsed 的用例；补手动改日期后轻提醒消失（D-2）与 ICS 只读展示（R-1）的用例。
  - 新增 test/wb268_guarded_import_test.dart：ICS 入口弹开学日期确认（取消后停留导入页）；网页入口不弹确认、直接进选校器；图片入口不弹确认、弹出拍照/相册选择；PDF 入口不弹确认。
  - school_picker_page_test.dart 补手动输入教务网址直进网页导入、不弹日期确认的用例。
- 全量回归 + 全仓 analyze 零问题；Kotlin 不动，CI 随发版。

## §5 红线

- 不动 Course/Semester/Dao/DbHelper 模型与数据层；不动 schools.json；不动版本号/CHANGELOG；不把任何学校写死进分支。
- 不动「导入完成」弹窗、同名周数检查、作息确认弹窗。
- `_guardedImport` 与 `_startConfirmedForId` 不删（ICS 在用）；`showSemesterStartConfirmDialog` 本身不删（表单提交时与 ICS 仍在用）。
- 不新增阻塞式弹窗：核对页的日期校验只用内联展示 + 提示条/轻量提示，绝不在确认导入前再弹日期弹窗。

## §6 实施

小马写代码；g 任务模式最高档审（只读审计，格式 B verdict）；BLOCK 按清单修到 PASS；只修清单内的项，不扩写新功能。

## §9 落盘补记

（待填：g 审查 verdict、修复记录、测试结果）

### 实现记录（2026-12-03 09:0x，小马亲手写）

- 改了 6 个 lib 文件 + 4 个旧测试文件 + 1 个新测试文件（test/wb268_start_date_inline_test.dart，9 条：evaluateStartDateWeek 纯函数 3 条 + 核对页 widget 6 条）。
- §2 正文已按落盘时的四处机制偏差订正：①选校器拿已存日期走构造参数 semesterStartDate（调用方传入），不按 semesterId 读库；②_guardedImport 加 confirmStartDate 开关（只跳过日期确认，F8 防重入锁照走），不绕过方法；③_saveStartDate 保留复用，不删除；④确认导入的真实方法名是 _importAll（规格初稿误写作 _confirmImport）。
- _buildStartDateSection 的两个 TextButton 初稿用了 tapTargetSize: shrinkWrap，全量第一遍被 WB_SPEC_256 §10.6 静态红线测试抓到（全仓唯一 1 挂），已删两行，按钮改回默认触摸尺寸。

### 测试结果（真实日志）

- wb268 新测试 9/9 全过；沾边 5 个旧文件（picker、form dialog、new_semester_entry、wb264_seg4、import_target_default_new）45/45 全过；11 个改动文件 analyze No issues。
- 全量第一遍 1107/1108（仅 §10.6 shrinkWrap 1 挂）；删两行后定向 22/22；全量第二遍 **1108/1108 All tests passed**（日志 wb268_fulltest2.log，约 9 分钟）。
- 环境插曲：施工期间 VM 换机两次，sqlite3 软链丢失两次（07:39、09:32），均按老办法恢复（ln -sf + ldconfig），第二遍全量前的 19 条假失败即由此引起，与代码无关。
- g 审查：待送审（新对话、任务模式、最高可用档，只问格式 B verdict）。

### 第一轮审查 BLOCK（2026-12-03 10:43 回递，新对话 0466887a0bcfdfea，Task 模式最高可用档）

- 总体 BLOCK。四维度：①规格符合 CONDITIONAL、②日期逻辑 BLOCK、③测试真实性 CONDITIONAL、④回归与安全 BLOCK。
- 问题清单 10 条：R-1 High（ICS 核对页改日期致课表周次静默错位）、D-1/D-2/D-3 Medium（表单确认弹窗改日期后 startDatePicked 仍 false、核对页改日期后轻提醒不消失、ImportPage 返回后 _target 与 _freshStartDatePicked 失步）、T-1/T-2 Medium（「点修改」用例选周一本身致周一对齐假绿、_guardedImport 分流与选校器手动输入零测试）、S-1 Medium（diff 混入 266 S1/S5 与「暂无课程」文案改动——工作树未提交批次混在一起所致，非代码问题）、D-4/R-2 Low（初值未归一化周一、内联行热区偏矮）、T-3 Info（两项未覆盖声明，计入放行条件）。
- 逐项核过代码，R-1/D-1/D-2/D-3/D-4/R-2/T-1/T-2 全部属实；S-1 属实但只能以「复审消息里逐项列明非 268 hunks」处理，提交拆分等发版时由他定。

### 第一轮修复记录（2026-12-03 10:4x–11:0x，只修清单内）

- R-1：核对页 timeBlocks 非空（ICS）时内联行只读（onTap 置 null、「修改」隐藏）。
- D-1：semester_form_dialog 返回 startDatePicked 追加 `|| iso != format(start)`；补表单确认弹窗改日期用例（11 月 15 日周日 → 对齐 11 月 9 日周一，startDatePicked 为真）。
- D-2：新增 _startDateModifiedInReview 标记，_pickStartDate 置 true，轻提醒条件追加取反；补用例。
- D-3：_guardedImport 确认分支成功后清 _freshStartDatePicked；_openReview 返回后从 semestersProvider 同步最新 _target 并清标记。
- D-4：_startDate 初值包 WeekCalc.alignToMonday。R-2：内联行包 ConstrainedBox minHeight 44。
- T-1：「点修改」改点 19 号周三断言对齐 2026-08-17 并断言确认导入后写库；补 confirmedStartDate 为空回落用例。
- T-2：新增 test/wb268_guarded_import_test.dart（4 条：ICS 弹确认、网页/图片/PDF 不弹确认）；school_picker_page_test 补手动输入直进用例。
- 测试：沾边 5 文件 + 新文件共 36/36 全过（日志 g268_audit/02_fixverify.log）；7 文件 analyze No issues。全量回归后台重跑中（日志 g268_audit/04_fulltest.log），通过后重送同一对话复审。
- 复审消息须附 S-1 的 hunk 对照：diff 里非 268 的改动只有 266 S1/S5（PDF 探测学校、_resolveNoTimeSlots、pickOnly）与 week_view_page 文案（近期暂无课程→暂无课程），其余均为 268。

### 第二轮复审 PASS（2026-12-03 11:42 回递，同一对话 0466887a0bcfdfea，Task 模式）

- 总体 PASS。四维度：①规格符合 CONDITIONAL（S-1 待拆分提交）、②日期逻辑 PASS、③测试真实性 CONDITIONAL（N-1）、④回归与安全 PASS。第一轮 10 条逐条核验：R-1/D-1/D-2/D-3/D-4/R-2/T-1/T-2 全部修好；S-1 部分修好（待拆分提交）；T-3 沿用（发版前真机必测）。
- 新发现 N-1（Medium，测试-only）：D-1 用例把 2026-11-09 写死，2026-12-07 跨周后日历翻到 12 月、点 15 号会得到 2026-12-14，断言必挂。已核实属实（确认弹窗初值是 alignToMonday(DateTime.now())，日历按初值所在月打开）。
- N-1 修复（2026-12-03 11:4x，仅改测试）：D-1 用例改动态算——base = alignToMonday(DateTime.now())，pickedDay = base.day == 15 ? 10 : 15，expected = alignToMonday(当月 pickedDay)，断言文案与 startDate 均按 expected 动态拼。semester_form_dialog_test.dart 8/8 全过，analyze 干净。
- 268 至此：生产代码全部达标、无阻断项；剩余发版前事项：S-1 拆分提交、T-3 真机教务导入手测。
