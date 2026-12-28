import CoreGraphics
import Foundation
import Testing
@testable import StatusTrioCore

struct AppStatusArtworkTests {
    private typealias Geometry = AggregateIconGeometry
    private let green = AggregateBuiltInPalette.activeGreen

    private func glyph() throws -> CGImage {
        let ctx = try #require(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8,
                                         bytesPerRow: 128, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(red: 1, green: 0, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        return try #require(ctx.makeImage())
    }

    private func render(_ scene: AggregateIconSceneState, height: CGFloat = 120) throws -> CGImage {
        try #require(AggregateIconRenderer.renderMenuBarCGImage(
            scene: scene, iconPointHeight: height, scale: 1, appearance: .light
        ))
    }

    // Compare every magenta artwork pixel in absolute coordinates, independent of badge canvas width.
    private func ink(_ image: CGImage) throws -> Set<Int> {
        let data = try #require(image.dataProvider?.data)
        let bytes = try #require(CFDataGetBytePtr(data))
        var mask = Set<Int>()
        for y in 0..<image.height {
            for x in 0..<image.width {
                let i = y * image.bytesPerRow + x * 4
                if bytes[i] > 160 && bytes[i + 1] < 100 && bytes[i + 2] > 160 {
                    mask.insert(y * 1024 + x)
                }
            }
        }
        return mask
    }

    @Test func fullCircleAndReservedTrack() throws {
        for n in 0...6 {
            let angles = Geometry.pointAngles(pointCount: n, bottomActivity: .hidden)
            #expect(angles.count == n)
            for (i, angle) in angles.enumerated() {
                let target = -CGFloat.pi / 2 + CGFloat(i) * 2 * CGFloat.pi / CGFloat(n)
                #expect(abs(angle - target) < 0.00001)
            }
            let reserved: [AggregateBottomActivityVisual] = [
                .activeSources(activeCount: 0, isSaturated: false), .metric(percent: 0), .metric(percent: 100)
            ]
            for track in reserved {
                #expect(Geometry.pointAngles(pointCount: n, bottomActivity: track)
                        == Geometry.pointAngles(pointCount: n, bottomActivity: .unavailable))
            }
        }
        func bottomPixel(_ track: AggregateBottomActivityVisual) throws -> UInt8 {
            let image = try render(.init(pointCount: 0, points: [], center: .unknownQuestionMark, bottomActivity: track))
            let data = try #require(image.dataProvider?.data)
            let bytes = try #require(CFDataGetBytePtr(data))
            return bytes[113 * image.bytesPerRow + 59 * 4 + 3]
        }
        #expect(try bottomPixel(.hidden) > 0)
        #expect(try bottomPixel(.activeSources(activeCount: 0, isSaturated: false)) == 0)
        #expect(try bottomPixel(.metric(percent: 0)) < 100)
        #expect(try bottomPixel(.metric(percent: 100)) > 200)
    }

    @MainActor @Test func badgePreservesArtworkOnBothSurfaces() throws {
        let image = try glyph()
        for n in 0...6 {
            let artwork = Dictionary(uniqueKeysWithValues: (0...n).map { ($0, image) })
            let scales = artwork.mapValues { _ in 1.25 }
            var menu = Set<Int>()
            var dock = Set<Int>()
            let badges: [AggregateSharedBadge] = [.none, .dot, .count(rawTotal: 42), .count(rawTotal: 123)]
            for badge in badges {
                let scene = AggregateIconSceneState(
                    pointCount: n, points: Array(repeating: .filled(color: green), count: n),
                    center: .statusDisc(color: green, symbolName: nil), badge: badge,
                    slotScales: scales, artwork: artwork
                )
                let menuInk = try ink(render(scene))
                let tile = try #require(DockIconRenderer.tileImage(
                    scene: .init(aggregate: scene), backgroundStyle: .light, pixelLength: 128
                ))
                let dockInk = try ink(tile)
                if badge == .none {
                    menu = menuInk
                    dock = dockInk
                    #expect(!dock.isEmpty)
                    #expect(try !ink(render(scene, height: 16)).isEmpty)
                    let centers = [Geometry.center] + Geometry.pointCenters(pointCount: n, bottomActivity: .hidden)
                    for c in centers {
                        #expect(menu.contains(Int(c.y) * 1024 + Int(c.x)))
                    }
                } else {
                    #expect(menu == menuInk)
                    #expect(dock == dockInk)
                }
            }
        }
    }

    @Test func independentScaleAndUnknownFallback() throws {
        let image = try glyph()
        func mask(_ scales: [Int: Double], unknown: Bool = false) throws -> Set<Int> {
            let scene = AggregateIconSceneState(
                pointCount: 1, points: [unknown ? .unknownHollow : .filled(color: green)],
                center: unknown ? .unknownQuestionMark : .statusDisc(color: green, symbolName: nil),
                slotScales: scales, artwork: [0: image, 1: image]
            )
            return try ink(render(scene))
        }
        let base = try mask([:])
        let larger = try mask([0: 1.25])
        let smaller = try mask([1: 0.75])
        #expect(larger.count > base.count && smaller.count < base.count)
        #expect(larger.symmetricDifference(base).allSatisfy { $0 / 1024 > 32 })
        #expect(smaller.symmetricDifference(base).allSatisfy { $0 / 1024 < 32 })
        #expect(try mask([0: 10]) == larger)
        #expect(try mask([:], unknown: true).isEmpty)
    }

    @MainActor @Test func sharedSizingAcrossSurfaces() throws {
        let image = try glyph()
        for n in [0, 6] {
            var previousMenu = 0
            var previousDock = 0
            for percentage in [1.0, 1.4, 1.75, 1.8] {
                let scene = AggregateIconSceneState(
                    pointCount: n, points: [], center: .statusDisc(color: green, symbolName: nil),
                    slotScales: [0: 1.25], artwork: [0: image], centerSizePercentage: percentage
                )
                let diameter = Geometry.artworkRadius(slot: 0, scene: scene) * 2
                #expect(abs(diameter - IconCenterSizingPolicy.baselineVisibleHeight * percentage) < 0.001)
                let tile = try #require(DockIconRenderer.tileImage(
                    scene: .init(aggregate: scene), backgroundStyle: .light, pixelLength: 256
                ))
                let menu = try ink(render(scene)).count
                let dock = try ink(tile).count
                #expect(menu > previousMenu)
                #expect(dock > previousDock)
                previousMenu = menu
                previousDock = dock
            }
        }
    }

    @MainActor @Test func sharedFooterSizing() throws {
        let tracks: [AggregateBottomActivityVisual] = [
            .hidden, .unavailable, .metric(percent: 0), .metric(percent: 75),
            .activeSources(activeCount: 7, isSaturated: false), .unreadSignal, .unreadDots(count: 5),
            .unreadLength(count: 3, degreesPerItem: 6)
        ]
        for track in tracks {
            var menu = Set<Data>()
            var dock = Set<Data>()
            var scenes = Set<AggregateIconSceneState>()
            for percentage in [0.8, 1.0, 1.2] {
                let scene = AggregateIconSceneState(
                    pointCount: 0, points: [], center: .foldOnlyContainerGlyph,
                    bottomActivity: track, centerSizePercentage: 1, footerStrokePercentage: percentage
                )
                scenes.insert(scene)
                let tile = try #require(DockIconRenderer.tileImage(
                    scene: .init(aggregate: scene), backgroundStyle: .light, pixelLength: 256
                ))
                let raster = try render(scene)
                menu.insert(try #require(raster.dataProvider?.data) as Data)
                dock.insert(try #require(tile.dataProvider?.data) as Data)
            }
            #expect(scenes.count == 3)
            #expect(menu.count == (track == .hidden ? 1 : 3))
            #expect(dock.count == (track == .hidden ? 1 : 3))
        }
    }

    @Test func equalFooterSpacingAndBoundedOverflow() {
        for n in 1...99 {
            let angles = Geometry.footerAngles(count: n)
            #expect(angles.count == n)
            let bounds = [StatusIconGeometry.volumeArcStartAngle] + angles + [StatusIconGeometry.volumeArcEndAngle]
            for (left, right) in zip(bounds, bounds.dropFirst()) {
                #expect(abs(left - right - Geometry.footerSweep / CGFloat(n + 1)) < 0.000001)
            }
        }
        #expect(Geometry.footerAngles(count: 0).isEmpty)
        #expect(Geometry.footerAngles(count: Int.max).count == 99)
        #expect(Geometry.unreadSweep(count: Int.max, degreesPerItem: 30) == Geometry.footerSweep)
        #expect(abs(Geometry.unreadSweep(count: 3, degreesPerItem: 6) - .pi / 10) < 0.000001)
    }

    @MainActor @Test func activityUsesLinearLightAndInvalidatesBothSurfaces() throws {
        typealias Palette = AggregateBuiltInPalette
        #expect(Palette.activityColor([]) == Palette.notRunning)
        #expect(Palette.activityColor([.unknownActivity]) == Palette.notRunning)
        #expect(Palette.activityColor([.microphone]) == Palette.inProgressYellow)
        #expect(Palette.activityColor([.eventTap]) == Palette.systemBlue)
        #expect(Palette.activityColor([.accessibilityActivity]) == Palette.systemBlue)
        let blend = Palette.activityColor([.eventTap, .microphone])
        #expect(abs(blend.red - 0.735357) < 0.00001)
        #expect(abs(blend.blue - 0.735357) < 0.00001)

        var icon = AppStatusIcon(id: UUID(), number: 1, pointCount: 0, members: [])
        icon.bottomSource = .activity
        var keys = Set<DockIconRenderKey>()
        var menu = Set<Data>()
        var dock = Set<Data>()
        let permissions: [Set<SystemProtectionAccessKind>] = [[.eventTap], [.microphone], [.microphone, .eventTap]]
        for kinds in permissions {
            let app = SystemProtectionActiveSource(identityKey: "one", bundleIdentifier: nil,
                                                   displayName: "One", accessKinds: kinds)
            let scene = IconPresentationMapper.aggregate(icon: icon, rows: [], badge: .none,
                activity: .verified(sources: [app], capturedAtMonotonic: 0))
            let aggregate = try #require(scene.aggregate)
            #expect(aggregate.activityKinds == [kinds])
            #expect(aggregate.bottomActivity == .activeSources(activeCount: 1, isSaturated: false))
            keys.insert(DockIconRenderKey(scene: scene, backgroundStyle: .light, pixelLength: 256))
            let raster = try render(aggregate)
            let tile = try #require(DockIconRenderer.tileImage(scene: scene, backgroundStyle: .light, pixelLength: 256))
            menu.insert(try #require(raster.dataProvider?.data) as Data)
            dock.insert(try #require(tile.dataProvider?.data) as Data)
        }
        #expect(keys.count == 3 && menu.count == 3 && dock.count == 3)
    }

    @Test func unreadFooterIsIndependentOfCornerBadge() throws {
        var icon = AppStatusIcon(id: UUID(), number: 1, pointCount: 0, members: [])
        icon.showsUnreadBadge = false
        icon.unreadDegreesPerItem = 8
        func resolve(_ badge: AggregateSharedBadge) throws -> AggregateIconSceneState {
            let scene = IconPresentationMapper.aggregate(icon: icon, rows: [], badge: badge,
                activity: .unavailable(reason: .readFailed))
            return try #require(scene.aggregate)
        }
        icon.bottomSource = .unreadDots
        let many = try resolve(.count(rawTotal: 250))
        #expect(many.badge == .none)
        #expect(many.bottomActivity == .unreadDots(count: 250))
        #expect(try resolve(.dot).bottomActivity == .unreadSignal)
        #expect(try resolve(.none).bottomActivity == .unavailable)
        let confirmedZero = AppStatusRow(
            member: .init(id: "test", team: nil, position: 0, signals: [.messages]), app: nil, observations: [],
            unread: .init(bundleIdentifier: "test", countsTowardBadge: true,
                          evidence: .verifiedCount(0), isClearedLocally: false), results: []
        )
        let zero = try #require(IconPresentationMapper.aggregate(icon: icon, rows: [confirmedZero], badge: .none,
            activity: .unavailable(reason: .readFailed)).aggregate)
        #expect(zero.bottomActivity == .unreadDots(count: 0))
        icon.bottomSource = .unreadLength
        #expect(try resolve(.count(rawTotal: 3)).bottomActivity == .unreadLength(count: 3, degreesPerItem: 8))
        #expect(try resolve(.dot).bottomActivity == .unreadSignal)
        icon.showsUnreadBadge = true
        #expect(try resolve(.count(rawTotal: 3)).badge == .count(rawTotal: 3))
        let row = AppStatusRow(
            member: .init(id: "test", team: nil, position: 0, signals: [.messages]), app: nil, observations: [],
            unread: .init(bundleIdentifier: "test", countsTowardBadge: true,
                          evidence: .unknown(reason: .notObserved), isClearedLocally: false), results: []
        )
        let unavailable = IconPresentationMapper.aggregate(icon: icon, rows: [row], badge: .none,
            activity: .unavailable(reason: .readFailed))
        #expect(unavailable.aggregate?.bottomActivity == .unavailable)
        let zeroImage = try render(zero)
        let data = try #require(zeroImage.dataProvider?.data)
        let bytes = try #require(CFDataGetBytePtr(data))
        #expect(bytes[113 * zeroImage.bytesPerRow + 59 * 4 + 3] == 0)
    }
}

extension AppStatusArtworkTests {
    @MainActor @Test func templatesTintAlphaOnlyAndKeepOpeningsOnBothSurfaces() throws {
        let context = try #require(CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8,
            bytesPerRow: 160, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        context.clear(CGRect(x: 13, y: 4, width: 14, height: 12))
        let glyph = try #require(context.makeImage())
        let app = DiscoveredApp(id: "test", name: "Test", url: URL(fileURLWithPath: "/Example.app"),
                                team: nil, version: "1", stamp: .distantPast, metadataStamp: .distantPast,
                                executableStamp: .distantPast, executable: "Example")
        func scene(_ condition: AppCondition, _ source: AppStatusArtwork, color: IconRGBA? = nil) -> IconSceneState {
            var member = AppStatusMember(id: "test", team: nil, position: 0)
            member.colors[condition.rawValue] = color
            let icon = AppStatusIcon(id: UUID(), number: 1, pointCount: 0, members: [member])
            let row = AppStatusRow(member: member, app: app,
                                   observations: [.init(condition: condition, sequence: 1)], unread: nil, results: [])
            return IconPresentationMapper.aggregate(icon: icon, rows: [row], badge: .none,
                activity: .unavailable(reason: .readFailed)) { _ in source }
        }
        func rgba(_ image: CGImage, _ x: Int, _ y: Int) throws -> [UInt8] {
            let data = try #require(image.dataProvider?.data)
            let bytes = try #require(CFDataGetBytePtr(data))
            let i = y * image.bytesPerRow + 4 * x
            return (0..<4).map { bytes[i + $0] }
        }
        let live = scene(.active, .template(glyph))
        let stopped = scene(.stopped, .template(glyph))
        let blue = scene(.active, .template(glyph), color: .init(red: 0, green: 0, blue: 1, alpha: 1))
        let original = scene(.active, .application(glyph))
        #expect(live.aggregate?.templateSlots == [0])
        #expect(original.aggregate?.templateSlots == [])
        let rendered = try render(#require(live.aggregate))
        #expect(try rgba(rendered, 59, 61)[3] == 0) // Interior hole.
        #expect(try rgba(rendered, 59, 49)[3] == 0) // Outside the 2:1 glyph; no status disc.
        let greenPixel = try rgba(rendered, 48, 61)
        #expect(greenPixel[1] > 190 && greenPixel[0] < 80 && greenPixel[3] == 255)
        let customPixel = try rgba(render(#require(blue.aggregate)), 48, 61)
        #expect(customPixel == [0, 0, 255, 255])
        let originalPixel = try rgba(render(#require(original.aggregate)), 48, 61)
        #expect(originalPixel == [255, 0, 255, 255])
        let peripheral = AggregateIconSceneState(pointCount: 1, points: [.filled(color: green)],
            center: .foldOnlyContainerGlyph, artwork: [1: glyph], templateSlots: [1])
        let outer = try render(peripheral)
        #expect(try rgba(outer, 59, 19)[3] == 0) // The guide track must not cross the opening.
        #expect(try rgba(outer, 52, 19)[1] > 190)
        var keys = Set<DockIconRenderKey>()
        var tiles = Set<Data>()
        var masks = Set<Data>()
        for example in [live, stopped, blue, original] {
            keys.insert(DockIconRenderKey(scene: example, backgroundStyle: .dark, pixelLength: 256))
            let tile = try #require(DockIconRenderer.tileImage(scene: example, backgroundStyle: .dark, pixelLength: 256))
            tiles.insert(try #require(tile.dataProvider?.data) as Data)
            let raster = try render(#require(example.aggregate))
            masks.insert(try #require(raster.dataProvider?.data) as Data)
        }
        #expect(keys.count == 4 && tiles.count == 4 && masks.count == 4)
    }
}
