# WB_SPEC_271：2.18.1（周视图 14 行 bug、巨名课拆分、同名弹窗换主次、总周数每次导入都自动算）

## §0 背景（2026-12-04 他真机反馈，2.18.0 已装）

他导入《Whm》（大连海洋吴浩铭课表，28 门、51 排课节次，开学 2026-09-01（周二），共 20 周）后反馈四件事。
已逐项核实：
- 课程数据干净：课程列表 28 门、最多 12 节（他两遍确认）；重启 App 后仍 14 行（排除运行时旧状态）；
  导入落库后确实 reload 了 coursesProvider（import_review_page.dart:387）；作息表实为 14 条
  （12 大连 + 13/14 残留——TimeSlotsChecker.compare 只比对 incoming 的节次，current 多出的
  节次不进 diff，所以“作息时间一致”弹窗不代表作息表只有 12 节；merged 保留未读到的节次）。
- 14 行与代码口径矛盾：effectiveSectionCount(slots=14, courses max 12) 应得 12，
  实际 14 行。根因未找到，须本地复现定位（本规格 §1）。
- 总周数：270 的自动算只在刚新建学期时跑（import_page.dart:572 `_freshStartDatePicked != null`），
  导进已有《Whm》不走这条，总周数一直是创建时默认 20（§4）。

## §1 14 行 bug：本地复现定位后修（根因待定）

- 复现：写 widget 测试，按真实场景泵周视图——作息 14 条（大连 12 节 + 浙师大 13/14 节残留）、
  课程 28 门最多 12 节——断言行数为 12。复现测试 2/2 全过（行数口径本身没错），
  真因由他发的 JSON 备份定位（见下）。
- 真因（2026-12-04 13:31 他发的 JSON 备份证实）：《Whm》28 门里有 7 门幽灵课
  （id 106-112，名『实践课程：泵与泵站课程设计王晶(共1周)/16周;』，周一到周日
  各一门，全是第 15 节、周次 [1,16]）。教务页底部“实践课程”备注行被解析器当成
  7 门真课；effectiveSectionCount 取 maxEnd=15 钳到作息 14 条 → 14 行；幽灵课
  第 15 节超出作息、又只在 1/16 周，网格里永远不显示。复现测试已证明有课时
  行数口径本身没错（wb271_section_count_repro_test 2/2 全过）。
- 修法：(A) 解析器过滤掉这种实践课程备注行，不再生成幽灵课（§2 的拆分修法
  覆盖同一处分块逻辑，见 §2）；(B) effectiveSectionCount 忽略超出作息表的课
  （endSection > slots.length 的不参与 maxEnd），defense in depth，已在库里的
  幽灵课不再撑行数；(C) 已在库里的 7 门幽灵课由他手动删（课程列表里按长名找），
  不删也行，修完它们不影响行数。
- 不改行数口径本身（仍按当前学期最晚结束节次，270 §2.1），不动导出图（保持满格）。
- 红线：不许把行数写死、不许按显示周改口径（他未确认按显示周算；按显示周是另一回事，见 §7）。

## §2 巨名课拆分：网页解析器按「课名+⊙N周」拆一格多课

- 根因（已读码证实）：周四 3-4 节一个格子里三门课（分别只在第 6 / 9 / 13 周上），格子文本
  没断开（单行），_splitBlocks 分块逻辑没拆开：整段成一个块，b.name 为空 → _blockToCourse
  兜底取详情文本周次之前的部分当课名 → 整段变课名；周次把 6、9、13 全收了；
  ScheduleDetailParser.parseDetail 在这段 dense 文本里认不出键值/裸值 → 老师、教室均为 null。
- 修法：WebScheduleParser 分块时按「课名 + ⊙N周」边界拆这种一格多课的格子（每段以课名起、
  以 ⊙N周为锚点），拆出的每门课分别走 _blockToCourse；老师/教室顺带从每段里抓出
  （文本里确实有：宛立/朱永英/刘晶茹；獐211/獐204/獐106；校区黑石礁校区）。
- 测试：构造一格三课的格子文本（取他截图里的真实文本脱敏后作固件），断言拆成 3 门、
  每门课名/周次/老师/教室都对；既有 266/269 解析测试全过。

## §3 同名周数弹窗换主次

- 现状：showAppConfirmDialog（import_review_page.dart:836-843），confirmLabel「自动统一」
  是实色主按钮，cancelLabel「保持不变」是文字按钮；点「自动统一」无二次确认就把没课的
  周也加上（幽灵课），他 2026-12-04 11:22 说“用户很容易点自动统一啊”，点选换主次。
- 改法：「保持不变」做实色主按钮，「自动统一」降成普通文字按钮；文案加风险提醒
  （自动统一会把同名各排课的周次并成最长集合，没课的周也会出现这门课）。
- 只改按钮主次与文案，不改自动统一本身的写库逻辑（事务批量 updateCourse 仍按原口径）。

## §4 总周数：每次导入都按解析课表自动算（现有学期也适用）

- 现状：import_page.dart:572 只在 `_freshStartDatePicked != null`（刚新建学期）且
  courses 非空时算 detectedTotalWeeks(courses)，与 target.totalWeeks 不同才 updateSemester。
- 改法：每次进 _openReview（courses 非空）都算；detected > 0 且与目标学期 totalWeeks 不同
  → 同样走 updateSemester 写库（复用 270 的同一段代码，只是放宽条件）。
  《Whm》会按课表里最晚的周次自动算出（不再是默认 20）。
- 注意：detectedTotalWeeks = 全部课程周次的最大值（import_page.dart:39-47），口径不动；
  手动在学期表单里改过的总周数，下次导入时若与解析结果不同仍会被覆盖（与 270 新建学期的
  行为一致，他已认可该口径）。

## §5 测试计划

- 新建 test/wb271_section_count_repro_test.dart（§1 复现，widget 级泵周视图断言行数）。
- 新建/扩充 web 解析器测试（§2 一格三课固件）。
- 同名弹窗测试：断言主按钮是「保持不变」（§3）。
- 总周数测试：已有学期导入后 totalWeeks 被改成解析最大值（§4）。
- 全量回归 + 全仓 analyze 干净后送 g 审。

## §6 红线

- 不动 270 行数口径与导出满格；不动 Course/Dao 模型；不动 _formatWeeks/formatInconsistentWeeks；
  不动 compare/merged 合并口径；g 的代码不经自查不落盘；跳过复审须在发版汇报如实说明。
- 写入链路六条（全角方括号转义、heredoc 存代码、python 三引号嵌套、泛型尖括号核对、
  bytes 字面量禁非 ASCII、子串替换缩进陷阱）照旧。

## §7 未做（另议）

- 按显示周算行数：他未点确认，不进本批。若 §1 复现证明真机数据另有 14 节课，再议。

## §9 实施记录

- 2026-12-04 13:20 他确认开工（widget-b938d5f7）。规格先行，代码随后。
- 2026-12-04 13:2x 复现测试 wb271_section_count_repro_test 新建，2/2 通过（按真实
  场景泵周视图只到 12 节）；结论：行数口径与接线没问题，真因在手机真实数据。
- 2026-12-04 13:31 他发来 JSON 备份，真因定位：7 门幽灵课（§1）。
- 2026-12-04 15:20 一次性 cron 复查，代码未动（只规格+真因+复现测试）；已向他汇报。
- 2026-12-04 16:05 他问「还么开始？」；16:05–16:20 四件全部落盘：
  - §1(A)：`_noteLabelRe`（实践课程/实习/毕业设计/毕业论文 + ：）过滤备注行，
    `_blockToCourse` 名字定稿后即判；§1(B)：`effectiveSectionCount` 忽略
    endSection > slots.length 的课。
  - §2：`_splitBlocks` 后 `_splitDenseBlocks` 按 ⊙ 锚点拆块（名字取锚点前最后
    一个分隔段，分隔符为斜杠/分号/方括号调标记）；`_blockToCourse` 名字兜底
    在 ⊙/单周前截断；`_extractDenseRoomTeacher` 兜底抓教室/老师（锚点后
    「校区教室老师」结构）；行循环把行尾节次 `rowEnd` 传给 `_blockToCourse`，
    文本没写节次时默认占整行（以前默认 end=start，会把两节课算成一节）。
  - §3：`showAppConfirmDialog` 换主次（保持不变=confirm 实色主按钮，
    自动统一=cancel 文字按钮）+ 风险文案；写库逻辑不动。
  - §4：`_openReview` 去掉 `_freshStartDatePicked != null` 条件，每次导入都算。
  - 探针结论：`ScheduleDetailParser.parseDetail` 对密集段教室/老师全是 null，
    所以 §2 必须有 `_extractDenseRoomTeacher` 兜底（已实测 5 段全 null）。
  - 新测试 3 个文件共 10 条：wb271_section_count_repro_test（+2 条 §1B 纯函数）、
    wb271_web_parser_split_test（4 条：巨名格/单 ⊙/渔业简史/备注行过滤）、
    wb271_same_name_popup_test（2 条 widget：主次+风险文案、点自动统一并周）。
    定向 10/10 全过；全仓 analyze No issues。
  - §4 无直接 widget 测试：`_openReview` 是 ImportPage 私有方法，测试文件调不到；
    `detectedTotalWeeks` 纯函数已有 270 测试覆盖；§4 只改了一个条件，以
    代码核对 + 全量回归验证。
  - 注意：`_importAll` 里已有 `_extendTotalWeeks`（默认开）只补“超出”不缩短；
    §4 的 _openReview 是唯一会把总周数往小调的地方（20→15），两者不冲突。
- 2026-12-04 16:58 g 第一轮审查 BLOCK（对话 fdc2983399c75f63，他电脑 Chrome、jieke 号、
  任务模式、Hydrogen；记录见 g271_audit/06_g_review_verdict.md）：
  总体「不能发版」。解析/行数 PASS；规格/总周数/测试/回归 CONDITIONAL；弹窗行为 BLOCK。
  BLOCK（已亲读代码核实属实）：showAppConfirmDialog 返回 Future<bool?>，
  barrierDismissible 默认 true，点遮罩/返回键关闭返回 null；原代码 if (keep == true) return;
  让 null 穿透进统一写库——关掉弹窗反而会把周次并掉。
  修复（按「BLOCK 直接修到 PASS」规矩，不等他确认）：
  ① if (keep != false) return;——只有明确点「自动统一」才写库；
  ② 补 null 关闭用例（点遮罩关弹窗，库里周次原样）；
  ③ 建议 1 的钳制顺手修：detectedMax.clamp(1, 30)；
  ④ 建议 3 顺手修：备注行不过 errors（!_noteLabelRe.hasMatch(b.name)）；
  ⑤ 建议 4 顺手补：解析器第 2、3 用例加 start/end 断言。
  未修：建议 1 后半「进核对页前即写库」（改动较大，记后续项）；建议 2（正则边角，
  启发式兜底的边界，记入已知局限）。
  修复后定向 11/11 全过、analyze 干净；全量回归已重跑（/tmp/full271b.log），
  绿了直接重送 g 复审（按他「直接送 g」新规矩）。
- 2026-12-04 17:2x g 第二轮复审 CONDITIONAL PASS（同一对话 fdc2983399c75f63，云端 E2；
  他电脑 Chrome 从定时任务里打不开，故走云端备选；记录见 g271_audit/10_g_review_round2.md）：
  代码层面已无任何 BLOCK 项；规格/解析/行数/弹窗四项 PASS；总周数/测试/回归三项
  CONDITIONAL（§4 无直接测试、真机与 Kotlin/CI 待跑）。g 纠正：08_analyze_fix.log 是
  5 个改动文件的针对性 analyze（非全仓），已补跑全仓 analyze（No issues，16.9s）。
  后续项：_openReview 提前写库时机（记后续）、正则边角（已知局限）。按「测试+审查+CI
  都绿就直接发」规矩提交推送，CI 绿了走发版；真机实测请他装好 2.18.1 后做。
