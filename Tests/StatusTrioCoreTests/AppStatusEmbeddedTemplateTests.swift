import CryptoKit
import Foundation
import ImageIO
import Testing
@testable import StatusTrioCore

struct AppStatusEmbeddedTemplateTests {
    private typealias Template = AppStatusEmbeddedTemplate

    @Test func requiresBothBundleAndTeam() {
        let clash = "io.github.clash-verge-rev.clash-verge-rev"
        let wechat = "com.tencent.xinWeChat"
        #expect(Template.region(id: clash, team: "JPH3Z7PPBB")?.path == "Contents/MacOS/clash-verge")
        #expect(Template.region(id: wechat, team: "5A4RE8SF68")?.path == "Contents/Resources/wechat.rcc")
        #expect(Template.region(id: clash, team: "5A4RE8SF68") == nil)
        #expect(Template.region(id: wechat, team: nil) == nil)
        #expect(Template.region(id: "other", team: "JPH3Z7PPBB") == nil)
    }

    @Test func decodesOnlyThePinnedTransparentImage() throws {
        let context = try #require(CGContext(
            data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 8,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let png = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(destination))
        let bytes = png as Data
        let region = Template.Region(path: "fixture", offset: 0, length: bytes.count,
                                     sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        let image = try #require(region.decode(bytes))
        #expect(image.width == 2)
        #expect(image.height == 1)
        #expect(image.alphaInfo == .last || image.alphaInfo == .premultipliedLast)
        #expect(region.decode(bytes.dropLast()) == nil)
        var changed = bytes
        changed[changed.count - 1] ^= 1
        #expect(region.decode(changed) == nil)
    }
}
