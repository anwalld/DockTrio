import AppKit

/// Only explicitly named, transparent menu artwork from the matched bundle.
/// Never search other apps, scrape the screen or treat an arbitrary template as a tray icon.
actor AppStatusArtworkSource {
    func load(_ apps: [DiscoveredApp]) -> [String: AppStatusArtwork] {
        var images: [String: AppStatusArtwork] = [:]
        for app in apps {
            guard !Task.isCancelled else { break }
            images[app.id] = autoreleasepool { Self.artwork(for: app) }
        }
        return images
    }

    static func artwork(for app: DiscoveredApp) -> AppStatusArtwork? {
        guard app.url.isFileURL, FileManager.default.fileExists(atPath: app.url.path) else { return nil }
        if let image = namedTemplate(for: app) ?? AppStatusEmbeddedTemplate.image(for: app).flatMap(trim) {
            return .template(image)
        }
        guard !Task.isCancelled else { return nil }
        var rect = CGRect(x: 0, y: 0, width: 128, height: 128)
        return NSWorkspace.shared.icon(forFile: app.url.path)
            .cgImage(forProposedRect: &rect, context: nil, hints: nil).map { .application($0) }
    }

    static func namedTemplate(for app: DiscoveredApp) -> CGImage? {
        let bundle = app.url.resolvingSymlinksInPath()
        let root = bundle.appendingPathComponent("Contents/Resources")
        let names = Set([app.name, app.executable, app.url.deletingPathExtension().lastPathComponent]
            .map { normalized($0) }.filter { !$0.isEmpty })
        // Rank all directories together. A nested menu template outranks
        // a generic logo even when the latter has a higher pixel density.
        let folders = ["", "icons", "images", "assets", "app/resource", "app/assets", "app/assets/icons",
                       "app.asar.unpacked/assets", "app.asar.unpacked/resources"]
        let formats = ["png", "pdf", "tiff"]
        var candidates: [(rank: Int, density: Int, directory: Int, file: URL)] = []
        for (index, folder) in folders.enumerated() {
            guard !Task.isCancelled else { return nil }
            let dir = root.appendingPathComponent(folder).resolvingSymlinksInPath()
            guard dir.path.hasPrefix(bundle.path + "/"),
                  let files = FileManager.default.enumerator(
                    at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
                  ) else { continue }
            for case let file as URL in files.prefix(1024) where formats.contains(file.pathExtension.lowercased()) {
                var stem = file.deletingPathExtension().lastPathComponent.lowercased()
                for variant in ["-dark", "-light"] where stem.hasSuffix(variant) {
                    stem.removeLast(variant.count)
                }
                let scale = stem.hasSuffix("@3x") ? 3 : stem.hasSuffix("@2x") ? 2 : 1
                if scale > 1 { stem.removeLast(3) }
                for variant in ["-dark", "-light"] where stem.hasSuffix(variant) {
                    stem.removeLast(variant.count)
                }
                let key = normalized(stem)
                if let rank = priority(key, names: names) {
                    candidates.append((rank, scale, index, file))
                }
            }
        }
        candidates.sort { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            if lhs.density != rhs.density { return lhs.density > rhs.density }
            if lhs.directory != rhs.directory { return lhs.directory < rhs.directory }
            return lhs.file.path < rhs.file.path
        }
        for candidate in candidates.prefix(8) {
            guard !Task.isCancelled else { return nil }
            let url = candidate.file.resolvingSymlinksInPath()
            guard url.path.hasPrefix(bundle.path + "/"),
                  let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  info.isRegularFile == true, let bytes = info.fileSize, bytes <= 2_097_152,
                  let icon = IconImageRasterizer.image(at: url, maximumPixelLength: 256),
                  let raw = icon.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let glyph = trim(raw) else { continue }
            return glyph
        }
        return nil
    }

    private static func normalized(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func priority(_ key: String, names: Set<String>) -> Int? {
        for base in ["menubar", "statusbar", "statusitem", "tray", "systemtray"] {
            for suffix in ["icontemplate", "template", "icon", ""] {
                let pattern = base + suffix
                if key == pattern || names.contains(where: { key == $0 + pattern }) {
                    return suffix.hasSuffix("template") ? 0 : 1
                }
            }
        }
        if ["statusicontemplate", "menuicontemplate"].contains(key) { return 0 }
        if names.contains(where: { key == $0 + "template" || key == $0 + "logotemplate" || key == $0 + "icontemplate" }) {
            return 2
        }
        if key == "templateicon" { return 3 }
        return nil
    }

    /// Alpha bounds in image pixel coordinates, independent of the bitmap's channel order.
    static func trim(_ image: CGImage) -> CGImage? {
        let w = image.width, h = image.height
        guard (1...1024).contains(w), (1...1024).contains(h),
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let rgba = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var left = w, right = -1, top = h, bottom = -1, transparent = 0
        for y in 0..<h {
            for x in 0..<w {
                if rgba[(y * w + x) * 4 + 3] < 8 { transparent += 1; continue }
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
            }
        }
        guard transparent > 0, right > left, bottom > top else { return nil }
        return image.cropping(to: CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1))
    }
}
