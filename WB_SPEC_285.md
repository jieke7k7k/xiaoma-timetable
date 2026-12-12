# WB_SPEC_285 修复小部件切换不即时生效（2.25.1）

## 现象
2.25.0 真机（小米 14 HyperOS）：小部件删重加后按当前设置渲染，
之后设置页切玻璃/磨砂档位桌面不变，必须删重加。2.24.1/2.24.2 即时生效。

## 根因（g 分析，同对话 007e601b20b80060）
provider 每次 onUpdate 对覆盖层 ImageView 调 setImageViewResource
（nine-patch 仅 xxhdpi 桶）。HyperOS 启动器 reapply 更新包时跨包加载
该资源失败，静默放弃整个 RemoteViews 更新，连带背景与
contentDescription 一并不生效。首帧全量 inflate 走不同容错路径故能渲染。

## 修法（g 首选方案）
布局放三个 ImageView（widget_frost_light/mid/strong），src 在 XML 写死
对应 nine-patch，默认全 gone；provider 只用 setViewVisibility 控制显隐，
彻底不用 setImageViewResource。玻璃背景与 contentDescription 逻辑不动。
纯函数 frostDrawableRes 改 frostViewId（回要显示的视图 id 或 null）。
升版 2.25.1+72（修复升小号）。

## 验证
analyze 零问题、全量测试绿、Kotlin 单测同步、g 代码审查 PASS 后发版。
真机验收：不删重加，玻璃四档与磨砂四档切换即时生效。

## 附带修复（他 2026-12-13 00:39 截图指出）
周视图午间/晚间分隔带通栏直角贴边，与全屏圆角不一致。改为左右各留
3dp 缝 + AppRadii.chip(10) 圆角；分享图分隔带同步同款。
