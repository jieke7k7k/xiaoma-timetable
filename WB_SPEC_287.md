# WB_SPEC_287 一键添加 HyperOS 权限引导（2.26.1）
2.26.0 真机：点添加到桌面系统弹窗未出现，落手动说明。
根因：HyperOS 需先开「创建桌面快捷方式」权限。
修：Manifest 声明 INSTALL_SHORTCUT；说明弹层加去开权限按钮，
跳 MIUI 权限编辑页（失败回退应用详情）；返回后自动重试一次。
追加：桌面切换仍不立刻变。背景 setInt setBackgroundResource 与 285
磨砂层同病，改四层背景预置 View 写死 XML 只控显隐，删 setInt。
