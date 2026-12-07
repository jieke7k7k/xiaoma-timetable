# WB_SPEC_275：一个课表一个作息（分学期作息）

## §0 背景与根因

- 2026-12-06 他切回自己的课表（大三下，浙师大）后截图：左边节次列是 14 节，10 节 16:55–17:40、13 节 20:10–20:55、还有 14 节 21:00–21:45，全是大连那套。
- 根因：作息表 `time_slots` 是全 App 共用一份（`section INTEGER PRIMARY KEY`，无 semesterId；建表注释写明"每个学期暂共用一套，阶段四多学期再评估拆分"）。2026-12-05 他重导《Whm》时，大连的 14 节直接覆盖了全局那份，切回自己的课表也跟着变成大连时间。
- 他 2026-12-06 定：一个课表一个作息，不要全局。每个学期自己存一份作息，切哪个学期就显示哪个学期的时间。《Whm》留大连 14 节，自己的课表回到浙师大默认 13 节。

## §1 方案

- 数据库升到 v8：`time_slots` 加 `semesterId INTEGER NOT NULL`，主键改为复合主键 `(semesterId, section)`，并加外键 `FOREIGN KEY (semesterId) REFERENCES semesters(id) ON DELETE CASCADE`（删学期时联同删掉该学期作息）。
- Dao：`getTimeSlots` / `updateTimeSlot` / `deleteTimeSlot` 全部改成按学期（`semesterId` 必填参数）；新增 `getTimeSlotsForSemester(semesterId)`（无记录时返回空列表，由调用方按"预设/默认"兜底，不在 Dao 里静默写默认）。
- 调用方一律以"当前学期"为准：
  - 周视图/时间轴、提醒、常驻通知、桌面小组件：读当前学期的作息。
  - 作息设置页、"增加一节/删除一节"：改当前学期的作息。
  - 导入（网页/图片/PDF/ICS）：把本次读到或选用的作息存到目标学期名下，不动其它学期。
  - 备份/恢复：按学期备份与恢复作息；老备份（全局一份）恢复时写到恢复后的当前学期。
- 兜底口径：某学期没有作息记录时，`TimeSlotsNotifier.build()` 返回浙师大默认 13 节展示（不静默写库）；第一次改动作息时，由改动方法先把整份默认作息落库（`_materializeIfEmpty`），再做单节修改，避免只写一节后其余节次丢失。`updateSlot` / `updateSlotsBatch` / `addSection` / `removeLastSection` / `applyPresetBigSections` 五处改动入口都先 materialize。
- 迁移（v7 → v8，`upgradeSchema` 内）：
  - 先建新表 `time_slots_new (semesterId, section, startTime, endTime, PRIMARY KEY (semesterId, section))`，再导数据、删旧表、改名。
  - 导数据口径：把现有一份全局作息，复制给"最近更新过课程的那个学期"（按 `courses.updatedAt` 的 MAX 取，`《Whm》` 2026-12-05 刚重导过，取到它）；其它学期不预填，首次显示走"预设/默认"兜底（浙师大默认 13 节即回到正确时间）。
  - 迁移后全局旧表不再存在；`createSchema`（新库）直接按新结构建表并给默认学期播种默认作息。

## §2 要改的文件

- `lib/database/db_helper.dart`：`_dbVersion` 7 → 8；`createSchema` 里 `time_slots` 建表改新结构并给默认学期播种；`upgradeSchema` 加 v8 分支（建新表、导数据、删旧表、改名）。
- `lib/database/dao.dart`：`getTimeSlots` / `updateTimeSlot` / `deleteTimeSlot` 改按学期；`getTimeSlots` 保留无参重载的删除（不留全局入口，避免以后又误用全局）。
- `lib/providers/providers.dart`：`TimeSlotsNotifier` 改为依赖当前学期（`build` 读当前学期；`updateSlot` / `updateSlotsBatch` / `addSection` / `deleteSection` 等全部带当前 semesterId）；切学期时失效重读。
- 导入：`import_page.dart` / `import_review_page.dart` 里写库/校准作息的调用点，全部带目标 semesterId。
- 备份：备份格式升到 v4，`timeSlots` 每条带 `semesterId`；`BackupData.timeSlots` 改为 `List<({int semesterId, TimeSlot slot})>`；恢复时按学期 id 映射写回。v3 旧备份（无 semesterId）恢复时，作息统一归到备份里的当前学期名下。
- 提醒/通知/小组件：`notification_service.dart`、`ongoing_notice_service.dart`、`widget_service.dart` 读当前学期作息。
- 作息设置页：入口不变，读写当前学期作息。
- 测试：`test/wb275_per_semester_slots_test.dart`（新建，含内存库迁移测试）。

## §3 测试计划

- 内存库迁移：v7 老库（全局大连 14 节 + 两学期课程，`《Whm》` updatedAt 最新）升到 v8 后，`《Whm》` 仍是大连 14 节，其它学期查不到记录（走兜底得浙师大默认 13 节）。
- Dao：同一 section 在两个学期可存不同时间；改 A 学期不影响 B 学期；删学期联同删作息（外键级联）。
- Provider：切学期后作息跟着变；改当前学期作息不影响另一学期。
- 导入：往 `《Whm》` 导入大连作息后，自己课表仍是浙师大默认。
- 沾边回归：全量回归全绿；analyze 干净。

## §4 边界与已知局限

- 迁移用"最近更新过课程的学期"认领旧全局作息，是启发式：若用户最近改的是自己课表的课、而全局作息其实是大连的，会认领错；认领错时重导一次该学期即可纠正（导入会按学期重写正确作息）。
- 某学期没有作息记录时不写库，只走显示兜底；只有用户在作息页动手改、或导入带了作息时才落库。
- 本批不动分隔带（午间/晚间）——分隔带已是按学期存的（`SegmentSettings`），不受影响；不动 274（274 已全绿，随本版一起发）。

## §5 红线

- 不留任何无参读/写全局作息的入口；全仓 grep `getTimeSlots()` / `updateTimeSlot(` 必须都带 semesterId。
- 迁移必须在事务内完成（`upgradeSchema` 已在事务里），中途失败整体回滚，不丢课、不丢学期。
- 不改学校预设（大连 14 节已由 273 定稿）与浙师大默认 13 节。
- 不改 274 的推算逻辑（274 已全绿，只随本版一起发，不返工）。

## §9 记录

- 2026-12-06：他定一个课表一个作息、不要全局，立项 275。
- 2026-12-07：他问"弄好没"时仍未实现，先立规格再动手。
- 2026-12-07 实现：数据库升 v8（`time_slots` 主键改 `(semesterId, section)` + 外键级联）；Dao 三方法改按学期；`TimeSlotsNotifier` 依赖当前学期 + 无记录时默认兜底 + 改动前 materialize；导入按目标学期读写；备份升 v4。定向新测 3 例 + 全量 1315 全绿、analyze 干净。修过两处回归：wb266（写库异步竞态，测试改轮询等写完再断言）、new_semester_entry/wb236（新学期无作息时周视图/作息页无节次可显示，靠 build 兜底默认修复）。
