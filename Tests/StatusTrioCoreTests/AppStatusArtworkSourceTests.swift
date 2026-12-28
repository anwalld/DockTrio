import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import StatusTrioCore

struct AppStatusArtworkSourceTests {
    private func writeGlyph(_ file: URL, width: Int = 12, opaque: Bool = false) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let ctx = try #require(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 160,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(opaque ? CGRect(x: 0, y: 0, width: 40, height: 40) : CGRect(x: 3, y: 1, width: width, height: 15))
        let image = try #require(ctx.makeImage())
        let dest = try #require(CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
    }

    @Test func boundedNamedResourcesPreferMenuTemplatesAndRejectOtherArtwork() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/groups/\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = root.appendingPathComponent("Demo.app")
        let resources = bundle.appendingPathComponent("Contents/Resources")
        let app = DiscoveredApp(id: "example.demo", name: "Demo", url: bundle, team: nil, version: "1",
                                stamp: .distantPast, metadataStamp: .distantPast, executableStamp: .distantPast,
                                executable: "demo")
        try writeGlyph(resources.appendingPathComponent("ToolbarTemplate.png"))
        try writeGlyph(resources.appendingPathComponent("OtherTemplate.png"))
        try writeGlyph(resources.appendingPathComponent("trayIcon.png"), opaque: true)
        let outside = root.appendingPathComponent("external.png")
        try writeGlyph(outside)
        try FileManager.default.createSymbolicLink(at: resources.appendingPathComponent("MenuBarIcon.png"),
                                                  withDestinationURL: outside)
        #expect(AppStatusArtworkSource.namedTemplate(for: app) == nil)
        try writeGlyph(resources.appendingPathComponent("app/resource/DemoLogoTemplate@2x.png"))
        let nested = try #require(AppStatusArtworkSource.namedTemplate(for: app))
        #expect(nested.width == 12 && nested.height == 15)
        #expect(AppStatusArtworkSource.trim(nested) == nil) // solid rectangle after trimming
        try writeGlyph(resources.appendingPathComponent("demoTemplate.png"), width: 9)
        try writeGlyph(resources.appendingPathComponent("demoTemplate@2x.png"), width: 18)
        #expect(AppStatusArtworkSource.namedTemplate(for: app)?.width == 18)
        try writeGlyph(resources.appendingPathComponent("assets/menuIconTemplate.png"), width: 22)
        #expect(AppStatusArtworkSource.namedTemplate(for: app)?.width == 22)
        try writeGlyph(resources.appendingPathComponent("menu-bar-icon-Template.png"), width: 24)
        let selected = try #require(AppStatusArtworkSource.artwork(for: app))
        #expect(selected.isTemplate)
        #expect(selected.image.width == 24)
        try writeGlyph(resources.appendingPathComponent("app/assets/icons/trayIconTemplate-dark@2x.png"), width: 29)
        #expect(AppStatusArtworkSource.namedTemplate(for: app)?.width == 29)
        try writeGlyph(resources.appendingPathComponent("app.asar.unpacked/resources/statusIconTemplate@3x.png"), width: 31)
        #expect(AppStatusArtworkSource.namedTemplate(for: app)?.width == 31)
    }
}
