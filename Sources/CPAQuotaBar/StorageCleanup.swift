import AppKit
import Foundation

// MARK: - Unified Storage & Cleanup Models

enum DiskCleanupTab: String, CaseIterable, Identifiable, Sendable {
    case cache
    case apps
    case bigFiles
    case ai

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cache: "缓存"
        case .apps: "卸载"
        case .bigFiles: "大文件"
        case .ai: "AI"
        }
    }

    var searchPlaceholder: String {
        switch self {
        case .cache: "搜索缓存名称或路径…"
        case .apps: "搜索应用名称或 Bundle ID…"
        case .bigFiles: "搜索大文件名或路径…"
        case .ai: "搜索 AI 缓存、模型或配置…"
        }
    }

    var primaryActionTitle: String {
        self == .apps ? "彻底卸载" : "移入废纸篓"
    }
}

enum BigFileThreshold: Int64, CaseIterable, Identifiable, Sendable {
    case mb50 = 52_428_800
    case mb200 = 209_715_200
    case gb1 = 1_073_741_824

    var id: Int64 { rawValue }

    var label: String {
        switch self {
        case .mb50: "50M+"
        case .mb200: "200M+"
        case .gb1: "1G+"
        }
    }
}

/// 一个可以安全移入废纸篓的清理对象。
/// 缓存/大文件/AI 数据始终限定在用户目录内；应用卸载限定在 /Applications 与 ~/Applications 且排除自身及系统核心应用。
struct StorageCleanupItem: Hashable, Identifiable, Sendable {
    let id: String
    let categoryID: String
    let path: String
    let name: String
    let bytes: Int64
    let isDirectory: Bool
    let tab: DiskCleanupTab
    let subtitle: String
    let relatedPaths: [String]
    let isSafeAutoSelect: Bool
    let badge: String?
    let bundleID: String?

    init(
        id: String,
        categoryID: String,
        path: String,
        name: String,
        bytes: Int64,
        isDirectory: Bool,
        tab: DiskCleanupTab = .cache,
        subtitle: String = "",
        relatedPaths: [String] = [],
        isSafeAutoSelect: Bool = true,
        badge: String? = nil,
        bundleID: String? = nil
    ) {
        self.id = id
        self.categoryID = categoryID
        self.path = path
        self.name = name
        self.bytes = bytes
        self.isDirectory = isDirectory
        self.tab = tab
        self.subtitle = subtitle
        self.relatedPaths = relatedPaths
        self.isSafeAutoSelect = isSafeAutoSelect
        self.badge = badge
        self.bundleID = bundleID
    }
}

struct StorageCleanupCategory: Identifiable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let symbol: String
    let items: [StorageCleanupItem]

    var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
}

struct StorageCleanupSnapshot: Sendable {
    let categories: [StorageCleanupCategory]
    let scannedAt: Date

    var bytes: Int64 { categories.reduce(0) { $0 + $1.bytes } }
    var itemCount: Int { categories.reduce(0) { $0 + $1.items.count } }
}

struct DiskAuxStats: Sendable, Equatable {
    var totalBytes: Int64 = 0
    var freeBytes: Int64 = 0
    var trashCount: Int = 0
    var trashBytes: Int64 = 0
    var xcodeDerivedDataBytes: Int64 = 0
    var trashRequiresFDA: Bool = false

    var usedBytes: Int64 { max(0, totalBytes - freeBytes) }
}

struct UnifiedCleanupSnapshot: Sendable {
    let cacheCategories: [StorageCleanupCategory]
    let apps: [StorageCleanupItem]
    let bigFiles: [StorageCleanupItem]
    let aiData: [StorageCleanupItem]
    let auxStats: DiskAuxStats
    let scannedAt: Date
    let skippedProtectedFolders: Bool

    init(
        cacheCategories: [StorageCleanupCategory],
        apps: [StorageCleanupItem],
        bigFiles: [StorageCleanupItem],
        aiData: [StorageCleanupItem],
        auxStats: DiskAuxStats,
        scannedAt: Date,
        skippedProtectedFolders: Bool = false
    ) {
        self.cacheCategories = cacheCategories
        self.apps = apps
        self.bigFiles = bigFiles
        self.aiData = aiData
        self.auxStats = auxStats
        self.scannedAt = scannedAt
        self.skippedProtectedFolders = skippedProtectedFolders
    }

    var cacheItems: [StorageCleanupItem] {
        cacheCategories.flatMap(\.items)
    }

    var allItems: [StorageCleanupItem] {
        cacheItems + apps + bigFiles + aiData
    }

    var reclaimableBytes: Int64 {
        let cacheTotal = cacheCategories.reduce(Int64(0)) { $0 + $1.bytes }
        let bigTotal = bigFiles.reduce(Int64(0)) { $0 + $1.bytes }
        let aiTotal = aiData.reduce(Int64(0)) { $0 + $1.bytes }
        return cacheTotal + bigTotal + aiTotal
    }

    func items(
        for tab: DiskCleanupTab,
        bigFileThreshold: BigFileThreshold = .mb50,
        query: String = ""
    ) -> [StorageCleanupItem] {
        let raw: [StorageCleanupItem]
        switch tab {
        case .cache:
            raw = cacheItems
        case .apps:
            raw = apps
        case .bigFiles:
            raw = bigFiles.filter { $0.bytes >= bigFileThreshold.rawValue }
        case .ai:
            raw = aiData
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return raw }
        return raw.filter { item in
            item.name.lowercased().contains(q)
                || item.path.lowercased().contains(q)
                || item.subtitle.lowercased().contains(q)
                || (item.badge?.lowercased().contains(q) ?? false)
                || (item.bundleID?.lowercased().contains(q) ?? false)
        }
    }

    func totalBytes(for tab: DiskCleanupTab, bigFileThreshold: BigFileThreshold = .mb50) -> Int64 {
        items(for: tab, bigFileThreshold: bigFileThreshold).reduce(0) { $0 + $1.bytes }
    }

    func safeAutoSelectIDs(
        for tab: DiskCleanupTab,
        bigFileThreshold: BigFileThreshold = .mb50,
        query: String = ""
    ) -> Set<String> {
        Set(
            items(for: tab, bigFileThreshold: bigFileThreshold, query: query)
                .filter(\.isSafeAutoSelect)
                .map(\.id)
        )
    }

    func removing(ids: Set<String>, auxStats updatedAux: DiskAuxStats? = nil) -> UnifiedCleanupSnapshot {
        let filteredCategories = cacheCategories.compactMap { category -> StorageCleanupCategory? in
            let kept = category.items.filter { !ids.contains($0.id) }
            guard !kept.isEmpty else { return nil }
            return StorageCleanupCategory(
                id: category.id,
                title: category.title,
                subtitle: category.subtitle,
                symbol: category.symbol,
                items: kept
            )
        }
        return UnifiedCleanupSnapshot(
            cacheCategories: filteredCategories,
            apps: apps.filter { !ids.contains($0.id) },
            bigFiles: bigFiles.filter { !ids.contains($0.id) },
            aiData: aiData.filter { !ids.contains($0.id) },
            auxStats: updatedAux ?? auxStats,
            scannedAt: scannedAt,
            skippedProtectedFolders: skippedProtectedFolders
        )
    }

    static let empty = UnifiedCleanupSnapshot(
        cacheCategories: [],
        apps: [],
        bigFiles: [],
        aiData: [],
        auxStats: DiskAuxStats(),
        scannedAt: Date()
    )
}

struct StorageCleanupResult: Sendable {
    let removedIDs: Set<String>
    let removedCount: Int
    let reclaimedBytes: Int64
    let skippedCount: Int
    let errors: [String]

    init(
        removedIDs: Set<String> = [],
        removedCount: Int,
        reclaimedBytes: Int64,
        skippedCount: Int,
        errors: [String]
    ) {
        self.removedIDs = removedIDs
        self.removedCount = removedCount
        self.reclaimedBytes = reclaimedBytes
        self.skippedCount = skippedCount
        self.errors = errors
    }
}

struct DirectMaintenanceOutcome: Sendable, Equatable {
    let removedCount: Int
    let freedBytes: Int64
    let failedCount: Int
    let usedFinderFallback: Bool
    let errorMessage: String?
}

// MARK: - Unified Concurrent Storage Cleanup Engine

enum StorageCleanupService {
    private static let maxItemsPerCategory = 5_000
    private static let maxTraversalFiles = 250_000
    private static let minGenericCacheBytes: Int64 = 1
    static let defaultSelfBundleID = "com.local.CPAQuotaBar"

    struct DevCacheSpec: Sendable {
        let relPath: String
        let title: String
        let badge: String
        let safeByDefault: Bool
        let guardedByXcode: Bool
    }

    struct AIDataSpec: Sendable {
        let relPath: String
        let title: String
        let badge: String
        let safe: Bool
    }

    /// 合并 Super Dashboard 与 Super Monitor v1.2.0 全部开发工具缓存路径（并集去重）。
    static let developerCacheSpecs: [DevCacheSpec] = [
        .init(relPath: "Library/Developer/Xcode/DerivedData", title: "Xcode DerivedData", badge: "开发", safeByDefault: true, guardedByXcode: true),
        .init(relPath: "Library/Developer/Xcode/iOS DeviceSupport", title: "Xcode iOS 设备符号", badge: "开发", safeByDefault: true, guardedByXcode: false),
        .init(relPath: "Library/Developer/CoreSimulator/Caches", title: "Xcode 模拟器缓存", badge: "开发", safeByDefault: true, guardedByXcode: true),
        .init(relPath: "Library/Developer/Xcode/Archives", title: "Xcode 构建归档", badge: "归档", safeByDefault: false, guardedByXcode: false),
        .init(relPath: "Library/Caches/com.apple.dt.Xcode", title: "Xcode 运行缓存", badge: "开发", safeByDefault: true, guardedByXcode: true),
        .init(relPath: "Library/Caches/Homebrew", title: "Homebrew 缓存", badge: "开发", safeByDefault: true, guardedByXcode: false),
        .init(relPath: "Library/Caches/org.swift.swiftpm", title: "SwiftPM 包缓存", badge: "开发", safeByDefault: true, guardedByXcode: false),
        .init(relPath: "Library/Caches/CocoaPods", title: "CocoaPods 缓存", badge: "开发", safeByDefault: true, guardedByXcode: false),
        .init(relPath: "Library/Caches/pip", title: "pip 缓存", badge: "开发", safeByDefault: true, guardedByXcode: false),
        .init(relPath: ".cache/pip", title: "pip 缓存 (~/.cache)", badge: "开发", safeByDefault: true, guardedByXcode: false),
        .init(relPath: ".cache/uv", title: "uv 包缓存", badge: "开发", safeByDefault: true, guardedByXcode: false),
        .init(relPath: "Library/Caches/Yarn", title: "Yarn 缓存", badge: "开发", safeByDefault: true, guardedByXcode: false),
        .init(relPath: ".cache/yarn", title: "Yarn 缓存 (~/.cache)", badge: "开发", safeByDefault: true, guardedByXcode: false),
        .init(relPath: "Library/Caches/ms-playwright", title: "Playwright 浏览器缓存", badge: "开发", safeByDefault: true, guardedByXcode: false),
        .init(relPath: "Library/Caches/typescript", title: "TypeScript 缓存", badge: "开发", safeByDefault: true, guardedByXcode: false),
        .init(relPath: ".npm/_cacache", title: "npm 缓存", badge: "开发", safeByDefault: true, guardedByXcode: false),
        .init(relPath: "Library/pnpm/store", title: "pnpm 包存储", badge: "开发", safeByDefault: true, guardedByXcode: false),
        .init(relPath: ".cargo/registry/cache", title: "Rust Cargo 缓存", badge: "开发", safeByDefault: true, guardedByXcode: false),
        .init(relPath: ".gradle/caches", title: "Gradle 构建缓存", badge: "开发", safeByDefault: true, guardedByXcode: false)
    ]

    /// 完整迁入 Super Monitor v1.2.0 覆盖的全部 15 项 AI 工具缓存/模型/数据路径。
    static let aiDataSpecs: [AIDataSpec] = [
        .init(relPath: "Library/Application Support/Claude/Cache", title: "Claude 资源缓存", badge: "AI 缓存", safe: true),
        .init(relPath: "Library/Application Support/Claude/Code Cache", title: "Claude 代码缓存", badge: "AI 缓存", safe: true),
        .init(relPath: "Library/Application Support/Claude/vm_bundles", title: "Claude 虚拟机运行包", badge: "AI 缓存", safe: true),
        .init(relPath: "Library/Application Support/Cursor/Cache", title: "Cursor 缓存", badge: "AI 缓存", safe: true),
        .init(relPath: "Library/Application Support/Cursor/CachedData", title: "Cursor 旧版更新缓存", badge: "AI 缓存", safe: true),
        .init(relPath: "Library/Application Support/Cursor/Code Cache", title: "Cursor 代码缓存", badge: "AI 缓存", safe: true),
        .init(relPath: ".ollama/models", title: "Ollama 本地模型", badge: "模型", safe: false),
        .init(relPath: ".cache/huggingface", title: "HuggingFace 模型缓存", badge: "模型", safe: false),
        .init(relPath: ".lmstudio/models", title: "LM Studio 本地模型", badge: "模型", safe: false),
        .init(relPath: ".claude", title: "Claude CLI 数据", badge: "含配置", safe: false),
        .init(relPath: ".codex", title: "Codex CLI 数据", badge: "含配置", safe: false),
        .init(relPath: ".cursor", title: "Cursor 插件与配置", badge: "含配置", safe: false),
        .init(relPath: ".gemini", title: "Gemini CLI 数据", badge: "含配置", safe: false),
        .init(relPath: ".openai", title: "OpenAI 数据", badge: "含配置", safe: false),
        .init(relPath: "Library/Application Support/Codex", title: "Codex 桌面端数据", badge: "含配置", safe: false)
    ]

    static let browserCacheRules: [(relPath: String, bundleID: String, title: String)] = [
        ("Library/Caches/com.apple.Safari", "com.apple.Safari", "Safari"),
        ("Library/Caches/Google/Chrome", "com.google.Chrome", "Chrome"),
        ("Library/Caches/com.microsoft.edgemac", "com.microsoft.edgemac", "Edge"),
        ("Library/Caches/org.mozilla.firefox", "org.mozilla.firefox", "Firefox"),
        ("Library/Caches/BraveSoftware/Brave-Browser", "com.brave.Browser", "Brave"),
        ("Library/Caches/Arc", "company.thebrowser.Browser", "Arc"),
        ("Library/Caches/com.vivaldi.Vivaldi", "com.vivaldi.Vivaldi", "Vivaldi")
    ]

    private static let genericCacheExclusions: Set<String> = [
        "Google", "BraveSoftware", "com.apple.Safari", "com.microsoft.edgemac",
        "org.mozilla.firefox", "Homebrew", "Code", "CocoaPods", "Chromium",
        "Arc", "com.vivaldi.Vivaldi", "org.swift.swiftpm", "CloudKit", "FamilyCircle",
        "pip", "Yarn", "ms-playwright", "typescript", "com.apple.dt.Xcode"
    ]

    // MARK: - Legacy Compatible Cache Scan Entry

    static func scan(
        runningBundleIdentifiers: Set<String> = [],
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
        excludingBundleID: String = Bundle.main.bundleIdentifier ?? defaultSelfBundleID,
        shouldContinue: @escaping @Sendable () -> Bool = { !Task.isCancelled }
    ) -> StorageCleanupSnapshot {
        let categories = scanMergedCaches(
            homePath: homePath,
            runningBundleIdentifiers: runningBundleIdentifiers,
            excludingBundleID: excludingBundleID,
            shouldContinue: shouldContinue
        )
        return StorageCleanupSnapshot(categories: categories, scannedAt: Date())
    }

    // MARK: - Unified Concurrent Scan

    static func scanUnified(
        runningBundleIdentifiers: Set<String> = [],
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
        appRoots: [URL]? = nil,
        bigFileRoots: [URL]? = nil,
        excludingBundleID: String = Bundle.main.bundleIdentifier ?? defaultSelfBundleID,
        excludingBundlePath: String = Bundle.main.bundleURL.standardizedFileURL.path,
        skipProtectedUserFolders: Bool = false,
        shouldContinue: @escaping @Sendable () -> Bool = { !Task.isCancelled }
    ) async -> UnifiedCleanupSnapshot {
        let resolvedAppRoots = appRoots ?? [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: homePath, isDirectory: true).appendingPathComponent("Applications", isDirectory: true)
        ]
        let defaultBigFolderNames = skipProtectedUserFolders
            ? ["Movies", "Pictures"]
            : ["Downloads", "Documents", "Desktop", "Movies", "Pictures"]
        let resolvedBigRoots = bigFileRoots ?? defaultBigFolderNames.map {
            URL(fileURLWithPath: homePath, isDirectory: true).appendingPathComponent($0, isDirectory: true)
        }

        async let cacheTask = Task.detached(priority: .utility) {
            scanMergedCaches(
                homePath: homePath,
                runningBundleIdentifiers: runningBundleIdentifiers,
                excludingBundleID: excludingBundleID,
                skipProtectedUserFolders: skipProtectedUserFolders,
                shouldContinue: shouldContinue
            )
        }.value

        async let aiTask = scanAIData(homePath: homePath, shouldContinue: shouldContinue)
        async let bigTask = scanBigFiles(
            roots: resolvedBigRoots,
            minBytes: BigFileThreshold.mb50.rawValue,
            homePath: homePath,
            shouldContinue: shouldContinue
        )
        async let appsTask = scanApps(
            appRoots: resolvedAppRoots,
            homePath: homePath,
            excludingBundleID: excludingBundleID,
            excludingPath: excludingBundlePath,
            skipProtectedUserFolders: skipProtectedUserFolders,
            shouldContinue: shouldContinue
        )
        async let auxTask = Task.detached(priority: .utility) {
            computeAuxDiskStats(
                homePath: homePath,
                skipProtectedUserFolders: skipProtectedUserFolders,
                shouldContinue: shouldContinue
            )
        }.value

        let (cacheCategories, aiItems, bigItems, appItems, auxStats) = await (
            cacheTask, aiTask, bigTask, appsTask, auxTask
        )

        return UnifiedCleanupSnapshot(
            cacheCategories: cacheCategories,
            apps: appItems.sorted { $0.bytes > $1.bytes },
            bigFiles: bigItems.sorted { $0.bytes > $1.bytes },
            aiData: aiItems.sorted { $0.bytes > $1.bytes },
            auxStats: auxStats,
            scannedAt: Date(),
            skippedProtectedFolders: skipProtectedUserFolders
        )
    }

    // MARK: - 1. Merged Cache Scanner (Union & Deduplicated)

    static func scanMergedCaches(
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
        runningBundleIdentifiers: Set<String> = [],
        excludingBundleID: String = Bundle.main.bundleIdentifier ?? defaultSelfBundleID,
        skipProtectedUserFolders: Bool = false,
        shouldContinue: @escaping @Sendable () -> Bool = { !Task.isCancelled }
    ) -> [StorageCleanupCategory] {
        let normalizedHome = URL(fileURLWithPath: homePath).standardizedFileURL.path
        let fm = FileManager.default
        let xcodeRunning = runningBundleIdentifiers.contains("com.apple.dt.Xcode")

        var buckets: [String: (title: String, subtitle: String, symbol: String, items: [StorageCleanupItem])] = [
            "developerCaches": ("开发工具缓存", "Xcode、模拟器、Homebrew 与包管理器缓存", "hammer.fill", []),
            "userCaches": ("应用缓存", "~/Library/Caches 中可重建的缓存", "shippingbox.fill", []),
            "browserCaches": ("浏览器缓存", "Safari、Chrome、Edge、Firefox 等缓存", "safari.fill", []),
            "logs": ("日志与诊断", "应用日志与崩溃诊断报告", "doc.text.magnifyingglass", []),
            "downloads": ("未完成下载", "Downloads 中未完成的临时下载文件", "arrow.down.circle.fill", [])
        ]

        var seenPaths = Set<String>()
        var traversalBudget = maxTraversalFiles

        // 1A. 开发工具缓存（母版 + Super Monitor 完整并集，优先归类以赋予友好名称与安全标记）
        var existingDevSpecs: [(spec: DevCacheSpec, url: URL)] = []
        for spec in developerCacheSpecs {
            guard shouldContinue() else { break }
            let fullPath = normalizedHome + "/" + spec.relPath
            guard isSafeUserPath(fullPath, homePath: normalizedHome) else { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: fullPath, isDirectory: &isDir), isDir.boolValue else { continue }
            let url = URL(fileURLWithPath: fullPath, isDirectory: true).standardizedFileURL
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
            existingDevSpecs.append((spec, url))
        }
        let devSizes = measureSizes(of: existingDevSpecs.map(\.url), shouldContinue: shouldContinue)
        for pair in existingDevSpecs {
            guard shouldContinue() else { break }
            let stdPath = pair.url.path
            guard seenPaths.insert(stdPath).inserted else { continue }
            let bytes = devSizes[stdPath] ?? size(
                of: pair.url,
                isDirectory: true,
                shouldContinue: shouldContinue,
                traversalBudget: &traversalBudget
            )
            guard bytes >= minGenericCacheBytes else { continue }
            let isSafe = pair.spec.safeByDefault && !(pair.spec.guardedByXcode && xcodeRunning)
            let subtitleSuffix = (pair.spec.guardedByXcode && xcodeRunning) ? " · Xcode 运行中" : ""
            buckets["developerCaches"]?.items.append(
                StorageCleanupItem(
                    id: stdPath,
                    categoryID: "developerCaches",
                    path: stdPath,
                    name: pair.spec.title,
                    bytes: bytes,
                    isDirectory: true,
                    tab: .cache,
                    subtitle: abbreviateHomePath(stdPath, homePath: normalizedHome) + subtitleSuffix,
                    relatedPaths: [],
                    isSafeAutoSelect: isSafe,
                    badge: pair.spec.badge,
                    bundleID: nil
                )
            )
        }

        // 1B. 浏览器缓存（跳过正在运行的浏览器，保留母版安全边界）
        for rule in browserCacheRules {
            guard shouldContinue() else { break }
            guard !runningBundleIdentifiers.contains(rule.bundleID) else { continue }
            let rootPath = normalizedHome + "/" + rule.relPath
            guard let rootURL = safeDirectoryURL(path: rootPath, homePath: normalizedHome) else { continue }
            let children = directChildren(of: rootURL, skipsHidden: false)
            let measured = measureSizes(of: children, shouldContinue: shouldContinue)
            for child in children {
                guard shouldContinue() else { break }
                let stdPath = child.standardizedFileURL.path
                guard seenPaths.insert(stdPath).inserted else { continue }
                guard let item = makeCacheItem(
                    url: child,
                    categoryID: "browserCaches",
                    displayName: "\(rule.title) · \(child.lastPathComponent)",
                    homePath: normalizedHome,
                    measuredBytes: measured[child.path] ?? measured[stdPath],
                    isSafeAutoSelect: true,
                    badge: "浏览器",
                    shouldContinue: shouldContinue,
                    traversalBudget: &traversalBudget
                ) else { continue }
                guard item.bytes > 0, (buckets["browserCaches"]?.items.count ?? 0) < maxItemsPerCategory else { continue }
                buckets["browserCaches"]?.items.append(item)
            }
        }

        // 1C. 用户应用缓存 ~/Library/Caches（排除自身、运行中应用、系统同步与已被开发/浏览器接管的目录）
        if shouldContinue(),
           let cachesRoot = safeDirectoryURL(path: normalizedHome + "/Library/Caches", homePath: normalizedHome) {
            let children = directChildren(of: cachesRoot, skipsHidden: true)
            let filtered = children.filter { url in
                let name = url.lastPathComponent
                if name == excludingBundleID || name == defaultSelfBundleID { return false }
                if name.hasPrefix("com.apple.bird") || genericCacheExclusions.contains(name) { return false }
                if runningBundleIdentifiers.contains(name) { return false }
                return true
            }
            let measured = measureSizes(of: filtered, shouldContinue: shouldContinue)
            for child in filtered {
                guard shouldContinue() else { break }
                let stdPath = child.standardizedFileURL.path
                guard seenPaths.insert(stdPath).inserted else { continue }
                guard let item = makeCacheItem(
                    url: child,
                    categoryID: "userCaches",
                    displayName: child.lastPathComponent,
                    homePath: normalizedHome,
                    measuredBytes: measured[child.path] ?? measured[stdPath],
                    isSafeAutoSelect: true,
                    badge: nil,
                    shouldContinue: shouldContinue,
                    traversalBudget: &traversalBudget
                ) else { continue }
                guard item.bytes > 0, (buckets["userCaches"]?.items.count ?? 0) < maxItemsPerCategory else { continue }
                buckets["userCaches"]?.items.append(item)
            }
        }

        // 1D. 日志与诊断
        let logRoots = [
            normalizedHome + "/Library/Logs",
            normalizedHome + "/Library/Logs/CoreSimulator",
            normalizedHome + "/Library/DiagnosticReports"
        ]
        for logRootPath in logRoots {
            guard shouldContinue() else { break }
            guard let rootURL = safeDirectoryURL(path: logRootPath, homePath: normalizedHome) else { continue }
            let children = directChildren(of: rootURL, skipsHidden: false)
            let measured = measureSizes(of: children, shouldContinue: shouldContinue)
            for child in children {
                guard shouldContinue() else { break }
                let stdPath = child.standardizedFileURL.path
                guard seenPaths.insert(stdPath).inserted else { continue }
                guard let item = makeCacheItem(
                    url: child,
                    categoryID: "logs",
                    displayName: child.lastPathComponent,
                    homePath: normalizedHome,
                    measuredBytes: measured[child.path] ?? measured[stdPath],
                    isSafeAutoSelect: true,
                    badge: "日志",
                    shouldContinue: shouldContinue,
                    traversalBudget: &traversalBudget
                ) else { continue }
                guard item.bytes > 0, (buckets["logs"]?.items.count ?? 0) < maxItemsPerCategory else { continue }
                buckets["logs"]?.items.append(item)
            }
        }

        // 1E. 未完成下载（未授予完全磁盘访问时跳过 Downloads，避免触发系统目录授权弹窗）
        if !skipProtectedUserFolders,
           shouldContinue(),
           let downloadsURL = safeDirectoryURL(path: normalizedHome + "/Downloads", homePath: normalizedHome) {
            let suffixes = [".download", ".crdownload", ".part", ".tmp"]
            let matches = directChildren(of: downloadsURL, skipsHidden: false).filter { url in
                let lower = url.lastPathComponent.lowercased()
                return suffixes.contains { lower.hasSuffix($0) }
            }
            let measured = measureSizes(of: matches, shouldContinue: shouldContinue)
            for child in matches {
                guard shouldContinue() else { break }
                let stdPath = child.standardizedFileURL.path
                guard seenPaths.insert(stdPath).inserted else { continue }
                guard let item = makeCacheItem(
                    url: child,
                    categoryID: "downloads",
                    displayName: child.lastPathComponent,
                    homePath: normalizedHome,
                    measuredBytes: measured[child.path] ?? measured[stdPath],
                    isSafeAutoSelect: true,
                    badge: "临时",
                    shouldContinue: shouldContinue,
                    traversalBudget: &traversalBudget
                ) else { continue }
                guard item.bytes > 0, (buckets["downloads"]?.items.count ?? 0) < maxItemsPerCategory else { continue }
                buckets["downloads"]?.items.append(item)
            }
        }

        return buckets.compactMap { id, value -> StorageCleanupCategory? in
            guard !value.items.isEmpty else { return nil }
            return StorageCleanupCategory(
                id: id,
                title: value.title,
                subtitle: value.subtitle,
                symbol: value.symbol,
                items: value.items.sorted { $0.bytes > $1.bytes }
            )
        }
        .sorted { $0.bytes > $1.bytes }
    }

    // MARK: - 2. AI Data Scanner

    static func scanAIData(
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
        shouldContinue: @escaping @Sendable () -> Bool = { !Task.isCancelled }
    ) async -> [StorageCleanupItem] {
        let normalizedHome = URL(fileURLWithPath: homePath).standardizedFileURL.path
        let fm = FileManager.default

        struct Target: Sendable {
            let url: URL
            let spec: AIDataSpec
        }

        var targets: [Target] = []
        for spec in aiDataSpecs {
            guard shouldContinue() else { break }
            let full = normalizedHome + "/" + spec.relPath
            guard isSafeUserPath(full, homePath: normalizedHome) else { continue }
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue {
                let url = URL(fileURLWithPath: full, isDirectory: true).standardizedFileURL
                if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
                targets.append(Target(url: url, spec: spec))
            }
        }

        return await mapConcurrent(targets, maxConcurrency: 6, shouldContinue: shouldContinue) { target in
            let stdPath = target.url.path
            let bytes = fileOrDirectorySize(target.url, shouldContinue: shouldContinue)
            guard bytes > 0 else { return nil }
            return StorageCleanupItem(
                id: stdPath,
                categoryID: "aiData",
                path: stdPath,
                name: target.spec.title,
                bytes: bytes,
                isDirectory: true,
                tab: .ai,
                subtitle: abbreviateHomePath(stdPath, homePath: normalizedHome),
                relatedPaths: [],
                isSafeAutoSelect: target.spec.safe,
                badge: target.spec.badge,
                bundleID: nil
            )
        }
    }

    // MARK: - 3. Big File Scanner

    static func scanBigFiles(
        roots: [URL],
        minBytes: Int64 = BigFileThreshold.mb50.rawValue,
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
        shouldContinue: @escaping @Sendable () -> Bool = { !Task.isCancelled }
    ) async -> [StorageCleanupItem] {
        let normalizedHome = URL(fileURLWithPath: homePath).standardizedFileURL.path
        let nested = await mapConcurrent(roots, maxConcurrency: 5, shouldContinue: shouldContinue) { root -> [StorageCleanupItem]? in
            enumerateBigFiles(in: root, minBytes: minBytes, homePath: normalizedHome, shouldContinue: shouldContinue)
        }
        var seen = Set<String>()
        var result: [StorageCleanupItem] = []
        for list in nested {
            for item in list where seen.insert(item.id).inserted {
                result.append(item)
            }
        }
        return result.sorted { $0.bytes > $1.bytes }
    }

    private static func enumerateBigFiles(
        in root: URL,
        minBytes: Int64,
        homePath: String,
        shouldContinue: @escaping @Sendable () -> Bool
    ) -> [StorageCleanupItem] {
        guard shouldContinue(), FileManager.default.fileExists(atPath: root.path) else { return [] }
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey,
            .fileSizeKey
        ]
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else { return [] }

        var found: [StorageCleanupItem] = []
        var counter = 0
        for case let fileURL as URL in enumerator {
            counter += 1
            if counter & 127 == 0, !shouldContinue() { break }
            guard let values = try? fileURL.resourceValues(forKeys: keys) else { continue }
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            if values.isRegularFile == true {
                let bytes = Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
                if bytes >= minBytes {
                    let stdPath = fileURL.standardizedFileURL.path
                    found.append(
                        StorageCleanupItem(
                            id: stdPath,
                            categoryID: "bigFiles",
                            path: stdPath,
                            name: fileURL.lastPathComponent,
                            bytes: bytes,
                            isDirectory: false,
                            tab: .bigFiles,
                            subtitle: abbreviateHomePath(stdPath, homePath: homePath),
                            relatedPaths: [],
                            isSafeAutoSelect: false,
                            badge: nil,
                            bundleID: nil
                        )
                    )
                }
            }
        }
        return found
    }

    // MARK: - 4. App Uninstaller & Residual Scanner

    static func isProtectedApp(
        url: URL,
        bundleID: String,
        excludingBundleID: String,
        excludingPath: String
    ) -> Bool {
        let stdPath = url.standardizedFileURL.path
        if !excludingPath.isEmpty && stdPath == excludingPath { return true }
        if !bundleID.isEmpty && (bundleID == excludingBundleID || bundleID == defaultSelfBundleID) { return true }
        if stdPath.hasPrefix("/System/") { return true }
        // 保护系统核心 Apple 内置应用（如 Safari 等位于 /Applications 的只读/系统核心 App）
        if bundleID.hasPrefix("com.apple.") { return true }
        return false
    }

    static func scanApps(
        appRoots: [URL],
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
        excludingBundleID: String = Bundle.main.bundleIdentifier ?? defaultSelfBundleID,
        excludingPath: String = Bundle.main.bundleURL.standardizedFileURL.path,
        skipProtectedUserFolders: Bool = false,
        shouldContinue: @escaping @Sendable () -> Bool = { !Task.isCancelled }
    ) async -> [StorageCleanupItem] {
        let fm = FileManager.default
        let normalizedHome = URL(fileURLWithPath: homePath).standardizedFileURL.path
        let normalizedSelfPath = excludingPath.isEmpty ? "" : URL(fileURLWithPath: excludingPath).standardizedFileURL.path

        var appURLs: [URL] = []
        var seen = Set<String>()
        for root in appRoots {
            guard shouldContinue() else { break }
            guard let list = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for url in list where url.pathExtension.lowercased() == "app" {
                if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
                let stdPath = url.standardizedFileURL.path
                if !normalizedSelfPath.isEmpty && stdPath == normalizedSelfPath { continue }
                if seen.insert(stdPath).inserted {
                    appURLs.append(url)
                }
            }
        }

        return await mapConcurrent(appURLs, maxConcurrency: 6, shouldContinue: shouldContinue) { appURL in
            let stdPath = appURL.standardizedFileURL.path
            let bundle = Bundle(url: appURL)
            let bundleID = bundle?.bundleIdentifier ?? ""
            if isProtectedApp(
                url: appURL,
                bundleID: bundleID,
                excludingBundleID: excludingBundleID,
                excludingPath: normalizedSelfPath
            ) {
                return nil
            }

            let rawName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? appURL.deletingPathExtension().lastPathComponent

            let appSize = fileOrDirectorySize(appURL, shouldContinue: shouldContinue)
            guard appSize > 0 else { return nil }

            let residuals = findAppResiduals(
                bundleID: bundleID,
                appName: rawName,
                homePath: normalizedHome,
                includeAppContainers: !skipProtectedUserFolders,
                shouldContinue: shouldContinue
            )
            let totalSize = appSize + residuals.totalBytes
            let badge: String? = residuals.paths.isEmpty ? nil : "含残留 \(residuals.paths.count) 项"

            let subtitle: String
            let idPart = bundleID.isEmpty ? abbreviateHomePath(stdPath, homePath: normalizedHome) : bundleID
            if residuals.totalBytes > 0 {
                subtitle = "\(idPart) · 本体 \(formatStorageBytes(appSize)) + 残留 \(formatStorageBytes(residuals.totalBytes))"
            } else {
                subtitle = idPart
            }

            return StorageCleanupItem(
                id: stdPath,
                categoryID: "apps",
                path: stdPath,
                name: rawName,
                bytes: totalSize,
                isDirectory: true,
                tab: .apps,
                subtitle: subtitle,
                relatedPaths: residuals.paths,
                isSafeAutoSelect: false,
                badge: badge,
                bundleID: bundleID.isEmpty ? nil : bundleID
            )
        }
    }

    static func findAppResiduals(
        bundleID: String,
        appName: String,
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
        includeAppContainers: Bool = true,
        shouldContinue: @escaping @Sendable () -> Bool = { !Task.isCancelled }
    ) -> (paths: [String], totalBytes: Int64) {
        guard !bundleID.isEmpty, !bundleID.hasPrefix("com.apple.") else {
            return ([], 0)
        }
        let normalizedHome = URL(fileURLWithPath: homePath).standardizedFileURL.path
        let fm = FileManager.default
        var candidates: [String] = [
            "\(normalizedHome)/Library/Application Support/\(bundleID)",
            "\(normalizedHome)/Library/Caches/\(bundleID)",
            "\(normalizedHome)/Library/Preferences/\(bundleID).plist",
            "\(normalizedHome)/Library/Saved Application State/\(bundleID).savedState",
            "\(normalizedHome)/Library/HTTPStorages/\(bundleID)",
            "\(normalizedHome)/Library/WebKit/\(bundleID)"
        ]
        if includeAppContainers {
            candidates.insert("\(normalizedHome)/Library/Containers/\(bundleID)", at: 3)
        }
        let trimmedName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.count >= 3, !trimmedName.contains("/") {
            candidates.append("\(normalizedHome)/Library/Application Support/\(trimmedName)")
        }

        var foundPaths: [String] = []
        var seen = Set<String>()
        var totalBytes: Int64 = 0

        for path in candidates {
            guard shouldContinue() else { break }
            let std = URL(fileURLWithPath: path).standardizedFileURL.path
            guard isSafeUserPath(std, homePath: normalizedHome),
                  seen.insert(std).inserted,
                  fm.fileExists(atPath: std) else { continue }
            let url = URL(fileURLWithPath: std)
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
            let bytes = fileOrDirectorySize(url, shouldContinue: shouldContinue)
            foundPaths.append(std)
            totalBytes += bytes
        }
        return (foundPaths, totalBytes)
    }

    // MARK: - 5. Aux Disk Stats (Volume + Trash + Xcode DerivedData)

    static func computeAuxDiskStats(
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
        skipProtectedUserFolders: Bool = false,
        shouldContinue: @escaping @Sendable () -> Bool = { !Task.isCancelled }
    ) -> DiskAuxStats {
        let normalizedHome = URL(fileURLWithPath: homePath).standardizedFileURL.path
        let homeURL = URL(fileURLWithPath: normalizedHome)
        var stats = DiskAuxStats()

        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]
        if let values = try? homeURL.resourceValues(forKeys: keys) {
            stats.totalBytes = Int64(values.volumeTotalCapacity ?? 0)
            stats.freeBytes = values.volumeAvailableCapacityForImportantUsage
                ?? Int64(values.volumeAvailableCapacity ?? 0)
        }

        let fm = FileManager.default
        let trashPath = normalizedHome + "/.Trash"
        if skipProtectedUserFolders {
            stats.trashRequiresFDA = true
        } else {
            do {
                let entries = try fm.contentsOfDirectory(atPath: trashPath)
                stats.trashCount = entries.count
                for name in entries {
                    guard shouldContinue() else { break }
                    stats.trashBytes += fileOrDirectorySize(
                        URL(fileURLWithPath: trashPath + "/" + name),
                        shouldContinue: shouldContinue
                    )
                }
            } catch let error as NSError {
                if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoPermissionError
                    || (error.domain == NSPOSIXErrorDomain && (error.code == Int(EPERM) || error.code == Int(EACCES))) {
                    stats.trashRequiresFDA = true
                }
            }
        }

        let derivedPath = normalizedHome + "/Library/Developer/Xcode/DerivedData"
        var isDir: ObjCBool = false
        if shouldContinue(), fm.fileExists(atPath: derivedPath, isDirectory: &isDir), isDir.boolValue {
            stats.xcodeDerivedDataBytes = fileOrDirectorySize(
                URL(fileURLWithPath: derivedPath),
                shouldContinue: shouldContinue
            )
        }
        return stats
    }

    // MARK: - 6. Safe Removal, Uninstall & Maintenance Actions

    /// 安全将选中条目移入废纸篓；卸载应用时会先关闭对应运行实例并将关联残留一并移入废纸篓。
    static func remove(
        items: [StorageCleanupItem],
        runningBundleIdentifiers: Set<String> = [],
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
        excludingBundleID: String = Bundle.main.bundleIdentifier ?? defaultSelfBundleID,
        excludingBundlePath: String = Bundle.main.bundleURL.standardizedFileURL.path,
        shouldContinue: @escaping @Sendable () -> Bool = { !Task.isCancelled }
    ) -> StorageCleanupResult {
        let normalizedHome = URL(fileURLWithPath: homePath).standardizedFileURL.path
        let normalizedSelfPath = excludingBundlePath.isEmpty ? "" : URL(fileURLWithPath: excludingBundlePath).standardizedFileURL.path
        let fileManager = FileManager.default
        var removedIDs = Set<String>()
        var removedCount = 0
        var reclaimedBytes: Int64 = 0
        var skippedCount = 0
        var errors: [String] = []
        var processedPaths = Set<String>()

        // 若同时选中目录与其内部子项，先处理外层目录避免重复移动
        let sorted = items.sorted { $0.path.count < $1.path.count }
        for item in sorted {
            guard shouldContinue() else { break }
            let stdPath = URL(fileURLWithPath: item.path).standardizedFileURL.path
            guard processedPaths.insert(stdPath).inserted else { continue }

            if item.tab == .apps {
                guard isSafeAppRemovalPath(
                    stdPath,
                    bundleID: item.bundleID ?? "",
                    homePath: normalizedHome,
                    excludingBundleID: excludingBundleID,
                    excludingPath: normalizedSelfPath
                ) else {
                    skippedCount += 1
                    continue
                }
            } else {
                guard isSafeUserPath(stdPath, homePath: normalizedHome) else {
                    skippedCount += 1
                    continue
                }
                if isCacheItemActive(item, runningBundleIdentifiers: runningBundleIdentifiers) {
                    skippedCount += 1
                    continue
                }
                if processedPaths.contains(where: { $0 != stdPath && stdPath.hasPrefix($0 + "/") }) {
                    skippedCount += 1
                    continue
                }
            }

            let url = URL(fileURLWithPath: stdPath, isDirectory: item.isDirectory)
            guard fileManager.fileExists(atPath: stdPath) else {
                skippedCount += 1
                continue
            }

            do {
                var resultingURL: NSURL?
                try fileManager.trashItem(at: url, resultingItemURL: &resultingURL)
                removedIDs.insert(item.id)
                removedCount += 1
                reclaimedBytes += item.bytes

                for extra in item.relatedPaths {
                    let stdExtra = URL(fileURLWithPath: extra).standardizedFileURL.path
                    guard isSafeUserPath(stdExtra, homePath: normalizedHome),
                          stdExtra.hasPrefix(normalizedHome + "/Library/"),
                          fileManager.fileExists(atPath: stdExtra) else { continue }
                    try? fileManager.trashItem(at: URL(fileURLWithPath: stdExtra), resultingItemURL: nil)
                }
            } catch {
                errors.append("\(item.name)：\(error.localizedDescription)")
            }
        }
        return StorageCleanupResult(
            removedIDs: removedIDs,
            removedCount: removedCount,
            reclaimedBytes: reclaimedBytes,
            skippedCount: skippedCount,
            errors: Array(errors.prefix(8))
        )
    }

    @MainActor
    static func terminateAppsBeforeUninstall(_ items: [StorageCleanupItem]) {
        let appTargets = items.filter { $0.tab == .apps }
        guard !appTargets.isEmpty else { return }
        let appPaths = Set(appTargets.map { URL(fileURLWithPath: $0.path).standardizedFileURL.path })
        let appBundles = Set(appTargets.compactMap(\.bundleID).filter { !$0.isEmpty && $0 != defaultSelfBundleID })
        for running in NSWorkspace.shared.runningApplications where running != NSRunningApplication.current {
            let matchURL = running.bundleURL.map { appPaths.contains($0.standardizedFileURL.path) } ?? false
            let matchID = running.bundleIdentifier.map { appBundles.contains($0) } ?? false
            if matchURL || matchID {
                _ = running.terminate()
            }
        }
    }

    static func cleanXcodeDerivedData(
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    ) -> DirectMaintenanceOutcome {
        let normalizedHome = URL(fileURLWithPath: homePath).standardizedFileURL.path
        let derivedPath = normalizedHome + "/Library/Developer/Xcode/DerivedData"
        guard isSafeUserPath(derivedPath, homePath: normalizedHome) else {
            return DirectMaintenanceOutcome(removedCount: 0, freedBytes: 0, failedCount: 1, usedFinderFallback: false, errorMessage: "路径安全校验未通过")
        }
        let fm = FileManager.default
        guard let list = try? fm.contentsOfDirectory(atPath: derivedPath), !list.isEmpty else {
            return DirectMaintenanceOutcome(removedCount: 0, freedBytes: 0, failedCount: 0, usedFinderFallback: false, errorMessage: nil)
        }
        var removed = 0
        var freed: Int64 = 0
        var failed = 0
        for entry in list {
            let url = URL(fileURLWithPath: derivedPath + "/" + entry)
            let sz = fileOrDirectorySize(url)
            do {
                try fm.removeItem(at: url)
                removed += 1
                freed += sz
            } catch {
                failed += 1
            }
        }
        return DirectMaintenanceOutcome(
            removedCount: removed,
            freedBytes: freed,
            failedCount: failed,
            usedFinderFallback: false,
            errorMessage: nil
        )
    }

    static func emptyTrash(
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
        allowFinderFallback: Bool = true
    ) -> DirectMaintenanceOutcome {
        let normalizedHome = URL(fileURLWithPath: homePath).standardizedFileURL.path
        let trashPath = normalizedHome + "/.Trash"
        let fm = FileManager.default
        if let list = try? fm.contentsOfDirectory(atPath: trashPath) {
            var removed = 0
            var freed: Int64 = 0
            var failed = 0
            for entry in list {
                let url = URL(fileURLWithPath: trashPath + "/" + entry)
                let sz = fileOrDirectorySize(url)
                do {
                    try fm.removeItem(at: url)
                    removed += 1
                    freed += sz
                } catch {
                    failed += 1
                }
            }
            return DirectMaintenanceOutcome(
                removedCount: removed,
                freedBytes: freed,
                failedCount: failed,
                usedFinderFallback: false,
                errorMessage: nil
            )
        }

        guard allowFinderFallback else {
            return DirectMaintenanceOutcome(
                removedCount: 0,
                freedBytes: 0,
                failedCount: 1,
                usedFinderFallback: false,
                errorMessage: "无法读取废纸篓目录"
            )
        }

        var errorDict: NSDictionary?
        let script = NSAppleScript(source: "tell application \"Finder\" to empty the trash")
        _ = script?.executeAndReturnError(&errorDict)
        if errorDict == nil {
            return DirectMaintenanceOutcome(
                removedCount: 1,
                freedBytes: 0,
                failedCount: 0,
                usedFinderFallback: true,
                errorMessage: nil
            )
        }
        return DirectMaintenanceOutcome(
            removedCount: 0,
            freedBytes: 0,
            failedCount: 1,
            usedFinderFallback: true,
            errorMessage: "无法直接清空废纸篓，请在系统设置中授予完全磁盘访问或访达自动化权限"
        )
    }

    // MARK: - Internal Helpers & Concurrency

    static func mapConcurrent<Input: Sendable, Output: Sendable>(
        _ inputs: [Input],
        maxConcurrency: Int = 6,
        shouldContinue: @escaping @Sendable () -> Bool = { !Task.isCancelled },
        transform: @Sendable @escaping (Input) -> Output?
    ) async -> [Output] {
        guard !inputs.isEmpty, shouldContinue() else { return [] }
        let limit = max(1, maxConcurrency)
        return await withTaskGroup(of: Output?.self, returning: [Output].self) { group in
            var iterator = inputs.makeIterator()
            var active = 0
            while active < limit, shouldContinue(), let next = iterator.next() {
                active += 1
                group.addTask {
                    guard shouldContinue() else { return nil }
                    return transform(next)
                }
            }
            var results: [Output] = []
            while let completed = await group.next() {
                if let item = completed {
                    results.append(item)
                }
                if shouldContinue(), let next = iterator.next() {
                    group.addTask {
                        guard shouldContinue() else { return nil }
                        return transform(next)
                    }
                }
            }
            return results
        }
    }

    static func fileOrDirectorySize(
        _ url: URL,
        shouldContinue: @escaping @Sendable () -> Bool = { !Task.isCancelled }
    ) -> Int64 {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey,
            .fileSizeKey
        ]
        guard let rootValues = try? url.resourceValues(forKeys: keys) else { return 0 }
        if rootValues.isSymbolicLink == true { return 0 }
        if rootValues.isRegularFile == true && rootValues.isDirectory != true {
            return Int64(rootValues.totalFileAllocatedSize ?? rootValues.fileAllocatedSize ?? rootValues.fileSize ?? 0)
        }
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: [],
            errorHandler: { _, _ in true }
        ) else { return 0 }

        var total: Int64 = 0
        var counter = 0
        for case let fileURL as URL in enumerator {
            counter += 1
            if counter & 255 == 0, !shouldContinue() { return total }
            guard let v = try? fileURL.resourceValues(forKeys: keys) else { continue }
            if v.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            if v.isRegularFile == true {
                total += Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? v.fileSize ?? 0)
            }
        }
        return total
    }

    private static func isCacheItemActive(
        _ item: StorageCleanupItem,
        runningBundleIdentifiers: Set<String>
    ) -> Bool {
        if item.categoryID == "userCaches" {
            return runningBundleIdentifiers.contains(item.name)
        }
        if item.categoryID == "browserCaches" {
            return browserCacheRules.contains { rule in
                item.path.contains("/" + rule.relPath) && runningBundleIdentifiers.contains(rule.bundleID)
            }
        }
        return false
    }

    private static func directChildren(of root: URL, skipsHidden: Bool) -> [URL] {
        let options: FileManager.DirectoryEnumerationOptions = skipsHidden ? [.skipsHiddenFiles] : []
        return (try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .totalFileAllocatedSizeKey],
            options: options
        )) ?? []
    }

    private static func makeCacheItem(
        url: URL,
        categoryID: String,
        displayName: String,
        homePath: String,
        measuredBytes: Int64?,
        isSafeAutoSelect: Bool,
        badge: String?,
        shouldContinue: @escaping @Sendable () -> Bool,
        traversalBudget: inout Int
    ) -> StorageCleanupItem? {
        let stdPath = url.standardizedFileURL.path
        guard isSafeUserPath(stdPath, homePath: homePath) else { return nil }
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values?.isSymbolicLink != true else { return nil }
        let isDirectory = values?.isDirectory == true
        let bytes = measuredBytes ?? size(
            of: url,
            isDirectory: isDirectory,
            shouldContinue: shouldContinue,
            traversalBudget: &traversalBudget
        )
        return StorageCleanupItem(
            id: stdPath,
            categoryID: categoryID,
            path: stdPath,
            name: displayName,
            bytes: bytes,
            isDirectory: isDirectory,
            tab: .cache,
            subtitle: abbreviateHomePath(stdPath, homePath: homePath),
            relatedPaths: [],
            isSafeAutoSelect: isSafeAutoSelect,
            badge: badge,
            bundleID: nil
        )
    }

    private static func measureSizes(
        of urls: [URL],
        shouldContinue: @escaping @Sendable () -> Bool
    ) -> [String: Int64] {
        guard !urls.isEmpty, shouldContinue() else { return [:] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        process.arguments = ["-sk"] + urls.map(\.path)
        process.environment = ["LC_ALL": "C", "LANG": "C"]
        let output = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        final class DataBox: @unchecked Sendable {
            private let lock = NSLock()
            private var storage = Data()
            var data: Data {
                get { lock.withLock { storage } }
                set { lock.withLock { storage = newValue } }
            }
        }
        let box = DataBox()
        let group = DispatchGroup()
        let reader = output.fileHandleForReading
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            box.data = reader.readDataToEndOfFile()
            group.leave()
        }

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do {
            try process.run()
        } catch {
            try? output.fileHandleForWriting.close()
            return [:]
        }
        try? output.fileHandleForWriting.close()

        let deadline = Date().addingTimeInterval(12.0)
        while done.wait(timeout: .now() + 0.1) == .timedOut {
            if !shouldContinue() || Date() >= deadline {
                process.terminate()
                if done.wait(timeout: .now() + 0.3) == .timedOut, process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                    _ = done.wait(timeout: .now() + 0.4)
                }
                _ = group.wait(timeout: .now() + 0.4)
                return [:]
            }
        }
        _ = group.wait(timeout: .now() + 1.0)
        guard !box.data.isEmpty, let text = String(data: box.data, encoding: .utf8) else { return [:] }
        var result: [String: Int64] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(
                maxSplits: 1,
                omittingEmptySubsequences: true,
                whereSeparator: { $0 == " " || $0 == "\t" }
            )
            guard parts.count == 2, let kilobytes = Int64(parts[0]) else { continue }
            let path = URL(fileURLWithPath: String(parts[1])).standardizedFileURL.path
            result[path] = min(max(0, kilobytes), Int64.max / 1024) * 1024
        }
        return result
    }

    private static func size(
        of url: URL,
        isDirectory: Bool,
        shouldContinue: @escaping @Sendable () -> Bool,
        traversalBudget: inout Int
    ) -> Int64 {
        if !isDirectory {
            let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileSizeKey]
            let values = try? url.resourceValues(forKeys: keys)
            return Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        }
        guard traversalBudget > 0 else { return 0 }
        var total: Int64 = 0
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .totalFileAllocatedSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else { return 0 }
        for case let child as URL in enumerator {
            if !shouldContinue() { break }
            traversalBudget -= 1
            guard traversalBudget >= 0 else { break }
            let values = try? child.resourceValues(forKeys: keys)
            if values?.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            if values?.isDirectory == true { continue }
            total += Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        }
        return total
    }

    private static func safeDirectoryURL(path: String, homePath: String) -> URL? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir),
              isDir.boolValue,
              isSafeUserPath(path, homePath: homePath) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static func isSafeUserPath(_ path: String, homePath: String) -> Bool {
        let normalizedHome = URL(fileURLWithPath: homePath).standardizedFileURL.path
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        guard normalized.hasPrefix(normalizedHome + "/") else { return false }
        guard !normalized.contains("/../"), !normalized.hasSuffix("/..") else { return false }
        let resolvedHome = URL(fileURLWithPath: normalizedHome).resolvingSymlinksInPath().standardizedFileURL.path
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        return resolved.hasPrefix(resolvedHome + "/")
    }

    static func isSafeAppRemovalPath(
        _ path: String,
        bundleID: String,
        homePath: String,
        excludingBundleID: String,
        excludingPath: String
    ) -> Bool {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard url.pathExtension.lowercased() == "app" else { return false }
        guard !isProtectedApp(
            url: url,
            bundleID: bundleID,
            excludingBundleID: excludingBundleID,
            excludingPath: excludingPath
        ) else { return false }
        let std = url.path
        let normalizedHome = URL(fileURLWithPath: homePath).standardizedFileURL.path
        if std.hasPrefix("/Applications/") && !std.dropFirst("/Applications/".count).contains("/") {
            return true
        }
        if std.hasPrefix(normalizedHome + "/Applications/") {
            let tail = std.dropFirst((normalizedHome + "/Applications/").count)
            return !tail.contains("/")
        }
        // 允许单元测试在临时目录中安全演练（仅限 /var/folders 或 /tmp 下的 .app）
        if std.hasPrefix("/var/folders/") || std.hasPrefix("/private/var/folders/") || std.hasPrefix("/tmp/") || std.hasPrefix("/private/tmp/") {
            return true
        }
        return false
    }
}

func abbreviateHomePath(_ path: String, homePath: String = NSHomeDirectory()) -> String {
    let normalizedHome = URL(fileURLWithPath: homePath).standardizedFileURL.path
    if path == normalizedHome { return "~" }
    if path.hasPrefix(normalizedHome + "/") {
        return "~" + path.dropFirst(normalizedHome.count)
    }
    return path
}

func formatStorageBytes(_ bytes: Int64) -> String {
    guard bytes > 0 else { return "0 B" }
    return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
