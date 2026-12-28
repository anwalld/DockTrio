import CoreGraphics
import Foundation

/// Visual representation of the center slot in an aggregate status icon.
enum AggregateCenterVisual: Codable, Equatable, Hashable, Sendable {
    /// Filled status glyph / badge disc with explicit semantic RGBA color.
    case statusDisc(color: IconRGBA, symbolName: String?)
    /// Unknown state: centered `?` glyph (`未知: 中心用 ?`).
    case unknownQuestionMark
    /// Pure fold-only preset center mark (`纯收纳图标使用内置收纳图形`).
    case foldOnlyContainerGlyph
}

/// Visual representation of one peripheral status point (`0...6`).
enum AggregateOuterPointVisual: Codable, Equatable, Hashable, Sendable {
    /// Solid status dot with resolved semantic/custom RGBA color.
    case filled(color: IconRGBA)
    /// Hollow ring marker for unknown/unreadable state (`外围用空心标记`).
    case unknownHollow
}

/// Visual representation of the independent bottom arc (`底部: 系统权限活动`).
enum AggregateBottomActivityVisual: Codable, Equatable, Hashable, Sendable {
    case hidden
    case metric(percent: Int)
    case unreadSignal
    case unreadDots(count: Int)
    case unreadLength(count: Int, degreesPerItem: Double)
    /// The exact source count survives even when the last slot becomes a plus sign.
    case activeSources(activeCount: Int, isSaturated: Bool)
    /// Current count cannot be confirmed (`无法确认当前数量时显示不可用`, dashed/muted unavailable track, never `0` or old value).
    case unavailable
}

/// Pure value-only drawing state for an aggregate status icon.
///
/// Shared identically across Menu Bar, Dock (`DockIconRenderKey`), and Settings live previews.
/// Contains NO timestamps, app names, chat contents, or accessibility prose.
struct AggregateIconSceneState: Equatable, Hashable, Sendable {
    static let validPointCountRange: ClosedRange<Int> = 0...6
    static let footerDotLimit: Int = 99

    var style: AggregationStyle = .ring
    var showsTrack = true
    var showsCenter = true
    var valueText = ""
    var centerPercent: Int?
    let pointCount: Int
    let points: [AggregateOuterPointVisual]
    let center: AggregateCenterVisual
    let bottomActivity: AggregateBottomActivityVisual
    let badge: AggregateSharedBadge
    let slotScales: [Int: Double]
    /// Immutable snapshots supplied by the app catalog. Reuse images across frames for Dock key equality.
    let artwork: [Int: CGImage]
    /// Template alpha is tinted with the slot color. Other slots retain full-color app artwork.
    let templateSlots: Set<Int>
    let centerSizePercentage: Double?
    let footerStrokePercentage: Double?
    let activityKinds: [Set<SystemProtectionAccessKind>]

    init(
        pointCount: Int,
        points: [AggregateOuterPointVisual],
        center: AggregateCenterVisual,
        bottomActivity: AggregateBottomActivityVisual = .hidden,
        badge: AggregateSharedBadge = .none,
        slotScales: [Int: Double] = [:],
        artwork: [Int: CGImage] = [:],
        templateSlots: Set<Int> = [],
        centerSizePercentage: Double? = nil,
        footerStrokePercentage: Double? = nil,
        activityKinds: [Set<SystemProtectionAccessKind>] = []
    ) {
        let clampedCount = min(
            Self.validPointCountRange.upperBound,
            max(Self.validPointCountRange.lowerBound, pointCount)
        )
        self.pointCount = clampedCount
        if points.count >= clampedCount {
            self.points = Array(points.prefix(clampedCount))
        } else {
            self.points = points + Array(
                repeating: .unknownHollow,
                count: clampedCount - points.count
            )
        }
        self.center = center
        if case let .activeSources(count, _) = bottomActivity {
            self.activityKinds = Array(activityKinds.prefix(min(max(0, count), Self.footerDotLimit)))
        } else {
            self.activityKinds = []
        }
        self.centerSizePercentage = centerSizePercentage.map { IconCenterSizingPolicy.normalizedPercentage($0) }
        self.footerStrokePercentage = footerStrokePercentage.map {
            IconStrokeSizingPolicy.percentage(for: IconStrokeSizingPolicy.strokeScale(for: $0))
        }
        if case let .metric(percent) = bottomActivity {
            self.bottomActivity = .metric(percent: min(100, max(0, percent)))
        } else {
            self.bottomActivity = bottomActivity
        }
        self.artwork = artwork.filter { (0...clampedCount).contains($0.key) }
        self.templateSlots = templateSlots.intersection(self.artwork.keys)
        self.slotScales = slotScales.filter {
            (0...clampedCount).contains($0.key) && $0.value.isFinite
        }.mapValues { min(1.25, max(0.75, $0)) }
        self.badge = badge
    }

    static func bottomVisual(from snapshot: SystemProtectionActivitySnapshot, enabled: Bool) -> AggregateBottomActivityVisual {
        guard enabled else { return .hidden }
        switch snapshot {
        case .verified(let sources, _):
            let count = max(0, sources.count)
            return .activeSources(
                activeCount: count,
                isSaturated: count > Self.footerDotLimit
            )
        case .unavailable:
            return .unavailable
        }
    }
}

/// Preset geometry on Trio's 120-unit Y-down coordinate system (`artworkCenterX = 59.5`, `batteryCenterY = 61.487...`).
enum AggregateIconGeometry {
    static let baseCanvasSize = CGSize(width: 120, height: 120)
    static let center = CGPoint(
        x: StatusIconGeometry.artworkCenterX,
        y: StatusIconGeometry.batteryCenterY
    )

    /// Reuses Trio's circular battery ring start (`148.69°`) and full `242.62°` sweep without top gap.
    static let arcStartRadians: CGFloat = StatusIconGeometry.batteryStart
    static let arcSweepRadians: CGFloat = StatusIconGeometry.batterySweep

    /// Matches Trio's circular battery ring outer silhouette (`51.5 ± 4.0 = 55.5`) while keeping
    /// `> 3.0` canvas units border clearance at `n = 4` (`179.02°`) and clearing the top-right badge.
    static let guideRingRadius: CGFloat = 51.5
    static let guideRingStrokeWidth: CGFloat = 8.0
    static let pointOrbitRadius: CGFloat = 42.0
    static let filledPointRadius: CGFloat = 6.8
    static let hollowPointRadius: CGFloat = 5.5
    static let hollowPointStrokeWidth: CGFloat = 2.7

    static let centerDiscRadius: CGFloat = 19.5
    static let bottomArcRadius: CGFloat = 51.0
    static let bottomArcStrokeWidth: CGFloat = 7.5

    /// Y-down angles increase clockwise. A reserved bottom track keeps the legacy arc midpoints.
    static func pointAngles(
        pointCount: Int, bottomActivity: AggregateBottomActivityVisual = .unavailable
    ) -> [CGFloat] {
        guard pointCount > 0 else { return [] }
        let count = min(AggregateIconSceneState.validPointCountRange.upperBound, pointCount)
        let fullCircle = bottomActivity == .hidden
        let step = (fullCircle ? 2 * CGFloat.pi : arcSweepRadians) / CGFloat(count)
        let first = fullCircle ? -CGFloat.pi / 2 : arcStartRadians + step / 2
        return (0..<count).map { first + CGFloat($0) * step }
    }

    static func pointCenters(
        pointCount: Int, bottomActivity: AggregateBottomActivityVisual = .unavailable
    ) -> [CGPoint] {
        pointAngles(pointCount: pointCount, bottomActivity: bottomActivity).map { angle in
            CGPoint(
                x: center.x + pointOrbitRadius * cos(angle),
                y: center.y + pointOrbitRadius * sin(angle)
            )
        }
    }

    /// Keep a two-unit gap between neighbors and leave the outer four units clear at the bottom.
    /// Reserve space for the largest center glyph even when only one peripheral scale changes.
    static func artworkRadius(slot: Int, scene: AggregateIconSceneState) -> CGFloat {
        let scale = CGFloat(scene.slotScales[slot] ?? 1)
        if slot == 0 {
            if let percentage = scene.centerSizePercentage {
                // Use the same footprint for a tightly cropped template or an application disc.
                return centerDiscRadius * IconCenterSizingPolicy.drawingMultiplier(
                    percentage: percentage, referenceVisibleHeight: 2 * centerDiscRadius
                )
            }
            return scene.pointCount == 0 ? 33 * scale : min(26, 22 * scale)
        }
        let edgeLimit = baseCanvasSize.height - center.y - pointOrbitRadius - 4
        let sweep = scene.bottomActivity == .hidden ? 2 * CGFloat.pi : arcSweepRadians
        let halfStep = sweep / (2 * CGFloat(max(2, scene.pointCount)))
        let neighborLimit = pointOrbitRadius * sin(halfStep) - 1
        return min(11 * scale, edgeLimit, neighborLimit)
    }

    static let footerSweep = StatusIconGeometry.volumeArcStartAngle - StatusIconGeometry.volumeArcEndAngle

    static func footerAngles(count: Int) -> [CGFloat] {
        let slots = min(max(0, count), AggregateIconSceneState.footerDotLimit)
        let step = footerSweep / CGFloat(slots + 1)
        return (0..<slots).map { StatusIconGeometry.volumeArcStartAngle - CGFloat($0 + 1) * step }
    }

    static func unreadSweep(count: Int, degreesPerItem: Double) -> CGFloat {
        let range = AppStatusIcon.unreadDegreesRange
        let degrees = degreesPerItem.isFinite ? min(range.upperBound, max(range.lowerBound, degreesPerItem)) : 6
        return min(footerSweep, CGFloat(max(0, count)) * degrees * .pi / 180)
    }

    struct BadgeLayout: Equatable, Sendable {
        let canvasWidth: CGFloat
        let badgeRect: CGRect?
        let cornerRadius: CGFloat
        let text: String?
        let fontSize: CGFloat
    }

    /// Top-right badge layout positioned on the upper-right shoulder of the 120-unit ring so it
    /// never overlaps any of the `0...6` peripheral points and never touches the raster edge.
    static func badgeLayout(for badge: AggregateSharedBadge) -> BadgeLayout {
        switch badge {
        case .none:
            return BadgeLayout(
                canvasWidth: baseCanvasSize.width,
                badgeRect: nil,
                cornerRadius: 0,
                text: nil,
                fontSize: 0
            )
        case .dot:
            let rect = CGRect(x: 113, y: 7, width: 20, height: 20)
            return BadgeLayout(
                canvasWidth: 140,
                badgeRect: rect,
                cornerRadius: 10,
                text: nil,
                fontSize: 0
            )
        case .count(let rawTotal):
            guard rawTotal > 0 else {
                return badgeLayout(for: .none)
            }
            let label = rawTotal > 99 ? "99+" : "\(rawTotal)"
            let pillWidth: CGFloat
            switch label.count {
            case 1: pillWidth = 38
            case 2: pillWidth = 52
            default: pillWidth = 68
            }
            let rect = CGRect(x: 116, y: 8, width: pillWidth, height: 38)
            return BadgeLayout(
                canvasWidth: rect.maxX + 8,
                badgeRect: rect,
                cornerRadius: 19,
                text: label,
                fontSize: 28
            )
        }
    }

    /// Use the Dock tile margin above the glyph. The badge clears even the top-right
    /// point without translating or scaling the 120-unit artwork.
    static func dockBadgeRect(for badge: AggregateSharedBadge) -> CGRect? {
        guard let rect = badgeLayout(for: badge).badgeRect else { return nil }
        let width = rect.width * 0.55
        let height = rect.height * 0.55
        return CGRect(x: 121 - width, y: -14, width: width, height: height)
    }

    /// Point width of a menu-bar raster whose height is `iconSize` points (`120` design units tall).
    static func menuBarWidth(for iconSize: CGFloat, badge: AggregateSharedBadge) -> CGFloat {
        guard iconSize.isFinite, iconSize > 0 else { return 24 }
        let layout = badgeLayout(for: badge)
        return (iconSize * layout.canvasWidth / baseCanvasSize.height).rounded(.up)
    }
}
