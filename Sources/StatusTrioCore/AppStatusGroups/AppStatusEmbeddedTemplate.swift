import CryptoKit
import Darwin
import Foundation
import ImageIO

/// Known transparent menu artwork embedded in containers that ImageIO can't open directly.
/// Read just the pinned PNG. A changed layout or payload falls through to normal artwork.
enum AppStatusEmbeddedTemplate {
    struct Region {
        let path: String
        let offset: off_t
        let length: Int
        let sha256: String

        func decode(_ data: Data) -> CGImage? {
            guard data.count == length,
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sha256,
                  let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
    }

    static func region(id: String, team: String?) -> Region? {
        switch (id, team) {
        case ("io.github.clash-verge-rev.clash-verge-rev", "JPH3Z7PPBB"):
            // Clash Verge 2.4.4, ICO entry (256 × 256).
            return Region(path: "Contents/MacOS/clash-verge", offset: 23_067_515, length: 8_230,
                          sha256: "9397f31f7c2e458b55208a9d6b94045e0ff07d22d6c784ce59c1bf16d2edaa9c")
        case ("com.tencent.xinWeChat", "5A4RE8SF68"):
            // WeChat 4.2.2 (270861), Qt resource (44 × 36).
            return Region(path: "Contents/Resources/wechat.rcc", offset: 4_714_692, length: 1_528,
                          sha256: "3eebfd4a48da7f9e51a13e0c80037de4a1d190ca48fc1a0bbeff93cd51ce26ea")
        default:
            return nil
        }
    }

    static func image(for app: DiscoveredApp) -> CGImage? {
        guard app.url.isFileURL, app.url.pathExtension == "app",
              let region = region(id: app.id, team: app.team) else { return nil }
        let url = app.url.appendingPathComponent(region.path, isDirectory: false)
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        }
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= 64 * 1024 * 1024,
              info.st_size >= region.offset + off_t(region.length) else { return nil }
        var bytes = Data(count: region.length)
        let count = bytes.withUnsafeMutableBytes {
            pread(fd, $0.baseAddress, $0.count, region.offset)
        }
        guard count == region.length else { return nil }
        return region.decode(bytes)
    }
}
