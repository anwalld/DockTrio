# DockTrio 0.1.1（2）验收记录

基线为 anwalld/DockTrio 其主分支的 a053a84。清单勾选表示对应实现及自动化检查，现场验收单列。当前仅适合草稿审查，暂不归档、合并或发布。

| 维度 | 结论 |
| --- | --- |
| 完整性 | 五份规格覆盖 19 条要求。9 项已实现，10 项尚有差距，见[任务清单](tasks.md) |
| 正确性 | 每个任务的实现、自动化覆盖或待验证情形见下表。测试替身不能证明真实设备行为 |
| 一致性 | 复用 AppKit 设置窗口、共享图标场景和系统快照。旧系统图标、文字与圆环保留专用编辑器 |
| 移除与重命名 | 无已归档规格的删除或重命名 |

## 要求与证据

源码相对 Sources/StatusTrioCore，测试相对 Tests/StatusTrioCoreTests。未勾选任务按 CRITICAL 跟进，现场覆盖不足按 WARNING 跟进。

| 任务 | 实现或待办 |
| --- | --- |
| T1 | UI/Settings/SettingsView.swift、AppGroupsSettings.swift 提供三项侧栏、隐藏区和预览排序。旧实例仍需统一卡片操作，补全键盘与辅助功能验收 |
| T2 | AppStatusGroups/AggregationWorkspace.swift、AppGroupsSettings.swift 提供空白、预设及隐藏副本。旧文字、圆环仍受原实例数量限制 |
| T3 | Settings/SettingsStore.swift、AppStatusGroups/AppStatusMenu.swift 和 AggregationWorkspaceTests 覆盖最后入口、Dock 单独保留、右键删除、导入。未验证屏幕空间不足及切换期间的物理可操作性 |
| T4 | App/AppEnvironment.swift 唯一快捷键打开聚合首页。StatusPanelShortcutTests 检查旧绑定不会自动转用，SettingsNavigationModelTests 检查回首页 |
| T5 | AppStatusConfigurationTests、AggregationWorkspaceTests 覆盖跨图复用、分离面板成员、同应用多位置及缩减位置 |
| T6 | AppStatusGroups/AggregateIconRenderer.swift、IconSurfaceIntegrationTests 覆盖共享场景。尚缺逐位置颜色继承和预览命中区域的实机对照 |
| T7 | AppStatusGroups/AggregationMetric.swift、AggregationWorkspaceTests 覆盖快照、同位状态优先级及未知值 |
| T8 | AppStatusIntegrationTests.sharedAppClearDoesNotLeakAcrossOtherSources、AggregationWorkspaceTests 覆盖独立角标与跨图清除。真实 Dock 读取需另测权限 |
| T9 | AppStatusIntegrationTests.batterySubscriptionIsSharedUntilLastVisibleSurfaceLeaves 覆盖三个图标共享订阅及最后释放。未测实机能耗 |
| T10 | UI/Settings/AppStatusPanelEditor.swift 提供模块拖动和编辑。AppStatusPanelOptionsTests 覆盖重复蓝牙模块独立筛选、隐藏及序列化 |
| T11 | UI/StatusPopoverView.swift、BluetoothStatusView.swift 复用系统控制。蓝牙当前按类别筛选，未实现逐个设备的独立顺序 |
| T12 | AppStatusGroups/AppStatusMenu.swift 使用三种显示方式，点击只调用打开程序，底栏独立于可编辑模块。未实际启动 Clash |
| T13 | AppStatusMenu.swift、UI/StatusBarController.swift、App/AppDelegate.swift 接入单面板与 Dock。仍需独立详情位置和多屏恢复验收 |
| T14 | UI/Settings/SettingsSearchIndex.swift 及其测试覆盖图标、模块和共享设置搜索。仍需逐项检查所有外观默认值继承与重置 |
| T15 | Settings/AggregationMigrationBackup.swift、AggregationTransfer.swift、SettingsTransferIconTests 覆盖升级前备份、单图新增隐藏副本、排除收纳意愿及撤销。备份还原须在加载设置前执行 |
| T16 | AggregationWorkspaceTests 覆盖选择性复制、四级重置及身份与面板保留。AppGroupsSettings.swift 提交前确认并复查原配置 |
| T17 | BLOCKED。AppStatusGroups/MenuBarFoldingPrototype.swift 中，控制中心偏好写入在强退后无法独立恢复，分隔条会误伤未选项目。须先验证可按身份隔离且独立恢复的后端 |
| T18 | BLOCKED。T17 未满足，保留原入口并解释原因。未接入实际临时展开、恢复前选择和故障恢复，不能将原型测试视为验收 |
| T19 | 同版交付条件未满足。需完成以上缺口以及跨系统、权限、能耗与异常恢复验收 |

## 验证范围

- PASS · 在干净提交 `f16f0b9` 执行 `bash scripts/verify-local.sh release`，退出码 0。XCTest 共 5,271 项，跳过 110 项，零失败。Swift Testing 通过 1,575 项。未开启可见 UI 测试。覆盖设置、传输、角标、生命周期、菜单栏和程序坞共享场景、Wi-Fi 对齐、定位搜索及配置目录。
- PASS · Release 编译、arm64 Ad-hoc 验证包、最低系统版本 13.0 和 SDK 27.3 静态检查、Helper、依赖及离线发布模拟。签名阶段通过 APP_OUTPUT_PATH 将临时包放在同步目录外，避免 Finder 元数据被重写。MobileBattery 按清单的六个固定提交从本地源码重建，未更改代理或跳过校验。
- 已处理 · 缺电池样本、面板顺序、旧版品牌断言、异步角标测试轮询超时、Helper 测试标识和离线更新样本。保留真实空频道，发布时仍要求精确版本匹配。
- macOS 27.3.1 首次检查 · 后台启动 PASS，当次交互 BLOCKED。开发包路径含符号链接，启动器首次未通过路径检查，使用规范化路径经同一工具 reuse 核实进程、启动参数及提交。前台处于登录窗口，仅观测到隔离实例有窗口，未发送交互。约 23 秒目标观测期内未观察到激活或前台切换，退出测试实例结束观测，未覆盖完整 120 秒。键盘路由、指针、剪贴板和空间切换未测。
- NOT RUN · Ventura 运行、两端实机视觉和交互、真实权限、设备、功耗、第三方收纳与强退恢复、Universal、正式签名、公证及发布。不得据此标记同版验收通过。

## 2026-12-29 · Computer Use 截图复验

在 macOS 27.3.1 通过项目启动器底层工具绑定独立 Debug 包 `f16f0b9`（0.1.1，构建 2）。使用 Computer Use 的应用窗口截图和辅助功能控件操作。首次检查的交互阻塞已部分解除。

| 路径 | 观察结果 |
| --- | --- |
| 引导 → 调整外观 → 应用聚合 | 截图可见应用聚合、应用设置、关于三项侧栏，右侧有系统状态卡片、新建入口和顶部预览。卡片与更多按钮没有重叠 |
| 仅剩系统状态 → 更多 | 辅助功能树显示隐藏选项禁用并提示「至少保留一个可见入口」。程序坞选项可用，未实际切换 |
| 新建聚合图标 → 空白图标 → 图标设计 | 截图可见圆环、独立图标、纯文字、图标与文字四种样式及空白预览 |
| 同一图标 → 状态面板 | 切换后截图可见左键点击、应用显示方式、系统与设备模块、添加模块及当前面板外观与交互。删除本次创建的空白测试图标后，确认回到单卡首页 |

**待修**：系统状态卡片的「更多 → 状态面板」仍跳到「应用设置」，与新图标的页内编辑不同。顶部仍称「主图标」，菜单栏显示开关沿用「显示额外圆环图标」，删除操作仍称「删除分组」。这些差异涉及 T1、T3 和 T14。

**证据范围**：仅核对上述窗口和菜单。实际菜单栏、Dock、真实设备控制与强退恢复仍未验证。完成引导仅影响开发实例，未开启匿名数据分享。约 106 秒目标观测期间系统报告三次其他进程激活，未观测到开发实例激活。退出该实例后结束观测。未测键盘路由、指针、剪贴板及空间切换。

## 2026-12-29 · 多卡、重启和最后入口复验

同一隔离开发版，使用 Computer Use 窗口截图、辅助功能控件及只读开发版偏好交叉检查。下表补充前一轮的未测项。

| 场景 | 实测结果 |
| --- | --- |
| T1 切换和排序 | 在电池卡 #2 与网络卡 #3 之间切换，保留「状态面板」分类。点击 #2 的向右箭头，预览和首页同时变为系统卡在前、#2 在后，隐藏的 #3 仍在隐藏区。未测拖动和系统菜单栏实际排序 |
| T3 仅剩程序坞 | 指定 #2 为程序坞图标，只有它出现程序坞背景选项。依次关闭三张卡的菜单栏显示，#2 仍在显示区。「在程序坞显示图标」和「删除分组」均禁用，提示「至少保留一个可见入口」 |
| T3 恢复 | 重新显示 #2 和系统卡后，#2 的关闭和删除选项恢复可用。关闭程序坞、清理测试卡后，唯一系统卡的隐藏选项再次禁用。只验证设置层防护，未验证切换瞬间、菜单栏拥挤时的真实可点击性 |
| T6 四种样式 | 外圈关闭后依次切换独立图标、纯文字、图标与文字，再回圆环。文字和图文预览显示 100%，回到圆环后外圈仍关闭，底轨仍是电池 |
| T10 面板独立 | #2 从 330 调到 340 pt，加入音量后保留电池。新建 #3 仍是 330 pt，只有网络模块 |
| T16 复制和取消 | #3 只复制 #2 的面板外观后宽度为 340 pt，仍只有网络。重启后两张卡的宽度、模块及各自外圈开关均保留。隐藏 #3 后再次选择整图重置，确认框点名 #3，取消后仍可从隐藏区打开，网络和 340 pt 均保留 |

**截图发现**：仅剩程序坞时，总体预览只剩深浅色按钮，卡片的「显示位置与程序坞」换行。独立图标样式选择器靠左，其他样式居中，切换时位置跳动。前一轮的系统卡路由和旧文案仍待修。

**清理和观测**：按确认框中的编号依次移除本轮 #3、#2。开发版偏好中聚合列表为空，系统图标可见，程序坞关闭，下一编号为 4。原测试进程已退出。分段采样未观察到目标激活，程序坞关闭前后 activationPolicy 从 0 变为 1。观测有间隙，未测键盘路由、指针、剪贴板及空间切换。策略值和设置窗口截图不能证明真实程序坞图像或点击路径。

## 2026-12-29 · 独立弹出面板

原测试进程退出后，同包另一个进程缺少测试启动标识，未接管或关闭。使用独立 Bundle ID 从 `2ccc6b4` 构建 Debug 0.1.1（2），与上次完整检查仅有文档差异。

- PASS（窗口创建） · 通过项目后台启动器分别打开默认状态面板和网络详情。窗口观测到默认面板 330 × 312 pt、网络详情 330 × 454 pt，位置均为 (570, 40)，各自另有 1 × 1 pt 窗口。两次观测约 21 秒和 18 秒，未记录激活事件，两次均已核对身份后退出。
- BLOCKED（内容和交互） · Computer Use 分别按包标识和路径绑定，仅返回空白小图和无内容的窗口节点，无法选中面板本体。窗口尺寸变化只能证明有对应窗口，无法核实模块内容、裁切、固定底栏及交互。后台直开也未经过真实菜单栏或 Dock 点击。
- NOT RUN · 本机运行的是 macOS 27.3.1，未在 Ventura 或多屏环境复验。未变更系统权限、连接真实外设、启动第三方应用或做功耗对照。T17、T18 缺少可安全独立恢复的实现，无法实测强退恢复。以上结果不改变 T19 的未通过结论。

## 2026-12-29 · 界面修复复验

以下结果更新前两轮的界面问题，范围限于 macOS 27.3.1 隔离 Debug 设置窗口。

- 系统卡路由 · 首次改为页内打开后，实测触发崩溃。崩溃栈指向直接访问 `PopoverSectionView.groups` 时缺少 SwiftUI 本地化环境。`d796914` 改为嵌入完整视图，补充 `SettingsViewTests.testStatusElementPanesRenderWithoutCrashing` 的系统卡面板路径。Computer Use 截图确认「更多 → 状态面板」留在应用聚合，展示背景样式、打开动画及显示项目，返回可回到首页。
- 程序坞预览 · 首页和顶部使用同一份可见图标列表。`AppStatusSearchTests.testPreviewIncludesDockOnlyTargetsOnceAndExcludesHiddenIcons` 覆盖系统卡、聚合卡、同时显示和隐藏。仅程序坞时重启，顶部仍有系统图标，关闭入口仍禁用。恢复菜单栏后可关闭程序坞。
- 卡片和样式 · 仅缩短徽标文案时仍会换行。`266b000` 调整自适应列宽后，同一 1000 × 664 pt 窗口截图确认「系统状态」「程序坞」和尺寸同排。独立图标样式选择器居中。菜单显示「在菜单栏显示」，移除确认框显示「移除图标 #1」。测试卡已移除。
- 观测边界 · Computer Use 重连期间有观测间隙。分段采样未发现绑定目标激活，其他进程有激活事件。早期崩溃后另有同包新进程，未沿用旧测试凭证操作或关闭该进程。未测键盘路由、指针、剪贴板和空间切换。
- 剩余限制 · 未解决独立弹出面板截图选窗、真实菜单栏与 Dock 点击及跨系统等现场覆盖问题。现有收纳候选机制分别影响系统功能、无法强退恢复或无法按应用选择，继续保留原入口。T17、T18、T19 仍未通过。
- 最终复查 · `64f0381` 截图确认尺寸来源为「系统状态」，圆环和独立图标的选择器位置一致。再次从系统卡进入面板，辅助功能树显示应用聚合仍选中、状态面板值为 1、背景样式已加载。清理 #2 并退出后只读检查确认聚合卡数量为零，系统卡可见，程序坞关闭。
- 本轮验证 · 最终代码的 quick 聚焦检查通过 102 项 XCTest 和 37 项 Swift Testing，覆盖设置渲染、聚合和原型、搜索、图标双端及 Wi-Fi 对齐。docs 和 OpenSpec 严格检查通过。本轮未重跑全量 release，前文完整检查仅对应历史提交。
