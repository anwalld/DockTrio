import AppKit
import CoreGraphics
import CoreText
import Foundation

/// Appearance context used when rasterizing an `AggregateIconSceneState`, so Light, Dark,
/// and Increase Contrast can be rendered deterministically both live and in offline tests.
struct AggregateIconAppearanceContext: Equatable, Sendable {
    var isDark: Bool
    var highContrast: Bool

    static let light = Self(isDark: false, highContrast: false)
    static let dark = Self(isDark: true, highContrast: false)
    static let lightHighContrast = Self(isDark: false, highContrast: true)
    static let darkHighContrast = Self(isDark: true, highContrast: true)

    @MainActor
    static func resolve(from appearance: NSAppearance, highContrast: Bool = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast) -> Self {
        let match = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
        let isDark = (match == .darkAqua || match == .accessibilityHighContrastDarkAqua)
        let isHC = highContrast || match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua
        return Self(isDark: isDark, highContrast: isHC)
    }
}

/// Built-in semantic color palette for aggregate application states (`specs/app-status-icons/spec.md`).
enum AggregateBuiltInPalette {
    /// 未运行：灰色
    static let notRunning = IconRGBA(red: 0.56, green: 0.56, blue: 0.58, alpha: 1)
    /// 空闲 / 已确认关闭：蓝色
    static let idleBlue = IconRGBA(red: 0.04, green: 0.52, blue: 1.00, alpha: 1)
    /// 系统代理开启 / 任务完成 / 媒体播放：绿色
    static let activeGreen = IconRGBA(red: 0.19, green: 0.82, blue: 0.35, alpha: 1)
    /// TUN 开启：紫色
    static let tunPurple = IconRGBA(red: 0.69, green: 0.32, blue: 0.87, alpha: 1)
    /// 任务执行中：黄色
    static let inProgressYellow = IconRGBA(red: 1.00, green: 0.80, blue: 0.00, alpha: 1)
    /// 待处理事项：橙色
    static let actionRequiredOrange = IconRGBA(red: 1.00, green: 0.58, blue: 0.00, alpha: 1)
    /// 任务失败 / 断网 / 错误：红色
    static let errorRed = IconRGBA(red: 1.00, green: 0.23, blue: 0.19, alpha: 1)
    static let systemBlue = IconRGBA(red: 0, green: 122.0 / 255, blue: 1, alpha: 1)

    /// Average each permission in linear light, encoding back to sRGB only once.
    static func activityColor(_ kinds: Set<SystemProtectionAccessKind>) -> IconRGBA {
        guard !kinds.isEmpty else { return notRunning }
        let colors = kinds.sorted { $0.rawValue < $1.rawValue }.map { kind -> IconRGBA in
            switch kind {
            case .microphone: return inProgressYellow
            case .eventTap, .accessibilityActivity: return systemBlue
            case .unknownActivity: return notRunning
            }
        }
        if colors.count == 1 { return colors[0] }
        func blend(_ key: KeyPath<IconRGBA, Double>) -> Double {
            let mean = colors.reduce(0.0) { sum, color in
                let value = color[keyPath: key]
                return sum + (value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4))
            } / Double(colors.count)
            return mean <= 0.0031308 ? 12.92 * mean : 1.055 * pow(mean, 1 / 2.4) - 0.055
        }
        return IconRGBA(red: blend(\.red), green: blend(\.green), blue: blend(\.blue), alpha: 1)
    }

    /// 消息角标底色：高辨识度系统红
    static let badgeRed = IconRGBA(red: 0.96, green: 0.18, blue: 0.18, alpha: 1)
}

enum AggregateIconRenderer {
    private static let colorSpace = CGColorSpaceCreateDeviceRGB()

    /// Renders an `AggregateIconSceneState` at `iconPointHeight` (e.g. `18`, `22`, `24`) and backing `scale` (`1` or `2`).
    static func renderMenuBarCGImage(
        scene: AggregateIconSceneState,
        iconPointHeight: CGFloat,
        scale: CGFloat,
        appearance: AggregateIconAppearanceContext
    ) -> CGImage? {
        guard iconPointHeight.isFinite, scale.isFinite, iconPointHeight > 0, scale > 0 else {
            return nil
        }
        let layout = AggregateIconGeometry.badgeLayout(for: scene.badge)
        let pointWidth = iconPointHeight * layout.canvasWidth / AggregateIconGeometry.baseCanvasSize.height
        let pxWidth = max(1, Int((pointWidth * scale).rounded(.up)))
        let pxHeight = max(1, Int((iconPointHeight * scale).rounded(.up)))

        guard let ctx = CGContext(
            data: nil,
            width: pxWidth,
            height: pxHeight,
            bitsPerComponent: 8,
            bytesPerRow: pxWidth * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.clear(CGRect(x: 0, y: 0, width: pxWidth, height: pxHeight))

        // Flip CoreGraphics bottom-left context into Trio's 120-unit Y-down canvas space.
        let unitScale = CGFloat(pxHeight) / AggregateIconGeometry.baseCanvasSize.height
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(pxHeight))
        ctx.scaleBy(x: unitScale, y: -unitScale)

        drawInYDownCanvas(
            ctx: ctx,
            scene: scene,
            appearance: appearance,
            includesBadge: true
        )

        ctx.restoreGState()
        return ctx.makeImage()
    }

    @MainActor
    static func renderMenuBarNSImage(
        scene: AggregateIconSceneState,
        iconPointHeight: CGFloat,
        scale: CGFloat,
        appearance: AggregateIconAppearanceContext
    ) -> NSImage? {
        guard let cg = renderMenuBarCGImage(
            scene: scene,
            iconPointHeight: iconPointHeight,
            scale: scale,
            appearance: appearance
        ) else {
            return nil
        }
        let size = NSSize(
            width: CGFloat(cg.width) / scale,
            height: CGFloat(cg.height) / scale
        )
        let rep = NSBitmapImageRep(cgImage: cg)
        rep.size = size
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        image.isTemplate = false
        return image
    }

    /// Renders a menu-bar `NSImage` with Trio's standard bottom transparent padding (`1.0 pt`)
    /// so AppKit's vertical status-button centering lifts the aggregate ring to the exact same
    /// optical baseline as Trio's main menu-bar icon.
    @MainActor
    static func renderMenuBarPaddedNSImage(
        scene: AggregateIconSceneState,
        iconPointHeight: CGFloat,
        scale: CGFloat,
        appearance: AggregateIconAppearanceContext,
        bottomPad: CGFloat = StatusIconRenderer.menuBarArtworkBottomPad
    ) -> NSImage? {
        guard let cg = renderMenuBarCGImage(
            scene: scene,
            iconPointHeight: iconPointHeight,
            scale: scale,
            appearance: appearance
        ) else {
            return nil
        }
        let padPx = max(0, Int((bottomPad * scale).rounded(.up)))
        let finalCG: CGImage
        if padPx > 0,
           let paddedCtx = CGContext(
               data: nil,
               width: cg.width,
               height: cg.height + padPx,
               bitsPerComponent: 8,
               bytesPerRow: cg.width * 4,
               space: colorSpace,
               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
           ) {
            paddedCtx.clear(CGRect(x: 0, y: 0, width: cg.width, height: cg.height + padPx))
            paddedCtx.draw(cg, in: CGRect(x: 0, y: padPx, width: cg.width, height: cg.height))
            finalCG = paddedCtx.makeImage() ?? cg
        } else {
            finalCG = cg
        }
        let size = NSSize(
            width: CGFloat(finalCG.width) / scale,
            height: CGFloat(finalCG.height) / scale
        )
        let rep = NSBitmapImageRep(cgImage: finalCG)
        rep.size = size
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        image.isTemplate = false
        return image
    }

    /// Draws the aggregate artwork inside an already-configured Y-down 120×120 canvas
    /// (used by both `StatusIconRenderer` and `DockIconRenderer` so all three surfaces share one vector implementation).
    static func drawInYDownCanvas(
        ctx: CGContext,
        scene: AggregateIconSceneState,
        appearance: AggregateIconAppearanceContext,
        includesBadge: Bool,
        dockBadgeRectOverride: CGRect? = nil
    ) {
        let fgPrimary = primaryForeground(for: appearance)
        let trackAlpha: CGFloat = appearance.highContrast ? 0.42 : 0.24
        let trackColor = fgPrimary.copy(alpha: trackAlpha) ?? fgPrimary

        let c = AggregateIconGeometry.center
        if scene.style == .ring {
            drawRing(ctx: ctx, scene: scene, appearance: appearance, fgPrimary: fgPrimary, trackColor: trackColor)
        }
        if scene.style != .text && (scene.style != .ring || scene.showsCenter) {
            ctx.saveGState()
            if scene.style != .ring {
                let factor: CGFloat = scene.style == .icon ? 2.2 : 1.4
                ctx.translateBy(x: c.x, y: scene.style == .icon ? c.y : 36)
                ctx.scaleBy(x: factor, y: factor)
                ctx.translateBy(x: -c.x, y: -c.y)
            }
            drawPrimary(ctx: ctx, scene: scene, appearance: appearance, fgPrimary: fgPrimary)
            ctx.restoreGState()
        }
        if scene.style == .text || scene.style == .iconAndText {
            let maximum: CGFloat = scene.style == .text ? 59 : 38
            drawCenteredText(ctx: ctx, string: scene.valueText,
                             center: CGPoint(x: c.x, y: scene.style == .text ? c.y : 93),
                             fontSize: min(maximum, 110 / CGFloat(max(1, scene.valueText.count)) * 1.25),
                             weight: .semibold, color: fgPrimary)
        }
        if scene.style == .ring {
            drawBottomActivity(ctx: ctx, scene: scene, fgPrimary: fgPrimary, trackColor: trackColor, appearance: appearance)
        }
        if includesBadge {
            drawBadge(ctx: ctx, badge: scene.badge, appearance: appearance, overrideRect: dockBadgeRectOverride)
        }
    }

    private static func drawRing(ctx: CGContext, scene: AggregateIconSceneState,
                                 appearance: AggregateIconAppearanceContext, fgPrimary: CGColor, trackColor: CGColor) {
        let c = AggregateIconGeometry.center
        let centers = AggregateIconGeometry.pointCenters(pointCount: scene.pointCount, bottomActivity: scene.bottomActivity)
        let guide = scene.pointCount == 0
        let radius = guide ? AggregateIconGeometry.guideRingRadius : AggregateIconGeometry.pointOrbitRadius
        let subtleTrack = fgPrimary.copy(alpha: appearance.highContrast ? 0.22 : 0.13) ?? trackColor
        ctx.saveGState()
        // Leave the wallpaper or Dock tile visible through cutouts in template glyphs.
        // Clip the track only, without clearing pixels from the underlying surface.
        for (index, pt) in centers.enumerated() where scene.templateSlots.contains(index + 1) {
            guard case .filled = scene.points[index] else { continue }
            let r = AggregateIconGeometry.artworkRadius(slot: index + 1, scene: scene)
            ctx.addRect(CGRect(origin: .zero, size: AggregateIconGeometry.baseCanvasSize))
            ctx.addRect(CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
            ctx.clip(using: .evenOdd)
        }
        ctx.setStrokeColor(scene.showsTrack ? (guide ? trackColor : subtleTrack) : CGColor(gray: 0, alpha: 0))
        ctx.setLineWidth(guide ? AggregateIconGeometry.guideRingStrokeWidth : 5.6)
        ctx.setLineCap(.round)
        if scene.bottomActivity == .hidden {
            ctx.strokeEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: 2 * radius, height: 2 * radius))
        } else {
            ctx.addArc(
                center: c, radius: radius, startAngle: AggregateIconGeometry.arcStartRadians,
                endAngle: AggregateIconGeometry.arcStartRadians + AggregateIconGeometry.arcSweepRadians,
                clockwise: false
            )
            ctx.strokePath()
        }
        ctx.restoreGState()

        for (idx, pt) in centers.enumerated() {
            let slot = idx + 1
            let scale = CGFloat(scene.slotScales[slot] ?? 1)
            switch scene.points[idx] {
            case .filled(let rgba):
                let fill = resolvedColor(rgba, appearance: appearance)
                if let image = scene.artwork[slot] {
                    drawArtwork(ctx: ctx, image: image, template: scene.templateSlots.contains(slot), center: pt, color: fill,
                                radius: AggregateIconGeometry.artworkRadius(slot: slot, scene: scene))
                    continue
                }
                let r = AggregateIconGeometry.filledPointRadius * scale
                let rect = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
                ctx.saveGState()
                ctx.setFillColor(fill)
                ctx.fillEllipse(in: rect)
                if appearance.highContrast {
                    ctx.setStrokeColor(fgPrimary.copy(alpha: 0.85) ?? fgPrimary)
                    ctx.setLineWidth(1.4)
                    ctx.strokeEllipse(in: rect)
                }
                ctx.restoreGState()

            case .unknownHollow:
                let r = AggregateIconGeometry.hollowPointRadius * scale
                let rect = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
                ctx.saveGState()
                ctx.setStrokeColor(fgPrimary.copy(alpha: appearance.highContrast ? 0.95 : 0.78) ?? fgPrimary)
                ctx.setLineWidth(AggregateIconGeometry.hollowPointStrokeWidth * scale)
                ctx.strokeEllipse(in: rect)
                ctx.restoreGState()
            }
        }

    }

    private static func drawPrimary(ctx: CGContext, scene: AggregateIconSceneState,
                                    appearance: AggregateIconAppearanceContext, fgPrimary: CGColor) {
        let c = AggregateIconGeometry.center
        if let percent = scene.centerPercent {
            drawCenteredText(ctx: ctx, string: String(percent), center: c,
                             fontSize: percent == 100 ? 25 : 32, weight: .semibold, color: fgPrimary)
            return
        }
        // 3. Center slot (`statusDisc`, `?`, or `foldOnlyContainerGlyph`).
        if case let .statusDisc(color, _) = scene.center, let image = scene.artwork[0] {
            drawArtwork(ctx: ctx, image: image, template: scene.templateSlots.contains(0), center: c,
                        color: resolvedColor(color, appearance: appearance),
                        radius: AggregateIconGeometry.artworkRadius(slot: 0, scene: scene))
        } else {
            var scale = CGFloat(scene.slotScales[0] ?? 1)
            // Unlike a disc the container has corners extending beyond its half-width.
            if let percentage = scene.centerSizePercentage {
                let referenceHeight: CGFloat
                switch scene.center {
                case .statusDisc:
                    referenceHeight = 2 * AggregateIconGeometry.centerDiscRadius + (appearance.highContrast ? 1.6 : 0)
                case .foldOnlyContainerGlyph:
                    referenceHeight = 31 + (appearance.highContrast ? 5.4 : 4.6)
                case .unknownQuestionMark:
                    let font = NSFont.monospacedDigitSystemFont(ofSize: 44, weight: .bold)
                    let line = CTLineCreateWithAttributedString(NSAttributedString(string: "?", attributes: [.font: font]))
                    referenceHeight = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds]).height
                }
                scale = IconCenterSizingPolicy.drawingMultiplier(
                    percentage: percentage, referenceVisibleHeight: referenceHeight
                )
            } else if scene.center == .foldOnlyContainerGlyph && !(scene.pointCount == 0) {
                scale = min(scale, 1.05)
            }
            ctx.saveGState()
            ctx.translateBy(x: c.x, y: c.y)
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -c.x, y: -c.y)
            drawCenter(ctx: ctx, center: scene.center, fgPrimary: fgPrimary, appearance: appearance,
                       normalized: scene.centerSizePercentage != nil)
            ctx.restoreGState()
        }
    }

    private static func drawArtwork(
        ctx: CGContext, image: CGImage, template: Bool, center: CGPoint, color: CGColor, radius: CGFloat
    ) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: center.x, y: center.y)
        ctx.scaleBy(x: 1, y: -1)
        let disc = CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius)
        ctx.setFillColor(color)
        if template {
            let scale = 2 * radius / CGFloat(max(image.width, image.height))
            let w = CGFloat(image.width) * scale
            let h = CGFloat(image.height) * scale
            let bounds = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
            ctx.interpolationQuality = .high
            // RGBA artwork is not a monochrome CG mask. Isolate its alpha
            // from the Dock background and cover whole device pixels at the
            // edges so fractional bounds cannot leave a fringe of source RGB.
            let layer = ctx.convertToUserSpace(ctx.convertToDeviceSpace(bounds).integral)
            ctx.beginTransparencyLayer(in: layer, auxiliaryInfo: nil)
            ctx.draw(image, in: bounds)
            ctx.setBlendMode(.sourceIn)
            ctx.fill(layer)
            ctx.endTransparencyLayer()
            return
        }
        ctx.fillEllipse(in: disc)
        // Preserve the semantic rim even for opaque square icons. AppKit supplies padded icons.
        // At menu-bar sizes a proportional rim can be thinner than half a
        // pixel. Reserve one device pixel where possible on either surface.
        let pixel = ctx.convertToUserSpace(CGSize(width: 1, height: 0)).width.magnitude
        let rim = min(radius * 0.40, max(radius * 0.16, pixel))
        let inner = disc.insetBy(dx: rim, dy: rim)
        ctx.addEllipse(in: inner)
        ctx.clip()
        ctx.interpolationQuality = .high
        ctx.draw(image, in: disc)
    }

    private static func drawCenter(
        ctx: CGContext,
        center: AggregateCenterVisual,
        fgPrimary: CGColor,
        appearance: AggregateIconAppearanceContext,
        normalized: Bool
    ) {
        let c = AggregateIconGeometry.center
        switch center {
        case .statusDisc(let rgba, _):
            let r = AggregateIconGeometry.centerDiscRadius
            let rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
            ctx.saveGState()
            ctx.setFillColor(resolvedColor(rgba, appearance: appearance))
            ctx.fillEllipse(in: rect)
            // Crisp inner status ring/core so colorblind / high-contrast users also see distinct form.
            let innerR: CGFloat = 6.2
            ctx.setFillColor(cgColor(red: 1, green: 1, blue: 1, alpha: appearance.highContrast ? 0.95 : 0.88))
            ctx.fillEllipse(in: CGRect(x: c.x - innerR, y: c.y - innerR, width: innerR * 2, height: innerR * 2))
            if appearance.highContrast {
                ctx.setStrokeColor(fgPrimary)
                ctx.setLineWidth(1.6)
                ctx.strokeEllipse(in: rect)
            }
            ctx.restoreGState()

        case .unknownQuestionMark:
            drawCenteredText(
                ctx: ctx,
                string: "?",
                center: c,
                fontSize: 44,
                weight: .bold,
                color: fgPrimary
            )

        case .foldOnlyContainerGlyph:
            // Crisp tray/drawer box centered on (59.5, 61.49), sized to match Trio's 38-unit center symbol.
            // Keep the normalized tray within the same circular footprint as the status disc.
            let halfWidth: CGFloat = normalized ? 15.5 : 19.5
            let corner: CGFloat = normalized ? 14 : 6.5
            let box = CGRect(x: c.x - halfWidth, y: c.y - 15.5, width: 2 * halfWidth, height: 31)
            ctx.saveGState()
            ctx.setStrokeColor(fgPrimary)
            ctx.setLineWidth(appearance.highContrast ? 5.4 : 4.6)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            let path = CGPath(roundedRect: box, cornerWidth: corner, cornerHeight: corner, transform: nil)
            ctx.addPath(path)
            ctx.strokePath()

            ctx.move(to: CGPoint(x: box.minX + 6, y: c.y + 1))
            ctx.addLine(to: CGPoint(x: c.x - 5.5, y: c.y + 1))
            ctx.addLine(to: CGPoint(x: c.x - 2.5, y: c.y + 5.5))
            ctx.addLine(to: CGPoint(x: c.x + 2.5, y: c.y + 5.5))
            ctx.addLine(to: CGPoint(x: c.x + 5.5, y: c.y + 1))
            ctx.addLine(to: CGPoint(x: box.maxX - 6, y: c.y + 1))
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    private static func drawBottomActivity(
        ctx: CGContext,
        scene: AggregateIconSceneState,
        fgPrimary: CGColor,
        trackColor: CGColor,
        appearance: AggregateIconAppearanceContext
    ) {
        let bottom = scene.bottomActivity
        let percentage = scene.footerStrokePercentage
        guard bottom != .hidden else { return }
        let strokeScale = percentage.map { CGFloat(IconStrokeSizingPolicy.strokeScale(for: $0)) }
        let width = strokeScale.map { 7 * $0 } ?? AggregateIconGeometry.bottomArcStrokeWidth
        func arc(progress: CGFloat? = nil) -> CGPath {
            if let strokeScale {
                if let progress {
                    return StatusIconGeometry.volumeArcFill(progress: progress, strokeScale: strokeScale)
                }
                return StatusIconGeometry.volumeArcTrack(strokeScale: strokeScale)
            }
            let start = StatusIconGeometry.volumeArcStartAngle
            let end = StatusIconGeometry.volumeArcEndAngle
            let path = CGMutablePath()
            path.addArc(center: AggregateIconGeometry.center, radius: AggregateIconGeometry.bottomArcRadius,
                        startAngle: start, endAngle: progress.map { start - (start - end) * $0 } ?? end,
                        clockwise: true)
            return path
        }

        let fraction: CGFloat

        switch bottom {
        case .hidden:
            return

        case .unavailable:
            ctx.saveGState()
            ctx.setStrokeColor(fgPrimary.copy(alpha: appearance.highContrast ? 0.55 : 0.36) ?? trackColor)
            ctx.setLineWidth(percentage == nil ? width * 0.85 : width)
            ctx.setLineCap(.round)
            ctx.setLineDash(phase: 0, lengths: [6, 7])
            ctx.addPath(arc())
            ctx.strokePath()
            ctx.restoreGState()

            return

        case .activeSources(let count, _):
            drawFooterDots(ctx: ctx, count: count, width: width, appearance: appearance) { index in
                let kinds = scene.activityKinds
                return AggregateBuiltInPalette.activityColor(index < kinds.count ? kinds[index] : [])
            }
            return
        case .unreadSignal, .unreadDots:
            let count: Int
            if case .unreadDots(let total) = bottom { count = total } else { count = 1 }
            drawFooterDots(ctx: ctx, count: count, width: width, appearance: appearance) { _ in
                AggregateBuiltInPalette.badgeRed
            }
            return
        case .unreadLength(let count, let degrees):
            let sweep = AggregateIconGeometry.unreadSweep(count: count, degreesPerItem: degrees)
            guard sweep > 0 else { return }
            let mid = StatusIconGeometry.volumeArcStartAngle - AggregateIconGeometry.footerSweep / 2
            ctx.saveGState()
            ctx.setLineCap(.round)
            ctx.setLineWidth(width)
            ctx.setStrokeColor(resolvedColor(AggregateBuiltInPalette.badgeRed, appearance: appearance))
            ctx.addArc(center: AggregateIconGeometry.center, radius: AggregateIconGeometry.guideRingRadius,
                       startAngle: mid + sweep / 2, endAngle: mid - sweep / 2, clockwise: true)
            ctx.strokePath()
            ctx.restoreGState()
            return
        case .metric(let percent):
            fraction = CGFloat(percent) / 100
        }

        // Base groove
        ctx.saveGState()
        ctx.setStrokeColor(trackColor)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        let track = arc()
        ctx.addPath(track)
        ctx.strokePath()
        if fraction > 0 {
            let fillColor = resolvedColor(AggregateBuiltInPalette.idleBlue, appearance: appearance)
            ctx.setStrokeColor(fillColor)
            ctx.setLineWidth(width)
            ctx.addPath(arc(progress: fraction))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private static func drawFooterDots(
        ctx: CGContext, count: Int, width: CGFloat, appearance: AggregateIconAppearanceContext,
        color: (Int) -> IconRGBA
    ) {
        let angles = AggregateIconGeometry.footerAngles(count: count)
        guard !angles.isEmpty else { return }
        let center = AggregateIconGeometry.center
        let orbit = AggregateIconGeometry.guideRingRadius
        // Keep a gap even at 120%, without flattening the stroke slider for dense rows.
        let halfChord = orbit * sin(AggregateIconGeometry.footerSweep / (2 * CGFloat(angles.count + 1)))
        let diameter = width * min(1, 1.8 * halfChord / (7 * IconStrokeSizingPolicy.strokeScale(for: 1.2)))
        let radius = diameter / 2
        ctx.saveGState()
        defer { ctx.restoreGState() }
        for (index, angle) in angles.enumerated() {
            let x = center.x + orbit * cos(angle)
            let y = center.y + orbit * sin(angle)
            let fill = resolvedColor(color(index), appearance: appearance)
            if count > angles.count && index == angles.count - 1 {
                ctx.setStrokeColor(fill)
                ctx.setLineWidth(diameter * 0.4)
                ctx.move(to: CGPoint(x: x - radius, y: y))
                ctx.addLine(to: CGPoint(x: x + radius, y: y))
                ctx.move(to: CGPoint(x: x, y: y - radius))
                ctx.addLine(to: CGPoint(x: x, y: y + radius))
                ctx.strokePath()
            } else {
                ctx.setFillColor(fill)
                ctx.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: diameter, height: diameter))
            }
        }
    }

    static func drawBadge(
        ctx: CGContext,
        badge: AggregateSharedBadge,
        appearance: AggregateIconAppearanceContext,
        overrideRect: CGRect? = nil
    ) {
        let layout = AggregateIconGeometry.badgeLayout(for: badge)
        guard let baseRect = overrideRect ?? layout.badgeRect else { return }
        let radius = overrideRect != nil ? min(baseRect.width, baseRect.height) / 2 : layout.cornerRadius
        let path = CGPath(roundedRect: baseRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        ctx.saveGState()
        // Cutout halo separates badge from background wallpaper & high-contrast borders.
        ctx.setStrokeColor(cutoutColor(for: appearance))
        ctx.setLineWidth(appearance.highContrast ? 3.2 : 2.2)
        ctx.addPath(path)
        ctx.strokePath()

        ctx.setFillColor(resolvedColor(AggregateBuiltInPalette.badgeRed, appearance: appearance))
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()

        if let text = layout.text {
            let fontScale = overrideRect.map { $0.height / 38.0 } ?? 1.0
            drawCenteredText(
                ctx: ctx,
                string: text,
                center: CGPoint(x: baseRect.midX, y: baseRect.midY),
                fontSize: layout.fontSize * fontScale,
                weight: .heavy,
                color: cgColor(red: 1, green: 1, blue: 1, alpha: 1)
            )
        }
    }

    private static func drawCenteredText(
        ctx: CGContext,
        string: String,
        center: CGPoint,
        fontSize: CGFloat,
        weight: NSFont.Weight,
        color: CGColor
    ) {
        let nsFont = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: weight)
        let ctFont = nsFont as CTFont
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: ctFont,
            kCTForegroundColorAttributeName: color,
        ]
        let attrString = CFAttributedStringCreate(nil, string as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrString)
        let bounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])

        ctx.saveGState()
        // Our canvas is Y-down, whereas CoreText draws glyphs Y-up; flip locally around `center`.
        ctx.translateBy(x: center.x, y: center.y)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(
            x: -bounds.midX,
            y: -bounds.midY
        )
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func primaryForeground(for appearance: AggregateIconAppearanceContext) -> CGColor {
        if appearance.isDark {
            return cgColor(red: 1, green: 1, blue: 1, alpha: 1)
        }
        return appearance.highContrast
            ? cgColor(red: 0, green: 0, blue: 0, alpha: 1)
            : cgColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1)
    }

    private static func cutoutColor(for appearance: AggregateIconAppearanceContext) -> CGColor {
        appearance.isDark
            ? cgColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 0.96)
            : cgColor(red: 1, green: 1, blue: 1, alpha: 0.96)
    }

    private static func resolvedColor(
        _ rgba: IconRGBA,
        appearance: AggregateIconAppearanceContext
    ) -> CGColor {
        var r = CGFloat(rgba.red)
        var g = CGFloat(rgba.green)
        var b = CGFloat(rgba.blue)
        let a = CGFloat(rgba.alpha)
        if appearance.highContrast {
            if appearance.isDark {
                // Slightly brighten chroma on high-contrast dark background.
                r = min(1, r * 1.08 + 0.04)
                g = min(1, g * 1.08 + 0.04)
                b = min(1, b * 1.08 + 0.04)
            } else {
                // Slightly deepen light hues (e.g. yellow/green) on high-contrast light background.
                r = max(0, r * 0.88)
                g = max(0, g * 0.88)
                b = max(0, b * 0.88)
            }
        }
        return cgColor(red: r, green: g, blue: b, alpha: a)
    }

    private static func cgColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) -> CGColor {
        CGColor(colorSpace: colorSpace, components: [red, green, blue, alpha])
            ?? CGColor(gray: 0, alpha: 1)
    }
}
