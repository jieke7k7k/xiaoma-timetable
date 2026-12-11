# WB_SPEC_283 玻璃小部件加磨砂噪点纹理（2.24.2）

## 1. 背景
2.24.1 真机反馈（2026-12-12 00:20）：「磨砂质感还是有点不够」「背景都还能看清楚」。
三选一他点选「加磨砂噪点纹理，背景打散」（不选单纯加深透明度），并说「现在做」。
真模糊做不到（280 已确认：RemoteViews 读不到壁纸、无模糊接口），
用细噪点纹理打散背景轮廓模拟磨砂。

## 2. 方案候选（待 g 设计评审定）
A. layer-list：现有 shape（填充+描边+圆角）上叠一层噪点 bitmap 平铺
   （128px tile，drawable-nodpi，一份共用）。体积小（约 16KB）。
   缺点：bitmap 层是矩形，圆角外四角三角区会有 faint 噪点溢出到壁纸上。
B. 烘焙 nine-patch PNG：每档每深浅一张 .9.png（圆角+填充+描边+噪点全烘焙，
   拉伸区避开圆角），共 6 张，替换现有 6 个 XML，资源名不变。
   圆角干净；缺点：噪点 PNG 不可压缩，2x 渲染约 175KB/张、共约 1MB；
   小部件拉伸时噪点颗粒随之拉长（最大约 1.5 倍）。
倾向 B（视觉干净），体积代价可接受；g 若判 A 的四角溢出可忽略则 A 更轻。

## 3. 噪点参数（待 g 定）
细颗粒：2px 块（2x 渲染下约 1dp）；白色噪点 alpha 峰值约 14%，
黑色噪点 alpha 峰值约 10%，随机分布。三档同强度（淡档背景透得多，
噪点相对更显眼，符合磨砂预期）。深浅共用同一噪点分布逻辑。

## 4. 预览
设置页预览 mock 同步加噪点：CustomPaint 在圆角裁剪内画 seeded 伪随机噪点，
强度与桌面一致，所见即所得。

## 5. 不改
四档数值（282 定版）、描边、原版、预设存储、provider 逻辑、备份格式。
升版 2.24.2+70。

## 6. 验证
analyze 零问题；全量测试全绿；g 设计+代码审查；真机看三档磨砂感与四角。

## 7. g 设计评审结论（2026-12-12，对话 https://gemini.google.com/app/007e601b20b80060 ）
选 B 烘焙 nine-patch，弃 A（四角溢出不可接受）。参数修正全采纳：
源图 140x90dp@2x；浅白噪点峰值 9% + 黑 6%，深白 12% 无黑；
三档强度 1.0/0.7/0.4 递减；Bayer 8x8 有序抖动近似蓝噪声；
预览用同参数噪点 tile 平铺。拉伸区避开圆角与描边。

## 8. 实现记录
生成脚本 ~/workspace/goals/app/hidden_files/gen_wb283_noise.py（PIL）：
6 张 .9.png 入 drawable-xhdpi / drawable-night-xhdpi，合计约 66KB
（Bayer 结构压缩率高，远低于评审预估）；删 6 个玻璃 XML，资源名不变，
provider 不动。预览噪点 tile assets/icon/noise_light.png / noise_dark.png
（128px，1px 颗粒），设置页预览 foregroundDecoration 平铺 +
Opacity 按档强度，原版无噪点。枚举加 noiseStrength 字段。
升版 2.24.2+70。

## 9. g 代码审查（同对话）BLOCK 两条已修
1. nine-patch padding 标记会与布局 XML padding 冲突：已删右/下标记，
   内边距完全归布局 XML。
2. xhdpi 桶在 xxhdpi 设备颗粒插值模糊：主力升 xxhdpi@3x
   （420x270，圆角 48，描边 3，颗粒 3px），xhdpi@2x 保留兜底，
   两桶合计约 176KB。g 明示修后无需再审直接发版。
非阻断：预览 tile 颗粒 1px 在 Flutter 逻辑像素下即 1dp，与桌面一致，不改；
噪点盖文字保留；XML 换 PNG 零风险。
