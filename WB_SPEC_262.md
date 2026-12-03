# WB_SPEC_262：国内备用下载地址（双通道更新）

- 版本：**2.17.0+55**（跑马灯/大扫除的 2.16.0 发完之后再实现，不与 261 同批改同一份代码）
- 用户原始需求（2026-11-25 15:51–15:56）：「那国内没有 VPN 是不是更新不了」→ 决定「加一个国内能直连的备用下载地址」
- 决策（2026-11-25 16:32，他点选项「全选 A，按推荐的来」）：4 道选择题全选 A（见 §1）
- Neon 方案原文：`~/workspace/goals/app/hidden_files/neon_262_mirror.md`
- Neon 代码原文：`~/workspace/goals/app/hidden_files/neon_262_code.md`（三文件完整代码 + about_page 一行改动）
- **核对结论（2026-11-25，我亲自 diff 仓库现状核实，见 §5）：Neon 的代码不能整文件落盘，必须外科手术式合并**

## §1 四道选择题与答案（全 A）

1. **检查更新超时策略：A**——顺序尝试，GitHub raw 缩到 5 秒、失败立即切 jsDelivr（给 8 秒）。
2. **下载切源触发：A**——主源短超时（连接 10 秒、无数据卡顿 15 秒），失败立刻切 Gitee（给足 20/30 秒），不做低速自动切源。
3. **切源时 .part：A**——直接删除从头下载（防两边包不一致时跨源拼包损坏，PK 魔数查不出中间字节错位）。
4. **弹窗 UI：A**——切源时进度条下提示「主线路不可用，正在尝试备用线路…」，全部失败后点「重试」按主→备重走。

## §2 方案骨架

- channel.json 的 latest 块新增可选字段 `downloadUrlCn`（老版本 App 自动忽略，完全向后兼容）。
- 检查更新双通道：先 GitHub raw（5 秒），不通自动切 jsDelivr 镜像读同一份 channel.json（`https://cdn.jsdelivr.net/gh/jieke7k7k/xiaoma-app-channel@main/channel.json`）。
- 下载安装包双通道：先 GitHub 发布页，不通自动切 Gitee 发行版附件直链（`https://gitee.com/{用户名}/{仓库名}/releases/download/{tag}/{文件名}`，以网页复制为准）。
- 安装包放 **Gitee**（他 2026-11-25 16:11 点选定案）。腾讯云方案已排除：CVM 免费试用 2026-12-04 到期、且只有 3Mbps 带宽（70MB 包约下 3 分钟）。

## §3 代码改动（按 Neon 代码外科手术式合并，见 §5 红线）

### channel_service.dart

- `LatestInfo` 新增 `final String downloadUrlCn`，构造器可选参数默认 `''`。
- `parseChannel` 解析 `l['downloadUrlCn'] as String? ?? ''`。
- `ChannelService` 新增常量 `channelMirrorUrl`（jsDelivr 地址，见 §2）。
- `fetch()` 改为顺序遍历 `[channelUrl(5s), channelMirrorUrl(8s)]`：仅 200 且 `parseChannel(raw) != null` 才算成功并写缓存；任一环节异常静默切下一个；全部失败回退本地缓存；每次请求在 finally 中关闭 HttpClient。
- 预留可选参数 `httpClientFactory` 与 `sources`，供 flutter test 注入本地测试源。

### apk_download_service.dart

- `downloadApk()` 新增可选参数：`List<String> fallbackUrls = const []`（过滤空字符串与无效 URL）、`void Function(int sourceIndex, int totalSources)? onSourceChange`、`fallbackConnectionTimeout`（20 秒）、`fallbackIdleTimeout`（30 秒）；主源默认超时改为连接 10 秒 / 无数据卡顿 15 秒。
- 切源时先删旧 `.part` 再从头下载（3A）；用户主动取消（`cancelToken.isCancelled`）与 `FileSystemException`（空间不足）直接中止，不切源。
- 顺手修三个现有隐患：`HttpClient.idleTimeout` 是连接池空闲超时、不防下载中途假死，改对 `request.close()` 与 response 数据流加 `.timeout(...)`；镜像返回 200 text/html（风控跳登录页）时读响应头即拒绝并切源；PK 魔数校验失败时删 `.part`（现代码没删，重试会基于脏文件 Range 追加）。

### update_download_dialog.dart（及 about_page.dart 一行传参）

- `UpdateDownloadDialog` 新增可选参数 `final String? fallbackDownloadUrl`。
- `about_page.dart` 调用处（`lib/pages/about_page.dart:98`，已核实路径与调用点真实存在）在 `downloadUrl: latest.downloadUrl,` 下补一行 `fallbackDownloadUrl: latest.downloadUrlCn,`（为空自动忽略）。
- 弹窗监听 `onSourceChange`，切到备用源时更新状态文案「主线路不可用，正在尝试备用线路…」并重置进度显示；点击「重试」或「取消下载」时重置 `_usingFallback`，重试按主→备重走。

## §4 发布流程变化

1. 本地打包好最终版 `xiaoma-timetable-2.17.0-arm64.apk`（GitHub 与 Gitee 传同一份构建产物）。
2. 先传 GitHub Release，拿到 downloadUrl。
3. 打开 Gitee 对应公开仓库 → 发行版 → 新建发行版：Tag 与 GitHub 一致（如 v2.17.0），上传同一个 .apk 到发行版附件并发布。**绝不能把 APK 提交进 Gitee 的 Git 仓库（单文件上限 50MB）；必须传发行版附件（单文件上限 100MB）。**
4. 发布后复制该附件的下载链接，填入 channel.json 的 `downloadUrlCn`。
5. 更新 xiaoma-app-channel 仓库的 channel.json 并推送到 main。
6. （可选）访问一次 `https://purge.jsdelivr.net/gh/jieke7k7k/xiaoma-app-channel@main/channel.json` 触发 jsDelivr 缓存刷新。

维护提醒：Gitee 社区版单仓库附件总配额 1GB，70MB/版约 13–14 版满，每发 10 来个版本删最老的几个 Gitee 发行版附件。

## §5 核对结论：Neon 代码的三处落盘红线（diff 实测，2026-11-25）

Neon 是凭粘贴的三份文件原文凭记忆重写，**整文件替换会丢东西**，必须按下面三条外科手术式合并，只加新逻辑、不删现有成员与注释：

1. **channel_service.dart 绝对不能整文件替换**：Neon 版删掉了整套公告状态 API——`seenIds()`、`markSeen()`、`dismissedIds()`、`dismiss()`、`dismissedVersionCode()`、`dismissVersion()` 及私有 helper `_idSet`/`_addIds`。这些都是正在用的：announcements_page.dart:23 调 `markSeen`，about_page.dart:37/:223 与 week_view_page.dart:176-178/:226/:920/:933/:939 调其余五个。整文件落盘会导致这些调用点编译失败。正确做法：只加 `downloadUrlCn` 字段、`channelMirrorUrl` 常量与 `fetch()` 的源循环，保留全部现有方法。
2. **apk_download_service.dart 不能整文件替换**：Neon 版删掉了 `buildExpectedFileProviderUri(String fileName)`（供单测与校验用的 content:// URI 构造，FileProvider 的 cache-path name 必须与 `cacheSubDirName` 一致的说明也在其注释里）。`test/services/apk_download_service_test.dart:205` 在用它，删了测试编译不过。正确做法：保留该方法，只加 fallback 参数、切源循环与三处隐患修复。
3. **update_download_dialog.dart 可整文件替换**：diff 显示 Neon 版只删了空白行与注释、把 `return [` 改为 `return <Widget>[`，无任何逻辑丢失。但为保持仓库注释规矩（DeepSeek 复审 P1-3/P1-4/P1-5 的由来注释），建议仍以合并方式落盘，保留现有 `///` 注释。
4. 其余核对通过：泛型完整（`Map<String, dynamic>` 等 grep 核实无吞字）；代码未硬编码版本号 2055 与安装包名（只出现在 Neon 结尾说明里）；本地缓存文件名 builder `xiaomakebiao_v<version>.apk` 未变，那只是设备上的缓存名，不是发布附件名，无需改；about_page 调用点路径 `lib/pages/about_page.dart:98-100` 已核实真实存在。

## §6 测试计划

### 单元测试（flutter test，本地 HttpServer / Mock HttpClient，不依赖外网）

- channel_service：主源 200 合法 JSON 直接返回、不请求备用源；主源 500/超时/垃圾文本自动切备用源并更新缓存；主备全挂回退本地缓存。
- apk_download_service：主源 500 或连接失败自动切备用源、触发 `onSourceChange(1, 2)`、最终下载完成且 PK 魔数通过；主源返回 200 text/html 拒绝并切备用源；主源下到一半断开后切备用源、验证 .part 按 3A 删除重下；下载中 `cancelToken.cancel()` 立即抛取消异常、不尝试备用源；`FileSystemException` 直接失败、不尝试备用源。
- update_download_dialog（Widget 测试，真实 IO 包 `tester.runAsync`）：主源失败切备用源时 UI 出现提示文案，全部失败时显示错误并支持重试。

### 手动验证

- 黑洞地址 `https://10.255.255.1/test.apk` 模拟 GitHub 不通，点「去下载」观察自动切 Gitee 并跑完下载、调起系统安装器。
- 临时把 channelUrl 改成不可达地址，点「检查更新」，确认 5 秒左右切到 jsDelivr 拉回最新 channel.json。
- 下载中点「取消下载」确认无残留报错；切飞行模式再恢复后点「重试」，确认能正常完成。

## §7 前置动作（需要他本人做，Gitee 风控待实测）

- 开 Gitee 账号（2026-12-03 00:48 实测：建公开仓全程没出现实名认证；卡住的是账号安全评级——须先完成 2FA 或绑定可靠第三方账号（QQ/微信/GitHub 等），实名不是建仓的前置条件）。
- 建镜像仓、传一个测试附件，用无 Cookie 的 curl 验两条（Neon 明确说不保证，写代码前必须实测）：
  - `curl -IL "<直链>"`（看跳转次数与最终 Content-Type 是否二进制）
  - `curl -I -L -r 0-1023 "<直链>"`（看是否 206 + Content-Range）
- 若第一条 302 到 gitee.com/login 或返回 text/html，说明 Gitee 匿名下载已被封堵，换备用镜像（如 Cloudflare R2 / 阿里云 OSS / 蓝奏云）。
- jsDelivr 对 @main 分支缓存约 12 小时（边缘最长 24 小时），purge 对分支不保证立即生效且有频率限制；20 小时一次的静默检查通常可接受，紧急热修国内用户最多延迟半天。

## §8 已知限制

- Neon 凭记忆写的 API 名已按 §5 核对，落盘时仍以仓库源码为准；泛型尖括号已 grep 核对完整。
- Neon 主动提出可补三个文件的 flutter test 单测代码，需要时再向同一对话索取（对话 https://gemini.google.com/app/4b4b70fc77616106）。

## §9 落盘补记（2026-12-03 00:2x，小马亲手写，待 g 任务模式最高档审查）

- 落盘方式：外科手术式合并（§5 红线全守住）。channel_service.dart 保留 B18 状态锁语义（网络在锁外、写缓存重读后在锁内、_writeStateUnlocked 原子 rename）与全部公告 API；apk_download_service.dart 保留 buildExpectedFileProviderUri 与 _openHttpsResponse 手动重定向（B17 HTTPS 校验）；update_download_dialog.dart 保留 S3-5 防重入锁与 F21 进度节流（g 的 11-25 版没有这两处，整文件替换会丢，故改为合并）。
- 与 g 版有意不同两处（审查时说明）：① _parseValidUris 只认 HTTPS，g 放行了 http——本仓坚持 B17 仅 HTTPS；② fetch() 的 client 关闭用 close(force: true)，原版是普通 close()。
- 测试：channel_service_test 10/10（新增 downloadUrlCn 解析 1 + fetch 双通道 5，本地 HttpServer）；apk_download_service_test 新增 262 组 7 个（500 切源、text/html 切源、半路断开删 .part 重下、预取消不切源、空间不足不切源、PK 失败删 .part、fallbackUrls 过滤）；dialog 新增切源提示文案 1 个。三文件合计 33/33 通过；analyze 干净。
- 版本：不随代码改 pubspec，发版时再定（规格头写的 2.17.0 目标不变，与 266/动效/震动/横幅同批进下个版本）。
- 待他做的前置（§7，代码已就绪、只差这一步）：Gitee 账号实名 → 建公开镜像仓 → 发行版附件传测试 APK → curl 两条验证匿名直链与 Range/206。没这一步，检查更新能走 jsDelivr 看到新版，但下载仍只有 GitHub 主源、国内无 VPN 下不下来。
- 2026-12-03 00:22 账号注册成功：用户名 jieke7k7k、手机号 19700941572、主页 https://gitee.com/jieke7k7k（浏览器核对过“欢迎您！您已注册成功”）；密码经 Secure Vault 存好。2026-12-03 00:48 实测建公开仓 xiaoma-timetable：全程无实名步骤，卡在「帐号安全评级较低，发布公开内容前请在个人设置完成2FA设置，或绑定可靠第三方帐号」——仓库未建成；解法二选一：开 2FA（他本人用验证器 App 扫码）或绑第三方账号（GitHub/微信/QQ 等）。 2026-12-03 00:55 已解决：GitHub jieke7k7k 绑定成功（2FA 码 680300 他现发的，910744 已过期作废），公开仓 xiaoma-timetable 已建成（https://gitee.com/jieke7k7k/xiaoma-timetable，空仓）；实名从未出现。只差发行版附件传测试 APK + curl 验两条。

- g 审查 verdict PASS（2026-12-03 00:42，对话 9ac20d139b52430d）：四维度 ①④ PASS、②③ CONDITIONAL；7 条修补 2026-12-03 01:0x 全修完：①finally 关客户端改 force: true；②_openHttpsResponse 两处 drain 补 2 秒超时；③备用源失败退出时清 .part（防重试回主源跨源续传）；④_parseValidUris 补 host 校验；⑤onSourceChange 里重置 F21 节流状态；⑥「空间不足不切源」改在写盘阶段触发（.part 路径预占成目录）+ 补「中途取消不切源」「卡顿超时切源」两例；⑦补「主备全挂回退已有本地缓存」（path_provider mock + HttpOverrides.global = null 还原真 HttpClient）与「弹窗全部失败展示错误、隐藏备用线路提示并点重试重走」断言。修后三文件 37/37 全过、analyze 干净（日志 g262_audit/06_fixverify.log）；全量回归 1079/1079 全过（日志 g262_audit/06_fulltest_after_fixes.log，含 266 两条新用例与 262 四条新用例）。
- Gitee 直链实测（2026-12-03 01:00）：测试发行版 test-20261203 + 附件 2.16.2 APK 已建（先点「初始化 README」才有发行版入口，README 初始化是唯一一次 git 提交 f7b6d2b，APK 未进 git）；匿名 curl -IL 返回 200 application/zip，Content-Length 70865098 与本地文件字节数一致，文件名正确——匿名下载可用。Range 实测：服务器忽略 Range 头，GET -r 0-1023 返回 200 全量（无 Content-Range/Accept-Ranges），即断点续传在 Gitee 源上会从头重下、不会坏包（下载器收到 200 即按从头写覆盖，逻辑已覆盖）。不阻塞发版；真机验证时留意大文件从头重下的耗时。
