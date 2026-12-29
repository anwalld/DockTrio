# Status Trio 1.13.2 与 DockTrio 0.1.1 功能对照

2026-12-29。按本机原版仓库的 1.13.2 提交 `12b50094` 和 DockTrio `3e36c40` 对照。排除原版工作树内未提交的二开。按路径和文件内容比较原版 StatusTrioCore 的 726 个 Swift 文件，对照设置入口、选项过滤、运行时和更新路径。以下是确认的差异，不能由文件存在推定所有功能实机等价。路径相对 [StatusTrioCore](../Sources/StatusTrioCore)。

## 系统状态图标中缺少或受限的选项

| 原版入口 | DockTrio 现状 | 证据 |
| --- | --- | --- |
| 圆弧 → 本机硬件监控 | 不能新选硬件指标作为外环 | [AppIconRingView](../Sources/StatusTrioCore/UI/Settings/AppIconRingView.swift) 过滤 hardwareMonitor |
| 圆弧 → AirPods 不可用时的备用来源 | 不能选择硬件监控 | 同文件的 AirPodsRingFallback 过滤 |
| 中间图标 → 硬件指标 | 不出现在来源列表 | [MiddleIconSettingsGroup](../Sources/StatusTrioCore/UI/Settings/MiddleIconSettingsGroup.swift) 过滤 hardwareMetric |
| 中间图标 → 功耗 | 不出现在来源列表，充电状态与电量百分比仍保留 | 同文件过滤 power |
| 底部 → 监控指标 | 不能新选 metric 作为底部来源 | [AppIconBottomIndicatorView](../Sources/StatusTrioCore/UI/Settings/AppIconBottomIndicatorView.swift) |
| 颜色 → 系统监控及内存压力 | 颜色页没有渲染 systemMonitorGroup，原搜索目标 colors.group.monitor 缺少落点。硬件指标配色仍可从监控页改，内存压力设置依赖已选指标 | [ColorsSectionView](../Sources/StatusTrioCore/UI/Settings/ColorsSectionView.swift)、[监控页](../Sources/StatusTrioCore/UI/Settings/HardwareMonitorSectionView.swift)、[搜索](../Sources/StatusTrioCore/UI/Settings/SettingsSearchIndex.swift) |
| 系统状态面板 → 显示项目 | 无法在此处编排硬件监控行。可在监控页设置显示，聚合卡仍可添加硬件监控模块 | [PopoverSectionView](../Sources/StatusTrioCore/UI/Settings/PopoverSectionView.swift) 过滤 hardwareMonitor，[聚合卡](../Sources/StatusTrioCore/UI/Settings/AppStatusPanelEditor.swift) 枚举所有模块 |

前五项在 DockTrio 主分支的 `b7a8129`、`a053a84` 已有移除记录。本轮只列出差异，没有替用户恢复这些选择，也没有删除原有配置。

## 产品行为改变

- 原版直接打开状态面板的全局快捷键已按约定改为打开应用聚合首页，旧键位不自动转用。见 [AppEnvironment](../Sources/StatusTrioCore/App/AppEnvironment.swift)、[SettingsStore](../Sources/StatusTrioCore/Settings/SettingsStore.swift)。
- 原版运行时默认生成旧文字与圆环预设，DockTrio 默认不生成，可手动新建。见 [MenuBarInstancesRuntime.start](../Sources/StatusTrioCore/App/MenuBarInstancesRuntime.swift)。
- 正式包不提供原版匿名统计授权和设置，开发包可能仍显示。正式更新只走 DockTrio 的 GitHub 源，原版 Gitee 和代理回退不生效。见 [GeneralSectionView](../Sources/StatusTrioCore/UI/Settings/GeneralSectionView.swift)、[引导](../Sources/StatusTrioCore/UI/IconGuideOnboardingView.swift)、[UpdaterManager](../Sources/StatusTrioCore/App/UpdaterManager.swift) 和 [UpdateCycleState](../Sources/StatusTrioCore/App/UpdateCycleState.swift)。

## 入口移动或补齐

- 系统状态 → 图标设计 → 外观 → 顶部标识大小，原有电池数字尺寸范围为 90% 至 120%。本轮在圆弧 → 本机电池 → 顶部标识，以及电池设置的同组增加「电量数字/闪电大小」。两处和外观页通过同一图标的编辑上下文读写，步长 5%，沿用原来的存储、菜单栏和程序坞渲染。见 [TopMarkerScaleRow](../Sources/StatusTrioCore/UI/Settings/IconAppearanceSettingsGroup.swift)、[BatteryTopMarkersGroup](../Sources/StatusTrioCore/UI/Settings/BatteryTopMarkersGroup.swift)。
- 系统与设备、监控与数据采集、显示位置与程序坞、颜色、文字实例和分组仍可从「应用设置 → 前往设置」访问。右键快捷操作仍在应用设置。见 [目录映射](../Sources/StatusTrioCore/UI/Settings/SettingsSidebarGroup.swift) 和 [应用设置](../Sources/StatusTrioCore/UI/Settings/GeneralSectionView.swift)。
- 第三方原图标的选择性收纳是新增目标，独立恢复尚未满足要求，详见[研究记录](menubar-folding-research.zh-Hans.md)。
