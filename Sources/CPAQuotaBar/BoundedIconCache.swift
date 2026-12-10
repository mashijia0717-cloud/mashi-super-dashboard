import AppKit
import Foundation

/// 轻量化有界图标缓存：限制常驻内存中的缩略图标数量，避免长时间运行或全盘扫描导致内存膨胀。
@MainActor
final class BoundedIconCache {
    static let shared = BoundedIconCache(maxEntries: 96)

    private let maxEntries: Int
    private var storage: [String: NSImage] = [:]
    private var accessOrder: [String] = []
    private var symbolCache: [String: NSImage] = [:]

    init(maxEntries: Int = 96) {
        self.maxEntries = max(16, maxEntries)
    }

    var count: Int { storage.count }

    func icon(forFilePath path: String, size: CGFloat = 22) -> NSImage {
        let key = "file:\(Int(size)):\(path)"
        if let cached = touch(key) { return cached }
        let image: NSImage
        if FileManager.default.fileExists(atPath: path) {
            image = resized(NSWorkspace.shared.icon(forFile: path), size: size)
        } else {
            return symbol("doc.fill", size: size)
        }
        insert(image, forKey: key)
        return image
    }

    func icon(forBundleID bundleID: String?, fallbackPath: String?, size: CGFloat = 22) -> NSImage {
        let key = "bundle:\(Int(size)):\(bundleID ?? fallbackPath ?? "generic")"
        if let cached = touch(key) { return cached }
        let resolved: NSImage
        if let bundleID, !bundleID.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            resolved = resized(NSWorkspace.shared.icon(forFile: url.path), size: size)
        } else if let fallbackPath, !fallbackPath.isEmpty {
            let bundlePath = Self.enclosingAppBundlePath(for: fallbackPath) ?? fallbackPath
            if FileManager.default.fileExists(atPath: bundlePath) {
                resolved = resized(NSWorkspace.shared.icon(forFile: bundlePath), size: size)
            } else {
                return symbol("app.fill", size: size)
            }
        } else {
            return symbol("app.fill", size: size)
        }
        insert(resolved, forKey: key)
        return resolved
    }

    func icon(forProcess entry: SystemProcessEntry, size: CGFloat = 20) -> NSImage {
        if let bundleID = entry.bundleIdentifier, !bundleID.isEmpty {
            return icon(forBundleID: bundleID, fallbackPath: entry.executablePath, size: size)
        }
        if let bundlePath = Self.enclosingAppBundlePath(for: entry.executablePath),
           FileManager.default.fileExists(atPath: bundlePath) {
            return icon(forFilePath: bundlePath, size: size)
        }
        return symbol(entry.isGUIApp ? "app.fill" : "terminal", size: size)
    }

    func symbol(_ name: String, size: CGFloat = 20) -> NSImage {
        let key = "\(Int(size)):\(name)"
        if let cached = symbolCache[key] { return cached }
        let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)
            ?? NSImage(size: NSSize(width: size, height: size))
        let img = resized(base, size: size)
        symbolCache[key] = img
        return img
    }

    func removeAll() {
        storage.removeAll(keepingCapacity: false)
        accessOrder.removeAll(keepingCapacity: false)
    }

    nonisolated static func enclosingAppBundlePath(for executablePath: String) -> String? {
        if executablePath.hasSuffix(".app") { return executablePath }
        guard let range = executablePath.range(of: ".app/") else { return nil }
        return String(executablePath[..<range.upperBound].dropLast())
    }

    private func touch(_ key: String) -> NSImage? {
        guard let image = storage[key] else { return nil }
        if accessOrder.last != key, let idx = accessOrder.firstIndex(of: key) {
            accessOrder.remove(at: idx)
            accessOrder.append(key)
        }
        return image
    }

    private func insert(_ image: NSImage, forKey key: String) {
        if storage[key] != nil, let idx = accessOrder.firstIndex(of: key) {
            accessOrder.remove(at: idx)
        }
        storage[key] = image
        accessOrder.append(key)
        while storage.count > maxEntries, !accessOrder.isEmpty {
            let evicted = accessOrder.removeFirst()
            storage.removeValue(forKey: evicted)
        }
    }

    private func resized(_ source: NSImage, size: CGFloat) -> NSImage {
        let copy = (source.copy() as? NSImage) ?? source
        copy.size = NSSize(width: size, height: size)
        return copy
    }
}
