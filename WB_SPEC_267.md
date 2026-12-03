# WB_SPEC_267：常驻通知锁屏折叠修法（渠道 LOW → DEFAULT + 一次性迁移）

- 用户原始问题（2026-12-03 07:59，截图）：锁屏上小马课表的通知只显示「更多通知」，不显示内容。
- 根因已亲读代码确认：常驻通知（「今日课程」id 1001、备注）走 IMPORTANCE_LOW 渠道；小米锁屏会把低重要性通知折叠成「更多通知」，点开才能看内容。课程提醒是 HIGH 渠道，不受影响。
- 他 2026-12-03 08:01 补充：小米调不了重要程度（系统设置里没有该选项）。所以手动改设置这条路不存在，只能由 App 删了旧渠道重建。
- 版本标注：并入下个版本批次（262 规格目标 2.17.0），发版时再定。

## §0 范围

- 只动两个常驻渠道（「今日课程」ongoing_course_channel、「备注」）的重要性：LOW → DEFAULT；提醒渠道（HIGH）不动；通知文案、id、ongoing、onlyAlertOnce、静默（不响铃不震动）一律不动。
- 不动 Course/Semester/Dao/DbHelper、不动核对页、不动 schools.json、不动版本号/CHANGELOG。

## §1 修法

- 新渠道重要性：Dart `_ensureNoteChannel` / `_ensureOngoingCourseChannel` 与下发详情 `_noteDetails` / `_ongoingCourseDetails` 一律改 `Importance.defaultImportance` / `Priority.defaultPriority`；原生 `OngoingCourseReceiver.kt` 的 `ensureChannel` 改 `IMPORTANCE_DEFAULT`（注释同步）。
- 重要性选 DEFAULT 不选 HIGH：DEFAULT 够让锁屏直接显示内容；HIGH 会弹横幅（2026-12-01 的横幅问题就是横幅本身惹的祸，不许重蹈）。
- 静默三层（g 第一轮 BLOCK 后补）：①两处渠道补 `playSound: false`（Dart `AndroidNotificationChannel`）/ `setSound(null, null)`（原生 `ensureChannel`）——Android 8+ 声音以渠道为准，只在下发详情里写 playSound: false 拦不住；②两处下发详情补 `silent: true`，与原生下发侧 `.setSilent(true)` 对齐；③`_noteDetails` 补 `onlyAlertOnce: true`（此前缺失）。三层都在，升 DEFAULT 也不会响、不会震动。
- 一次性迁移（老用户已有 LOW 渠道，`createNotificationChannel` 改不了已建渠道的重要性；且 Android 同 ID 删了重建会直接恢复旧设置——删渠道是软删除，所以必须换新 ID）：
  - 新 ID：`ongoing_course_channel_v2` / `note_ongoing_channel_v2`（Dart 常量与原生 `CHANNEL_ID` 逐字一致）；旧 ID 留作 `kLegacy*` 常量，只用于删除。
  - `_initialize()` 里 `_plugin.initialize` 之后、ensure() 之前跑 `_migrateChannelImportance()`（`initialize()` 全 App 只跑一次）。决策是纯函数 `planChannelMigration`（可单测）：两个旧渠道的现有重要性 → 要删的旧渠道、是否把 ongoing 开关同步关掉、备注是否保持禁用、是否写 flag。
  - 旧渠道被用户关掉（NONE）时分通道处理：今日课程通道把 App 内 ongoing 开关同步关掉（`ongoing_enabled = '0'`，与用户的选择保持一致；原生闹钟链读库看到开关关了也会停链），再删旧渠道；备注通道保持禁用（不删旧渠道、不建新渠道、不写 flag，下次启动再看——若用户日后重新打开旧渠道，再走迁移；备注没有 App 内开关，不能删了就找不回来）。
  - 原生防复活守卫：`OngoingCourseReceiver.refreshAndReschedule` 开头先查旧渠道是否 NONE，是则不建 v2 渠道、不发通知、直接停链——否则升级后尚未打开 App 时后台闹钟会抢先复活通知。
  - 删完（且没有备注通道保持禁用）写 flag `notification_channel_importance_migrated = '1'`（app_settings）；删渠道会连带取消该渠道的常驻通知，下一轮 refresh() 会在新渠道上重发。
  - 全部异常内部捕获：迁移失败最多是旧渠道维持 LOW，绝不拖垮启动；flag 未写则下次启动重试。

## §2 测试计划

- 新增 `test/wb267_channel_importance_test.dart`：纯函数 `shouldMigrateChannelImportance` 7 条（新装不删、NONE 不动、LOW 删、MIN 删、DEFAULT 不动、HIGH 不动、已迁移过不再删）+ 新旧渠道 ID 断言 1 组（新 ID 必须是 v2、旧 ID 保留作删除用，防同 ID 重建回退）+ 纯函数 `planChannelMigration` 7 条（两旧渠道都不存在、今日课程关掉、备注关掉、两个都关掉、两个都是 LOW、今日课程已是 DEFAULT、今日课程关掉且备注是 LOW）。`_initialize()` → 迁移 → ensure 的联动（插件方法通道）单测覆盖不到，由代码走查 + g 审查 + 真机验证。
- 全量回归 + analyze 零问题。
- 真机必测（§6）：升级后打开 App，锁屏直接显示常驻通知内容（不再是「更多通知」）；常驻通知仍不响铃不震动；之前关掉常驻通知开关的用户，升级后通知仍是关着的（迁移不复活被关掉的渠道——此项须真机验，单测只覆盖了判定函数）；提醒（HIGH）行为不变。

## §3 实施

- 小马写代码，g 任务模式最高档审查（格式 B verdict 表），BLOCK 直接修到 PASS。DeepSeek 不走。

## §9 落盘补记

### 第一轮 g 审查 BLOCK（2026-12-03 08:15，对话 4a875b7b17b9846e，Task 模式最高可用档 Neon——最高档「代码和复杂工作 4 Carbon」带锁需 US$99.99/月，未获授权未升级）
- 总体 BLOCK，四维度：①③ BLOCK/CONDITIONAL、④ BLOCK。g 指出的 2 个真问题，小马逐项拿代码/官方文档核过属实：
  1. 同 ID 删渠道重建无效（致命）：Android 官方 `deleteNotificationChannel` 文档原文——同 ID 重建会直接 un-delete 旧渠道并恢复删除前全部设置（含 IMPORTANCE_LOW）；另有 AOSP 源码与多份文档佐证。原方案（同 ID 删了重建）会静默失效，锁屏仍折叠。
  2. 升 DEFAULT 后会响铃（高风险）：Android 8+ 声音以渠道为准，下发详情里的 playSound: false 拦不住；且旧代码两处渠道都没传 playSound，原生也没调 setSound(null, null)，`_noteDetails` 还缺 onlyAlertOnce。叠加 rescheduleAll 每次先 cancelAll 再重建，每次启动/改备注/改提醒都会响一声。
- 其余 4 项（注释失实 2 处、通知 id 归位常量区、测试与验证补齐）一并修了。6 项修复清单见 g 回递原文（`g267_audit/`），只修清单内的项，未扩写新功能。
- 修复（2026-12-03 08:2x）：新 channelId v2（Dart 与原生逐字一致）+ 删旧渠道；NONE 防复活（跳过且不写 flag，下次启动重试）；两处渠道补 playSound: false；原生补 setSound(null, null)；两处详情补 silent: true；`_noteDetails` 补 onlyAlertOnce: true；注释修正（备注渠道 doc 的 low、迁移 doc 的 flag 口径）；`kOngoingCourseNotificationId` 归位常量区；ongoing_notice_service.dart:23 与 notification_service.dart:11 的旧渠道 id 注释同步改 v2。
- 修复后测试：wb267 8 条 + ongoing_notice 10 条 + B2 3 条 = 21/21 全过（日志 `g267_audit/04_test_after_fix.log`）；analyze 干净（`g267_audit/05_analyze_after_fix.log`）；第二轮 diff `g267_audit/06_diff_round2.txt`。全量回归与 g 第二轮重审进行中，出结果后补记。
- 附：第一轮审查前全量回归 1089/1089 全过（日志 `b2_fulltest_after267.log`，含 B2 3 条 + 267 首版 7 条），验证的是修复前代码，修复后须重跑。

### 第二轮 g 审查 BLOCK（2026-12-03 08:27，对话 4a875b7b17b9846e，Task 模式最高可用档 Neon）
- 总体 BLOCK，四维度：①③④ CONDITIONAL、② BLOCK。第一轮的静默三层、新 ID、注释均已确认修完；唯一未闭环的是 NONE 防复活：迁移遇到旧渠道 NONE 时只跳过删除、不写 flag，但 `_initialize()` 紧接着无条件调 ensure 建出默认开启的 v2 渠道并往里发通知——此前关掉旧渠道的老用户升级后会立刻复活，且系统设置里出现两个同名渠道。另：原生闹钟在用户尚未打开 App 时也可能抢先建 v2 复活。
- 小马的判断：g 是对的，我第一轮的 flag 重试设计只推迟了删除，没拦住 v2 的创建——注释承诺了「绝不复活」，代码没兑现。
- 修复（2026-12-03 08:3x，按 g 清单的二选一、今日课程走「彻底切干净」方案、备注走「按注释」方案）：①新增纯函数 `planChannelMigration`（两个旧渠道重要性 → 删哪些旧渠道 / 是否同步关 ongoing 开关 / 备注是否保持禁用 / 是否写 flag），`_migrateChannelImportance` 只负责执行计划；②今日课程旧渠道 NONE → 同步 `ongoing_enabled = '0'` 再删旧渠道；③备注旧渠道 NONE → 进程内 `_noteChannelDisabledByUser` 置 true，`_ensureNoteChannel` 与 `refreshNoteNotice` 都跳过（后者顺手清残留），不删旧渠道、不写 flag，下次启动再看；④原生 `OngoingCourseReceiver.refreshAndReschedule` 开头加 `isLegacyChannelDisabled` 守卫（旧渠道 NONE 时不建 v2、不发通知、直接停链）+ `LEGACY_CHANNEL_ID` 常量。
- 修复后测试：wb267 15 条 + ongoing_notice 10 条 + B2 3 条 = 28/28 全过（日志 `g267_audit/07_test_after_fix2.log`）；analyze 干净（`g267_audit/08_analyze_after_fix2.log`）；第三轮 diff `g267_audit/09_diff_round3.txt`（只含 267 的三个文件，B2 改动另在 265 名下，不再混进本批 diff）。全量回归与 g 第三轮重审进行中，出结果后补记。
- 附：修复前全量回归 1090/1090 全过（日志 `b2_fulltest_after267fix.log`，含 B2 3 条 + 267 第二版 8 条），验证的是修复前代码，修复后须重跑。

### 第三轮 g 审查 PASS（2026-12-03 08:39，对话 4a875b7b17b9846e，Task 模式最高可用档 Neon）
- 总体 PASS（可发版），四维度：①②④ PASS、③ CONDITIONAL（待全量回归/全仓 analyze/CI/真机收口）。无剩余代码级 BLOCK 项。
- g 逐项核对：planChannelMigration 四路决策准确；今日课程 NONE 先写 ongoing_enabled='0' 再删旧渠道、二次启动不误覆写；备注 NONE 置标记、跳过建渠道与下发、不删不写 flag；原生守卫在 refreshAndReschedule 开头、读库之前；flag 与异常路径正确；isLegacyChannelDisabled 对 API<26/空 manager/旧渠道不存在均安全返回 false。
- 门禁收口（2026-12-03 08:3x–08:4x）：全量回归 1097/1097 全过（日志 `b2_fulltest_after267fix2.log`，含 wb267 15 条）；全仓 analyze 初跑 1 个 info 级问题——`test/wb264_seg1_test.dart:2` 多余的 `dart:typed_data` 导入（264 旧文件、与 267 无关，git 确认未改动过），已删 1 行，复跑 analyze 零问题（日志 `g267_audit/10_full_analyze.log`），该文件 16/16 仍全过。剩余门禁：CI（Kotlin 编译，发版推 main 时）与真机必测（锁屏展示、不响铃不震动、两通道 NONE 不复活、提醒 HIGH 不变）。
- 267 代码已全部完成并通过审查，待发版批次决定（发版时机仍悬置：07:33 的选项至今未点）。
