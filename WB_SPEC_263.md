# WB_SPEC_263：OCR 只有开始时间时推断完整作息（改良版 A）

- 用户原始需求（2026-12-02）：大连海洋课表截图导入时，OCR 读不到作息时间。
- 他 2026-12-03 定：按小马推荐，走改良版 A（B 只当可选显示开关，本次不做）。
- 版本标注：并入下个版本批次（262 规格目标 2.17.0），发版时再定。

## §0 根因与范围

- 根因已定论：OCR 链路只认成对时间段（`_timeRangeReg` 要求「开始-结束」），周视图左侧只画每节开始时间 → 凑不出一节完整作息 → 回退横幅；他图二左边那列是没读到大连海洋作息后套用的浙师大默认时间。
- 本批只修 OCR 读作息这一件事：让只有开始时间的截图也能推断出完整作息。不动课程解析、不动网页导入、不动 266/262/B2/「暂无课程」文案（各自另立）。

## §1 方案（g 解法，对话 d9dcc74764c7307b，全文见 hidden_files/neon_263_ocr_times.md）

- 首选：改良版 A 为主方案。左列空间过滤 + 三级解析（成对起止 → 无横线纵向配对 → 只有开始时间时推断）+ 一键切换时长（40/45/50 分钟 chips）。既修根因，也覆盖外部截图（WakeUp、超级课程表、教务小程序）和历史截图。
- 不要只把跨大空档的节次弹出来逐节核对：只有开始时间时，分不清「40 分钟课 + 10 分钟课间」和「45 分钟课 + 5 分钟课间」——所有下课时间都是推断出来的。改为统一推断一个时长，让用户一键整体校准。
- B 不做：只对新版截的图有效；两行上下叠着的「08:00」「08:45」（中间没横线）在 ML Kit 里仍是两条独立文本行，现有成对正则匹配不上，TimeSlotsChecker 照样得改；还会挤窄节次栏。

## §2 核心算法

- 不要算「下课 = 下一节上课减 10 分钟」。从 13 个开始时间取相邻间隔 [50, 50, 50, 50, 160, 50, 50, 50, 90, 50, 50, 50]，丢掉大间隔（>75 分钟，如午休 160、晚间 90）和过小的（<35 分钟），取众数/中位数当典型周期（这里是 50），再推断课时（周期 50 → 默认 45 分钟；周期 ≥55 → 45；40–50 → 周期减 5），下课 = 上课 + 推断课时。
- 第 5 节：11:20–12:05（选 40 分钟则是 11:20–12:00），而不是错的 13:50；最后一节也能闭合。
- 加防重叠钳制（仅当下一节是短课间时，下课 > 下一节上课减 5 分钟则截到下一节上课减 5 分钟）；检测长短间隔交替，识别无横线纵向配对。

## §3 要改的文件/函数

- `lib/services/ocr_service.dart`：`recognizeAndParse` 继续把完整行给 `HeuristicParser.parse(lines)`，新增 `_extractLeftColumnLines(RecognizedText, Size)`，过滤状态栏（图片高度顶部 <5%）且只取左列（宽度左侧 <25%），按从上到下排序。
- `lib/utils/time_slots_checker.dart`：新增 `TimeSlotExtractionResult`（slots、isEstimated、inferredDurationMinutes、startTimesMinutes）与 `extractFromOcrLines(leftLines, allLines, {preferredDurationMinutes})` 跑三级流水线，另加纯函数 `rebuildSlotsWithDuration(...)`；`extractFromSectionTexts(List<String>)` 签名与行为保持不变，网页导入零回归。
- `lib/pages/import_review_page.dart`：优先级不变（教务网页节次栏 > schools.json > OCR，精确 > 推断）；推断出的 OCR 作息横幅改为「已识别上课时间，下课时间按每节 45 分钟推算」，附 [40分钟][45分钟][50分钟] ChoiceChips，点后调 `rebuildSlotsWithDuration`。
- 注意（小马 2026-11-25 已核实）：g 原文说往 `lib/models/ocr_import_result.dart` 加字段，但该文件不存在——`recognizeAndParse` 返回的是 ocr_service.dart 里的匿名记录（{List<Course> courses, List<TimeSlot> timeSlots}），字段应加在该记录上。其他文件引用（ocr_service.dart、time_slots_checker.dart、import_review_page.dart）均核实存在；核对页横幅原文在 import_review_page.dart:1167。

## §4 边界情况

- 状态栏时钟污染：空间裁剪 + 最长严格递增子序列，有效范围 06:00–23:30。
- OCR 漏识别某一节：用同行/相邻行的节次号绑定（如第 5 节还是第 5 节），只统计节次差为 1 的间隔。
- OCR 符号混淆：08：00 / 08.00 / 08;00、O→0（仅时间语境），不要匹配裸 4 位数字（如教室 1020、年份 2026）。
- 裁剪图没有节次栏：要求 ≥3 个单调时间且至少一个 35–75 分钟间隔，否则返回空、走现有「没读到」流程。
- 三档确认弹窗：OCR 开始时间与现有作息完全一致时，复用其真实时长/判为「一致」，避免误报「作息不同」。
- 网页导入只调 `extractFromSectionTexts`，不变。

## §5 测试计划

- `test/utils/time_slots_checker_test.dart`（及 OCR 服务测试）：
  - 成对格式回归（08:00-08:45、8:00~8:45、08:00–08:45，isEstimated == false）。
  - 完整 13 节只有开始时间的序列（第 5 节 12:05 不是 13:50、第 9 节 17:15、第 13 节 21:15，isEstimated == true）。
  - `rebuildSlotsWithDuration(anchors, 40)` 使第 5 节 11:20–12:00；45 分钟周期自动降到 40 分钟时长。
  - 无横线纵向配对（["1","08:00","08:45","2","08:55","09:40","3","10:00","10:45"] → 精确作息）。
  - 状态栏/正文噪声过滤（头部 14:23、中间 22:50）；缺节稳定性（删掉「4 10:30」后第 5 节仍绑定 5）。
  - 异常符号/样本过少（08：00 / 08.00 能解析；只有 2 个时间 → 空）。
- 全量回归 + analyze 零问题；小马核对：间隔算术已核实无误（第 5 节 +45 = 12:05、第 9 节 +45 = 17:15、第 13 节 +45 = 21:15，均对）；B 的暗坑属实；A 修正的理由成立。

## §6 红线

- 不动 Course/Semester/Dao/DbHelper、不动核对页既有的三档弹窗文案与作息确认流程、不动 pickPreferredSlots 优先级、不动 schools.json、不动版本号/CHANGELOG。
- 不许把「大连海洋」或任何学校名写死进分支；推断逻辑只认时间几何，不认学校。

## §7 实施

- 小马写代码，g 任务模式最高档审查（格式 B verdict 表），BLOCK 直接修到 PASS。DeepSeek 不走。
- 本规格书只待他确认后开工；确认前不动代码。
