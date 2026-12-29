import SwiftUI

@MainActor
struct AppStatusPanelEditor: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var localization: Localization
    let icon: AppStatusIcon
    @Binding var options: AppStatusPanelOptions
    @Binding var magnified: Bool
    @Environment(\.openSettingsSection) private var openSettingsSection
    @Binding var selected: String?

    private func text(_ zh: String, _ en: String) -> String {
        aggregationText(localization, zh, en)
    }

    var body: some View {
        SettingsGroup(localization.string(.settingsTabPanel)) {
            SettingsRow(title: text("左键点击", "Left click")) {
                Menu(actionTitle) {
                    Button(localization.string(.settingsTabPanel)) { choose(.panel) }
                    Button(localization.string(.menuSettings)) { choose(.settings) }
                    Button(text("无动作", "No action")) { choose(.none) }
                    Menu(text("打开详情", "Open details")) {
                        ForEach([AppStatusPanelOptions.Action.battery, .wifi, .inputSource, .cpu], id: \.self) { action in
                            Button(title(for: action)) { choose(action) }
                        }
                    }
                    Menu(localization.string(.settingsPopupOrderQuickActions)) {
                        Button(title(for: .mute)) { choose(.mute) }
                        Button(title(for: .refresh)) { choose(.refresh) }
                    }
                    if !icon.members.isEmpty {
                        Divider()
                        ForEach(icon.members) { app in
                            Button(appName(app.id)) { choose(.application, app: app.id) }
                        }
                    }
                }.frame(width: SettingsMetrics.menuPickerWidth)
            }
            SettingsDivider()
            SettingsMenuRow(
                title: text("应用显示方式", "App display"), selection: $options.display,
                options: AppStatusPanelOptions.Display.allCases
            ) { mode in
                switch mode {
                case .icons: text("图标", "Icons")
                case .list: text("列表", "List")
                case .details: text("详细", "Details")
                }
            }
            SettingsDivider()
            SettingsToggleRow(symbol: "magnifyingglass.circle", tint: .purple,
                              title: text("显示放大预览", "Show magnified preview"), isOn: $magnified)
        }
        modules
        appearance
    }

    private func choose(_ action: AppStatusPanelOptions.Action, app: String? = nil) {
        var next = options
        next.action = action
        next.applicationID = app
        options = next
    }

    private func appName(_ id: String) -> String {
        store.appStatusRuntime.apps.first { $0.id == id }?.name ?? id
    }

    private var actionTitle: String { title(for: options.action) }

    private func title(for action: AppStatusPanelOptions.Action) -> String {
        switch action {
        case .battery: localization.string(.settingsPopupOrderBattery)
        case .wifi: "Wi-Fi"
        case .inputSource: localization.string(.settingsPopupOrderInputSource)
        case .cpu: "CPU"
        case .mute: localization.string(.menuBarRightClickToggleMute)
        case .refresh: localization.string(.menuBarRightClickRefreshStatus)
        case .panel: localization.string(.settingsTabPanel)
        case .settings: localization.string(.menuSettings)
        case .none: text("无动作", "No action")
        case .application: appName(options.applicationID ?? "")
        }
    }

    private var modules: some View {
        SettingsGroup(text("系统与设备模块", "System and device modules"),
                      footnote: text("拖动模块调整顺序。此处只改变当前面板，设备状态和权限由所有图标共享。",
                                     "Drag modules to reorder. Layout applies to this panel. Device state and permissions are shared.")) {
            SettingsRow(title: text("面板预览", "Panel preview")) {
                Menu(text("添加模块", "Add module")) {
                    ForEach(PopupSection.allCases) { section in
                        Button(localization.string(section.titleKey)) { add(section.rawValue) }
                    }
                    Divider()
                    Button(text("标题", "Heading")) { add("title") }
                    Button(text("分隔线", "Divider")) { add("divider") }
                }.frame(width: SettingsMetrics.menuPickerWidth)
            }
            HStack(alignment: .top, spacing: SettingsMetrics.groupSpacing) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(options.modules) { module in
                        preview(module)
                    }
                    Divider()
                    Label(localization.string(.menuSettings), systemImage: "gearshape")
                        .foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if let selected, let module = options.modules.first(where: { $0.id == selected }) {
                    editor(for: module).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, SettingsMetrics.rowPaddingH)
            .padding(.bottom, SettingsMetrics.rowPaddingV)
        }
    }

    private func add(_ kind: String) {
        var module = AppStatusPanelModule(kind)
        if kind == "title" { module.title = text("标题", "Heading") }
        options.modules.append(module)
        selected = module.id
    }

    private func preview(_ module: AppStatusPanelModule) -> some View {
        Button {
            selected = module.id
        } label: {
            HStack {
                Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                if let section = module.section {
                    Label(localization.string(section.titleKey), systemImage: section.systemImage)
                } else if module.kind == "title" {
                    Text(module.title).font(.headline).lineLimit(1)
                } else {
                    Divider().frame(maxWidth: .infinity)
                }
                Spacer(minLength: 0)
                if module.hidden { Image(systemName: "eye.slash") }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected == module.id ? Color.accentColor : Color.primary)
        .draggable(module.id)
        .dropDestination(for: String.self) { ids, _ in
            guard let source = ids.first else { return false }
            return options.move(source, to: module.id)
        }
    }

    private func binding<Value>(_ module: AppStatusPanelModule,
                                _ path: WritableKeyPath<AppStatusPanelModule, Value>) -> Binding<Value> {
        Binding(
            get: { (options.modules.first { $0.id == module.id } ?? module)[keyPath: path] },
            set: { value in
                guard let index = options.modules.firstIndex(where: { $0.id == module.id }) else { return }
                options.modules[index][keyPath: path] = value
            }
        )
    }

    private func editor(for module: AppStatusPanelModule) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if module.kind == "title" {
                TextField(text("标题", "Heading"), text: binding(module, \.title))
            }
            Text(text("当前面板", "This panel")).font(.headline)
            Toggle(text("隐藏此模块", "Hide this module"), isOn: binding(module, \.hidden))
            if module.section == .bluetooth {
                Picker(text("设备", "Devices"), selection: binding(module, \.devices)) {
                    ForEach(AppStatusPanelModule.DeviceFilter.allCases, id: \.self) { filter in
                        Text(filterName(filter)).tag(filter)
                    }
                }
                Toggle(text("隐藏电源开关", "Hide power switch"), isOn: binding(module, \.hidesPower))
            }
            if let section = module.section {
                Button(text("共享设置（影响所有图标）", "Shared settings (all icons)")) {
                    switch section {
                    case .bluetooth: openSettingsSection(.bluetooth)
                    case .network, .vpn: openSettingsSection(.network)
                    case .battery: openSettingsSection(.battery)
                    case .volume, .audioInput: openSettingsSection(.audio)
                    case .brightness: openSettingsSection(.brightness)
                    case .hardwareMonitor: openSettingsSection(.monitor)
                    case .quickActions: openSettingsSection(.keepAwake)
                    case .inputSource: openSettingsSection(.general)
                    }
                }.buttonStyle(.link)
            }
            HStack {
                ForEach([-1, 1], id: \.self) { step in
                    let index = (options.modules.firstIndex { $0.id == module.id } ?? 0) + step
                    Button {
                        guard options.modules.indices.contains(index) else { return }
                        let target = options.modules[index].id
                        options.move(module.id, to: target)
                    } label: {
                        Image(systemName: step < 0 ? "chevron.up" : "chevron.down")
                    }.disabled(!options.modules.indices.contains(index))
                }
                Button(text("移除", "Remove")) {
                    options.modules.removeAll { $0.id == module.id }
                    selected = nil
                }
            }
        }
    }

    private func filterName(_ filter: AppStatusPanelModule.DeviceFilter) -> String {
        switch filter {
        case .all: text("全部", "All")
        case .audio: text("音频设备", "Audio")
        case .mouse: text("鼠标", "Mouse")
        case .keyboard: text("键盘", "Keyboard")
        }
    }

    private var appearance: some View {
        SettingsGroup(text("当前面板外观与交互", "Panel appearance and interaction")) {
            SettingsRow(title: text("宽度", "Width")) {
                Stepper("\(options.width) pt", value: $options.width, in: 330...480, step: 10)
            }
            SettingsDivider()
            SettingsMenuRow(title: localization.string(.settingsPanelBackgroundStyle),
                            selection: Binding(get: { options.material ?? store.panelBackgroundStyle },
                                               set: { options.background = $0.rawValue }),
                            options: PanelBackgroundStyle.availableStyles) { style in
                switch style {
                case .liquidGlass: localization.string(.settingsPanelBackgroundStyleLiquidGlass)
                case .classicMaterial: localization.string(.settingsPanelBackgroundStyleClassicMaterial)
                case .solid: localization.string(.settingsPanelBackgroundStyleSolid)
                }
            }
            SettingsDivider()
            SettingsMenuRow(title: localization.string(.settingsPanelOpenAnimationTitle),
                            selection: Binding(get: { options.transition ?? store.panelOpenAnimation },
                                               set: { options.animation = $0.rawValue }),
                            options: PanelOpenAnimation.allCases) { value in
                switch value {
                case .fade: localization.string(.settingsPanelOpenAnimationFade)
                case .drop: localization.string(.settingsPanelOpenAnimationDrop)
                case .slide: localization.string(.settingsPanelOpenAnimationSlide)
                case .quick: localization.string(.settingsPanelOpenAnimationQuick)
                case .none: localization.string(.settingsPanelOpenAnimationNone)
                }
            }
            SettingsDivider()
            SettingsToggleRow(symbol: "bold", title: text("粗体文字", "Bold text"),
                              isOn: Binding(get: { options.bold ?? store.statusPanelBoldTextEnabled },
                                            set: { options.bold = $0 }))
            SettingsDivider()
            SettingsToggleRow(symbol: "slider.horizontal.3", title: text("滑块与亮度条等厚", "Match brightness slider thickness"),
                              isOn: Binding(get: { options.thickSliders ?? store.panelLevelSliderMatchesBrightnessThickness },
                                            set: { options.thickSliders = $0 }))
            SettingsDivider()
            SettingsToggleRow(symbol: "cursorarrow", title: text("悬停时打开", "Open on hover"),
                              isOn: Binding(get: { options.hover ?? store.showsPanelOnHover },
                                            set: { options.hover = $0 }))
            SettingsDivider()
            SettingsRow(title: text("恢复外观与交互默认值", "Restore appearance and interaction defaults")) {
                Button(text("恢复", "Restore")) { options.restoreAppearance() }
            }
        }
    }
}
