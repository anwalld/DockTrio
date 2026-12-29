# DockTrio 0.1.1 第三方菜单栏收纳与强退恢复

**结论：T17、T18 仍受阻。** 在核对的实现里，没有一种同时做到按可信身份选择、保留系统功能和强退后无需重开就恢复。建议保留第三方原入口，禁用真实收纳，继续允许用户操作聚合入口。此状态不满足 [T17、T18](../openspec/changes/unify-app-aggregation/specs/recoverable-item-folding/spec.md) 和 [T19 同版验收](../openspec/changes/unify-app-aggregation/tasks.md#L23-L25)。以下是静态核查和实验设计，未启用私有接口、改系统偏好、操作 UI 或做故障注入。

核查基线为 DockTrio `a92ed7c09c80dfa2e53a36979165b464a6f1b0e9`，主机 `sw_vers` 为 macOS 27.3.1（26C91），`xcrun --show-sdk-version` 和 `--show-sdk-build-version` 为 27.3（26C57）。下文 Apple 头文件均相对 `xcrun --show-sdk-path`，框架路径以 `System/Library/Frameworks/` 为根。上游按提交锁定，未移植代码。

## 先区分发现、隐藏、恢复

- Apple [NSStatusBar](https://developer.apple.com/documentation/appkit/nsstatusbar) 和 `AppKit.framework/Headers/NSStatusBar.h:23–32` 提供创建和按对象移除状态项的方法，未提供按其他进程的 PID 或 bundle ID 取回其 NSStatusItem 的接口。[isVisible](https://developer.apple.com/documentation/appkit/nsstatusitem/isvisible) 属于状态项对象，可能按 autosaveName 持久化。即使被应用菜单挡住仍可能为真，不能据此判定用户点得到入口。见同目录 `NSStatusItem.h:70–76`。
- AX 能描述额外菜单栏。属性是否可写要逐对象检查，注册通知也可能返回不支持。不能从拿到 AX 元素推导出可写的隐藏开关，也不能用一次关闭通知证明整棵子菜单均已退出。见 `ApplicationServices.framework/Frameworks/HIServices.framework/Headers/` 下 `AXAttributeConstants.h:1010`、`AXUIElement.h:198–214,630–648`、`AXNotificationConstants.h:208–220`。
- SIGKILL 不可捕获或忽略（SDK `usr/include/sys/signal.h:97`）。任何只靠本进程退出回调、析构或下次启动的恢复都会留下空窗。XPC 可通知另一进程连接中断或失效，但中断后可能重连，回调间顺序无保证（`Foundation.framework/Headers/NSXPCConnection.h:104–112`）。这些通知本身既不回滚外部写入，也不能保证恢复者仍有权限。

## 已核对的机制

| 机制与一手依据 | 能做什么 | 未通过的条件 |
| --- | --- | --- |
| Ice [11edd391，ControlItem.swift 第 24–28 行](https://github.com/jordanbaird/Ice/blob/11edd39115f3f43a83ae114b5348df6a0e1741cf/Ice/MenuBar/ControlItem/ControlItem.swift#L24-L28) 和 [第 154–167 行](https://github.com/jordanbaird/Ice/blob/11edd39115f3f43a83ae114b5348df6a0e1741cf/Ice/MenuBar/ControlItem/ControlItem.swift#L154-L167)，[GPL v3 文本](https://github.com/jordanbaird/Ice/blob/11edd39115f3f43a83ae114b5348df6a0e1741cf/LICENSE) | 隐藏分区时把自己的控制项加宽到 10,000 点。 | 边界依赖排列。选中 A、C 而 B 夹在中间时，单段无法跳过 B。搬动图标另有顺序恢复问题，见[本仓旧实验第 5 节](menubar-manager-macos13-15.md)。 |
| MenuBarHider [0ccf6d1b，macOS 27+](https://github.com/happy666End/MenuBarHider/blob/0ccf6d1b2d209a199320f4164065b20e2845308e/README.md#L5-L15)，[MIT](https://github.com/happy666End/MenuBarHider/blob/0ccf6d1b2d209a199320f4164065b20e2845308e/LICENSE)，[私有断言桥接](https://github.com/happy666End/MenuBarHider/blob/0ccf6d1b2d209a199320f4164065b20e2845308e/MenuBarHider/Services/MenuBarAgentBridge.swift#L4-L40) | 用 MBAssessmentModeAssertion 限制允许显示的系统项和应用。 | [作者说明](https://github.com/happy666End/MenuBarHider/blob/0ccf6d1b2d209a199320f4164065b20e2845308e/README.md#L76-L89)明确通知中心被阻断，悬停时钟需临时解禁。单此项就不合格。原型还记录专注、正在播放和摄像头提示风险，本次未复现实测。主动释放的效果也不能证明强退恢复。 |
| 同版 MenuBarHider [偏好存储](https://github.com/happy666End/MenuBarHider/blob/0ccf6d1b2d209a199320f4164065b20e2845308e/MenuBarHider/Services/SystemTrackedApplicationsStore.swift#L76-L103)和[恢复逻辑](https://github.com/happy666End/MenuBarHider/blob/0ccf6d1b2d209a199320f4164065b20e2845308e/MenuBarHider/Services/NativeHidingEngine.swift#L70-L149) | 通过私有容器偏好接口改持久开关，先记归属，再写入、回读，恢复成功后清记录。 | [作者明确说明](https://github.com/happy666End/MenuBarHider/blob/0ccf6d1b2d209a199320f4164065b20e2845308e/README.md#L106-L125)强退须等下次启动，且共用开关的两项无法拆分。开关读回成功也尚未证明图标已重现且可操作。 |

## 最小可验证方案

依照[设计中的收纳决策](../openspec/changes/unify-app-aggregation/design.md#L26-L32)，先验证单个目标的故障恢复，再做批量操作或设置页。以下是建议，均未实现。

1. **先找恢复责任方。** 优先验证由系统按连接生命周期自动解除、仅针对一个目标且不干扰系统功能的临时限制。本次未找到符合条件的接口。若研究独立用户进程，只让它管理已验证目标，连接中断即停止新收纳并恢复。先用替身验证主进程与恢复进程分别退出、共同退出和撤权。持久开关缺少独立自动失效保证，两个进程共同退出或写权限被撤时仍会遗留，不能仅靠加一个 Helper 放行。依据见上文 SIGKILL、XPC 和偏好存储。
2. **先保住归属，再撤入口。** [原型 reconcile](../Sources/StatusTrioCore/AppStatusGroups/MenuBarFoldingPrototype.swift#L133-L211) 同时要求主图标和聚合图标可达，需改为核实至少一个实际承载入口。[releaseTarget](../Sources/StatusTrioCore/AppStatusGroups/MenuBarFoldingPrototype.swift#L283-L310) 忽略恢复返回值且无条件清状态，建议返回逐项结果，失败保留归属、可操作入口和重试信息。若用户或别的工具也写了相同的隐藏值，单看布尔值无法证明归属，未解决冲突前禁止接管。
3. **临时展开默认保持可见。** [原型展开逻辑](../Sources/StatusTrioCore/AppStatusGroups/MenuBarFoldingPrototype.swift#L225-L279) 使用代次和菜单追踪布尔值。建议逐目标记录打开的菜单与子菜单，全部关闭后重新核验身份、选择、权限和承载入口。通知不支持、状态未知或代次过期就不重收。主动隐藏前列受影响项，提供取消和恢复后隐藏，仅在另有已验证载体时允许继续收纳。故障恢复不得等对话框。见 [T18](../openspec/changes/unify-app-aggregation/specs/recoverable-item-folding/spec.md#L18-L25)。

## 验证顺序与判定

依据 [T17–T19](../openspec/changes/unify-app-aggregation/tasks.md#L23-L25) 和 [项目后台测试约束](../AGENTS.md#background-ui-testing)，在另行授权的隔离会话中逐项取证。当前 [FakeFoldingBackend](../Tests/StatusTrioCoreTests/AppStatusGroupsPrototypeTests.swift#L13) 只能验证控制逻辑。Ventura 和当前系统的以下现场项均为 **NOT RUN**。

1. 记录系统构建、签名、安装路径、权限、屏幕、各目标身份和原始顺序。准备相邻 A、B、C 和预先被其他工具隐藏的 D。只选 A、C，核对 B、D 和新启动的未选项不受影响，拒绝身份冲突和共用开关。验证时钟打开通知中心、专注、正在播放及隐私提示保持正常。
2. 分开测试正常退出、强退、撤权、菜单栏服务重启。每项从干净基线开始，记录故障发生到原入口可操作的时间及恢复者，期间不重开 DockTrio。分别覆盖写入前后、恢复中断、目标已退出、同名进程重启、他方改动。不得拉起已退出应用或覆盖其他工具决定。缺少独立恢复证据即停止启用。
3. 仅在上一步通过后测试右键单个和全部展开、嵌套菜单、延迟通知、仅 Dock、满栏、多屏和唤醒。逐一验证取消、恢复后隐藏、另有载体时继续收纳及部分恢复失败。记录真实点击结果，配置值和替身返回值均不足以验收。
