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

## 2026-12-29 · 弹出面板实机交互与闪退复查

本节更新「独立弹出面板」的选窗阻塞。仅在后台测试直开面板时，保留用于坐标转换的透明定位窗，不把它排到屏幕上。正常菜单栏与程序坞入口不经过该测试分支。使用项目 Debug 启动器和 Computer Use 按包标识绑定，在 macOS 27.3.1 验证。

| 场景 | 结果 |
| --- | --- |
| 测试入口 | 单独启用可见 UI 的 StatusBarMemoryPressureTests.testBackgroundPanelKeepsItsPositioningWindowOffscreen 通过。面板可见且不是键窗口，定位窗不可见，关闭后定位窗已释放。 |
| 首页面板 | 基于 a92ed7c 加定位窗修复。截图确认有电池、快捷操作、网络、音量、设置、版本和更多。点击电池查看详情，返回后展开更多，取消再打开，选择退出。进程退出。截图发现设置旁仍有单独绘制的开发代号，已从底栏移除。 |
| 网络详情 | 从测试启动参数进入网络详情，截图核对吞吐量、趋势、接口统计和应用列表。点左上返回，点下载数值重新进入详情，再返回，从底栏打开设置，确认应用聚合选中。未触碰网络开关或授权。 |
| 直接切换面板 | 从顶部系统状态图标进入，点击「状态面板」后出现背景样式，仍选中应用聚合。两个 10:46 的崩溃记录均对应早期调试包 2ff037f，调用栈与 09:00 的 PopoverSectionView.groups 环境对象缺失一致。d796914 已修复该路径。 |
| 原有电量数字滑块 | 外观页从 100% 调至 120%、90%，截图可见预览数字变化，最终恢复 100%。新增圆弧入口及搜索词见[功能对照](../../../docs/status-trio-feature-comparison.zh-Hans.md)。 |

两次应用观测分别约 59 秒、80 秒，最大采样间隔约 103、213 毫秒，记录到其他进程激活 3、2 次，未观察到对应目标激活。未测键盘路由、指针、剪贴板及空间切换。这里测试的是主状态面板及其内部交互，未覆盖实际点击系统菜单栏、Dock 图标或独立聚合项开启弹窗。T17/T18 仍按[研究记录](../../../docs/menubar-folding-research.zh-Hans.md)保留原入口。

### 原路径检查版复测（3e36c40）

已在旧崩溃记录对应的临时开发包位置重新构建 DockTrio 0.1.1 检查版，未替换 Applications 内的正式包。Computer Use 截图确认面板底栏不再显示开发代号。从设置页顶部选择系统状态图标，再点「状态面板」，背景样式正常加载，进程持续运行。圆弧页新增的「电量数字/闪电大小」滑块可以调到 120%，截图已确认。随后从外观页改到 90%，只读核对开发包的 batterySymbolScale 为 0.9。

锁屏后 Computer Use 重连超时，未能再从圆弧页核对 90% 或恢复本次开发包的 100%。三个观测区间分别约 21、87、15 秒，没有观测到目标激活，但观测工具均报告目标消失而提前结束，不能覆盖间隙。重新核对启动凭证和进程时仍为同一实例。键盘路由、指针、剪贴板和空间切换未测。

基线 origin/main 为 a053a84。代码提交 3e36c40 的 bash scripts/verify-local.sh full 退出码 0。XCTest 共 5274 项，其中 111 项跳过、0 失败，Swift Testing 报告 1575 项通过。Release 编译、非 Universal 的 Ad-hoc 本地包、平台与依赖契约通过。未验证 Ventura 实机、正式签名、公证和发布。OpenSpec 仍为 9/19，不能据此宣称整体验收通过。

## 2026-12-29 · 聚合圆环与应用独立编辑页

基线为 origin/main 的 a053a84，本轮代码为 3a577ea。范围限于应用聚合的圆环样式，旧系统状态设计器、文字实例和硬件精简范围不变。

| 检查 | 结果及边界 |
| --- | --- |
| T5 同一来源复用 | AppStatusConfiguration.swift:352 使用已有 additionalPositions。AppStatusIntegrationTests.swift:511 验证保留原位置、颜色和面板成员，拒绝重复点位、签名团队不符和越界点位。 |
| T6 页面与位置 | AppGroupsSettings.swift:1346、1385、2156 由圆心和外围按钮进入独立页。底弧定位到底轨设置。空白点提供搜索，单成员直达，多成员可切换。圆环页不再重复列出所有在用成员。已移出范围的成员保留重新分配入口。 |
| T7、T8 状态与颜色 | AppStatusPresentation.swift:62 和 AppStatusMenu.swift 使用同一颜色来源。未读沿用成员颜色表内的 attention 键，不增加全局偏好。读取 Dock 角标须手动开启，应用的角标含义由该应用决定。未增加采集或权限请求。 |
| T14 搜索 | 删除已精简的 colors.group.monitor 入口。SettingsSearchIndexTests 验证 CPU 温度颜色仅指向仍存在的监控页配色组。 |
| 回归 | 首次未读颜色测试发现中心和外围仍用旧色。改为让未读参与状态排序后，已有共享点位测试发现任务失败和完成状态被覆盖。现仅在选出应用和状态后决定颜色，原测试保持不变。新增复用测试的宏展开编译错误已通过拆开修改与断言解决。最终聚焦测试通过 83 项 XCTest 和 36 项 Swift Testing。 |

实机复验步骤为新建空白聚合圆环，点「＋」选应用，核对运行和未运行颜色，开启未读后检查未读颜色，返回再点已有应用。复用另一个点位，确认原位置仍在。切换底轨、外围点数和样式，核对明暗外观、实际菜单栏与 Dock。不要把测试数据注入等同于实际读取微信未读。

实机部分通过。独立 Debug 检查版 3a577ea 以 Computer Use 进入空白圆环，截图核对中心及四个外围加号、底轨入口。点外围 1 搜索并选择微信，截图确认独立页有运行中绿色、未运行灰色。打开 Dock 角标开关后，辅助功能树显示未读消息橙色和需授权提示。未授予权限，已关闭开关。返回点「● 1 · 微信」直达原配色页，再切换状态面板，出现背景样式，切回后微信仍在。实际微信角标读取、修改颜色、不同外观和多屏未验。观测有间隙，未测键盘路由、指针、剪贴板和空间切换。

第一次 full 通过测试后，检查版与验收包并行重建 MobileBattery 的依赖，造成 OpenSSL Makefile.new 冲突。改为检查版结束后串行重跑 full。

2026-12-30 复核串行结果。3a577ea 的 full 通过，XCTest 共 5274 项，111 项跳过、0 失败，Swift Testing 通过 1577 项。Release 编译、非 Universal 的 Ad-hoc 本地包、平台与依赖检查均通过。独立检查版本地签名校验通过，原测试进程已退出。三段各 120 秒的观察均未记录激活事件，最大采样间隔约 333 毫秒。未进行 Ventura 实机、正式签名、公证或发布。T6 仍需核对逐位置颜色继承和双端实际显示，T14 仍需逐项检查继承与重置。整体保持 9/19，暂不归档。

## 0.1.2 (3) · preview · 2026-12-30

基线为 5419d97，复查 origin/main 020b8da，分叉点 a053a84。先行版不合并、不创建标签，正式源保持原样。

| 维度 | 证据与范围 |
| --- | --- |
| 完整性 | 21 条要求、25 个场景，沿用上方 T1–T19 证据。T20 的空面板实际退出和主窗口按键尚未实测，T21 的真实升级单独记录。 |
| 正确性 | AppStatusConfiguration.swift:154、312–405 和 AppStatusPresentation.swift:106、221 处理面板名单及圆环。AppStatusConfigurationTests、AggregationWorkspaceTests、SettingsTransferIconTests 覆盖隐藏、恢复、旧名单和配置传输。 |
| 一致性 | AppGroupsSettings.swift:331、510、1278 与 IconInstancesSectionView.swift:524 共用原菜单栏组件，保持共享场景。PopoverFooterView.swift:68 和 StatusPopoverView.swift:86 固定退出。SettingsWindowController.swift:424 限定本窗口快捷键。UpdaterManager.swift:80、184 和 UpdateChannel.swift 使用内置源与本机选择。 |
| 运行环境 | macOS 27.3.1，Ventura NOT RUN。未验证 Universal、Developer ID、公证或特权 Helper。 |

Computer Use 通过独立 Debug 包检查首页、空白图标、Finder 与两个图标、控制中心、时间、五个展开开关及优先级。首次截图发现原生 Menu 压缩大加号，随后改用整卡按钮。第二次对齐修订后以离屏 NSHostingView 检查 752 pt 内容宽度的深浅色布局，两栏同宽且上下对齐，优先级完整显示。离屏数据为空列表，未覆盖长列表滚动、所有窗口尺寸或最终卡片的真实点击。两个独立实例均出现前台激活，未操作正式版，未测键盘路由、指针、剪贴板和空间切换。

底栏延伸至详情页后，StatusPanelHeightCapTests.testChangingRoutesReturnsThePageToTheTop 检出 22 pt 滚动残留。滚动视图按当前宿主页标识重建后原断言通过。最终 XCTest 5274 项中跳过 111 项、失败 0 项，Swift Testing 1584 项通过。可见窗口测试未启用。

**未归档**。T1–T3、T6、T11、T13、T14、T17–T19 的未结项与补验建议见上方逐项表。T20 需在独立交互会话补验快捷键和退出。T21 需区分 Sparkle 实际安装与应用内弹窗操作。
