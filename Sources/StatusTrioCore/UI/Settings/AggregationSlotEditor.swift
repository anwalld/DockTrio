import SwiftUI

struct AggregationSlotEditor: View {
    let icon: AppStatusIcon
    let localization: Localization
    @Binding var selectedSlot: Int
    var showsPositionPicker = true
    let save: (AppStatusIcon) -> Void

    private func title(_ metric: AggregationMetric) -> String {
        localization.string(metric == .charging ? .settingsMiddleIconChargingStatus : metric.section.titleKey)
    }

    var body: some View {
        let slot = min(selectedSlot, icon.pointCount)
        let enabled = icon.metrics[slot] ?? []
        SettingsGroup {
            if showsPositionPicker {
                Picker("", selection: $selectedSlot) {
                    Text(localization.string(.menuBarEditorCenter)).tag(0)
                    ForEach(0..<icon.pointCount, id: \.self) { i in
                        Text("● \(i + 1)").tag(i + 1)
                    }
                }.pickerStyle(.segmented).labelsHidden().padding(10)

            }
            SettingsRow("desktopcomputer", title: aggregationText(localization, "系统与设备", "System & devices"),
                        subtitle: AggregationMetric.allCases.filter { enabled.contains($0) }.map { title($0) }.joined(separator: " · ")) {
                Menu(localization.string(.menuBarEditorAdd)) {
                    ForEach(AggregationMetric.allCases, id: \.self) { metric in
                        Toggle(title(metric), isOn: Binding(get: { enabled.contains(metric) }, set: { on in
                            var next = icon
                            var values = enabled
                            if on { values.insert(metric) } else { values.remove(metric) }
                            next.metrics[slot] = values.isEmpty ? nil : values
                            save(next)
                        }))
                    }
                }.fixedSize()
            }
            let order = icon.priority ?? AppCondition.allCases
            SettingsRow("arrow.up.arrow.down", title: aggregationText(localization, "状态优先级", "Status priority")) {
                Menu(order.first?.title(localization) ?? "") {
                    ForEach(order, id: \.self) { state in
                        Button(state.title(localization)) {
                            var next = icon
                            next.priority = [state] + order.filter { $0 != state }
                            save(next)
                        }
                    }
                    Divider()
                    Button(localization.string(.settingsHardwareRingReset)) {
                        var next = icon
                        next.priority = nil
                        save(next)
                    }
                }.fixedSize().help(aggregationText(localization, "选择要移到首位的状态", "Move a state to the top"))
            }
        }
    }
}
