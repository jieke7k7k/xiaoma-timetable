# WB_SPEC_284 柔光玻璃 + 磨砂调节（目标 2.25.0+71）

## 1. 起因
2.24.2 真机验收他发截图原话：「你这是啥磨砂，太难看了，还有磨砂可以跟
玻璃质感一样调节，也可以关。图一是你的，太难看了，我要图二那种，或者
苹果那种。柔光玻璃质感」。图一：283 噪点呈可见棋盘格纱窗纹（Bayer
有序抖动排布太规律）；图二：系统日历小部件深色柔光毛玻璃（重模糊、
平滑渐变、无可见颗粒）。他问真模糊为何做不到、还有别的办法吗；三路
（读壁纸真模糊/选图模糊/柔光模拟）他选先做柔光模拟加磨砂调节，
读壁纸真模糊留作后续可选。

## 2. 需求（已确认）
- 玻璃三档改柔光玻璃：去棋盘格噪点，极细随机微粒（无可见颗粒感）+
  上亮下暗柔和渐变 + 顶部细高光，往系统日历/苹果质感靠。
- 新增「磨砂」调节预设：关闭/轻/中/强，默认中，与玻璃淡/中/浓独立
  组合；关闭回纯半透明。设置页预览同步。
- 玻璃三档透明度数值不动（浅白 25/55/85、深黑 35/65/90）。
- 原版实心不受磨砂影响（磨砂仅玻璃档生效）。
- 新功能升中号 2.25.0+71。

## 3. 实现方案（待 g 设计评审定参数）
倾向分层：底图回 282 的 shape XML（6 个）；磨砂做独立覆盖层
ImageView（布局根改 FrameLayout，覆盖层 match_parent 在内容之下），
覆盖层 nine-patch 烘焙渐变光泽+微粒+高光，每档强度一张
（轻/中/强 × 深浅 × xhdpi/xxhdpi = 12 张），provider 按
widget_frost_level 偏好 setImageViewResource / 关闭或原版时隐藏。
备选全烘焙组合 36 张，倾向分层（少重复、磨砂独立）。
微粒：真随机（非 Bayer 规律排布）、亚 dp 细颗粒、极低 alpha。
预览：渐变+微粒 tile 覆盖层按档缩放，关闭无覆盖。
存储键 widget_frost_level（off/light/mid/strong，默认 mid），不进备份。

## 4. 不改
四档数值与描边圆角、原版、预设键、备份格式、文字色与阴影、
contentDescription 档位名。

## 5. g 设计评审结论（同 283 对话）
分层覆盖确认。参数定版：光泽 alpha 浅 0.22/深 0.14，截止 38%/32%，
深色底部压暗 0.10 自 70% 渐入，顶部高光线 1dp 浅 0.45/深 0.28；
微粒真随机 1px、密度约 40%、白色提亮、alpha 上限浅 13/深 18（中档），
禁有序抖动；轻 ×0.5（高光 ×0.7），强 ×1.6（高光 ×1.3，微粒上限
浅 20/深 26）且强档加底色洗（浅白 0.12/深黑 0.15）；圆角烘进覆盖层
alpha，覆盖层不画描边、不绑点击。预览微粒整图不平铺、叠加顺序一致。
偏离一处：g 建议按尺寸档烘整图不用 nine-patch；小部件可连续缩放且
provider 拿不到精确尺寸，改 nine-patch 但拉伸区只放中部带
（纵向 45%–55%，渐变已归零处），微粒 alpha 极低拉伸不可见。
覆盖层只出 xxhdpi 桶（低密度机自动缩小），6 张约 580KB。

## 6. 实现记录
脚本 ~/workspace/goals/app/hidden_files/gen_wb284_frost.py。
底图恢复 282 六个 XML，删 283 十二张噪点 nine-patch 与预览噪点 tile；
覆盖层 course_widget_frost_{light,mid,strong}.9.png（xxhdpi + night）；
预览微粒 assets/icon/frost_grain_{light,dark}.png 整图 cover。
布局根改 FrameLayout：widget_frost ImageView 在内容之下，内层
LinearLayout 承接原 padding 与子项。provider frostDrawableRes 纯函数
（原版/关闭/未知隐藏，无键默认中）+ Kotlin 单测。Dart WidgetFrostLevel
枚举、WidgetService frostLevel/setFrostLevel、设置页「磨砂」四档行、
预览渐变+微粒覆盖（强档微粒 opacity 1 近似）。删 283 noiseStrength。
升版 2.25.0+71。
