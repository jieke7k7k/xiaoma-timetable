# WB_SPEC_288 去开权限按钮无反应修复（2.26.2）
287 把 openShortcutPermission 注册在 device 通道，Dart 误调
ongoing_course 通道，notImplemented 被 catch 吞掉，按钮无反应。
改 Dart 通道名为 com.jieke.xiaomakebiao/device。
追加：2.26.1 桌面小部件载入失败。根因：RemoteViews 不允许裸 View，
背景层改 FrameLayout（在允许列表内）。
