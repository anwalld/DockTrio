import Foundation

/// Only consume values from the existing status snapshot. No extra device readers.
enum AggregationMetric: String, Codable, CaseIterable, Sendable {
    case battery, charging, network, volume, brightness

    var section: PopupSection {
        switch self {
        case .battery, .charging: .battery
        case .network: .network
        case .volume: .volume
        case .brightness: .brightness
        }
    }

    struct Reading: Equatable, Sendable {
        let state: AppCondition
        var percent: Int?
    }

    func reading(_ snapshot: StatusSnapshot) -> Reading {
        let unavailable = Reading(state: .unknown)
        switch self {
        case .network:
            switch snapshot.connection {
            case .unknown: return unavailable
            case .offline: return Reading(state: .error)
            case .wifi, .ethernet, .other: return Reading(state: .active)
            }
        case .charging:
            guard snapshot.battery.isPresent else { return unavailable }
            return Reading(state: snapshot.battery.isCharging ? .active : .idle)
        case .battery:
            guard snapshot.battery.isPresent, let percent = snapshot.battery.rawPercentage,
                  (0...100).contains(percent) else { return unavailable }
            return Reading(state: percent <= 20 && !snapshot.battery.isConnectedToPower ? .attention : .active,
                           percent: percent)
        case .volume, .brightness:
            let value = self == .volume ? snapshot.volume.scalar : snapshot.brightness.displays.first?.scalar
            guard let value, (0...1).contains(value) else { return unavailable }
            let percent = self == .volume && snapshot.volume.isMuted ? 0 : Int((100 * value).rounded())
            return Reading(state: percent == 0 ? .idle : .active, percent: percent)
        }
    }
}

extension AppStatusIcon {
    var metricDemand: Set<AggregationMetric> {
        var result = Set(metrics.filter { (0...pointCount).contains($0.key) }.flatMap(\.value))
        if bottomSource == .battery { result.insert(.battery) }
        if bottomSource == .volume { result.insert(.volume) }
        return result
    }

    func outranks(_ observation: AppObservation, _ other: AppObservation) -> Bool {
        guard let priority, observation.condition != other.condition else { return observation.outranks(other) }
        return (priority.firstIndex(of: observation.condition) ?? priority.count)
            < (priority.firstIndex(of: other.condition) ?? priority.count)
    }
}
